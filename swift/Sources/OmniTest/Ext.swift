// RUN: make test
// RUN-SOME: ./.build/debug/omnitest "ext ctxargs"
//
// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

import Foundation
import Omni

// The pattern pins reach matchval and checkpattern through these subjects,
// which count their calls so that the suite can tell a skipped entry.
var patterncalls = 0

let MATCHVAL: Subject = { args in
  patterncalls += 1
  guard 2 == args.count else {
    throw OmniError("omni: matchval takes a want and a value")
  }
  return .bool(matchval(args[0], args[1]))
}

let CHECKPATTERN: Subject = { args in
  patterncalls += 1
  guard let source = args.first?.asstr else {
    throw OmniError("omni: checkpattern takes a source")
  }
  return .str(checkpattern(source) ?? "")
}

func patternentries(_ val: Json) -> Int {
  switch val {
  case .list(let items):
    return items.reduce(0) { $0 + patternentries($1) }
  case .map(let entries):
    let fn = val.get("fn").asstr
    let own = "matchval" == fn || "checkpattern" == fn ? 1 : 0
    return entries.reduce(own) { $0 + patternentries($1.1) }
  default:
    return 0
  }
}

func extprovider() -> Provider {
  let subjects: [String: Subject] = [
    "fib": FIB, "fibseq": FIBSEQ, "fibrange": FIBRANGE, "fibinfo": FIBINFO,
    "matchval": MATCHVAL, "checkpattern": CHECKPATTERN,
  ]
  return Provider(
    subject: { name in subjects[name] },
    contextify: { val in
      var out = val
      out.set("mark", .str("CTX"))
      return out
    }
  )
}

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
let FIBSHIFTED: Subject = { args in
  let arg = { (at: Int) -> Json in at < args.count ? args[at] : .absent }
  let ctx = arg(0)
  guard "CTX" == ctx.get("mark").asstr, !ctx.get("client").isnone else {
    throw FibError("fib: context not delivered")
  }
  let shift = ctx.get("shift").asnum ?? 0
  let shifted = { (val: Json) -> Json in val.asnum.map { .num($0 + shift) } ?? val }
  return try Fib.fibrange(shifted(arg(1)), shifted(arg(2)))
}

func extrunner(_ spec: Json) throws -> RunPack {
  return try makeRunner(spec, extprovider()).runner("fib")
}

