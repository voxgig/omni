package omni

import (
	"fmt"
	"regexp"
	"regexp/syntax"
	"strconv"
	"strings"
	"unicode/utf16"
	"unicode/utf8"
)

// The pattern subset. A source is read by UTF-16 unit, as a RegExp with no
// flag reads it, into a tree; the tree is then written out as a new pattern
// for the regexp package. DOCS.md gives the grammar.

const (
	maxcount = 1000
	maxdepth = 50

	// The max of a repeat that has none.
	unbounded = -1

	// A half is one character of plane 15 to the engine.
	halfshift = 0xf0000 - 0xd800

	syntaxchars = `^$\.*+?()[]{}|/`
	nocount     = `a { that opens no count (write \{)`
)

type span struct{ lo, hi int }

var (
	digitset = []span{{0x30, 0x39}}
	wordset  = []span{{0x30, 0x39}, {0x41, 0x5a}, {0x5f, 0x5f}, {0x61, 0x7a}}
	spaceset = []span{{0x09, 0x0d}, {0x20, 0x20}, {0xa0, 0xa0}, {0x1680, 0x1680}, {0x2000, 0x200a},
		{0x2028, 0x2029}, {0x202f, 0x202f}, {0x205f, 0x205f}, {0x3000, 0x3000}, {0xfeff, 0xfeff}}
	lineends = []span{{0x0a, 0x0a}, {0x0d, 0x0d}, {0x2028, 0x2029}}

	controlunits = map[int]int{'t': 0x09, 'n': 0x0a, 'v': 0x0b, 'f': 0x0c, 'r': 0x0d}
)

type nodekind int

const (
	charnode nodekind = iota
	classnode
	startnode
	endnode
	boundarynode
	groupnode
	seqnode
	altnode
	repeatnode
)

// node is one node of a parsed pattern: inner for a group and a repeat, kids
// for a sequence and an alternation.
type node struct {
	kind    nodekind
	unit    int
	ranges  []span
	negated bool
	inner   *node
	kids    []*node
	min     int
	max     int
}

type refusal struct {
	what string
	at   int
}

type patternreader struct {
	src   []uint16
	pos   int
	depth int
}

func ishigh(unit int) bool {
	return 0xd800 <= unit && unit <= 0xdbff
}

func ishalf(unit int) bool {
	return 0xd800 <= unit && unit <= 0xdfff
}

func among(chars string, unit int) bool {
	return unit < utf8.RuneSelf && 0 <= strings.IndexByte(chars, byte(unit))
}

// units reads a text as the units of UTF-16. A run of bytes that starts a
// character and then stops is one U+FFFD, and the byte that stopped it is
// read again.
func units(text string) []uint16 {
	out := make([]uint16, 0, len(text))
	for at := 0; at < len(text); {
		char, size := utf8.DecodeRuneInString(text[at:])
		if utf8.RuneError == char && 1 == size {
			for size < len(text)-at && !utf8.FullRuneInString(text[at:at+size+1]) {
				size++
			}
		}
		out = utf16.AppendRune(out, char)
		at += size
	}
	return out
}

// maptext is the text the engine is handed: one character a unit.
func maptext(text string) string {
	var out strings.Builder
	out.Grow(len(text))
	for _, unit := range units(text) {
		if ishalf(int(unit)) {
			out.WriteRune(rune(unit) + halfshift)
		} else {
			out.WriteRune(rune(unit))
		}
	}
	return out.String()
}

func complement(ranges []span) []span {
	out := []span{}
	from := 0
	for _, one := range ranges {
		if from < one.lo {
			out = append(out, span{from, one.lo - 1})
		}
		from = one.hi + 1
	}
	if from <= 0xffff {
		out = append(out, span{from, 0xffff})
	}
	return out
}

func setof(name int) []span {
	switch name | 0x20 {
	case 'd':
		return digitset
	case 'w':
		return wordset
	}
	return spaceset
}

// hexval is the value of count hex digits at a position, or -1.
func hexval(src []uint16, at int, count int) int {
	val := 0
	for step := 0; step < count; step++ {
		if len(src) <= at+step {
			return -1
		}
		unit := int(src[at+step])
		switch {
		case '0' <= unit && unit <= '9':
			val = val*16 + unit - '0'
		case 'A' <= unit && unit <= 'F':
			val = val*16 + unit - 'A' + 10
		case 'a' <= unit && unit <= 'f':
			val = val*16 + unit - 'a' + 10
		default:
			return -1
		}
	}
	return val
}

