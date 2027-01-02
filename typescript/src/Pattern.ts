
// The gate of the pattern subset: which sources a /pattern/ want may hold.
// DOCS.md gives the grammar; a source is read by code unit, as a RegExp reads it.

const MAXCOUNT = 1000
const MAXDEPTH = 50

const CONTROL = 'tnvfr'
const CONTROLUNITS = [0x09, 0x0a, 0x0b, 0x0c, 0x0d]
const SETS = 'dDwWsS'
const SYNTAX = '^$\\.*+?()[]{}|/'

const NOCOUNT = '(write \\{)'

class Refusal {
  constructor(
    readonly what: string,
    readonly at: number,
  ) {}
}

type Atom = { weight: number; assertion: boolean }

const PLAIN: Atom = { weight: 1, assertion: false }
const ASSERTION: Atom = { weight: 1, assertion: true }

function ishigh(unit: number): boolean {
  return 0xd800 <= unit && unit <= 0xdbff
}

function islow(unit: number): boolean {
  return 0xdc00 <= unit && unit <= 0xdfff
}

function refuse(what: string, at: number): never {
  throw new Refusal(what, at)
}

// The value of `count` hex digits at `at`, or -1.
function hexval(src: number[], at: number, count: number): number {
  let val = 0
  for (let step = 0; step < count; step++) {
    const unit = src[at + step]
    let digit = -1
    if (0x30 <= unit && unit <= 0x39) {
      digit = unit - 0x30
    } else if (0x41 <= unit && unit <= 0x46) {
      digit = unit - 0x37
    } else if (0x61 <= unit && unit <= 0x66) {
      digit = unit - 0x57
    }
    if (digit < 0) {
      return -1
    }
    val = val * 16 + digit
  }
  return val
}

