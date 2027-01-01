
// The pattern subset: the gate that reads a source, and the engine that
// matches one. DOCS.md gives the grammar. A source and a text are read by
// UTF-16 unit, as a RegExp with no flag reads them.

use std::sync::Arc;

const MAXCOUNT: usize = 1000;
const MAXDEPTH: usize = 50;

type Range = (u16, u16);

const DIGIT: &[Range] = &[(0x30, 0x39)];
const WORD: &[Range] = &[(0x30, 0x39), (0x41, 0x5a), (0x5f, 0x5f), (0x61, 0x7a)];
const SPACE: &[Range] = &[
    (0x09, 0x0d),
    (0x20, 0x20),
    (0xa0, 0xa0),
    (0x1680, 0x1680),
    (0x2000, 0x200a),
    (0x2028, 0x2029),
    (0x202f, 0x202f),
    (0x205f, 0x205f),
    (0x3000, 0x3000),
    (0xfeff, 0xfeff),
];
const LINEEND: &[Range] = &[(0x0a, 0x0a), (0x0d, 0x0d), (0x2028, 0x2029)];

const SYNTAX: &str = "^$\\.*+?()[]{}|/";

const NOCOUNT: &str = "a { that opens no count (write \\{)";

enum Node {
    Char(u16),
    Class(Arc<[Range]>, bool),
    Start,
    End,
    Boundary(bool),
    Group(Box<Node>),
    Seq(Vec<Node>),
    Alt(Vec<Node>),
    Repeat(Box<Node>, usize, Option<usize>),
}

struct Refusal {
    what: String,
    at: usize,
}

fn refuse<T>(what: &str, at: usize) -> Result<T, Refusal> {
    Err(Refusal {
        what: what.to_string(),
        at,
    })
}

enum Member {
    Unit(u16),
    Set(Vec<Range>),
}

fn ishigh(unit: u16) -> bool {
    (0xd800..=0xdbff).contains(&unit)
}

fn letter(unit: u16) -> char {
    char::from_u32(u32::from(unit)).unwrap_or('\u{fffd}')
}

fn complement(ranges: &[Range]) -> Vec<Range> {
    let mut out = Vec::new();
    let mut from = 0u32;

    for &(lo, hi) in ranges {
        if from < u32::from(lo) {
            out.push((from as u16, lo - 1));
        }
        from = u32::from(hi) + 1;
    }
    if from <= 0xffff {
        out.push((from as u16, 0xffff));
    }

    out
}

fn setof(name: char) -> &'static [Range] {
    match name.to_ascii_lowercase() {
        'd' => DIGIT,
        'w' => WORD,
        _ => SPACE,
    }
}

struct Reader<'a> {
    src: &'a [u16],
    pos: usize,
    depth: usize,
}

