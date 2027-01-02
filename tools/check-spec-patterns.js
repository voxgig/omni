#!/usr/bin/env node
/* Copyright © 2026 Voxgig Ltd, MIT License. */

// check-spec-patterns.js — check the wants of each compiled spec against
// the pattern subset that DOCS.md defines.
//
// A want is an entry's `err` text or a text leaf of its `match`. Three
// things are reported, each with the file and the path of the want:
//   - a /pattern/ outside the subset, in the words the runner fails with;
//   - a want in slashes that holds a line end, which makes it a text;
//   - a text want with a letter past ASCII that has a case, which the
//     ports do not all fold alike.
//
// The reader here is the tool's own, so a spec is checked without a port.
//
// Usage: node check-spec-patterns.js [spec.json ...]
//   With no arguments, checks every *.json in ../spec.
//   --self-test additionally proves the reader against its own table.

'use strict'

const Fs = require('node:fs')
const Path = require('node:path')

const SPEC_DIR = Path.resolve(__dirname, '..', 'spec')

const MAXCOUNT = 1000
const MAXDEPTH = 50

const CONTROL = 'tnvfr'
const SETS = 'dDwWsS'
const SYNTAX = '^$\\.*+?()[]{}|/'
const LINEENDS = ['\n', '\r', '\u2028', '\u2029']

class Outside {
  constructor(what, at) {
    this.what = what
    this.at = at
  }
}

const ishigh = (unit) => 0xd800 <= unit && unit <= 0xdbff
const islow = (unit) => 0xdc00 <= unit && unit <= 0xdfff

function hexval(src, at, count) {
  let val = 0
  for (let step = 0; step < count; step++) {
    const unit = src[at + step]
    const digit = 0x30 <= unit && unit <= 0x39 ? unit - 0x30
      : 0x41 <= unit && unit <= 0x46 ? unit - 0x37
        : 0x61 <= unit && unit <= 0x66 ? unit - 0x57 : -1
    if (digit < 0) {
      return -1
    }
    val = val * 16 + digit
  }
  return val
}

