// The pattern subset (Swift port): the gate of typescript/src/Pattern.ts, and
// the pattern it writes for NSRegularExpression. DOCS.md gives the grammar; a
// source is read by UTF-16 unit, as a RegExp with no flag reads it.

import Foundation

private let MAXCOUNT = 1000
private let MAXDEPTH = 50

// The max of a repeat that has none.
private let UNBOUNDED = -1

// A half is one character of plane 15 to the engine.
private let HALFSHIFT = 0xf0000 - 0xd800

private let OUTSIDE = "pattern outside the subset: "
private let NOCOUNT = "a { that opens no count (write \\{)"
private let PASTCOUNT = "a count past \(MAXCOUNT)"

private typealias Span = (lo: Int, hi: Int)

private let DIGITSET: [Span] = [(0x30, 0x39)]
private let WORDSET: [Span] = [(0x30, 0x39), (0x41, 0x5a), (0x5f, 0x5f), (0x61, 0x7a)]
private let SPACESET: [Span] = [
  (0x09, 0x0d), (0x20, 0x20), (0xa0, 0xa0), (0x1680, 0x1680), (0x2000, 0x200a), (0x2028, 0x2029),
  (0x202f, 0x202f), (0x205f, 0x205f), (0x3000, 0x3000), (0xfeff, 0xfeff),
]
private let LINEENDS: [Span] = [(0x0a, 0x0a), (0x0d, 0x0d), (0x2028, 0x2029)]

private let WORDCLASS = "[0-9A-Za-z_]"

// The engine takes \b and \w from Unicode, so a boundary is spelled out.
private let BOUNDARY = "(?:(?<=\(WORDCLASS))(?!\(WORDCLASS))|(?<!\(WORDCLASS))(?=\(WORDCLASS)))"
private let NOTBOUNDARY = "(?:(?<=\(WORDCLASS))(?=\(WORDCLASS))|(?<!\(WORDCLASS))(?!\(WORDCLASS)))"

private func code(_ char: Unicode.Scalar) -> Int {
  return Int(char.value)
}

private func codes(_ chars: String) -> Set<Int> {
  return Set(chars.unicodeScalars.map(code))
}

private let CONTROLS: [Int: Int] = [
  code("t"): 0x09, code("n"): 0x0a, code("v"): 0x0b, code("f"): 0x0c, code("r"): 0x0d,
]
private let SETS = codes("dDwWsS")
private let UPPERSETS = codes("DWS")
private let SYNTAX = codes("^$\\.*+?()[]{}|/")

private indirect enum Node {
  case char(Int)
  case set([Span], negated: Bool)
  case start
  case end
  case boundary(negated: Bool)
  case group(Node)
  case seq([Node])
  case alt([Node])
  case times(Node, min: Int, max: Int)
}

private struct Refusal: Error {
  let what: String
  let at: Int

  init(_ what: String, _ at: Int) {
    self.what = what
    self.at = at
  }
}

private func ishigh(_ unit: Int) -> Bool {
  return 0xd800 <= unit && unit <= 0xdbff
}

private func ishalf(_ unit: Int) -> Bool {
  return 0xd800 <= unit && unit <= 0xdfff
}

private func setof(_ name: Int) -> [Span] {
  switch name | 0x20 {
  case code("d"): return DIGITSET
  case code("w"): return WORDSET
  default: return SPACESET
  }
}

private func complement(_ ranges: [Span]) -> [Span] {
  var out: [Span] = []
  var from = 0
  for range in ranges {
    if from < range.lo {
      out.append((from, range.lo - 1))
    }
    from = range.hi + 1
  }
  if from <= 0xffff {
    out.append((from, 0xffff))
  }
  return out
}

private struct Reader {
  let src: [UInt16]
  var pos = 0
  var depth = 0

  init(_ source: String) {
    src = Array(source.utf16)
  }

  // The unit at a position, and -1 past the end.
  func unit(_ at: Int) -> Int {
    return at < src.count ? Int(src[at]) : -1
  }

  func isat(_ char: Unicode.Scalar, _ offset: Int = 0) -> Bool {
    return code(char) == unit(pos + offset)
  }

  func isquantifier() -> Bool {
    return isat("*") || isat("+") || isat("?")
  }

  // The character at a position as a sentence names it: both halves of one past the BMP.
  func named(_ at: Int) -> String {
    let end = min(src.count, at + (ishigh(unit(at)) ? 2 : 1))
    return at < end ? String(decoding: src[at..<end], as: UTF16.self) : ""
  }

