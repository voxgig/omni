// What the corpus cannot hold about a /pattern/ want: what matchval answers
// for a source outside the subset, the edges of a count, and a map built in
// code, whose keys hold one letter in both its spellings.

import Foundation
import Omni

let OUTSIDE = "pattern outside the subset: "
let LAZY = OUTSIDE + "a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/"

// Texts are compared by scalar here: a String's own == takes é and e with a
// combining accent for one text.
func samescalars(_ one: String?, _ other: String?) -> Bool {
  guard let left = one, let right = other else {
    return nil == one && nil == other
  }
  return left.unicodeScalars.elementsEqual(right.unicodeScalars)
}

func shown(_ text: String?) -> String {
  guard let text = text else {
    return "nil"
  }
  return 80 < text.utf16.count ? String(text.prefix(80)) + "..." : text
}

func expectfound(_ want: String, _ text: String, _ expected: Bool) throws {
  if expected != matchval(.str(want), .str(text)) {
    throw OmniError("omni: expected matchval(\(shown(want)), \(shown(text))) to be \(expected)")
  }
}

func expectgate(_ source: String, _ expected: String?) throws {
  let got = checkpattern(source)
  if !samescalars(expected, got) {
    throw OmniError("omni: checkpattern(\(shown(source))) gave: \(shown(got))")
  }
}

func expectjsonstr(_ val: Json, _ expected: String) throws {
  let got = jsonstr(val)
  if !samescalars(expected, got) {
    throw OmniError("omni: jsonstr wrote \(got)")
  }
}

func nest(_ open: String, _ depth: Int) -> String {
  return String(repeating: open, count: depth) + "a" + String(repeating: ")", count: depth)
}

func patternsuite() {
  testcase("pattern: matchval answers no for a source outside the subset, checkpattern says why") {
    try expectfound("/a+?/", "aa", false)
    try expectfound("/a{,3}/", "a{,3}", false)
    try expectgate("a+?", LAZY)
    try expectgate("a{,3}", OUTSIDE + #"a { that opens no count (write \{) at 1: /a{,3}/"#)
    try expectgate("a+", nil)
    try expectgate("", OUTSIDE + "an empty pattern at 0: //")
  }

  testcase("pattern: equality and the form of a want come before the gate") {
    try expectfound("/a+?/", "/a+?/", true)
    try expectfound("a+?", "xA+?x", true)
    for end in ["\n", "\r", "\u{2028}", "\u{2029}"] {
      try expectfound("/a\(end)+?/", "x/A\(end)+?/x", true)
    }
    try expectfound("//", "a//b", true)
  }

  testcase("pattern: a count and a nesting are held at their bounds, whatever the digits") {
    for source in [
      "a{0999}", "a{1000}", "a{0,1000}", "a{1000,}", "((a{10}){10}){10}", "(a{0}){1000}",
      "(a{1000}){0}", "(a?){1000}", "(a{1000})*", "\\xff", "\\uffff", "\\u0000", "[\\x00-\\uffff]",
      "\\ud7ff\\ue000",
    ] {
      try expectgate(source, nil)
    }
    for source in [
      "a{1001}", "a{01000}", "a{1000,1001}", "a{4294967297}", "a{18446744073709551617}",
      "a{99999999999999999999}",
    ] {
      try expectgate(source, OUTSIDE + "a count past 1000 at 1: /\(source)/")
    }
    try expectgate("a{2,1}", OUTSIDE + "a count out of order at 1: /a{2,1}/")
    for source in ["((a{10}){10}){11}", "(a{2}){501}"] {
      try expectgate(source, OUTSIDE + "counts that multiply past 1000 at 0: /\(source)/")
    }

    try expectgate(nest("(", 50), nil)
    try expectgate(nest("(?:", 50), nil)
    try expectgate(nest("(", 51), OUTSIDE + "groups nested past 50 at 50: /\(nest("(", 51))/")

    let many = String(repeating: "a", count: 70000)
    try expectgate(many + "b", nil)
    try expectgate(
      many + "+?",
      OUTSIDE + "a lazy quantifier (the greedy one matches the same texts) at 70001: /\(many)+?/")
  }

  testcase("pattern: a text of a thousand units and a count at its bound are matched") {
    let text = "a" + String(repeating: "x", count: 1000) + "b"
    try expectfound("/^a[^b]{1000}b$/", text, true)
    try expectfound("/^a[^b]{999}b$/", text, false)
    try expectfound("/^(?:ax*)+b$/", text, true)
    try expectfound("/^(?:x{10}){100}$/", String(repeating: "x", count: 1000), true)
    try expectfound("/^(?:x{10}){100}$/", String(repeating: "x", count: 999), false)
    try expectfound("/^$/", "", true)
    try expectfound("/a/", "", false)
    try expectfound("/^\\x00\\uffff$/", "\u{0}\u{ffff}", true)

    let faces = String(repeating: "\u{1f600}", count: 500)
    try expectfound("/^.{1000}$/", faces, true)
    try expectfound("/^.{500}$/", faces, false)
    try expectfound("/^(?:\u{1f600}){500}$/", faces, true)
  }

  testcase("keys: jsonstr writes the keys of a map in the order of their code units") {
    var map = Json.map([])
    for key in ["b", "a", "\u{ffee}", "\u{1f600}", "10", "9", "\u{e9}", "e\u{301}", "Z"] {
      map.set(key, .num(1))
    }
    try expectjsonstr(
      map,
      "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u{301}\":1,\"\u{e9}\":1,"
        + "\"\u{1f600}\":1,\"\u{ffee}\":1}")
  }

  testcase("keys: two spellings of one letter are two keys, and two texts") {
    let parsed = try Json.parse("{\"e\\u0301\":1,\"\\u00e9\":2,\"f\":3,\"E\":4}")
    try expectjsonstr(parsed, "{\"E\":4,\"e\u{301}\":1,\"f\":3,\"\u{e9}\":2}")

    var map = Json.mapOf([("\u{e9}", .num(1)), ("e\u{301}", .num(2))])
    map.set("e\u{301}", .num(3))
    try expectjsonstr(map, "{\"e\u{301}\":3,\"\u{e9}\":1}")
    guard 1 == map.get("\u{e9}").asnum, 3 == map.get("e\u{301}").asnum, map.has("\u{e9}"),
      !map.has("E\u{301}"), 1 == getpath(map, ["\u{e9}"]).asnum,
      3 == getpath(map, ["e\u{301}"]).asnum
    else {
      throw OmniError("omni: a key was read by its other spelling")
    }

    try checkequal(false, .str("\u{e9}"), .str("e\u{301}"), "two spellings of a letter")
    try checkequal(
      false, Json.mapOf([("\u{e9}", .num(1))]), Json.mapOf([("e\u{301}", .num(1))]),
      "maps keyed by the two spellings")
    try checkequal(
      true, map, Json.mapOf([("e\u{301}", .num(3)), ("\u{e9}", .num(1))]),
      "the same keys in another order")
  }
}
