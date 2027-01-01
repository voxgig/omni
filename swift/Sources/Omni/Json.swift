// The omni JSON value model, with a small in-tree parser.
//
// The omni runner must be able to test *any* library, and must add no
// third-party dependencies, so it carries its own JSON support. A hand
// written model also keeps booleans and numbers distinct, which the
// Foundation JSON bridge does not guarantee on every platform.

import Foundation

/// Equality by scalar. A String's own `==` takes é and e with a combining
/// accent for one text, which JSON does not.
func sametext(_ one: String, _ other: String) -> Bool {
  return one.utf8.elementsEqual(other.utf8)
}

/// A JSON value. `absent` is the marker for "no value at all", as
/// distinct from `null`.
public indirect enum Json {
  case absent
  case null
  case bool(Bool)
  case num(Double)
  case str(String)
  case list([Json])
  // An INSERTION-ORDERED association list, not a Swift Dictionary. JSON
  // objects are unordered by the letter of the spec, but a runner is a
  // measuring instrument: a consumer whose own maps are ordered (and every
  // struct port's are) reads back `keysof`, `items`, `stringify` and walk
  // order from the order the spec author wrote. A Dictionary silently
  // reshuffles them, and the failure looks like a library bug rather than a
  // runner one. omni-haskell and omni-ocaml carry the same association list;
  // omni-scala a ListMap; omni-clojure an array-map.
  case map([(String, Json)])
  // A live Provider reference, attached to a contextified map argument by
  // the runner (see RunPack.resolveargs) so a subject can reach the
  // client that owns it - the Swift analogue of canonical's
  // `first.client = testpack.client`. The JSON parser never produces this
  // case: it exists only for values the runner injects at call time, and
  // is never part of a spec file.
  case provider(Provider)

  public var ismap: Bool {
    if case .map = self { return true }
    return false
  }

  public var islist: Bool {
    if case .list = self { return true }
    return false
  }

  public var isnode: Bool { return ismap || islist }

  public var isabsent: Bool {
    if case .absent = self { return true }
    return false
  }

  public var isnull: Bool {
    if case .null = self { return true }
    return false
  }

  public var isnone: Bool { return isabsent || isnull }

  public var isnum: Bool {
    if case .num = self { return true }
    return false
  }

  public var isstr: Bool {
    if case .str = self { return true }
    return false
  }

  public var isbool: Bool {
    if case .bool = self { return true }
    return false
  }

  public var asnum: Double? {
    if case .num(let val) = self { return val }
    return nil
  }

  public var asstr: String? {
    if case .str(let val) = self { return val }
    return nil
  }

  public var asmap: [(String, Json)]? {
    if case .map(let val) = self { return val }
    return nil
  }

  /// The attached Provider, for a value set by `resolveargs`. `nil` for
  /// every value a spec can actually author.
  public var asprovider: Provider? {
    if case .provider(let val) = self { return val }
    return nil
  }

  public var aslist: [Json]? {
    if case .list(let val) = self { return val }
    return nil
  }

  /// Read a map entry. Returns `.absent` when missing.
  public func get(_ key: String) -> Json {
    if case .map(let val) = self {
      for (entrykey, entry) in val where sametext(entrykey, key) {
        return entry
      }
    }
    return .absent
  }

  /// Is a map key present at all (even with a null value)?
  public func has(_ key: String) -> Bool {
    if case .map(let val) = self {
      return val.contains { sametext($0.0, key) }
    }
    return false
  }

  /// Set a map entry (no-op for non-maps). Re-assigning an existing key
  /// keeps its POSITION, the way every port's ordered map behaves.
  public mutating func set(_ key: String, _ val: Json) {
    if case .map(var entries) = self {
      if let at = entries.firstIndex(where: { sametext($0.0, key) }) {
        entries[at] = (key, val)
      } else {
        entries.append((key, val))
      }
      self = .map(entries)
    }
  }

  public static func mapOf(_ entries: [(String, Json)]) -> Json {
    var out: [(String, Json)] = []
    for (key, val) in entries {
      if let at = out.firstIndex(where: { sametext($0.0, key) }) {
        out[at] = (key, val)
      } else {
        out.append((key, val))
      }
    }
    return .map(out)
  }

  // ---- parsing ----

  // The text is read by Unicode scalar. A Character is a whole grapheme, so
  // CR LF, or a quote followed by a combining mark, is one, and is none of the
  // characters a reader looks for.
  public static func parse(_ text: String) throws -> Json {
    var chars = Array(text.unicodeScalars)
    var pos = 0

    skipws(chars, &pos)
    let val = try parseval(&chars, &pos)
    skipws(chars, &pos)

    if pos < chars.count {
      throw OmniError("omni: trailing JSON content at \(pos)")
    }

    return val
  }

  public static func parsefile(_ path: String) throws -> Json {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
      throw OmniError("omni: cannot read spec: \(path)")
    }
    return try parse(text)
  }

  private static func skipws(_ chars: [Unicode.Scalar], _ pos: inout Int) {
    while pos < chars.count {
      let ch = chars[pos]
      if " " == ch || "\t" == ch || "\n" == ch || "\r" == ch {
        pos += 1
      } else {
        break
      }
    }
  }

  private static func parseval(_ chars: inout [Unicode.Scalar], _ pos: inout Int) throws -> Json {
    guard pos < chars.count else {
      throw OmniError("omni: unexpected end of JSON")
    }

    switch chars[pos] {
    case "{": return try parsemap(&chars, &pos)
    case "[": return try parselist(&chars, &pos)
    case "\"": return .str(try parsestr(&chars, &pos))
    case "t":
      try parseword(chars, &pos, "true")
      return .bool(true)
    case "f":
      try parseword(chars, &pos, "false")
      return .bool(false)
    case "n":
      try parseword(chars, &pos, "null")
      return .null
    default: return try parsenum(chars, &pos)
    }
  }

  private static func parseword(_ chars: [Unicode.Scalar], _ pos: inout Int, _ word: String) throws {
    for expect in word.unicodeScalars {
      guard pos < chars.count, chars[pos] == expect else {
        throw OmniError("omni: bad JSON literal at \(pos)")
      }
      pos += 1
    }
  }

  private static func parsemap(_ chars: inout [Unicode.Scalar], _ pos: inout Int) throws -> Json {
    var out: [(String, Json)] = []
    pos += 1  // {

    skipws(chars, &pos)
    if pos < chars.count, "}" == chars[pos] {
      pos += 1
      return .map(out)
    }

    while true {
      skipws(chars, &pos)
      let key = try parsestr(&chars, &pos)
      skipws(chars, &pos)

      guard pos < chars.count, ":" == chars[pos] else {
        throw OmniError("omni: expected ':' at \(pos)")
      }
      pos += 1

      skipws(chars, &pos)
      let entry = try parseval(&chars, &pos)
      if let at = out.firstIndex(where: { sametext($0.0, key) }) {
        out[at] = (key, entry)
      } else {
        out.append((key, entry))
      }
      skipws(chars, &pos)

      guard pos < chars.count else {
        throw OmniError("omni: unterminated JSON object")
      }
      if "," == chars[pos] {
        pos += 1
        continue
      }
      if "}" == chars[pos] {
        pos += 1
        return .map(out)
      }
      throw OmniError("omni: expected ',' or '}' at \(pos)")
    }
  }

  private static func parselist(_ chars: inout [Unicode.Scalar], _ pos: inout Int) throws -> Json {
    var out: [Json] = []
    pos += 1  // [

    skipws(chars, &pos)
    if pos < chars.count, "]" == chars[pos] {
      pos += 1
      return .list(out)
    }

    while true {
      skipws(chars, &pos)
      out.append(try parseval(&chars, &pos))
      skipws(chars, &pos)

      guard pos < chars.count else {
        throw OmniError("omni: unterminated JSON array")
      }
      if "," == chars[pos] {
        pos += 1
        continue
      }
      if "]" == chars[pos] {
        pos += 1
        return .list(out)
      }
      throw OmniError("omni: expected ',' or ']' at \(pos)")
    }
  }

  private static func parsestr(_ chars: inout [Unicode.Scalar], _ pos: inout Int) throws -> String {
    guard pos < chars.count, "\"" == chars[pos] else {
      throw OmniError("omni: expected string at \(pos)")
    }
    pos += 1

    var out = String.UnicodeScalarView()

    while pos < chars.count {
      let ch = chars[pos]
      pos += 1

      if "\"" == ch {
        return String(out)
      }

      if ch.value < 0x20 {
        throw OmniError("omni: bad JSON control character at \(pos - 1)")
      }

      if "\\" != ch {
        out.append(ch)
        continue
      }

      guard pos < chars.count else { break }

      let escape = chars[pos]
      pos += 1

      switch escape {
      case "\"": out.append("\"")
      case "\\": out.append("\\")
      case "/": out.append("/")
      case "b": out.append("\u{8}")
      case "f": out.append("\u{c}")
      case "n": out.append("\n")
      case "r": out.append("\r")
      case "t": out.append("\t")
      case "u":
        var code = try parsehex4(chars, &pos)
        if (0xD800...0xDBFF).contains(code) {
          guard pos + 2 <= chars.count, "\\" == chars[pos], "u" == chars[pos + 1] else {
            throw OmniError(loneSurrogate)
          }
          pos += 2
          let low = try parsehex4(chars, &pos)
          guard (0xDC00...0xDFFF).contains(low) else {
            throw OmniError(loneSurrogate)
          }
          code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
        }
        guard let scalar = Unicode.Scalar(code) else {
          throw OmniError(loneSurrogate)
        }
        out.append(scalar)
      default:
        throw OmniError("omni: bad JSON escape at \(pos)")
      }
    }

    throw OmniError("omni: unterminated JSON string")
  }

  private static let loneSurrogate = "omni: bad JSON unicode escape (lone surrogate)"

  private static func parsehex4(_ chars: [Unicode.Scalar], _ pos: inout Int) throws -> UInt32 {
    guard pos + 4 <= chars.count else {
      throw OmniError("omni: bad JSON unicode escape")
    }
    var code: UInt32 = 0
    for ch in chars[pos..<(pos + 4)] {
      let digit: UInt32
      switch ch.value {
      case 0x30...0x39: digit = ch.value - 0x30
      case 0x41...0x46: digit = ch.value - 0x41 + 10
      case 0x61...0x66: digit = ch.value - 0x61 + 10
      default: throw OmniError("omni: bad JSON unicode escape")
      }
      code = code * 16 + digit
    }
    pos += 4
    return code
  }

  private static func isdigit(_ ch: Unicode.Scalar) -> Bool {
    return 0x30 <= ch.value && 0x39 >= ch.value
  }

  // JSON's grammar: -? (0 | [1-9][0-9]*) (. [0-9]+)? ([eE] [+-]? [0-9]+)?
  private static func isjsonnumber(_ span: ArraySlice<Unicode.Scalar>) -> Bool {
    var at = span.startIndex
    let end = span.endIndex

    func digits() -> Int {
      let from = at
      while at < end, isdigit(span[at]) {
        at += 1
      }
      return at - from
    }

    if at < end, "-" == span[at] {
      at += 1
    }
    let leadzero = at < end && "0" == span[at]
    let whole = digits()
    if 0 == whole || (leadzero && 1 < whole) {
      return false
    }
    if at < end, "." == span[at] {
      at += 1
      if 0 == digits() {
        return false
      }
    }
    if at < end, "e" == span[at] || "E" == span[at] {
      at += 1
      if at < end, "-" == span[at] || "+" == span[at] {
        at += 1
      }
      if 0 == digits() {
        return false
      }
    }
    return at == end
  }

  private static func parsenum(_ chars: [Unicode.Scalar], _ pos: inout Int) throws -> Json {
    let start = pos

    if pos < chars.count, "-" == chars[pos] || "+" == chars[pos] {
      pos += 1
    }

    while pos < chars.count {
      let ch = chars[pos]
      if isdigit(ch) || "." == ch || "e" == ch || "E" == ch || "-" == ch || "+" == ch {
        pos += 1
      } else {
        break
      }
    }

    let span = String(String.UnicodeScalarView(chars[start..<pos]))
    guard isjsonnumber(chars[start..<pos]), let val = nearest(chars[start..<pos], span) else {
      throw OmniError("omni: bad JSON number [\(span)] at \(start)")
    }

    return .num(val)
  }

  /// Double(String) keeps 768 digits of a number and takes any that follow
  /// for more than zero, which rounds a tie up. A longer number is handed to
  /// it without the zeros that end its digits: its exponent counts them.
  private static func nearest(_ span: ArraySlice<Unicode.Scalar>, _ text: String) -> Double? {
    guard 768 < span.count else {
      return Double(text)
    }
    let mark = span.firstIndex { "e" == $0 || "E" == $0 } ?? span.endIndex
    guard let written = mark == span.endIndex ? 0 : Int(String(String.UnicodeScalarView(span[(mark + 1)...])))
    else {
      return Double(text)
    }
    var shift = 0
    if let point = span[..<mark].firstIndex(of: ".") {
      shift = mark - point - 1
    }
    var digits = span[..<mark].filter(isdigit)
    while 1 < digits.count, "0" == digits.last {
      digits.removeLast()
      shift -= 1
    }
    // An exponent that the shift carries past Int is so far out that no
    // digit decides the number, and Double(String) reads it as written.
    let (exponent, past) = written.subtractingReportingOverflow(shift)
    guard !past else {
      return Double(text)
    }
    return Double(("-" == span.first ? "-" : "") + String(String.UnicodeScalarView(digits)) + "e\(exponent)")
  }
}