// The source as a tree of what repeats what, or an Outside thrown.
function parse(source) {
  const src = []
  for (let at = 0; at < source.length; at++) {
    src.push(source.charCodeAt(at))
  }
  let pos = 0
  let depth = 0

  const is = (ch, offset) => src[pos + (offset || 0)] === ch.charCodeAt(0)
  const out = (what, at) => {
    throw new Outside(what, at)
  }
  const named = (at) => String.fromCharCode(...src.slice(at, ishigh(src[at]) ? at + 2 : at + 1))

  for (let at = 0; at < src.length; at++) {
    if (ishigh(src[at]) && islow(src[at + 1])) {
      at++
    } else if (ishigh(src[at]) || islow(src[at])) {
      out('half of a character past the BMP', at)
    }
  }

  // The unit an escape stands for; -1 for a set or a boundary, left unread.
  function escaped(inclass) {
    const at = pos - 1
    if (src.length <= pos) {
      out('a backslash at the end', at)
    }
    const ch = String.fromCharCode(src[pos])
    if (CONTROL.includes(ch)) {
      pos++
      return 0x09 + CONTROL.indexOf(ch)
    }
    if ('x' === ch) {
      const val = hexval(src, pos + 1, 2)
      if (val < 0) {
        out('\\x without two hex digits', at)
      }
      pos += 3
      return val
    }
    if ('u' === ch) {
      const val = hexval(src, pos + 1, 4)
      if (val < 0) {
        out('\\u without four hex digits', at)
      }
      if (ishigh(val) || islow(val)) {
        out('half of a character past the BMP', at)
      }
      pos += 5
      return val
    }
    if (SYNTAX.includes(ch) || (inclass && '-' === ch)) {
      pos++
      return src[pos - 1]
    }
    if (SETS.includes(ch) || (!inclass && ('b' === ch || 'B' === ch))) {
      return -1
    }
    if (inclass && 'b' === ch) {
      pos++
      return 0x08
    }
    return out('the escape \\' + named(pos), at)
  }

  function parseclass() {
    const open = pos
    pos++
    if (is('^')) {
      pos++
    }
    if (is(']')) {
      out('a class with no member, or with ] as its first', open)
    }

    // One member: its unit, or -1 for a set.
    const member = () => {
      const at = pos
      if (src.length <= pos) {
        out('a class that does not end', open)
      }
      if (is('[')) {
        out('a [ in a class (write \\[)', at)
      }
      if (ishigh(src[pos])) {
        out('a character past the BMP in a class', at)
      }
      pos++
      if (0x5c !== src[at]) {
        return src[at]
      }
      const unit = escaped(true)
      if (unit < 0) {
        pos++
      }
      return unit
    }

    let first = true
    while (!is(']')) {
      if (src.length <= pos) {
        out('a class that does not end', open)
      }
      if (is('-')) {
        if (!first && !is(']', 1)) {
          out('a hyphen in a class that is neither first, last nor between two characters', pos)
        }
        pos++
        first = false
        continue
      }
      first = false
      const at = pos
      const from = member()
      if (!is('-') || is(']', 1)) {
        continue
      }
      if (from < 0) {
        out('a range from a class escape', at)
      }
      pos++
      if (src.length <= pos) {
        out('a class that does not end', open)
      }
      if (is('-')) {
        out('a range to an unescaped hyphen', pos)
      }
      const toat = pos
      const to = member()
      if (to < 0) {
        out('a range to a class escape', toat)
      }
      if (to < from) {
        out('a range out of order', at)
      }
      if (is('-') && !is(']', 1)) {
        out('a hyphen after a range', pos)
      }
    }
    pos++
    return { kind: 'one' }
  }

  // The most a count asks for: {m}, {m,} or {m,n}, digits only.
  function parsecount() {
    const at = pos
    let scan = pos + 1
    const number = () => {
      let val = 0
      let digits = 0
      while (0x30 <= src[scan] && src[scan] <= 0x39) {
        if (4 < ++digits) {
          out('a count past ' + MAXCOUNT, at)
        }
        val = val * 10 + (src[scan] - 0x30)
        scan++
      }
      return 0 === digits ? -1 : val
    }

    const min = number()
    if (min < 0) {
      out('a { that opens no count (write \\{)', at)
    }
    let max = min
    let open = false
    if (0x2c === src[scan]) {
      scan++
      if (0x7d === src[scan]) {
        open = true
      } else {
        max = number()
        if (max < 0) {
          out('a { that opens no count (write \\{)', at)
        }
      }
    }
    if (0x7d !== src[scan]) {
      out('a { that opens no count (write \\{)', at)
    }
    if (max < min) {
      out('a count out of order', at)
    }
    if (MAXCOUNT < min || MAXCOUNT < max) {
      out('a count past ' + MAXCOUNT, at)
    }
    pos = scan + 1
    return open ? min : max
  }

  function parseatom() {
    const at = pos
    if (is('(')) {
      pos++
      if (is('?')) {
        if (!is(':', 1)) {
          out('a group that opens with (? and is not (?:', at)
        }
        pos += 2
      }
      if (MAXDEPTH < ++depth) {
        out('groups nested past ' + MAXDEPTH, at)
      }
      const inner = parsealt()
      depth--
      if (!is(')')) {
        out('a group that does not close', at)
      }
      pos++
      return { kind: 'all', kids: [inner] }
    }
    if (is('[')) {
      return parseclass()
    }
    if (is('.')) {
      pos++
      return { kind: 'one' }
    }
    if (is('^') || is('$')) {
      pos++
      return { kind: 'assertion' }
    }
    if (is('\\')) {
      pos++
      if (0 <= escaped(false)) {
        return { kind: 'one' }
      }
      const boundary = is('b') || is('B')
      pos++
      return { kind: boundary ? 'assertion' : 'one' }
    }
    if (is('*') || is('+') || is('?')) {
      out('a quantifier with nothing to repeat', at)
    }
    if (is('{')) {
      out('a { with nothing to repeat (write \\{)', at)
    }
    if (is('}') || is(']')) {
      out('a ' + named(at) + ' that closes nothing (write it with a backslash)', at)
    }
    pos++
    if (ishigh(src[at])) {
      pos++
      if (is('*') || is('+') || is('?') || is('{')) {
        out('a quantifier on a character past the BMP (group it)', pos)
      }
    }
    return { kind: 'one' }
  }

  function parseterm() {
    const atom = parseatom()
    const at = pos
    let most = -1
    if (is('*')) {
      pos++
      most = 0
    } else if (is('+') || is('?')) {
      pos++
      most = 1
    } else if (is('{')) {
      most = parsecount()
    }
    if (most < 0) {
      return atom
    }
    if ('assertion' === atom.kind) {
      out('a quantifier on an assertion', at)
    }
    if (is('?')) {
      out('a lazy quantifier (the greedy one matches the same texts)', pos)
    }
    if (is('*') || is('+') || is('{')) {
      out('a quantifier on a quantifier', pos)
    }
    return { kind: 'repeat', most, kids: [atom] }
  }

  function parseseq() {
    const kids = []
    while (pos < src.length && !is('|') && !is(')')) {
      kids.push(parseterm())
    }
    return { kind: 'all', kids }
  }

  function parsealt() {
    const kids = [parseseq()]
    while (is('|')) {
      pos++
      kids.push(parseseq())
    }
    return { kind: 'all', kids }
  }

  if (0 === src.length) {
    out('an empty pattern', 0)
  }
  const root = parsealt()
  if (pos < src.length) {
    out('a ) that closes nothing', pos)
  }

  // Counts multiply through nesting, and the product has a ceiling of its own.
  const weigh = (node, room) => {
    let inner = room
    if ('repeat' === node.kind) {
      if (room < node.most) {
        out('counts that multiply past ' + MAXCOUNT, 0)
      }
      inner = 0 < node.most ? Math.floor(room / node.most) : room
    }
    for (const kid of node.kids || []) {
      weigh(kid, inner)
    }
  }
  weigh(root, MAXCOUNT)

  return root
}