impl Reader<'_> {
    fn is(&self, want: char, offset: usize) -> bool {
        self.src.get(self.pos + offset).map(|unit| letter(*unit)) == Some(want)
    }

    fn isany(&self, wants: &str) -> bool {
        wants.chars().any(|want| self.is(want, 0))
    }

    // The value of `count` hex digits at `at`, read digit by digit.
    fn hexval(&self, at: usize, count: usize) -> Option<u16> {
        let mut val = 0u16;

        for step in 0..count {
            let digit = match letter(*self.src.get(at + step)?) {
                ch @ '0'..='9' => ch as u16 - 0x30,
                ch @ 'A'..='F' => ch as u16 - 0x37,
                ch @ 'a'..='f' => ch as u16 - 0x57,
                _ => return None,
            };
            val = val * 16 + digit;
        }

        Some(val)
    }

    // The unit an escape stands for, or None for a set or a boundary, which
    // is left unread.
    fn escaped(&mut self, inclass: bool) -> Result<Option<u16>, Refusal> {
        let at = self.pos - 1;
        let unit = match self.src.get(self.pos) {
            Some(unit) => *unit,
            None => return refuse("a backslash at the end", at),
        };
        let ch = letter(unit);

        let control = match ch {
            't' => Some(0x09),
            'n' => Some(0x0a),
            'v' => Some(0x0b),
            'f' => Some(0x0c),
            'r' => Some(0x0d),
            _ => None,
        };
        if control.is_some() {
            self.pos += 1;
            return Ok(control);
        }

        if 'x' == ch {
            let val = match self.hexval(self.pos + 1, 2) {
                Some(val) => val,
                None => return refuse("\\x without two hex digits", at),
            };
            self.pos += 3;
            return Ok(Some(val));
        }

        if 'u' == ch {
            let val = match self.hexval(self.pos + 1, 4) {
                Some(val) => val,
                None => return refuse("\\u without four hex digits", at),
            };
            if (0xd800..=0xdfff).contains(&val) {
                return refuse("half of a character past the BMP", at);
            }
            self.pos += 5;
            return Ok(Some(val));
        }

        if SYNTAX.contains(ch) || (inclass && '-' == ch) {
            self.pos += 1;
            return Ok(Some(unit));
        }
        if "dDwWsS".contains(ch) || (!inclass && ('b' == ch || 'B' == ch)) {
            return Ok(None);
        }
        if inclass && 'b' == ch {
            self.pos += 1;
            return Ok(Some(0x08));
        }

        // A character past the BMP is named whole, as both of its units.
        let width = if ishigh(unit) { 2 } else { 1 };
        let units = self.src.iter().skip(self.pos).take(width);
        let named = String::from_utf16_lossy(&units.copied().collect::<Vec<u16>>());
        refuse(&format!("the escape \\{}", named), at)
    }

    fn member(&mut self, open: usize) -> Result<Member, Refusal> {
        let at = self.pos;
        let unit = match self.src.get(self.pos) {
            Some(unit) => *unit,
            None => return refuse("a class that does not end", open),
        };
        if self.is('[', 0) {
            return refuse("a [ in a class (write \\[)", at);
        }
        if ishigh(unit) {
            return refuse("a character past the BMP in a class", at);
        }
        self.pos += 1;
        if '\\' != letter(unit) {
            return Ok(Member::Unit(unit));
        }

        if let Some(unit) = self.escaped(true)? {
            return Ok(Member::Unit(unit));
        }
        let name = self.src.get(self.pos).map_or('s', |unit| letter(*unit));
        self.pos += 1;
        Ok(Member::Set(if name.is_ascii_lowercase() {
            setof(name).to_vec()
        } else {
            complement(setof(name))
        }))
    }

    fn parseclass(&mut self) -> Result<Node, Refusal> {
        let open = self.pos;
        self.pos += 1;

        let negated = self.is('^', 0);
        if negated {
            self.pos += 1;
        }
        if self.is(']', 0) {
            return refuse("a class with no member, or with ] as its first", open);
        }

        let mut ranges: Vec<Range> = Vec::new();
        let mut first = true;

        while !self.is(']', 0) {
            if self.src.len() <= self.pos {
                return refuse("a class that does not end", open);
            }
            if self.is('-', 0) {
                if !first && !self.is(']', 1) {
                    return refuse(
                        "a hyphen in a class that is neither first, last nor between two characters",
                        self.pos,
                    );
                }
                self.pos += 1;
                ranges.push((0x2d, 0x2d));
                first = false;
                continue;
            }
            first = false;

            let at = self.pos;
            let from = self.member(open)?;
            if !self.is('-', 0) || self.is(']', 1) {
                match from {
                    Member::Unit(unit) => ranges.push((unit, unit)),
                    Member::Set(set) => ranges.extend(set),
                }
                continue;
            }

            let from = match from {
                Member::Unit(unit) => unit,
                Member::Set(_) => return refuse("a range from a class escape", at),
            };
            self.pos += 1;
            if self.src.len() <= self.pos {
                return refuse("a class that does not end", open);
            }
            if self.is('-', 0) {
                return refuse("a range to an unescaped hyphen", self.pos);
            }
            let toat = self.pos;
            let to = match self.member(open)? {
                Member::Unit(unit) => unit,
                Member::Set(_) => return refuse("a range to a class escape", toat),
            };
            if to < from {
                return refuse("a range out of order", at);
            }
            ranges.push((from, to));
            if self.is('-', 0) && !self.is(']', 1) {
                return refuse("a hyphen after a range", self.pos);
            }
        }
        self.pos += 1;

        Ok(Node::Class(ranges.into(), negated))
    }

    // The number at `scan`, read digit by digit and refused past its fourth
    // digit, or None where no digit stands.
    fn number(&self, scan: &mut usize, at: usize) -> Result<Option<usize>, Refusal> {
        let mut val = 0usize;
        let mut digits = 0usize;

        while let Some(digit @ '0'..='9') = self.src.get(*scan).map(|unit| letter(*unit)) {
            digits += 1;
            if 4 < digits {
                return refuse(&format!("a count past {}", MAXCOUNT), at);
            }
            val = val * 10 + (digit as usize - 0x30);
            *scan += 1;
        }

        Ok(if 0 == digits { None } else { Some(val) })
    }

    fn parsecount(&mut self) -> Result<(usize, Option<usize>), Refusal> {
        let at = self.pos;
        let mut scan = self.pos + 1;
        let unitat = |scan: usize| self.src.get(scan).map(|unit| letter(*unit));

        let min = match self.number(&mut scan, at)? {
            Some(min) => min,
            None => return refuse(NOCOUNT, at),
        };
        let mut max = Some(min);
        if Some(',') == unitat(scan) {
            scan += 1;
            if Some('}') == unitat(scan) {
                max = None;
            } else {
                max = self.number(&mut scan, at)?;
                if max.is_none() {
                    return refuse(NOCOUNT, at);
                }
            }
        }
        if Some('}') != unitat(scan) {
            return refuse(NOCOUNT, at);
        }
        let most = max.unwrap_or(min);
        if most < min {
            return refuse("a count out of order", at);
        }
        if MAXCOUNT < min || MAXCOUNT < most {
            return refuse(&format!("a count past {}", MAXCOUNT), at);
        }
        self.pos = scan + 1;

        Ok((min, max))
    }

    fn parseatom(&mut self) -> Result<Node, Refusal> {
        let at = self.pos;
        let unit = match self.src.get(at) {
            Some(unit) => *unit,
            None => return Ok(Node::Seq(Vec::new())),
        };

        match letter(unit) {
            '(' => {
                self.pos += 1;
                if self.is('?', 0) {
                    if !self.is(':', 1) {
                        return refuse("a group that opens with (? and is not (?:", at);
                    }
                    self.pos += 2;
                }
                self.depth += 1;
                if MAXDEPTH < self.depth {
                    return refuse(&format!("groups nested past {}", MAXDEPTH), at);
                }
                let inner = self.parsealt()?;
                self.depth -= 1;
                if !self.is(')', 0) {
                    return refuse("a group that does not close", at);
                }
                self.pos += 1;
                return Ok(Node::Group(Box::new(inner)));
            }
            '[' => return self.parseclass(),
            '.' => {
                self.pos += 1;
                return Ok(Node::Class(LINEEND.into(), true));
            }
            '^' => {
                self.pos += 1;
                return Ok(Node::Start);
            }
            '$' => {
                self.pos += 1;
                return Ok(Node::End);
            }
            '\\' => {
                self.pos += 1;
                if let Some(unit) = self.escaped(false)? {
                    return Ok(Node::Char(unit));
                }
                let name = self.src.get(self.pos).map_or('s', |unit| letter(*unit));
                self.pos += 1;
                return Ok(match name {
                    'b' => Node::Boundary(false),
                    'B' => Node::Boundary(true),
                    _ => Node::Class(setof(name).into(), name.is_ascii_uppercase()),
                });
            }
            '*' | '+' | '?' => return refuse("a quantifier with nothing to repeat", at),
            '{' => return refuse("a { with nothing to repeat (write \\{)", at),
            closer @ ('}' | ']') => {
                return refuse(
                    &format!(
                        "a {} that closes nothing (write it with a backslash)",
                        closer
                    ),
                    at,
                )
            }
            _ => {}
        }

        self.pos += 1;
        if !ishigh(unit) {
            return Ok(Node::Char(unit));
        }

        // A quantifier here would repeat the second half alone.
        let low = self.src.get(self.pos).copied();
        self.pos += 1;
        if self.isany("*+?{") {
            return refuse(
                "a quantifier on a character past the BMP (group it)",
                self.pos,
            );
        }
        let mut nodes = vec![Node::Char(unit)];
        nodes.extend(low.map(Node::Char));
        Ok(Node::Seq(nodes))
    }

    fn parseterm(&mut self) -> Result<Node, Refusal> {
        let atom = self.parseatom()?;
        let at = self.pos;

        let (min, max) = if self.is('*', 0) {
            self.pos += 1;
            (0, None)
        } else if self.is('+', 0) {
            self.pos += 1;
            (1, None)
        } else if self.is('?', 0) {
            self.pos += 1;
            (0, Some(1))
        } else if self.is('{', 0) {
            self.parsecount()?
        } else {
            return Ok(atom);
        };

        if matches!(atom, Node::Start | Node::End | Node::Boundary(_)) {
            return refuse("a quantifier on an assertion", at);
        }
        if self.is('?', 0) {
            return refuse(
                "a lazy quantifier (the greedy one matches the same texts)",
                self.pos,
            );
        }
        if self.isany("*+{") {
            return refuse("a quantifier on a quantifier", self.pos);
        }

        Ok(Node::Repeat(Box::new(atom), min, max))
    }

    fn parseseq(&mut self) -> Result<Node, Refusal> {
        let mut nodes = Vec::new();

        while self.pos < self.src.len() && !self.isany("|)") {
            nodes.push(self.parseterm()?);
        }

        Ok(Node::Seq(nodes))
    }

    fn parsealt(&mut self) -> Result<Node, Refusal> {
        let mut branches = vec![self.parseseq()?];

        while self.is('|', 0) {
            self.pos += 1;
            branches.push(self.parseseq()?);
        }

        if 1 == branches.len() {
            return Ok(branches.remove(0));
        }

        Ok(Node::Alt(branches))
    }
}