  // The value of `count` hex digits at a position, or -1.
  func hexval(_ at: Int, _ count: Int) -> Int {
    var val = 0
    for step in 0..<count {
      let digit: Int
      switch unit(at + step) {
      case let one where code("0") <= one && one <= code("9"): digit = one - code("0")
      case let one where code("A") <= one && one <= code("F"): digit = one - code("A") + 10
      case let one where code("a") <= one && one <= code("f"): digit = one - code("a") + 10
      default: return -1
      }
      val = val * 16 + digit
    }
    return val
  }

  // The unit an escape stands for, or -1 for a set or a boundary, left unread.
  mutating func escaped(_ inclass: Bool) throws -> Int {
    let at = pos - 1
    guard pos < src.count else {
      throw Refusal("a backslash at the end", at)
    }
    let name = unit(pos)

    if let control = CONTROLS[name] {
      pos += 1
      return control
    }
    if code("x") == name || code("u") == name {
      let count = code("x") == name ? 2 : 4
      let val = hexval(pos + 1, count)
      if val < 0 {
        throw Refusal(2 == count ? "\\x without two hex digits" : "\\u without four hex digits", at)
      }
      if ishalf(val) {
        throw Refusal("half of a character past the BMP", at)
      }
      pos += 1 + count
      return val
    }
    if SYNTAX.contains(name) || (inclass && code("-") == name) {
      pos += 1
      return name
    }
    if SETS.contains(name) || (!inclass && (code("b") == name || code("B") == name)) {
      return -1
    }
    if inclass && code("b") == name {
      pos += 1
      return 0x08
    }
    throw Refusal("the escape \\" + named(pos), at)
  }

  // One member of a class: its unit, or the ranges of a set.
  mutating func member(_ open: Int) throws -> (unit: Int, set: [Span]?) {
    let at = pos
    guard pos < src.count else {
      throw Refusal("a class that does not end", open)
    }
    let first = unit(pos)
    if code("[") == first {
      throw Refusal("a [ in a class (write \\[)", at)
    }
    if ishigh(first) {
      throw Refusal("a character past the BMP in a class", at)
    }
    pos += 1
    if code("\\") != first {
      return (first, nil)
    }

    let got = try escaped(true)
    if 0 <= got {
      return (got, nil)
    }
    let name = unit(pos)
    pos += 1
    return (0, UPPERSETS.contains(name) ? complement(setof(name)) : setof(name))
  }

  mutating func parseclass() throws -> Node {
    let open = pos
    pos += 1
    let negated = isat("^")
    if negated {
      pos += 1
    }
    if isat("]") {
      throw Refusal("a class with no member, or with ] as its first", open)
    }

    var ranges: [Span] = []
    var first = true
    while !isat("]") {
      guard pos < src.count else {
        throw Refusal("a class that does not end", open)
      }
      if isat("-") {
        // A hyphen stands for itself only as the first member or the last.
        if !first && !isat("]", 1) {
          throw Refusal(
            "a hyphen in a class that is neither first, last nor between two characters", pos)
        }
        pos += 1
        ranges.append((code("-"), code("-")))
        first = false
        continue
      }
      first = false

      let at = pos
      let from = try member(open)
      if !isat("-") || isat("]", 1) {
        ranges.append(contentsOf: from.set ?? [(from.unit, from.unit)])
        continue
      }
      if nil != from.set {
        throw Refusal("a range from a class escape", at)
      }
      pos += 1
      guard pos < src.count else {
        throw Refusal("a class that does not end", open)
      }
      if isat("-") {
        throw Refusal("a range to an unescaped hyphen", pos)
      }
      let toat = pos
      let to = try member(open)
      if nil != to.set {
        throw Refusal("a range to a class escape", toat)
      }
      if to.unit < from.unit {
        throw Refusal("a range out of order", at)
      }
      ranges.append((from.unit, to.unit))
      // The character after a range starts a new member.
      if isat("-") && !isat("]", 1) {
        throw Refusal("a hyphen after a range", pos)
      }
    }
    pos += 1
    return .set(ranges, negated: negated)
  }

  // One number of a count, read digit by digit: it is refused past the
  // digits a count may have before anything is added up.
  func number(_ scan: inout Int, _ at: Int) throws -> Int {
    var val = 0
    var digits = 0
    while code("0") <= unit(scan) && unit(scan) <= code("9") {
      digits += 1
      if 4 < digits {
        throw Refusal(PASTCOUNT, at)
      }
      val = val * 10 + (unit(scan) - code("0"))
      scan += 1
    }
    if 0 == digits {
      throw Refusal(NOCOUNT, at)
    }
    return val
  }