function read(source: string): void {
  const src: number[] = []
  for (let at = 0; at < source.length; at++) {
    src.push(source.charCodeAt(at))
  }

  let pos = 0
  let depth = 0
  let heavy = false

  const is = (ch: string, offset = 0) => src[pos + offset] === ch.charCodeAt(0)

  // The character at `at` as a sentence names it: both halves of one past the BMP.
  const named = (at: number) =>
    String.fromCharCode(...src.slice(at, ishigh(src[at]) ? at + 2 : at + 1))

  // The unit an escape stands for, or -1 for a set or a boundary, left unread.
  function escaped(inclass: boolean): number {
    const at = pos - 1
    if (src.length <= pos) {
      refuse('a backslash at the end', at)
    }
    const unit = src[pos]
    const ch = String.fromCharCode(unit)

    const control = CONTROL.indexOf(ch)
    if (0 <= control) {
      pos++
      return CONTROLUNITS[control]
    }
    if ('x' === ch || 'u' === ch) {
      const count = 'x' === ch ? 2 : 4
      const val = hexval(src, pos + 1, count)
      if (val < 0) {
        refuse('x' === ch ? '\\x without two hex digits' : '\\u without four hex digits', at)
      }
      if (ishigh(val) || islow(val)) {
        refuse('half of a character past the BMP', at)
      }
      pos += 1 + count
      return val
    }
    if (SYNTAX.includes(ch) || (inclass && '-' === ch)) {
      pos++
      return unit
    }
    if (SETS.includes(ch) || (!inclass && ('b' === ch || 'B' === ch))) {
      return -1
    }
    if (inclass && 'b' === ch) {
      pos++
      return 0x08
    }
    return refuse('the escape \\' + named(pos), at)
  }

  // One member of a class: its unit, or -1 for a set.
  function member(open: number): number {
    const at = pos
    if (src.length <= pos) {
      refuse('a class that does not end', open)
    }
    const unit = src[pos]
    if (is('[')) {
      refuse('a [ in a class (write \\[)', at)
    }
    if (ishigh(unit)) {
      refuse('a character past the BMP in a class', at)
    }
    pos++
    if (0x5c !== unit) {
      return unit
    }
    const got = escaped(true)
    if (got < 0) {
      pos++
    }
    return got
  }

  function readclass(): void {
    const open = pos
    pos++
    if (is('^')) {
      pos++
    }
    if (is(']')) {
      refuse('a class with no member, or with ] as its first', open)
    }

    let first = true
    while (!is(']')) {
      if (src.length <= pos) {
        refuse('a class that does not end', open)
      }
      if (is('-')) {
        if (!first && !is(']', 1)) {
          refuse('a hyphen in a class that is neither first, last nor between two characters', pos)
        }
        pos++
        first = false
        continue
      }
      first = false

      const at = pos
      const from = member(open)
      if (!is('-') || is(']', 1)) {
        continue
      }
      if (from < 0) {
        refuse('a range from a class escape', at)
      }
      pos++
      if (src.length <= pos) {
        refuse('a class that does not end', open)
      }
      if (is('-')) {
        refuse('a range to an unescaped hyphen', pos)
      }
      const toat = pos
      const to = member(open)
      if (to < 0) {
        refuse('a range to a class escape', toat)
      }
      if (to < from) {
        refuse('a range out of order', at)
      }
      if (is('-') && !is(']', 1)) {
        refuse('a hyphen after a range', pos)
      }
    }
    pos++
  }

  // The most a count asks for: {m}, {m,} or {m,n}, digits only.
  function readcount(): number {
    const at = pos
    let scan = pos + 1

    const number = (): number => {
      let val = 0
      let digits = 0
      while (0x30 <= src[scan] && src[scan] <= 0x39) {
        if (4 < ++digits) {
          refuse('a count past ' + MAXCOUNT, at)
        }
        val = val * 10 + (src[scan] - 0x30)
        scan++
      }
      return 0 === digits ? -1 : val
    }

    const min = number()
    if (min < 0) {
      refuse('a { that opens no count ' + NOCOUNT, at)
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
          refuse('a { that opens no count ' + NOCOUNT, at)
        }
      }
    }
    if (0x7d !== src[scan]) {
      refuse('a { that opens no count ' + NOCOUNT, at)
    }
    if (max < min) {
      refuse('a count out of order', at)
    }
    if (MAXCOUNT < min || MAXCOUNT < max) {
      refuse('a count past ' + MAXCOUNT, at)
    }
    pos = scan + 1
    return open ? min : max
  }

  function readatom(): Atom {
    const at = pos
    if (is('(')) {
      pos++
      if (is('?')) {
        if (!is(':', 1)) {
          refuse('a group that opens with (? and is not (?:', at)
        }
        pos += 2
      }
      if (MAXDEPTH < ++depth) {
        refuse('groups nested past ' + MAXDEPTH, at)
      }
      const weight = readalt()
      depth--
      if (!is(')')) {
        refuse('a group that does not close', at)
      }
      pos++
      return { weight, assertion: false }
    }
    if (is('[')) {
      readclass()
      return PLAIN
    }
    if (is('.')) {
      pos++
      return PLAIN
    }
    if (is('^') || is('$')) {
      pos++
      return ASSERTION
    }
    if (is('\\')) {
      pos++
      if (0 <= escaped(false)) {
        return PLAIN
      }
      const boundary = is('b') || is('B')
      pos++
      return boundary ? ASSERTION : PLAIN
    }
    if (is('*') || is('+') || is('?')) {
      refuse('a quantifier with nothing to repeat', at)
    }
    if (is('{')) {
      refuse('a { with nothing to repeat ' + NOCOUNT, at)
    }
    if (is('}') || is(']')) {
      refuse('a ' + named(at) + ' that closes nothing (write it with a backslash)', at)
    }
    pos++
    if (ishigh(src[at])) {
      // A quantifier here would repeat the second half alone.
      pos++
      if (is('*') || is('+') || is('?') || is('{')) {
        refuse('a quantifier on a character past the BMP (group it)', pos)
      }
    }
    return PLAIN
  }

  // The largest product of counts nested in the term, which has a ceiling of its own.
  function readterm(): number {
    const atom = readatom()
    const at = pos
    let most = -1
    if (is('*')) {
      pos++
      most = 0
    } else if (is('+') || is('?')) {
      pos++
      most = 1
    } else if (is('{')) {
      most = readcount()
    }
    if (most < 0) {
      return atom.weight
    }
    if (atom.assertion) {
      refuse('a quantifier on an assertion', at)
    }
    if (is('?')) {
      refuse('a lazy quantifier (the greedy one matches the same texts)', pos)
    }
    if (is('*') || is('+') || is('{')) {
      refuse('a quantifier on a quantifier', pos)
    }
    const weight = (0 < most ? most : 1) * atom.weight
    if (MAXCOUNT < weight) {
      heavy = true
      return MAXCOUNT + 1
    }
    return weight
  }

  function readseq(): number {
    let weight = 1
    while (pos < src.length && !is('|') && !is(')')) {
      weight = Math.max(weight, readterm())
    }
    return weight
  }

  function readalt(): number {
    let weight = readseq()
    while (is('|')) {
      pos++
      weight = Math.max(weight, readseq())
    }
    return weight
  }

  for (let at = 0; at < src.length; at++) {
    if (ishigh(src[at]) && islow(src[at + 1])) {
      at++
    } else if (ishigh(src[at]) || islow(src[at])) {
      refuse('half of a character past the BMP', at)
    }
  }
  if (0 === src.length) {
    refuse('an empty pattern', 0)
  }
  readalt()
  if (pos < src.length) {
    refuse('a ) that closes nothing', pos)
  }
  // Reported last, so that any other refusal of the source comes first.
  if (heavy) {
    refuse('counts that multiply past ' + MAXCOUNT, 0)
  }
}

// Nothing when the source is in the subset, otherwise one sentence that says why not.
function checkpattern(source: string): string | undefined {
  try {
    read(source)
  } catch (err: any) {
    if (err instanceof Refusal) {
      return 'pattern outside the subset: ' + err.what + ' at ' + err.at + ': /' + source + '/'
    }
    throw err
  }
  return undefined
}

export { checkpattern }
