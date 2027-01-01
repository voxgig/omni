// Omni internal JSON utilities.
//
// Self-contained by design: the omni runner must be able to test *any*
// library, including libraries that provide these same operations.

import Foundation

public let NULLMARK = "__NULL__"  // Value is JSON null.
public let UNDEFMARK = "__UNDEF__"  // Value is not present.
public let EXISTSMARK = "__EXISTS__"  // Value exists (not undefined).

/// Deep copy a JSON value (the value model already has value semantics).
public func clone(_ val: Json) -> Json {
  return val
}

/// Read a value by path. Returns `.absent` when any step is missing.
public func getpath(_ val: Json, _ path: [String]) -> Json {
  var current = val

  for part in path {
    switch current {
    case .list(let entries):
      guard let index = Int(part), 0 <= index, index < entries.count else {
        return .absent
      }
      current = entries[index]
    case .map(let entries):
      guard let found = entries.first(where: { sametext($0.0, part) }) else {
        return .absent
      }
      current = found.1
    default:
      return .absent
    }
  }

  return current
}

/// Depth-first walk: children first, then the containing node.
public func walk(_ val: Json, _ apply: (Json, [String]) -> Json, _ path: [String] = []) -> Json {
  var next = val

  switch val {
  case .list(let entries):
    var out: [Json] = []
    for (index, entry) in entries.enumerated() {
      out.append(walk(entry, apply, path + [String(index)]))
    }
    next = .list(out)
  case .map(let entries):
    var out: [(String, Json)] = []
    for (key, entry) in entries {
      out.append((key, walk(entry, apply, path + [key])))
    }
    next = .map(out)
  default:
    break
  }

  return apply(next, path)
}

/// Deep structural equality: numbers by value, bools never numbers.
public func deepequal(_ a: Json, _ b: Json) -> Bool {
  switch (a, b) {
  case (.absent, .absent): return true
  case (.null, .null): return true
  case (.bool(let x), .bool(let y)): return x == y
  case (.num(let x), .num(let y)): return x == y || (x.isNaN && y.isNaN)
  case (.str(let x), .str(let y)): return sametext(x, y)
  case (.list(let x), .list(let y)):
    if x.count != y.count { return false }
    for index in 0..<x.count where !deepequal(x[index], y[index]) {
      return false
    }
    return true
  // Order-independent, like every other port's deepequal: two maps with the
  // same entries are equal however they were written.
  case (.map(let x), .map(let y)):
    if x.count != y.count { return false }
    for (key, val) in x {
      guard let other = y.first(where: { sametext($0.0, key) }), deepequal(val, other.1) else {
        return false
      }
    }
    return true
  default:
    return false
  }
}

/// Render a number the same way in every port: 5.0 prints as 5.
public func numstr(_ val: Double) -> String {
  if val.isNaN || val.isInfinite {
    return "null"
  }
  if val == val.rounded(.towardZero) && abs(val) < 9_007_199_254_740_992.0 {
    return String(Int64(val))
  }
  return jsnum(val)
}

// Swift's own text has the fewest digits that read back, laid out as 1e-07
// and 1e+16: JavaScript's String(val) lays the same digits out its own way.
private func jsnum(_ val: Double) -> String {
  let parts = "\(val.magnitude)".split(separator: "e")
  let mantissa = parts[0].split(separator: ".", omittingEmptySubsequences: false)
  let whole = String(mantissa[0])
  let all = whole + (1 < mantissa.count ? String(mantissa[1]) : "")
  var digits = String(all.drop(while: { "0" == $0 }))
  let exp = 1 < parts.count ? Int(parts[1]) ?? 0 : 0
  let point = whole.count + exp - (all.count - digits.count)
  while digits.hasSuffix("0") {
    digits.removeLast()
  }
  let count = digits.count
  let sign = val < 0 ? "-" : ""

  if count <= point && point <= 21 {
    return sign + digits + String(repeating: "0", count: point - count)
  }
  if 0 < point && point <= 21 {
    return sign + String(digits.prefix(point)) + "." + String(digits.dropFirst(point))
  }
  if -6 < point && point <= 0 {
    return sign + "0." + String(repeating: "0", count: -point) + digits
  }

  let head = String(digits.prefix(1)) + (1 < count ? "." + String(digits.dropFirst(1)) : "")
  return sign + head + (point < 1 ? "e-" : "e+") + String(Swift.abs(point - 1))
}

/// Render a string as a JSON string literal.
public func quote(_ val: String) -> String {
  var out = "\""

  for ch in val.unicodeScalars {
    switch ch {
    case "\"": out += "\\\""
    case "\\": out += "\\\\"
    case "\n": out += "\\n"
    case "\r": out += "\\r"
    case "\t": out += "\\t"
    default:
      if 0x20 > ch.value {
        out += String(format: "\\u%04x", ch.value)
      } else {
        out.unicodeScalars.append(ch)
      }
    }
  }

  return out + "\""
}

/// Compact JSON text with map keys sorted, identical in every port.
public func jsonstr(_ val: Json) -> String {
  switch val {
  case .absent: return "undefined"
  case .null: return "null"
  case .bool(let flag): return flag ? "true" : "false"
  case .num(let entry): return numstr(entry)
  case .str(let text): return quote(text)
  case .list(let entries): return "[" + entries.map(jsonstr).joined(separator: ",") + "]"
  // Sorted by UTF-16 unit, as JavaScript sorts: a String's own order goes
  // by scalar, which puts a key past the BMP after one from U+E000 up.
  case .map(let entries):
    let sorted = entries.sorted { $0.0.utf16.lexicographicallyPrecedes($1.0.utf16) }
    return "{" + sorted.map { quote($0.0) + ":" + jsonstr($0.1) }.joined(separator: ",") + "}"
  // Never authored in a spec (see Json.provider) - rendered only if a
  // failure message happens to reach into it.
  case .provider: return quote("<provider>")
  }
}

/// Strings verbatim, everything else as compact JSON.
public func stringify(_ val: Json) -> String {
  if case .str(let text) = val {
    return text
  }
  return jsonstr(val)
}

/// Render a path as a dotted string.
public func pathify(_ path: [String]) -> String {
  return path.joined(separator: ".")
}