// Counts multiply through nesting, and the product has a ceiling of its own.
fn weigh(node: &Node, room: usize) -> Result<(), Refusal> {
    match node {
        Node::Repeat(inner, min, max) => {
            let most = max.unwrap_or(*min);
            if room < most {
                return refuse(&format!("counts that multiply past {}", MAXCOUNT), 0);
            }
            weigh(inner, room.checked_div(most).unwrap_or(room))
        }
        Node::Group(inner) => weigh(inner, room),
        Node::Seq(nodes) | Node::Alt(nodes) => nodes.iter().try_for_each(|kid| weigh(kid, room)),
        _ => Ok(()),
    }
}

// The gate: the tree of a source in the subset, or why it is outside.
fn parse(src: &[u16]) -> Result<Node, Refusal> {
    if src.is_empty() {
        return refuse("an empty pattern", 0);
    }

    let mut reader = Reader {
        src,
        pos: 0,
        depth: 0,
    };
    let root = reader.parsealt()?;
    if reader.pos < src.len() {
        return refuse("a ) that closes nothing", reader.pos);
    }
    weigh(&root, MAXCOUNT)?;

    Ok(root)
}

fn sentence(refusal: &Refusal, source: &str) -> String {
    format!(
        "pattern outside the subset: {} at {}: /{}/",
        refusal.what, refusal.at, source
    )
}