func v1(_ requires: String, _ set: String) throws -> Json {
  return try Json.parse(
    #"{"OMNI":{"version":1,"requires":"# + requires + #"},"fib":{"g":{"set":"# + set + "}}}")
}

func refuses(_ pattern: String, _ run: () throws -> Void) throws {
  do {
    try run()
  } catch let err as OmniError {
    let regex = try NSRegularExpression(pattern: pattern)
    let range = NSRange(err.message.startIndex..., in: err.message)
    if nil == regex.firstMatch(in: err.message, range: range) {
      throw OmniError("omni: expected a failure matching: \(pattern)\ngot: \(err.message)")
    }
    return
  }
  throw OmniError("omni: expected a failure matching: \(pattern)")
}

func refuseswith(_ message: String, _ run: () throws -> Void) throws {
  do {
    try run()
  } catch let err as OmniError {
    if !samescalars(err.message, message) {
      throw OmniError("omni: expected the message [\(message)], got: \(err.message)")
    }
    return
  }
  throw OmniError("omni: expected a failure with the message: \(message)")
}

func extsuite() {
  let extpack = { try makeRunner(try specfile("ext.json"), extprovider()).runner("fib") }

  testcase("ext capabilities") {
    for cap in ["ctxargs", "fn", "wait"] where !CAPABILITIES.contains(cap) {
      throw OmniError("omni: missing capability: " + cap)
    }
  }

  testcase("ext ctxargs") {
    let R = try extpack()
    try R.runset(R.set("ctxargs"), FIBSHIFTED)
  }

  testcase("ext fn") {
    let R = try extpack()
    try R.runset(R.set("fn"), FIB)
  }

  testcase("ext wait") {
    let R = try extpack()
    try R.runset(R.set("wait"), FIB)
  }

  testcase("ext pattern") {
    let spec = try loadspec(try specfile("ext.json"))
    let P = try makeRunner(spec, extprovider()).runner("pattern")
    patterncalls = 0
    for (group, _) in P.spec.asmap ?? [] {
      try P.runsetflags(P.set(group), Flags(name: "pattern." + group))
    }
    let entries = patternentries(spec)
    if 0 == entries || entries != patterncalls {
      throw OmniError("omni: the pattern subjects ran \(patterncalls) times for \(entries) entries")
    }
  }

  testcase("a waiting entry that passes fails the set") {
    let R = try extrunner(try v1(#"["wait"]"#, #"[{"in":5,"out":5,"wait":{"cause":"gone#1"}}]"#))
    try refuses(#"\[0\]: stale wait: gone#1"#) { try R.runset(R.set("g"), FIB) }
  }

  testcase("the wait flag holds an entry by id") {
    let R = try extrunner(try v1("[]", #"[{"id":"a","in":6,"out":9},{"in":7,"out":13}]"#))
    let flags = Flags(wait: try Json.parse(#"{"a":{"cause":"flag#1"}}"#))
    try R.runsetflags(R.set("g"), flags, FIB)
  }

  testcase("the wait flag fails when its entry passes") {
    let R = try extrunner(try v1("[]", #"[{"id":"a","in":6,"out":8}]"#))
    let flags = Flags(wait: try Json.parse(#"{"a":{"cause":"flag#1"}}"#))
    try refuses("stale wait: flag#1") { try R.runsetflags(R.set("g"), flags, FIB) }
  }

  testcase("the wait flag must name an entry") {
    let R = try extrunner(try v1("[]", #"[{"id":"a","in":6,"out":8}]"#))
    let flags = Flags(wait: try Json.parse(#"{"zz":{"cause":"c"}}"#))
    try refuses("wait names no entry: zz") { try R.runsetflags(R.set("g"), flags, FIB) }
  }

  testcase("a wait needs a cause") {
    let R = try extrunner(try v1(#"["wait"]"#, #"[{"in":6,"out":9,"wait":{}}]"#))
    try refuses("entry wait has no cause") { try R.runset(R.set("g"), FIB) }
  }

  testcase("wait and fn are unknown fields unless required") {
    let W = try extrunner(try v1("[]", #"[{"in":6,"out":9,"wait":{"cause":"c"}}]"#))
    try refuses("unknown entry field: wait") { try W.runset(W.set("g"), FIB) }
    let F = try extrunner(try v1("[]", #"[{"fn":"fib","in":6,"out":8}]"#))
    try refuses("unknown entry field: fn") { try F.runset(F.set("g"), FIB) }
  }

  testcase("an unknown fn is a spec error") {
    let R = try extrunner(try v1(#"["fn"]"#, #"[{"fn":"nope","in":6,"out":8}]"#))
    try refuses("unknown fn: nope") { try R.runset(R.set("g"), FIB) }
  }

  testcase("ctx with args needs ctxargs, and never takes in") {
    let N = try extrunner(try v1("[]", #"[{"ctx":{"shift":0},"args":[0,1],"out":[0,1]}]"#))
    try refuses("more than one of in, args, ctx") { try N.runset(N.set("g"), FIBSHIFTED) }
    let I = try extrunner(try v1(#"["ctxargs"]"#, #"[{"in":1,"ctx":{"shift":0},"out":[0]}]"#))
    try refuses("entry has in beside args or ctx") { try I.runset(I.set("g"), FIBSHIFTED) }
  }

  testcase("a legacy spec ignores fn and wait") {
    let R = try extrunner(
      try Json.parse(
        #"{"fib":{"g":{"set":[{"in":6,"out":8,"fn":"nope","wait":{"cause":"c"}}]}}}"#))
    try R.runset(R.set("g"), FIB)
  }

  testcase("fn needs no default subject, but an entry without fn does") {
    let provider = Provider(subject: { name in "fibx" == name ? FIB : nil })
    let R = try makeRunner(try v1(#"["fn"]"#, #"[{"fn":"fibx","in":6,"out":8}]"#), provider)
      .runner("fib")
    try R.runset(R.set("g"))
    let N = try makeRunner(
      try v1(#"["fn"]"#, #"[{"fn":"fibx","in":6,"out":8},{"in":6,"out":8}]"#), provider
    ).runner("fib")
    try refuses("^omni: no test subject for: fib$") { try N.runset(N.set("g")) }
    let L = try makeRunner(try v1("[]", #"[{"in":6,"out":8}]"#), provider).runner("fib")
    try refuses("^omni: no test subject for: fib$") { try L.runset(L.set("g")) }
  }

  testcase("a wait is found by an id the entry owns, never an inherited one") {
    let R = try extrunner(
      try v1("[]", #"[{"id":"constructor","in":6,"out":8},{"id":"toString","in":7,"out":13}]"#))
    try R.runset(R.set("g"), FIB)
    try R.runsetflags(R.set("g"), Flags(wait: .map([])), FIB)
  }

  testcase("all reports every failure at once") {
    let R = try extrunner(
      try v1("[]", #"[{"in":5,"out":6},{"in":6,"out":8},{"in":7,"out":14}]"#))
    try refuses(
      #"(?s)^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch"#
    ) { try R.runsetflags(R.set("g"), Flags(all: true), FIB) }
    try refuses(#"^omni: fib\[0\]: result mismatch"#) { try R.runset(R.set("g"), FIB) }
  }

  testcase("an entry whose want is a pattern outside the subset fails, with the gate's sentence") {
    let R = try extrunner(
      try v1(
        "[]",
        #"[{"in":-3,"err":"/index+?/"},{"in":5,"out":5,"match":{"out":"/5{,2}/"}},{"in":6,"out":8}]"#))
    let lazy =
      "omni: fib[0]: " + OUTSIDE
      + "a lazy quantifier (the greedy one matches the same texts) at 6: /index+?/\n"
      + #"  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}"#
    let count =
      "omni: fib[1]: " + OUTSIDE + #"a { that opens no count (write \{) at 1: /5{,2}/"# + "\n"
      + #"  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}"#
    try refuseswith("omni: fib: 2 of 3 entries failed\n" + lazy + "\n" + count) {
      try R.runsetflags(R.set("g"), Flags(all: true), FIB)
    }
    try refuseswith(lazy) { try R.runset(R.set("g"), FIB) }
  }
}