  // The count at pos: {m}, {m,} or {m,n}.
  mutating func parsecount() throws -> (min: Int, max: Int) {
    let at = pos
    var scan = pos + 1
    let least = try number(&scan, at)
    var most = least
    if code(",") == unit(scan) {
      scan += 1
      most = UNBOUNDED
      if code("}") != unit(scan) {
        most = try number(&scan, at)
      }
    }
    if code("}") != unit(scan) {
      throw Refusal(NOCOUNT, at)
    }
    if UNBOUNDED != most && most < least {
      throw Refusal("a count out of order", at)
    }
    if MAXCOUNT < least || MAXCOUNT < most {
      throw Refusal(PASTCOUNT, at)
    }
    pos = scan + 1
    return (least, most)
  }

  mutating func parseatom() throws -> Node {
    let at = pos
    if isat("(") {
      pos += 1
      if isat("?") {
        if !isat(":", 1) {
          throw Refusal("a group that opens with (? and is not (?:", at)
        }
        pos += 2
      }
      depth += 1
      if MAXDEPTH < depth {
        throw Refusal("groups nested past \(MAXDEPTH)", at)
      }
      let inner = try parsealt()
      depth -= 1
      if !isat(")") {
        throw Refusal("a group that does not close", at)
      }
      pos += 1
      return .group(inner)
    }
    if isat("[") {
      return try parseclass()
    }
    if isat(".") {
      pos += 1
      return .set(LINEENDS, negated: true)
    }
    if isat("^") {
      pos += 1
      return .start
    }
    if isat("$") {
      pos += 1
      return .end
    }
    if isat("\\") {
      pos += 1
      let got = try escaped(false)
      if 0 <= got {
        return .char(got)
      }
      let name = unit(pos)
      pos += 1
      if code("b") == name || code("B") == name {
        return .boundary(negated: code("B") == name)
      }
      return .set(setof(name), negated: UPPERSETS.contains(name))
    }
    if isquantifier() {
      throw Refusal("a quantifier with nothing to repeat", at)
    }
    if isat("{") {
      throw Refusal("a { with nothing to repeat (write \\{)", at)
    }
    if isat("}") || isat("]") {
      throw Refusal("a " + named(at) + " that closes nothing (write it with a backslash)", at)
    }

    let first = unit(at)
    pos += 1
    if !ishigh(first) || src.count <= pos {
      return .char(first)
    }
    // A quantifier here would repeat the second half alone.
    let second = unit(pos)
    pos += 1
    if isquantifier() || isat("{") {
      throw Refusal("a quantifier on a character past the BMP (group it)", pos)
    }
    return .seq([.char(first), .char(second)])
  }

  mutating func parseterm() throws -> Node {
    let atom = try parseatom()

    let at = pos
    let bounds: (min: Int, max: Int)
    if isat("*") {
      pos += 1
      bounds = (0, UNBOUNDED)
    } else if isat("+") {
      pos += 1
      bounds = (1, UNBOUNDED)
    } else if isat("?") {
      pos += 1
      bounds = (0, 1)
    } else if isat("{") {
      bounds = try parsecount()
    } else {
      return atom
    }

    switch atom {
    case .start, .end, .boundary:
      throw Refusal("a quantifier on an assertion", at)
    default:
      break
    }
    if isat("?") {
      throw Refusal("a lazy quantifier (the greedy one matches the same texts)", pos)
    }
    if isat("*") || isat("+") || isat("{") {
      throw Refusal("a quantifier on a quantifier", pos)
    }
    return .times(atom, min: bounds.min, max: bounds.max)
  }

  mutating func parseseq() throws -> Node {
    var kids: [Node] = []
    while pos < src.count && !isat("|") && !isat(")") {
      kids.append(try parseterm())
    }
    return .seq(kids)
  }

  mutating func parsealt() throws -> Node {
    let first = try parseseq()
    if !isat("|") {
      return first
    }
    var branches = [first]
    while isat("|") {
      pos += 1
      branches.append(try parseseq())
    }
    return .alt(branches)
  }

  mutating func parse() throws -> Node {
    if src.isEmpty {
      throw Refusal("an empty pattern", 0)
    }
    let root = try parsealt()
    if pos < src.count {
      throw Refusal("a ) that closes nothing", pos)
    }
    // Weighed last, so that any other refusal of the source comes first.
    if heavy(root, MAXCOUNT) {
      throw Refusal("counts that multiply past \(MAXCOUNT)", 0)
    }
    return root
  }
}

// Nested counts whose product passes the room: a zero count weighs as one,
// and a count with no max as its min.
private func heavy(_ node: Node, _ room: Int) -> Bool {
  switch node {
  case .times(let inner, let least, let limit):
    let most = UNBOUNDED == limit ? least : limit
    if room < most {
      return true
    }
    return heavy(inner, 0 < most ? room / most : room)
  case .group(let inner):
    return heavy(inner, room)
  case .seq(let kids), .alt(let kids):
    return kids.contains { heavy($0, room) }
  default:
    return false
  }
}