/// Nothing when the source is in the pattern subset, otherwise one sentence
/// that says why not.
pub fn checkpattern(source: &str) -> Option<String> {
    let src: Vec<u16> = source.encode_utf16().collect();
    parse(&src).err().map(|refusal| sentence(&refusal, source))
}

enum Step {
    Char(u16),
    Class(Arc<[Range]>, bool),
    Split(usize, usize),
    Jump(usize),
    Start,
    End,
    Boundary(bool),
    Match,
}

/// A compiled pattern of the subset.
pub struct Regex {
    prog: Vec<Step>,
}

impl Regex {
    /// Compile a pattern. One outside the subset is the gate's sentence.
    pub fn new(pattern: &str) -> Result<Regex, String> {
        let src: Vec<u16> = pattern.encode_utf16().collect();
        let root = parse(&src).map_err(|refusal| sentence(&refusal, pattern))?;

        let mut regex = Regex { prog: Vec::new() };
        regex.build(&root);
        regex.prog.push(Step::Match);

        Ok(regex)
    }

    // A count is written out: its least turns in a row, then each further
    // turn behind a split, or one loop where it has no upper end.
    fn build(&mut self, node: &Node) {
        match node {
            Node::Char(unit) => self.prog.push(Step::Char(*unit)),
            Node::Class(ranges, negated) => self.prog.push(Step::Class(ranges.clone(), *negated)),
            Node::Start => self.prog.push(Step::Start),
            Node::End => self.prog.push(Step::End),
            Node::Boundary(negated) => self.prog.push(Step::Boundary(*negated)),
            Node::Group(inner) => self.build(inner),
            Node::Seq(nodes) => nodes.iter().for_each(|kid| self.build(kid)),
            Node::Alt(branches) => {
                let mut jumps = Vec::new();
                for (index, branch) in branches.iter().enumerate() {
                    if index + 1 == branches.len() {
                        self.build(branch);
                        break;
                    }
                    let split = self.split();
                    self.build(branch);
                    jumps.push(self.prog.len());
                    self.prog.push(Step::Jump(0));
                    self.land(split);
                }
                for jump in jumps {
                    self.land(jump);
                }
            }
            Node::Repeat(inner, min, max) => {
                for _turn in 0..*min {
                    self.build(inner);
                }
                match max {
                    None => {
                        let split = self.split();
                        self.build(inner);
                        self.prog.push(Step::Jump(split));
                        self.land(split);
                    }
                    Some(max) => {
                        let mut splits = Vec::new();
                        for _turn in *min..*max {
                            splits.push(self.split());
                            self.build(inner);
                        }
                        for split in splits {
                            self.land(split);
                        }
                    }
                }
            }
        }
    }