// What puts the source outside the subset, as `<what> at <index>`, or null.
function outside(source) {
  try {
    parse(source)
  } catch (err) {
    if (err instanceof Outside) {
      return err.what + ' at ' + err.at
    }
    throw err
  }
  return null
}

// The runner reads a want as a pattern when slashes enclose one character
// or more and it holds no line end.
function slashed(want) {
  return 3 <= want.length && want.startsWith('/') && want.endsWith('/')
}

function casedpastascii(text) {
  for (const ch of text) {
    if (0x7f < ch.codePointAt(0) && (ch.toLowerCase() !== ch || ch.toUpperCase() !== ch)) {
      return ch
    }
  }
  return null
}

// What is wrong with one want, or null.
function judge(want) {
  if (slashed(want)) {
    if (LINEENDS.some((end) => want.includes(end))) {
      return 'a want in slashes that holds a line end is read as a text: ' + JSON.stringify(want)
    }
    const source = want.slice(1, -1)
    const what = outside(source)
    return null === what ? null : 'pattern outside the subset: ' + what + ': /' + source + '/'
  }
  const cased = casedpastascii(want)
  if (null !== cased) {
    const code = cased.codePointAt(0).toString(16).toUpperCase().padStart(4, '0')
    return 'a text want holds a letter past ASCII that has a case (U+' + code + '), ' +
      'which the ports do not all fold alike: ' + JSON.stringify(want)
  }
  return null
}

const ismap = (val) => null != val && 'object' === typeof val && !Array.isArray(val)