private func isalnum(_ unit: Int) -> Bool {
  return (code("0") <= unit && unit <= code("9")) || (code("A") <= unit && unit <= code("Z"))
    || (code("a") <= unit && unit <= code("z"))
}

private func writechar(_ out: inout String, _ value: Int) {
  if isalnum(value), let scalar = Unicode.Scalar(value) {
    out.unicodeScalars.append(scalar)
  } else {
    out += "\\x{" + String(value, radix: 16, uppercase: true) + "}"
  }
}

private func writespan(_ out: inout String, _ lo: Int, _ hi: Int) {
  writechar(&out, lo)
  if lo < hi {
    out += "-"
    writechar(&out, hi)
  }
}

// A range is cut at the halves, whose part is written as the characters of
// plane 15 that stand for them.
private func writeranges(_ out: inout String, _ ranges: [Span]) {
  for range in ranges {
    if range.lo <= 0xd7ff {
      writespan(&out, range.lo, min(range.hi, 0xd7ff))
    }
    if 0xd800 <= range.hi && range.lo <= 0xdfff {
      writespan(&out, max(range.lo, 0xd800) + HALFSHIFT, min(range.hi, 0xdfff) + HALFSHIFT)
    }
    if 0xe000 <= range.hi {
      writespan(&out, max(range.lo, 0xe000), range.hi)
    }
  }
}

private func writecount(_ out: inout String, _ least: Int, _ most: Int) {
  if 0 == least && UNBOUNDED == most {
    out += "*"
  } else if 1 == least && UNBOUNDED == most {
    out += "+"
  } else if 0 == least && 1 == most {
    out += "?"
  } else if least == most {
    out += "{\(least)}"
  } else {
    out += "{\(least)," + (UNBOUNDED == most ? "" : "\(most)") + "}"
  }
}

private func writenode(_ out: inout String, _ node: Node) {
  switch node {
  case .char(let unit):
    writechar(&out, ishalf(unit) ? unit + HALFSHIFT : unit)
  case .set(let ranges, let negated):
    out += negated ? "[^" : "["
    writeranges(&out, ranges)
    out += "]"
  case .start:
    out += "\\A"
  case .end:
    out += "\\z"
  case .boundary(let negated):
    out += negated ? NOTBOUNDARY : BOUNDARY
  case .group(let inner):
    out += "(?:"
    writenode(&out, inner)
    out += ")"
  case .seq(let kids):
    for kid in kids {
      writenode(&out, kid)
    }
  case .alt(let kids):
    for (index, kid) in kids.enumerated() {
      if 0 < index {
        out += "|"
      }
      writenode(&out, kid)
    }
  case .times(let inner, let least, let most):
    var bare = false
    switch inner {
    case .char, .set, .group: bare = true
    default: break
    }
    out += bare ? "" : "(?:"
    writenode(&out, inner)
    out += bare ? "" : ")"
    writecount(&out, least, most)
  }
}

// A tree written as a new pattern for the engine: each character by its
// number and each set as its ranges, so that the engine's own reading of an
// escape, a class or a brace never reaches the answer.
private func emitpattern(_ root: Node) -> String {
  var out = "(?:"
  writenode(&out, root)
  return out + ")"
}

// The text the engine is handed: one character a unit.
private func maptext(_ text: String) -> String {
  var out = String.UnicodeScalarView()
  for unit in text.utf16 {
    let value = Int(unit)
    if let scalar = Unicode.Scalar(ishalf(value) ? value + HALFSHIFT : value) {
      out.append(scalar)
    }
  }
  return String(out)
}

private func readpattern(_ source: String) -> (root: Node?, refused: String?) {
  var reader = Reader(source)
  do {
    return (try reader.parse(), nil)
  } catch let refusal as Refusal {
    return (nil, OUTSIDE + "\(refusal.what) at \(refusal.at): /\(source)/")
  } catch {
    // The reader throws nothing else.
    return (nil, OUTSIDE + "\(error): /\(source)/")
  }
}

/// Nil for a source inside the pattern subset, otherwise one sentence that says why not.
public func checkpattern(_ source: String) -> String? {
  return readpattern(source).refused
}

/// Whether a source's pattern is found in a text. `refused` is the sentence
/// for a source outside the subset, or for a pattern the engine refuses.
func findpattern(_ source: String, _ text: String) -> (found: Bool, refused: String?) {
  let (root, refused) = readpattern(source)
  guard let tree = root else {
    return (false, refused)
  }
  guard let regex = try? NSRegularExpression(pattern: emitpattern(tree)) else {
    return (false, "pattern the engine refuses: /\(source)/")
  }
  let mapped = maptext(text)
  let whole = NSRange(mapped.startIndex..., in: mapped)
  return (nil != regex.firstMatch(in: mapped, range: whole), nil)
}