func (reader *patternreader) is(char byte) bool {
	return reader.pos < len(reader.src) && uint16(char) == reader.src[reader.pos]
}

func (reader *patternreader) nextis(char byte) bool {
	return reader.pos+1 < len(reader.src) && uint16(char) == reader.src[reader.pos+1]
}

// named is the character at a position as a sentence names it: both halves
// of one past the BMP.
func (reader *patternreader) named(at int) string {
	unit := rune(reader.src[at])
	if ishigh(int(unit)) && at+1 < len(reader.src) {
		return string(utf16.DecodeRune(unit, rune(reader.src[at+1])))
	}
	return string(unit)
}

// escapedchar is the unit an escape stands for, or -1 for a set or a
// boundary, which is left unread.
func (reader *patternreader) escapedchar(inclass bool) (int, *refusal) {
	at := reader.pos - 1
	if len(reader.src) <= reader.pos {
		return 0, &refusal{"a backslash at the end", at}
	}
	unit := int(reader.src[reader.pos])

	if control, is := controlunits[unit]; is {
		reader.pos++
		return control, nil
	}
	if 'x' == unit || 'u' == unit {
		count, what := 2, `\x without two hex digits`
		if 'u' == unit {
			count, what = 4, `\u without four hex digits`
		}
		val := hexval(reader.src, reader.pos+1, count)
		if val < 0 {
			return 0, &refusal{what, at}
		}
		if ishalf(val) {
			return 0, &refusal{"half of a character past the BMP", at}
		}
		reader.pos += 1 + count
		return val, nil
	}
	if among(syntaxchars, unit) || (inclass && '-' == unit) {
		reader.pos++
		return unit, nil
	}
	if among("dDwWsS", unit) || (!inclass && ('b' == unit || 'B' == unit)) {
		return -1, nil
	}
	if inclass && 'b' == unit {
		reader.pos++
		return 0x08, nil
	}
	return 0, &refusal{`the escape \` + reader.named(reader.pos), at}
}

// member is one member of a class: its unit, or the ranges of a set.
func (reader *patternreader) member(open int) (int, []span, *refusal) {
	at := reader.pos
	if len(reader.src) <= reader.pos {
		return 0, nil, &refusal{"a class that does not end", open}
	}
	unit := int(reader.src[reader.pos])
	if '[' == unit {
		return 0, nil, &refusal{`a [ in a class (write \[)`, at}
	}
	if ishigh(unit) {
		return 0, nil, &refusal{"a character past the BMP in a class", at}
	}
	reader.pos++
	if '\\' != unit {
		return unit, nil, nil
	}

	got, ref := reader.escapedchar(true)
	if nil != ref || 0 <= got {
		return got, nil, ref
	}
	name := int(reader.src[reader.pos])
	reader.pos++
	if among("DWS", name) {
		return 0, complement(setof(name)), nil
	}
	return 0, setof(name), nil
}

func (reader *patternreader) parseclass() (*node, *refusal) {
	open := reader.pos
	reader.pos++
	negated := reader.is('^')
	if negated {
		reader.pos++
	}
	if reader.is(']') {
		return nil, &refusal{"a class with no member, or with ] as its first", open}
	}

	ranges := []span{}
	first := true
	for !reader.is(']') {
		if len(reader.src) <= reader.pos {
			return nil, &refusal{"a class that does not end", open}
		}
		if reader.is('-') {
			if !first && !reader.nextis(']') {
				return nil, &refusal{"a hyphen in a class that is neither first, last nor between two characters", reader.pos}
			}
			reader.pos++
			ranges = append(ranges, span{'-', '-'})
			first = false
			continue
		}
		first = false

		at := reader.pos
		from, set, ref := reader.member(open)
		if nil != ref {
			return nil, ref
		}
		if !reader.is('-') || reader.nextis(']') {
			if nil == set {
				set = []span{{from, from}}
			}
			ranges = append(ranges, set...)
			continue
		}
		if nil != set {
			return nil, &refusal{"a range from a class escape", at}
		}
		reader.pos++
		if len(reader.src) <= reader.pos {
			return nil, &refusal{"a class that does not end", open}
		}
		if reader.is('-') {
			return nil, &refusal{"a range to an unescaped hyphen", reader.pos}
		}
		toat := reader.pos
		to, toset, ref := reader.member(open)
		if nil != ref {
			return nil, ref
		}
		if nil != toset {
			return nil, &refusal{"a range to a class escape", toat}
		}
		if to < from {
			return nil, &refusal{"a range out of order", at}
		}
		ranges = append(ranges, span{from, to})
		if reader.is('-') && !reader.nextis(']') {
			return nil, &refusal{"a hyphen after a range", reader.pos}
		}
	}
	reader.pos++
	return &node{kind: classnode, ranges: ranges, negated: negated}, nil
}

// parsecount reads {m}, {m,} or {m,n}, digit by digit: a number is refused
// past the digits a count may have before anything is added up.
func (reader *patternreader) parsecount() (int, int, *refusal) {
	at := reader.pos
	scan := reader.pos + 1
	src := reader.src
	past := "a count past " + strconv.Itoa(maxcount)

	number := func() (int, *refusal) {
		val, digits := 0, 0
		for scan < len(src) && '0' <= src[scan] && src[scan] <= '9' {
			if digits++; 4 < digits {
				return 0, &refusal{past, at}
			}
			val = val*10 + int(src[scan]-'0')
			scan++
		}
		if 0 == digits {
			return 0, &refusal{nocount, at}
		}
		return val, nil
	}

	least, ref := number()
	if nil != ref {
		return 0, 0, ref
	}
	most := least
	if scan < len(src) && ',' == src[scan] {
		scan++
		if scan < len(src) && '}' == src[scan] {
			most = unbounded
		} else if most, ref = number(); nil != ref {
			return 0, 0, ref
		}
	}
	if len(src) <= scan || '}' != src[scan] {
		return 0, 0, &refusal{nocount, at}
	}
	if unbounded != most && most < least {
		return 0, 0, &refusal{"a count out of order", at}
	}
	if maxcount < least || maxcount < most {
		return 0, 0, &refusal{past, at}
	}
	reader.pos = scan + 1
	return least, most, nil
}

func (reader *patternreader) parseatom() (*node, *refusal) {
	at := reader.pos
	if reader.is('(') {
		reader.pos++
		if reader.is('?') {
			if !reader.nextis(':') {
				return nil, &refusal{"a group that opens with (? and is not (?:", at}
			}
			reader.pos += 2
		}
		if reader.depth++; maxdepth < reader.depth {
			return nil, &refusal{"groups nested past " + strconv.Itoa(maxdepth), at}
		}
		inner, ref := reader.parsealt()
		if nil != ref {
			return nil, ref
		}
		reader.depth--
		if !reader.is(')') {
			return nil, &refusal{"a group that does not close", at}
		}
		reader.pos++
		return &node{kind: groupnode, inner: inner}, nil
	}
	if reader.is('[') {
		return reader.parseclass()
	}
	if reader.is('.') {
		reader.pos++
		return &node{kind: classnode, ranges: lineends, negated: true}, nil
	}
	if reader.is('^') {
		reader.pos++
		return &node{kind: startnode}, nil
	}
	if reader.is('$') {
		reader.pos++
		return &node{kind: endnode}, nil
	}
	if reader.is('\\') {
		reader.pos++
		unit, ref := reader.escapedchar(false)
		if nil != ref {
			return nil, ref
		}
		if 0 <= unit {
			return &node{kind: charnode, unit: unit}, nil
		}
		name := int(reader.src[reader.pos])
		reader.pos++
		if 'b' == name || 'B' == name {
			return &node{kind: boundarynode, negated: 'B' == name}, nil
		}
		return &node{kind: classnode, ranges: setof(name), negated: among("DWS", name)}, nil
	}
	if reader.is('*') || reader.is('+') || reader.is('?') {
		return nil, &refusal{"a quantifier with nothing to repeat", at}
	}
	if reader.is('{') {
		return nil, &refusal{`a { with nothing to repeat (write \{)`, at}
	}
	if reader.is('}') || reader.is(']') {
		return nil, &refusal{"a " + reader.named(at) + " that closes nothing (write it with a backslash)", at}
	}

	first := &node{kind: charnode, unit: int(reader.src[at])}
	reader.pos++
	if !ishigh(first.unit) || len(reader.src) <= reader.pos {
		return first, nil
	}
	// A quantifier here would repeat the second half alone.
	second := &node{kind: charnode, unit: int(reader.src[reader.pos])}
	reader.pos++
	if reader.is('*') || reader.is('+') || reader.is('?') || reader.is('{') {
		return nil, &refusal{"a quantifier on a character past the BMP (group it)", reader.pos}
	}
	return &node{kind: seqnode, kids: []*node{first, second}}, nil
}

func (reader *patternreader) parseterm() (*node, *refusal) {
	atom, ref := reader.parseatom()
	if nil != ref {
		return nil, ref
	}

	at := reader.pos
	least, most := 0, 0
	switch {
	case reader.is('*'):
		reader.pos++
		least, most = 0, unbounded
	case reader.is('+'):
		reader.pos++
		least, most = 1, unbounded
	case reader.is('?'):
		reader.pos++
		least, most = 0, 1
	case reader.is('{'):
		if least, most, ref = reader.parsecount(); nil != ref {
			return nil, ref
		}
	default:
		return atom, nil
	}

	if startnode == atom.kind || endnode == atom.kind || boundarynode == atom.kind {
		return nil, &refusal{"a quantifier on an assertion", at}
	}
	if reader.is('?') {
		return nil, &refusal{"a lazy quantifier (the greedy one matches the same texts)", reader.pos}
	}
	if reader.is('*') || reader.is('+') || reader.is('{') {
		return nil, &refusal{"a quantifier on a quantifier", reader.pos}
	}
	return &node{kind: repeatnode, inner: atom, min: least, max: most}, nil
}

func (reader *patternreader) parseseq() (*node, *refusal) {
	kids := []*node{}
	for reader.pos < len(reader.src) && !reader.is('|') && !reader.is(')') {
		term, ref := reader.parseterm()
		if nil != ref {
			return nil, ref
		}
		kids = append(kids, term)
	}
	return &node{kind: seqnode, kids: kids}, nil
}

func (reader *patternreader) parsealt() (*node, *refusal) {
	first, ref := reader.parseseq()
	if nil != ref || !reader.is('|') {
		return first, ref
	}
	branches := []*node{first}
	for reader.is('|') {
		reader.pos++
		branch, ref := reader.parseseq()
		if nil != ref {
			return nil, ref
		}
		branches = append(branches, branch)
	}
	return &node{kind: altnode, kids: branches}, nil
}

// heavy reports nested counts whose product passes the room: a zero count
// weighs as one, and a count with no max as its min.
func heavy(tree *node, room int) bool {
	switch tree.kind {
	case repeatnode:
		most := tree.max
		if unbounded == most {
			most = tree.min
		}
		if room < most {
			return true
		}
		if 0 < most {
			room /= most
		}
		return heavy(tree.inner, room)
	case groupnode:
		return heavy(tree.inner, room)
	case seqnode, altnode:
		for _, kid := range tree.kids {
			if heavy(kid, room) {
				return true
			}
		}
	}
	return false
}

func (reader *patternreader) parse() (*node, *refusal) {
	if 0 == len(reader.src) {
		return nil, &refusal{"an empty pattern", 0}
	}
	root, ref := reader.parsealt()
	if nil != ref {
		return nil, ref
	}
	if reader.pos < len(reader.src) {
		return nil, &refusal{"a ) that closes nothing", reader.pos}
	}
	// Weighed last, so that any other refusal of the source comes first.
	if heavy(root, maxcount) {
		return nil, &refusal{"counts that multiply past " + strconv.Itoa(maxcount), 0}
	}
	return root, nil
}

// parsepattern is the gate: the tree of a source in the subset, or the
// sentence that refuses it.
func parsepattern(source string) (*node, string) {
	reader := &patternreader{src: units(source)}
	root, ref := reader.parse()
	if nil != ref {
		return nil, "pattern outside the subset: " + ref.what + " at " + strconv.Itoa(ref.at) + ": /" + source + "/"
	}
	return root, ""
}

func alnum(unit int) bool {
	return ('0' <= unit && unit <= '9') || ('A' <= unit && unit <= 'Z') || ('a' <= unit && unit <= 'z')
}

func writeunit(out *strings.Builder, unit int) {
	if alnum(unit) {
		out.WriteByte(byte(unit))
		return
	}
	fmt.Fprintf(out, `\x{%X}`, unit)
}

func writespan(out *strings.Builder, lo int, hi int) {
	writeunit(out, lo)
	if lo < hi {
		out.WriteByte('-')
		writeunit(out, hi)
	}
}

// writeranges cuts a range at the halves, whose part is written as the
// characters of plane 15 that stand for them.
func writeranges(out *strings.Builder, ranges []span) {
	for _, one := range ranges {
		if one.lo <= 0xd7ff {
			writespan(out, one.lo, min(one.hi, 0xd7ff))
		}
		if 0xd800 <= one.hi && one.lo <= 0xdfff {
			writespan(out, max(one.lo, 0xd800)+halfshift, min(one.hi, 0xdfff)+halfshift)
		}
		if 0xe000 <= one.hi {
			writespan(out, max(one.lo, 0xe000), one.hi)
		}
	}
}

func writecount(out *strings.Builder, least int, most int) {
	switch {
	case 0 == least && unbounded == most:
		out.WriteByte('*')
	case 1 == least && unbounded == most:
		out.WriteByte('+')
	case 0 == least && 1 == most:
		out.WriteByte('?')
	case least == most:
		out.WriteString("{" + strconv.Itoa(least) + "}")
	case unbounded == most:
		out.WriteString("{" + strconv.Itoa(least) + ",}")
	default:
		out.WriteString("{" + strconv.Itoa(least) + "," + strconv.Itoa(most) + "}")
	}
}

func writenode(out *strings.Builder, tree *node) {
	switch tree.kind {
	case charnode:
		if ishalf(tree.unit) {
			writeunit(out, tree.unit+halfshift)
		} else {
			writeunit(out, tree.unit)
		}
	case classnode:
		out.WriteByte('[')
		if tree.negated {
			out.WriteByte('^')
		}
		writeranges(out, tree.ranges)
		out.WriteByte(']')
	case startnode:
		out.WriteString(`\A`)
	case endnode:
		out.WriteString(`\z`)
	case boundarynode:
		if tree.negated {
			out.WriteString(`\B`)
		} else {
			out.WriteString(`\b`)
		}
	case groupnode:
		out.WriteString("(?:")
		writenode(out, tree.inner)
		out.WriteByte(')')
	case seqnode:
		for _, kid := range tree.kids {
			writenode(out, kid)
		}
	case altnode:
		for index, kid := range tree.kids {
			if 0 < index {
				out.WriteByte('|')
			}
			writenode(out, kid)
		}
	case repeatnode:
		bare := charnode == tree.inner.kind || classnode == tree.inner.kind || groupnode == tree.inner.kind
		if !bare {
			out.WriteString("(?:")
		}
		writenode(out, tree.inner)
		if !bare {
			out.WriteByte(')')
		}
		writecount(out, tree.min, tree.max)
	}
}

// emitpattern writes a tree as a new pattern for the engine: each character
// by its number and each set as its ranges, so that the engine's own reading
// of an escape, a class or a brace never reaches the answer.
func emitpattern(root *node) string {
	var out strings.Builder
	out.WriteString("(?:")
	writenode(&out, root)
	out.WriteByte(')')
	return out.String()
}

// findpattern reports whether the pattern of a source is found anywhere in
// the text, or gives the sentence that refuses the source. The engine keeps
// a limit of its own on the size of a pattern, which the gate does not know.
func findpattern(source string, text string) (bool, string) {
	root, refused := parsepattern(source)
	if "" != refused {
		return false, refused
	}
	engine, err := regexp.Compile(emitpattern(root))
	if nil != err {
		reason := err.Error()
		if parsing, is := err.(*syntax.Error); is {
			reason = string(parsing.Code)
		}
		return false, "pattern the engine refuses: " + reason + ": /" + source + "/"
	}
	return engine.MatchString(maptext(text)), ""
}