    fn split(&mut self) -> usize {
        let at = self.prog.len();
        self.prog.push(Step::Split(at + 1, 0));
        at
    }

    // Point the way out of a split, or a jump, at the next step to be written.
    fn land(&mut self, at: usize) {
        let next = self.prog.len();
        match self.prog.get_mut(at) {
            Some(Step::Split(_, out)) | Some(Step::Jump(out)) => *out = next,
            _ => {}
        }
    }

    /// Is the pattern found anywhere in the text?
    pub fn is_match(&self, text: &str) -> bool {
        let subject: Vec<u16> = text.encode_utf16().collect();
        let mut run = Run {
            regex: self,
            subject: &subject,
            mark: vec![usize::MAX; self.prog.len()],
            stack: Vec::new(),
        };
        let mut live = Vec::new();
        let mut next = Vec::new();

        for pos in 0..=subject.len() {
            if run.add(&mut live, 0, pos) {
                return true;
            }
            let unit = match subject.get(pos) {
                Some(unit) => *unit,
                None => break,
            };
            next.clear();
            for pc in &live {
                let takes = match self.prog.get(*pc) {
                    Some(Step::Char(want)) => unit == *want,
                    Some(Step::Class(ranges, negated)) => inranges(ranges, unit) != *negated,
                    _ => false,
                };
                // A step added for the next position is marked with it, so
                // one mark serves both lists.
                if takes && run.add(&mut next, pc + 1, pos + 1) {
                    return true;
                }
            }
            std::mem::swap(&mut live, &mut next);
        }

        false
    }
}

fn inranges(ranges: &[Range], unit: u16) -> bool {
    ranges.iter().any(|(lo, hi)| *lo <= unit && unit <= *hi)
}

fn isword(unit: Option<&u16>) -> bool {
    matches!(unit, Some(unit) if inranges(WORD, *unit))
}

// One pass over a text: the steps alive at a position, each visited once.
struct Run<'a> {
    regex: &'a Regex,
    subject: &'a [u16],
    mark: Vec<usize>,
    stack: Vec<usize>,
}

impl Run<'_> {
    // Add a step at a position, following the steps that take no unit.
    // True when the pattern is found.
    fn add(&mut self, list: &mut Vec<usize>, first: usize, pos: usize) -> bool {
        self.stack.clear();
        self.stack.push(first);

        while let Some(pc) = self.stack.pop() {
            let (step, mark) = match (self.regex.prog.get(pc), self.mark.get_mut(pc)) {
                (Some(step), Some(mark)) => (step, mark),
                _ => continue,
            };
            if pos == *mark {
                continue;
            }
            *mark = pos;

            match step {
                Step::Jump(to) => self.stack.push(*to),
                Step::Split(near, far) => {
                    self.stack.push(*far);
                    self.stack.push(*near);
                }
                Step::Start => {
                    if 0 == pos {
                        self.stack.push(pc + 1);
                    }
                }
                Step::End => {
                    if self.subject.len() == pos {
                        self.stack.push(pc + 1);
                    }
                }
                Step::Boundary(negated) => {
                    let before = pos.checked_sub(1).and_then(|at| self.subject.get(at));
                    if (isword(before) != isword(self.subject.get(pos))) != *negated {
                        self.stack.push(pc + 1);
                    }
                }
                Step::Match => return true,
                Step::Char(_) | Step::Class(..) => list.push(pc),
            }
        }

        false
    }
}