// Every want of a spec, as [path, want]. Entries are the members of a `set`.
function wants(spec) {
  const found = []

  const leaves = (val, path) => {
    if ('string' === typeof val) {
      found.push([path, val])
    } else if (Array.isArray(val)) {
      val.forEach((item, index) => leaves(item, path + '[' + index + ']'))
    } else if (ismap(val)) {
      for (const key of Object.keys(val)) {
        leaves(val[key], path + '.' + key)
      }
    }
  }

  const walk = (val, path) => {
    if (Array.isArray(val)) {
      val.forEach((item, index) => walk(item, path + '[' + index + ']'))
      return
    }
    if (!ismap(val)) {
      return
    }
    for (const key of Object.keys(val)) {
      const at = '' === path ? key : path + '.' + key
      if ('set' !== key || !Array.isArray(val.set)) {
        walk(val[key], at)
        continue
      }
      val.set.forEach((entry, index) => {
        if (!ismap(entry)) {
          return
        }
        const ref = at + '[' + index + ']'
        if ('string' === typeof entry.err) {
          found.push([ref + '.err', entry.err])
        }
        leaves(entry.match, ref + '.match')
      })
    }
  }

  walk(spec, '')
  return found
}

// The findings of one spec, as [path, what], and how many wants it holds.
function checkspec(spec) {
  const all = wants(spec)
  const findings = []
  for (const [path, want] of all) {
    const what = judge(want)
    if (null !== what) {
      findings.push([path, what])
    }
  }
  return { findings, wants: all.length, patterns: all.filter(([, want]) => slashed(want)).length }
}

function specfiles(args) {
  if (0 < args.length) {
    return args.map((a) => Path.resolve(a))
  }
  return Fs.readdirSync(SPEC_DIR)
    .filter((n) => n.endsWith('.json'))
    .sort()
    .map((n) => Path.join(SPEC_DIR, n))
}

// A source, then what the reader says of it: null when it is inside.
const TABLE = [
  ['a+?', 'a lazy quantifier (the greedy one matches the same texts) at 2'],
  ['a*?', 'a lazy quantifier (the greedy one matches the same texts) at 2'],
  ['a??', 'a lazy quantifier (the greedy one matches the same texts) at 2'],
  ['a{2,3}?', 'a lazy quantifier (the greedy one matches the same texts) at 6'],
  ['(?=a)', 'a group that opens with (? and is not (?: at 0'],
  ['(?!a)', 'a group that opens with (? and is not (?: at 0'],
  ['(?<=a)b', 'a group that opens with (? and is not (?: at 0'],
  ['(?<!a)b', 'a group that opens with (? and is not (?: at 0'],
  ['(?<n>a)', 'a group that opens with (? and is not (?: at 0'],
  ['(?i)a', 'a group that opens with (? and is not (?: at 0'],
  ['(a)\\1', 'the escape \\1 at 3'],
  ['\\k<n>', 'the escape \\k at 0'],
  ['a{,3}', 'a { that opens no count (write \\{) at 1'],
  ['a{', 'a { that opens no count (write \\{) at 1'],
  ['a{2', 'a { that opens no count (write \\{) at 1'],
  ['a{x}', 'a { that opens no count (write \\{) at 1'],
  ['{', 'a { with nothing to repeat (write \\{) at 0'],
  ['a{1, 3}', 'a { that opens no count (write \\{) at 1'],
  ['a}', 'a } that closes nothing (write it with a backslash) at 1'],
  ['a]', 'a ] that closes nothing (write it with a backslash) at 1'],
  ['a)', 'a ) that closes nothing at 1'],
  ['(a', 'a group that does not close at 0'],
  ['[a', 'a class that does not end at 0'],
  ['[]', 'a class with no member, or with ] as its first at 0'],
  ['[^]', 'a class with no member, or with ] as its first at 0'],
  ['[]a]', 'a class with no member, or with ] as its first at 0'],
  ['[a[b]', 'a [ in a class (write \\[) at 2'],
  ['[[:alpha:]]', 'a [ in a class (write \\[) at 1'],
  ['[a-c-e]', 'a hyphen after a range at 4'],
  ['[a--]', 'a range to an unescaped hyphen at 3'],
  ['[\\d-z]', 'a range from a class escape at 1'],
  ['[a-\\d]', 'a range to a class escape at 3'],
  ['[c-a]', 'a range out of order at 1'],
  ['\\0', 'the escape \\0 at 0'],
  ['\\cJ', 'the escape \\c at 0'],
  ['\\c', 'the escape \\c at 0'],
  ['\\a', 'the escape \\a at 0'],
  ['\\e', 'the escape \\e at 0'],
  ['\\z', 'the escape \\z at 0'],
  ['\\A', 'the escape \\A at 0'],
  ['\\Z', 'the escape \\Z at 0'],
  ['\\h', 'the escape \\h at 0'],
  ['\\p{L}', 'the escape \\p at 0'],
  ['\\#', 'the escape \\# at 0'],
  ['\\"', 'the escape \\" at 0'],
  ['\\ ', 'the escape \\  at 0'],
  ['\\-', 'the escape \\- at 0'],
  ['\\1', 'the escape \\1 at 0'],
  ['\\8', 'the escape \\8 at 0'],
  ['\\\ud83d\ude00', 'the escape \\\ud83d\ude00 at 0'],
  ['\\x4', '\\x without two hex digits at 0'],
  ['\\u004', '\\u without four hex digits at 0'],
  ['\\u{1F600}', '\\u without four hex digits at 0'],
  ['\\ud83d', 'half of a character past the BMP at 0'],
  ['\\ud83d\\ude00', 'half of a character past the BMP at 0'],
  ['\ud83d', 'half of a character past the BMP at 0'],
  ['\ude00', 'half of a character past the BMP at 0'],
  ['[\ud83d\ude00]', 'a character past the BMP in a class at 1'],
  ['\ud83d\ude00+', 'a quantifier on a character past the BMP (group it) at 2'],
  ['\ud83d\ude00{2}', 'a quantifier on a character past the BMP (group it) at 2'],
  ['^*', 'a quantifier on an assertion at 1'],
  ['\\b+', 'a quantifier on an assertion at 2'],
  ['a**', 'a quantifier on a quantifier at 2'],
  ['a{2}{3}', 'a quantifier on a quantifier at 4'],
  ['*a', 'a quantifier with nothing to repeat at 0'],
  ['+', 'a quantifier with nothing to repeat at 0'],
  ['?', 'a quantifier with nothing to repeat at 0'],
  ['|*', 'a quantifier with nothing to repeat at 1'],
  ['a{1001}', 'a count past 1000 at 1'],
  ['a{00001}', 'a count past 1000 at 1'],
  ['(a{100}){11}', 'counts that multiply past 1000 at 0'],
  ['a{3,2}', 'a count out of order at 1'],
  ['(((((((((((((((((((((((((((((((((((((((((((((((((((a)))))))))))))))))))))))))))))))))))))))))))))))))))', 'groups nested past 50 at 50'],
  ['', 'an empty pattern at 0'],
  ['a\\', 'a backslash at the end at 1'],
  ['[a-b-]', null],
  ['a{2}', null],
  ['a{2,}', null],
  ['a{2,3}', null],
  ['\\{\\}\\[\\]', null],
  ['[-a]', null],
  ['[a-]', null],
  ['[a\\-c]', null],
  ['[\\b]', null],
  ['\\x00', null],
  ['\\x0a', null],
  ['(?:\ud83d\ude00)+', null],
  ['x\ud83d\ude00y', null],
  ['(a?){1000}', null],
  ['a{1000}', null],
  ['(a{10}){100}', null],
  ['((((((((((((((((((((((((((((((((((((((((((((((((((a))))))))))))))))))))))))))))))))))))))))))))))))))', null],
  ['()', null],
  ['|', null],
  ['a|', null],
  ['[^-]', null],
  ['[.*+?(){}|$]', null],
  ['\\/', null],
  ['/', null],
  ['[\\]\\[\\\\\\^]', null],
]

const OUTSIDE = 'pattern outside the subset: '

// A check that cannot fail proves nothing: each of these must be reported,
// at this path and in these words.
const REDSPEC = {
  primary: { s: { g: { set: [
    { in: 1, err: '/a+?/' },
    { in: 1, out: 1, match: { out: { deep: [0, '/[[:alpha:]]/'] } } },
    { in: 1, err: '/a\nb/' },
    { in: 1, err: '\u00c9cole' },
    { in: 1, match: { err: '/\ud83d/' } },
  ] } } },
  legacy: { set: [{ in: 1, err: '/(?<n>a)/' }] },
}

const REDWANT = [
  ['primary.s.g.set[0].err', OUTSIDE + 'a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/'],
  ['primary.s.g.set[1].match.out.deep[1]', OUTSIDE + 'a [ in a class (write \\[) at 1: /[[:alpha:]]/'],
  ['primary.s.g.set[2].err', 'a want in slashes that holds a line end is read as a text: "/a\\nb/"'],
  ['primary.s.g.set[3].err', 'a text want holds a letter past ASCII that has a case (U+00C9), ' +
    'which the ports do not all fold alike: "\u00c9cole"'],
  ['primary.s.g.set[4].match.err', OUTSIDE + 'half of a character past the BMP at 0: /\ud83d/'],
  ['legacy.set[0].err', OUTSIDE + 'a group that opens with (? and is not (?: at 0: /(?<n>a)/'],
]

// What is not a want is not read: a subject's input, and a text no fold changes.
const GREENSPEC = {
  primary: { s: { g: { set: [
    { fn: 'checkpattern', in: 'a+?', out: OUTSIDE + 'a lazy quantifier at 2: /a+?/' },
    { fn: 'matchval', args: ['/a+?/', { set: [{ err: '/a+?/' }] }], out: false },
    { in: { err: '/a+?/', match: '/a+?/' }, out: '/a+?/', err: '/^a+\\/$/' },
    { in: 1, err: 'index \u4e2d\u6587 \u0301' },
    { in: 1, err: '//', match: { out: '/' } },
    { in: 1, err: true },
  ] } } },
}

function selftest() {
  let bad = 0

  for (const [source, want] of TABLE) {
    const got = outside(source)
    if (got !== want) {
      bad++
      console.error('WRONG    ' + JSON.stringify(source) + ': ' + got + ', not ' + want)
    }
  }
  console.log('table    ' + TABLE.length + ' sources')

  const red = checkspec(REDSPEC).findings
  for (const [path, what] of REDWANT) {
    if (red.some(([gotpath, gotwhat]) => gotpath === path && gotwhat === what)) {
      console.log('red      ' + path)
    } else {
      bad++
      console.error('NOT RED  ' + path + ' — the check did not report it as expected')
    }
  }
  if (red.length !== REDWANT.length) {
    bad++
    console.error('WRONG    ' + red.length + ' findings where ' + REDWANT.length + ' were planted')
  }

  const green = checkspec(GREENSPEC)
  if (0 < green.findings.length || 4 !== green.wants) {
    bad++
    console.error('WRONG    the clean spec: ' + JSON.stringify(green))
  } else {
    console.log('green    a spec with none')
  }

  return bad
}

function main() {
  const args = process.argv.slice(2)
  const files = specfiles(args.filter((a) => !a.startsWith('-')))

  let bad = 0

  for (const file of files) {
    const rel = Path.relative(process.cwd(), file)
    let res
    try {
      res = checkspec(JSON.parse(Fs.readFileSync(file, 'utf8')))
    } catch (err) {
      bad++
      console.error('BAD      ' + rel)
      console.error('  ' + err.message)
      continue
    }

    if (0 === res.findings.length) {
      console.log('ok       ' + rel + ' (' + res.wants + ' wants, ' + res.patterns + ' in slashes)')
      continue
    }
    bad += res.findings.length
    console.error('BAD      ' + rel)
    for (const [path, what] of res.findings) {
      console.error('  ' + path + ': ' + what)
    }
  }

  if (args.includes('--self-test')) {
    bad += selftest()
  }

  if (bad) {
    console.error('\n' + bad + ' spec pattern failure(s)')
    process.exit(1)
  }
}

main()
