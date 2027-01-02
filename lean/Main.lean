/-
RUN: make test
RUN-SOME: ./.lake/build/bin/omnitest basic

The Fibonacci conformance suite: every omni port runs this same set of
groups, from the same spec/fib.json, against the same fib library.

No third-party test framework: a failing omni check is returned as a
message, which this harness reports.
-/

import Omni
import Fib

open Lean
open Omni

/-- Find the shared spec directory by walking up from the working dir. -/
partial def specfile (name : String) : IO String := do
  let rec search (dir : String) (step : Nat) : IO String := do
    if step >= 8 then
      throw (IO.userError s!"omni: spec not found: {name}")
    else
      let cand := s!"{dir}/spec/{name}"
      if ← System.FilePath.pathExists cand then
        pure cand
      else
        search s!"{dir}/.." (step + 1)
  search "." 0

-- `args` is a `List Val`, so `getD 0 none` is the argument itself, absent
-- and all; `.map some` lifts a subject that always has a value to answer.
def FIB : Subject := fun args => (Fib.fib (args.getD 0 none)).map some
def FIBSEQ : Subject := fun args => (Fib.fibseq (args.getD 0 none)).map some
def FIBRANGE : Subject := fun args =>
  (Fib.fibrange (args.getD 0 none) (args.getD 1 none)).map some
def FIBINFO : Subject := fun args => (Fib.fibinfo (args.getD 0 none)).map some

/-- The context-group subject: reports what the runner delivered - the
`contextify` mark and the attached client - as plain data, so the spec can
pin both with an ordinary `out` comparison. -/
def fibctx (ctx : Val) : Except String Json := do
  let nval := jget ctx "n"
  let val ← Fib.fib nval
  pure (jmap [
    ("n", nval.getD Json.null),
    ("val", val),
    ("mark", (jget ctx "mark").getD Json.null),
    ("hasclient", jbool (!isnone (jget ctx "client")))])

def FIBCTX : Subject := fun args => (fibctx (args.getD 0 none)).map some

/-- A subject that returns the sentinel spelling as ordinary string data,
so the negative test can prove that a literal "__UNDEF__" no longer
satisfies an assertion that the key is absent. -/
def FIBLITERALUNDEF : Subject := fun _args => pure (some (jmap [("a", jstr "__UNDEF__")]))

/-- The provider hosts the system under test. `shift` offsets the
Fibonacci index, so that a client-specific subject is observably
different. `contextify` marks the map, so the context group can prove the
hook ran. -/
partial def fibprovider (shift : Float) : Provider :=
  Omni.provider
    (subject := some (fun name =>
      match name with
      | "fib" => some (fun args =>
          match asnum (args.getD 0 none) with
          | some num => (Fib.fib (some (toJson (num + shift)))).map some
          | none => (Fib.fib (args.getD 0 none)).map some)
      | "fibseq" => some FIBSEQ
      | "fibrange" => some FIBRANGE
      | "fibinfo" => some FIBINFO
      | _ => none))
    (client := some (fun options =>
      fibprovider ((asnum (jget (some options) "shift")).getD 0.0)))
    (contextify := some (fun val => jset val "mark" (jstr "CTX")))

/-- Derive fib's error code from its message. -/
def fiberrcode (message : String) : String :=
  if "negative index".isPrefixOf message || (message.splitOn "negative index").length > 1 then
    "fib_negative"
  else if (message.splitOn "non-integer").length > 1 then
    "fib_noninteger"
  else if (message.splitOn "not a number").length > 1 then
    "fib_notanumber"
  else
    "fib_unknown"

/-- The same provider, plus the `errify` hook: fib's errors gain a CODE.

A SECOND runner rather than a hook on `fibprovider`, so that the `error`
group keeps exercising the DEFAULT errify. -/
def fibcodedprovider : Provider :=
  Omni.provider
    (subject := (fibprovider 0.0).subject)
    (client := (fibprovider 0.0).client)
    (contextify := (fibprovider 0.0).contextify)
    (errify := some (fun message =>
      jmap [("name", jstr "Error"), ("message", jstr message),
            ("code", jstr (fiberrcode message))]))

structure Counts where
  pass : Nat := 0
  fail : Nat := 0

def testcase (only : Option String) (counts : IO.Ref Counts) (name : String)
    (body : Except String Unit) : IO Unit := do
  match only with
  | some wanted => if wanted != name then return ()
  | none => pure ()

  match body with
  | .ok () =>
    counts.modify (fun c => { c with pass := c.pass + 1 })
    IO.println s!"ok   - {name}"
  | .error message =>
    counts.modify (fun c => { c with fail := c.fail + 1 })
    IO.println s!"FAIL - {name}"
    IO.println message

/-- The runner must fail when the subject is wrong - otherwise a green
suite means nothing. -/
def badspec : Json :=
  jmap [("fib", jmap [
    ("wrongout", jmap [("set", jlist [
      jmap [("in", jnum 5), ("out", jnum 5)],
      jmap [("in", jnum 6), ("out", jnum 999)]])]),
    ("wrongerr", jmap [("set", jlist [
      jmap [("in", jnum 1), ("err", jstr "never happens")]])]),
    ("wrongmatch", jmap [("set", jlist [
      jmap [("in", jnum 6), ("match", jmap [("out", jnum 999)])]])]),
    -- A literal "__UNDEF__" in the data is ordinary data, not the absent
    -- sentinel: __UNDEF__ asserts the key is MISSING, so a present literal
    -- must fail. A sentinel that accepts its own literal is not a sentinel.
    ("wrongundef", jmap [("set", jlist [
      jmap [("in", jnum 6),
            ("match", jmap [("out", jmap [("a", jstr "__UNDEF__")])])]])]),
    ("missing", jmap [("set", jlist [
      jmap [("in", jnum 6),
            ("match", jmap [("out", jmap [("nope", jstr "__EXISTS__")])])]])]),
    -- A concrete match leaf against a missing key must fail, not
    -- substring-match the text "undefined".
    ("matchabsent", jmap [("set", jlist [
      jmap [("in", jnum 6),
            ("match", jmap [("out", jmap [("nope", jstr "fine")])])]])]),
    -- __UNDEF__ (absent) must not be satisfied by a present null.
    ("undefonnull", jmap [("set", jlist [
      jmap [("in", jnum 0),
            ("match", jmap [("out", jmap [("prev", jstr "__UNDEF__")])])]])]),
    -- __NULL__ (present null) must not be satisfied by an absent key.
    ("nullonabsent", jmap [("set", jlist [
      jmap [("in", jnum 6),
            ("match", jmap [("out", jmap [("nope", jstr "__NULL__")])])]])]),
    -- An empty-string match leaf is not a wildcard.
    ("emptystr", jmap [("set", jlist [
      jmap [("in", jnum 6),
            ("match", jmap [("out", jmap [("label", jstr "")])])]])])])]

def expectfail (setname : String) (subject : Subject) : Except String Unit := do
  let pack ← makeRunnerSpec badspec emptyProvider "fib"
  match pack.runset (pack.set setname) (some subject) with
  | .error _ => pure ()
  | .ok () => throw s!"omni: expected a failure for set: {setname}"

def checkmessage : Except String Unit := do
  let spec := jmap [("fib", jmap [("g", jmap [("set", jlist [
    jmap [("in", jnum 1), ("out", jnum 1)],
    jmap [("id", jstr "x#2"), ("in", jnum 2), ("out", jnum 42)]])])])]

  let pack ← makeRunnerSpec spec emptyProvider "fib"

  match pack.runset (pack.set "g") (some FIB) with
  | .ok () => throw "omni: expected a failure"
  | .error message =>
    let wants := ["fib[1] (x#2)", "expected: 42", "actual:   1"]
    let missing := wants.filter (fun want => (message.splitOn want).length == 1)
    if missing.isEmpty then pure ()
    else throw s!"omni: message missing {missing}: {message}"

-- Does `message` contain `want` as a substring? Mirrors the `wants` check
-- in `checkmessage`, for the single-substring negative tests below.
def hastext (message want : String) : Bool := 1 != (message.splitOn want).length

-- A version-1 spec is rejected as a whole (before any group runs), so
-- these build ad hoc specs with `jmap`/`jlist` rather than reusing
-- `badspec`, and check the refusal through `makeRunnerSpec` directly.

def testUnsupportedVersion : Except String Unit :=
  let spec := jmap [
    ("OMNI", jmap [("version", jnum 99)]),
    ("fib", jmap [("g", jmap [("set", jlist [])])])]
  match makeRunnerSpec spec emptyProvider "fib" with
  | .error message =>
    if hastext message "unsupported spec version" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok _ => throw "omni: expected a refusal for an unsupported spec version"

def testUnknownCapability : Except String Unit :=
  let spec := jmap [
    ("OMNI", jmap [("version", jnum 1), ("requires", jlist [jstr "nosuchfeature"])]),
    ("fib", jmap [("g", jmap [("set", jlist [])])])]
  match makeRunnerSpec spec emptyProvider "fib" with
  | .error message =>
    if hastext message "unsupported capability" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok _ => throw "omni: expected a refusal for an unknown required capability"

def testMalformedVersion : Except String Unit :=
  let spec := jmap [
    ("OMNI", jmap [("version", jstr "one")]),
    ("fib", jmap [("g", jmap [("set", jlist [])])])]
  match makeRunnerSpec spec emptyProvider "fib" with
  | .error message =>
    if hastext message "malformed OMNI" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok _ => throw "omni: expected a refusal for a malformed version block"

-- A present-but-null block is malformed; only a genuinely absent OMNI key
-- is legacy. A port that tests definedness rather than presence silently
-- skips strict mode here, so both cases are pinned.
def testNullOmniBlock : Except String Unit := do
  let specnull := jmap [
    ("OMNI", Json.null),
    ("fib", jmap [("g", jmap [("set", jlist [jmap [("in", jnum 1), ("out", jnum 1)]])])])]
  match makeRunnerSpec specnull emptyProvider "fib" with
  | .error message =>
    if hastext message "malformed OMNI" then pure ()
    else throw s!"omni: wrong refusal message for a null OMNI block: {message}"
  | .ok _ => throw "omni: expected a refusal for a null OMNI block"

  let specnullrequires := jmap [
    ("OMNI", jmap [("version", jnum 1), ("requires", Json.null)]),
    ("fib", jmap [("g", jmap [("set", jlist [jmap [("in", jnum 1), ("out", jnum 1)]])])])]
  match makeRunnerSpec specnullrequires emptyProvider "fib" with
  | .error message =>
    if hastext message "malformed OMNI requires list" then pure ()
    else throw s!"omni: wrong refusal message for a null requires list: {message}"
  | .ok _ => throw "omni: expected a refusal for a null OMNI requires list"

  let specabsent := jmap [
    ("fib", jmap [("g", jmap [("set", jlist [jmap [("in", jnum 1), ("out", jnum 1)]])])])]
  match makeRunnerSpec specabsent emptyProvider "fib" with
  | .ok _ => pure ()
  | .error message => throw s!"omni: an absent OMNI key should load fine, got: {message}"

def testStrictUnknownField : Except String Unit := do
  let spec := jmap [
    ("OMNI", jmap [("version", jnum 1)]),
    ("fib", jmap [("g", jmap [("set", jlist [
      jmap [("in", jnum 6), ("matches", jmap [("out", jnum 999)])]])])])]
  let pack ← makeRunnerSpec spec emptyProvider "fib"
  match pack.runset (pack.set "g") (some FIBINFO) with
  | .error message =>
    if hastext message "unknown entry field: matches" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok () => throw "omni: expected a failure for an unknown entry field"

def testStrictMultipleArgSources : Except String Unit := do
  let spec := jmap [
    ("OMNI", jmap [("version", jnum 1)]),
    ("fib", jmap [("g", jmap [("set", jlist [
      jmap [("in", jnum 5), ("args", jlist [jnum 5]), ("out", jnum 5)]])])])]
  let pack ← makeRunnerSpec spec emptyProvider "fib"
  match pack.runset (pack.set "g") (some FIB) with
  | .error message =>
    if hastext message "more than one of in, args, ctx" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok () => throw "omni: expected a failure for more than one of in, args, ctx"

def testStrictErrWithOut : Except String Unit := do
  let spec := jmap [
    ("OMNI", jmap [("version", jnum 1)]),
    ("fib", jmap [("g", jmap [("set", jlist [
      jmap [("in", jnum (-1)), ("err", jbool true), ("out", jnum 5)]])])])]
  let pack ← makeRunnerSpec spec emptyProvider "fib"
  match pack.runset (pack.set "g") (some FIB) with
  | .error message =>
    if hastext message "both err and out" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok () => throw "omni: expected a failure for err together with out"

-- This is the test that catches a checkset that validates the
-- already-normalised set: under default flags an authored `id: null`
-- becomes the string "__NULL__", which silently passes the non-string-id
-- rule unless validation reads the AUTHORED entry.
def testStrictNullId : Except String Unit := do
  let spec := jmap [
    ("OMNI", jmap [("version", jnum 1)]),
    ("fib", jmap [("g", jmap [("set", jlist [
      jmap [("in", jnum 1), ("out", jnum 1), ("id", Json.null)]])])])]
  let pack ← makeRunnerSpec spec emptyProvider "fib"
  match pack.runset (pack.set "g") (some FIB) with
  | .error message =>
    if hastext message "entry id is not a string" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok () => throw "omni: expected a failure for a null id"

def testStrictEmptySet : Except String Unit := do
  let spec := jmap [
    ("OMNI", jmap [("version", jnum 1)]),
    ("fib", jmap [
      ("g", jmap [("set", jlist [])]),
      ("h", jmap [("set", jlist []), ("empty", jbool true)])])]
  let pack ← makeRunnerSpec spec emptyProvider "fib"
  match pack.runset (pack.set "g") (some FIB) with
  | .error message =>
    if hastext message "empty test set" then pure ()
    else throw s!"omni: wrong refusal message: {message}"
  | .ok () => throw "omni: expected a failure for an empty set"
  pack.runset (pack.set "h") (some FIB)

def testLegacyLenient : Except String Unit := do
  let spec := jmap [
    ("fib", jmap [("g", jmap [("set", jlist [
      jmap [("in", jnum 6), ("matches", jmap [("out", jnum 999)]), ("out", jnum 8)]])])])]
  let pack ← makeRunnerSpec spec emptyProvider "fib"
  pack.runset (pack.set "g") (some FIB)

/-- Assert one `deepequal` answer, naming the pair in the failure. -/
def expectequal (a b : Val) (want : Bool) (what : String) : Except String Unit :=
  if want == deepequal a b then pure ()
  else throw s!"omni: deepequal({what}) should be {want}"

/-- deepequal is structural, not IEEE: `deepequal NaN NaN` is true in every
port, and nothing in spec/fib.json can pin that - JSON has no NaN literal.

This port cannot pin the NaN half of it either, and not for want of trying:
a `Lean.Json` number is a `JsonNumber`, a decimal `mantissa : Int` over
`exponent : Nat`, and no NaN can be built in it. There is no pair of NaNs to
hand `deepequal` here, so the NaN case is pinned by the ports whose value
model can hold one.

What is pinned here is the rest of the numeric rule those ports share, and
the reason the NaN case is missing, so that the next reader does not take
its absence for an oversight: the same number written two ways is equal, a
bool is never a number, and numbers that differ are not equal. -/
def testDeepEqualNumbers : Except String Unit := do
  -- `JsonNumber` is decimal, so 1 is ⟨1, 0⟩ and 1.0 is ⟨10, 1⟩: two
  -- spellings of one number, which deepequal must not tell apart.
  let one := jnum 1
  let onepointzero := Json.num (JsonNumber.mk 10 1)

  expectequal (some one) (some onepointzero) true "1, 1.0"
  expectequal (some (jlist [one])) (some (jlist [onepointzero])) true "[1], [1.0]"
  expectequal (some (jmap [("x", one)])) (some (jmap [("x", onepointzero)])) true
    "{x:1}, {x:1.0}"

  expectequal (some (jbool true)) (some one) false "true, 1"
  expectequal (some one) (some (jnum 2)) false "1, 2"

/-- A number's text is JavaScript's String(val), which the canonical writes.
The edge values are built from their bits: a literal is read by
Float.ofScientific, which does not always give the nearest double. -/
def testNumStr : Except String Unit := do
  let cases : List (Float × String) := [
    (0.1, "0.1"),
    (1.5, "1.5"),
    (-2.25, "-2.25"),
    (0.30000000000000004, "0.30000000000000004"),
    (123456.789, "123456.789"),
    (12345678.9, "12345678.9"),
    (0.05, "0.05"),
    (0.000001, "0.000001"),
    (1e-7, "1e-7"),
    (-1.5e-10, "-1.5e-10"),
    (1e21, "1e+21"),
    (1e23, "1e+23"),
    (-1e30, "-1e+30"),
    (123456789012345680000.0, "123456789012345680000"),
    (999999999999999900000.0, "999999999999999900000"),
    (9007199254740992.0, "9007199254740992"),
    (9007199254740994.0, "9007199254740994"),
    (Float.ofBits 1, "5e-324"),
    (Float.ofBits 2, "1e-323"),
    (Float.ofBits 0x7FEFFFFFFFFFFFFF, "1.7976931348623157e+308"),
    (Float.ofBits 0x0060000000000000, "7.120236347223045e-307"),
    -- A tie between the nearest texts: the even one.
    (Float.ofBits 0x3E60000000000000, "2.9802322387695312e-8"),
    (1000000000000000.25, "1000000000000000.2"),
    (5.0, "5"),
    (-0.0, "0"),
    (1.0 / 0.0, "null"),
    (-1.0 / 0.0, "null"),
    (0.0 / 0.0, "null")]
  for (val, want) in cases do
    let got := numstr val
    unless want == got do
      throw s!"omni: expected {want} but got {got}"
  let list := jsonstr (some (Json.arr #[Json.num (JsonNumber.mk 1 1), Json.num (JsonNumber.mk 1 7),
    Json.num (JsonNumber.fromInt 1000000000000000000000)]))
  unless "[0.1,1e-7,1e+21]" == list do
    throw s!"omni: a list of numbers was written as {list}"

/-- `spec` is test/exponent.json as `loadspec` read it: numbers whose exponent
is further out than a double goes, which read as zero or as past the range. -/
def testFarExponent (spec : Except String Json) : Except String Unit := do
  let spec ← spec
  let want := "[null,null,0,0,0,null,0,0,null,0,null,100000,100,\"1e4294967296\"]"
  let got := jsonstr (some spec)
  unless want == got do
    throw s!"omni: test/exponent.json was read as {got}"
  for text in ["[6e191089009e+13E.]", "[091e1201]", "[-0070900E691]", "[01E-99999999999]",
      "[1.e99999999999]"] do
    if let .ok _ := parse text then
      throw s!"omni: {text} is not JSON and must be refused"

/-- `spec` is test/nearest.json as `loadspec` read it: decimals that fall
between two doubles, each read as the nearer, and a tie as the even one. -/
def testNearestDouble (spec : Except String Json) : Except String Unit := do
  let spec ← spec
  let want := "[2.225073858507201e-308,7667430860752687,-6.7235233325996," ++
    "2.4373430317376497e-113,9007199254740992,9007199254740996,0,5e-324," ++
    "1.7976931348623157e+308,null,0.01,0,12345678901234567000]"
  let got := jsonstr (some spec)
  unless want == got do
    throw s!"omni: test/nearest.json was read as {got}"
  let near ← parse "2.2250738585072011e-308"
  expectequal (some near) (some (← parse "2.225073858507201e-308")) true
    "2.2250738585072011e-308, 2.225073858507201e-308"
  unless asnum (some near) == some (Float.ofBits 0x000FFFFFFFFFFFFF) do
    throw "omni: 2.2250738585072011e-308 is the largest double below the normal range"
  -- Written, a number past the range is null whatever its sign, so the two
  -- are checked as asnum gives them.
  let far ← parse "1.7976931348623159e+308"
  let low ← parse "-1.7976931348623159e+308"
  unless asnum (some far) == some (Float.ofBits 0x7FF0000000000000) &&
      asnum (some low) == some (Float.ofBits 0xFFF0000000000000) do
    throw "omni: a number past the top of the range is infinite, with its sign"

/-- A subject that hands back the number its argument spells, as Lean's own
`Json.parse` reads it. Nothing bounds an exponent there, as `loadspec` does for
a spec's. -/
def READ : Subject := fun args => do
  pure (some (← Json.parse ((asstr (args.getD 0 none)).getD "")))

/-- Each double is checked by its bits, so that the sign of a zero shows. -/
def testSubjectNumber : Except String Unit := do
  let zeros (count : Nat) : String := String.mk (List.replicate count '0')
  let rows : List (String × UInt64 × String) := [
    ("1e-5000000000", 0, "0"),
    ("-1e-5000000000", 0x8000000000000000, "0"),
    ("0e-5000000000", 0, "0"),
    -- The last exponent whose power is raised for one digit, and the next.
    ("-1e-366", 0x8000000000000000, "0"),
    ("-1e-367", 0x8000000000000000, "0"),
    ("5e-324", 1, "5e-324"),
    ("2.4703282292062328e-324", 1, "5e-324"),
    ("2.4703282292062327e-324", 0, "0"),
    ("1" ++ zeros 400 ++ "e-400", 0x3FF0000000000000, "1"),
    ("1" ++ zeros 1000 ++ "e-1323", 2, "1e-323"),
    ("9" ++ zeros 999, 0x7FF0000000000000, "null"),
    ("-9" ++ zeros 999, 0xFFF0000000000000, "null")]
  for (numeral, bits, text) in rows do
    let val ← Json.parse numeral
    unless (asnum (some val)).map Float.toBits == some bits && text == jsonstr (some val) do
      throw s!"omni: {numeral} was read as {jsonstr (some val)}"

  let far := jstr "1e-5000000000"
  let pack ← makeRunnerSpec (jmap [("fib", jmap [("g", jmap [("set", jlist [
    jmap [("in", far), ("out", jnum 0)],
    jmap [("in", far), ("out", jnum 7)],
    jmap [("in", far), ("match", jmap [("out", jstr "zzz")])]])])])]) emptyProvider "fib"
  let want := "omni: fib: 2 of 3 entries failed\n" ++
    "omni: fib[1]: result mismatch\n  expected: 7\n  actual:   0\n" ++
    "  entry:    {\"in\":\"1e-5000000000\",\"out\":7}\n" ++
    "omni: fib[2]: match failed at out\n  expected: zzz\n  actual:   0\n" ++
    "  entry:    {\"in\":\"1e-5000000000\",\"match\":{\"out\":\"zzz\"},\"out\":\"__NULL__\"}"
  match pack.runsetflags (pack.set "g") { all := true } (some READ) with
  | .ok () => throw "omni: expected a failure, got none"
  | .error message => unless want == message do throw message

def hassubstr (text sub : String) : Bool := 1 < (text.splitOn sub).length

/-- `spec` is test/unicode.json as `loadspec` read it. -/
def testUnicodePair (spec : Except String Json) : Except String Unit := do
  let spec ← spec
  let literal := jget (some spec) "literal"
  let emoji := String.singleton (Char.ofNat 0x1F600)
  unless deepequal literal (some (jstr emoji)) && 4 == emoji.utf8ByteSize do
    throw "omni: the literal must be the 4-byte UTF-8 of U+1F600"
  unless deepequal (jget (some spec) "escaped") literal && deepequal (jget (some spec) "upper") literal do
    throw "omni: an escaped pair must deep-equal the literal"
  let bmp := String.mk [Char.ofNat 0x41, Char.ofNat 0xE9, Char.ofNat 0x20AC]
  unless deepequal (some (← parse "\"\\u0041\\u00e9\\u20ac\"")) (some (jstr bmp)) do
    throw "omni: a BMP escape must still decode as itself"
  let nul := String.mk ['a', Char.ofNat 0, 'b']
  unless deepequal (some (← parse "\"a\\u0000b\"")) (some (jstr nul)) do
    throw "omni: a \\u0000 escape must be kept"
  unless "\"a\\u0000b\\u001f\"" == jsonstr (some (jstr (nul.push (Char.ofNat 0x1F)))) do
    throw "omni: jsonstr must render a control character as four hex digits"

def testUnicodeLone : Except String Unit := do
  for text in ["\"\\ud800\"", "\"\\ude00\"", "\"\\ude00\\ud83d\"", "\"\\ud83dx\"",
               "\"\\ud83d\\u0041\"", "\"\\ud83d\\ud83d\""] do
    match parse text with
    | .error message => unless hassubstr message "lone surrogate" do throw message
    | .ok _ => throw s!"omni: expected a lone surrogate error for {text}"

/- ---- the capability suite: spec/ext.json requires ctxargs, fn and wait,
beside the runner flag `all` ---- -/

/-- The ctxargs subject: the context comes first, and must arrive
contextified with its client attached. -/
def FIBSHIFTED : Subject := fun args => do
  let ctx := args.getD 0 none
  if asstr (jget ctx "mark") != some "CTX" || isnone (jget ctx "client") then
    throw "fib: context not delivered"
  let shift := (asnum (jget ctx "shift")).getD 0.0
  let shifted (val : Val) : Val :=
    match asnum val with
    | some num => some (toJson (num + shift))
    | none => val
  (Fib.fibrange (shifted (args.getD 1 none)) (shifted (args.getD 2 none))).map some

def extrunner (spec : Json) : Except String RunPack :=
  makeRunnerSpec spec (fibprovider 0.0) "fib"

def extv1 (requires : List String) (set : List Json) : Json :=
  jmap [
    ("OMNI", jmap [("version", jnum 1), ("requires", jlist (requires.map jstr))]),
    ("fib", jmap [("g", jmap [("set", jlist set)])])]

def refuses (result : Except String Unit) (pattern : String) : Except String Unit :=
  match result with
  | .ok () => throw s!"omni: expected a failure matching: {pattern}"
  | .error message =>
    if regexFind pattern message then pure ()
    else throw s!"omni: expected a failure matching: {pattern}\ngot: {message}"

def waitflag (id cause : String) : Flags :=
  { wait := some (jmap [(id, jmap [("cause", jstr cause)])]) }

def testExtCapabilities : Except String Unit :=
  match ["ctxargs", "fn", "wait"].find? (fun cap => !CAPABILITIES.contains cap) with
  | some cap => throw s!"omni: capability not listed: {cap}"
  | none => pure ()

def testExtStaleWait : Except String Unit := do
  let pack ← extrunner (extv1 ["wait"] [
    jmap [("in", jnum 5), ("out", jnum 5), ("wait", jmap [("cause", jstr "gone#1")])]])
  refuses (pack.runset (pack.set "g") (some FIB)) "\\[0\\]: stale wait: gone#1"

def testExtWaitFlagHolds : Except String Unit := do
  let pack ← extrunner (extv1 [] [
    jmap [("id", jstr "a"), ("in", jnum 6), ("out", jnum 9)],
    jmap [("in", jnum 7), ("out", jnum 13)]])
  pack.runsetflags (pack.set "g") (waitflag "a" "flag#1") (some FIB)

def testExtWaitFlagStale : Except String Unit := do
  let pack ← extrunner (extv1 [] [jmap [("id", jstr "a"), ("in", jnum 6), ("out", jnum 8)]])
  refuses (pack.runsetflags (pack.set "g") (waitflag "a" "flag#1") (some FIB))
    "stale wait: flag#1"

def testExtWaitFlagNamesEntry : Except String Unit := do
  let pack ← extrunner (extv1 [] [jmap [("id", jstr "a"), ("in", jnum 6), ("out", jnum 8)]])
  refuses (pack.runsetflags (pack.set "g") (waitflag "zz" "c") (some FIB))
    "wait names no entry: zz"

def testExtWaitCause : Except String Unit := do
  let pack ← extrunner (extv1 ["wait"] [
    jmap [("in", jnum 6), ("out", jnum 9), ("wait", jmap [])]])
  refuses (pack.runset (pack.set "g") (some FIB)) "entry wait has no cause"

def testExtUnrequiredFields : Except String Unit := do
  let waits ← extrunner (extv1 [] [
    jmap [("in", jnum 6), ("out", jnum 9), ("wait", jmap [("cause", jstr "c")])]])
  refuses (waits.runset (waits.set "g") (some FIB)) "unknown entry field: wait"
  let fns ← extrunner (extv1 [] [jmap [("fn", jstr "fib"), ("in", jnum 6), ("out", jnum 8)]])
  refuses (fns.runset (fns.set "g") (some FIB)) "unknown entry field: fn"

def testExtUnknownFn : Except String Unit := do
  let pack ← extrunner (extv1 ["fn"] [
    jmap [("fn", jstr "nope"), ("in", jnum 6), ("out", jnum 8)]])
  refuses (pack.runset (pack.set "g") (some FIB)) "unknown fn: nope"

def testExtCtxArgs : Except String Unit := do
  let noctxargs ← extrunner (extv1 [] [
    jmap [("ctx", jmap [("shift", jnum 0)]), ("args", jlist [jnum 0, jnum 1]),
          ("out", jlist [jnum 0, jnum 1])]])
  refuses (noctxargs.runset (noctxargs.set "g") (some FIBSHIFTED))
    "more than one of in, args, ctx"
  let within ← extrunner (extv1 ["ctxargs"] [
    jmap [("in", jnum 1), ("ctx", jmap [("shift", jnum 0)]), ("out", jlist [jnum 0])]])
  refuses (within.runset (within.set "g") (some FIBSHIFTED)) "entry has in beside args or ctx"

def testExtLegacy : Except String Unit := do
  let pack ← extrunner (jmap [("fib", jmap [("g", jmap [("set", jlist [
    jmap [("in", jnum 6), ("out", jnum 8), ("fn", jstr "nope"),
          ("wait", jmap [("cause", jstr "c")])]])])])])
  pack.runset (pack.set "g") (some FIB)

-- `runset` takes `Option Subject`, so `none` is "no subject".
def testExtFnNoDefault : Except String Unit := do
  let fibx := Omni.provider (subject := some (fun name => if name == "fibx" then some FIB else none))
  let named := jmap [("fn", jstr "fibx"), ("in", jnum 6), ("out", jnum 8)]
  let unnamed := jmap [("in", jnum 6), ("out", jnum 8)]

  let pack ← makeRunnerSpec (extv1 ["fn"] [named]) fibx "fib"
  pack.runset (pack.set "g") none

  let mixed ← makeRunnerSpec (extv1 ["fn"] [named, unnamed]) fibx "fib"
  refuses (mixed.runset (mixed.set "g") none) "^omni: no test subject for: fib$"

  let legacy ← makeRunnerSpec (extv1 [] [unnamed]) fibx "fib"
  refuses (legacy.runset (legacy.set "g") none) "^omni: no test subject for: fib$"

def testExtWaitOwnId : Except String Unit := do
  let pack ← extrunner (extv1 [] [
    jmap [("id", jstr "constructor"), ("in", jnum 6), ("out", jnum 8)],
    jmap [("id", jstr "toString"), ("in", jnum 7), ("out", jnum 13)]])
  pack.runset (pack.set "g") (some FIB)
  pack.runsetflags (pack.set "g") { wait := some (jmap []) } (some FIB)

def testExtAll : Except String Unit := do
  let pack ← extrunner (extv1 [] [
    jmap [("in", jnum 5), ("out", jnum 6)],
    jmap [("in", jnum 6), ("out", jnum 8)],
    jmap [("in", jnum 7), ("out", jnum 14)]])
  refuses (pack.runsetflags (pack.set "g") { all := true } (some FIB))
    ("^omni: fib: 2 of 3 entries failed\\n(.|\\n)*fib\\[0\\]: result mismatch" ++
      "(.|\\n)*fib\\[2\\]: result mismatch")
  refuses (pack.runset (pack.set "g") (some FIB)) "^omni: fib\\[0\\]: result mismatch"

/- ---- the pattern subset: spec/ext.json, section pattern ---- -/

def MATCHVAL : Subject := fun args =>
  match args with
  | [want, value] => pure (some (jbool (matchval want value)))
  | _ => throw "omni: matchval takes a want and a value"

def CHECKPATTERN : Subject := fun args =>
  match args with
  | [some (.str source)] => pure (some (jstr ((checkpattern source).getD "")))
  | _ => throw "omni: checkpattern takes one text"

def patternprovider (matching checking : Subject) : Provider :=
  Omni.provider (subject := some (fun name =>
    match name with
    | "matchval" => some matching
    | "checkpattern" => some checking
    | _ => none))

/-- How many entries of a spec name one of the two subjects. -/
partial def patternentries (val : Json) : Nat :=
  let own := match jget (some val) "fn" with
    | some (.str "matchval") | some (.str "checkpattern") => 1
    | _ => 0
  match val with
  | .arr entries => entries.foldl (fun sum entry => sum + patternentries entry) 0
  | .obj kvs => kvs.toArray.foldl (fun sum kv => sum + patternentries kv.2) own
  | _ => 0

/-- Every group of the section passes, and no entry is skipped. A subject is
pure and keeps no count of its calls, so each group runs again on subjects that
fail when they are called, and the failures are counted. -/
def testPattern (spec : Json) : Except String Unit := do
  let pack ← makeRunnerSpec spec (patternprovider MATCHVAL CHECKPATTERN) "pattern"
  let called : Subject := fun _ => throw "called"
  let counting ← makeRunnerSpec spec (patternprovider called called) "pattern"
  let mut calls := 0
  for (group, _) in (asmap (some pack.spec)).getD [] do
    pack.runset (pack.set group) none
    if let .error message := counting.runsetflags (counting.set group) { all := true } none then
      calls := calls + (message.splitOn "unexpected error\n  actual:   called\n").length - 1
  let entries := patternentries spec
  unless 0 < entries && calls == entries do
    throw s!"omni: {calls} of {entries} pattern entries ran"

def outside (what : String) (index : Nat) (source : String) : String :=
  s!"pattern outside the subset: {what} at {index}: /{source}/"

def lazyquant : String := "a lazy quantifier (the greedy one matches the same texts)"
def nocount : String := "a { that opens no count (write \\{)"

def holds (good : Bool) (what : String) : Except String Unit :=
  unless good do throw s!"omni: {what}"

def fails (result : Except String Unit) (want : String) : Except String Unit :=
  match result with
  | .ok () => throw s!"omni: expected the failure: {want}"
  | .error message => holds (message == want) s!"expected the failure: {want}\ngot: {message}"

def testOutsideFailsEntry : Except String Unit := do
  let pack ← extrunner (extv1 [] [
    jmap [("in", jnum (-3)), ("err", jstr "/index+?/")],
    jmap [("in", jnum 5), ("out", jnum 5), ("match", jmap [("out", jstr "/5{,2}/")])],
    jmap [("in", jnum 6), ("out", jnum 8)]])
  let first := "omni: fib[0]: " ++ outside lazyquant 6 "index+?" ++
    "\n  entry:    {\"err\":\"/index+?/\",\"in\":-3,\"out\":\"__NULL__\"}"
  let second := "omni: fib[1]: " ++ outside nocount 1 "5{,2}" ++
    "\n  entry:    {\"in\":5,\"match\":{\"out\":\"/5{,2}/\"},\"out\":5}"
  fails (pack.runsetflags (pack.set "g") { all := true } (some FIB))
    s!"omni: fib: 2 of 3 entries failed\n{first}\n{second}"
  fails (pack.runset (pack.set "g") (some FIB)) first

def finds (want text : String) : Bool := matchval (some (jstr want)) (some (jstr text))

def testOutsideAnswersNo : Except String Unit := do
  holds (!finds "/a+?/" "aa") "/a+?/ was found in aa"
  holds (!finds "/a{,3}/" "a{,3}") "/a{,3}/ was found in a{,3}"
  holds (finds "/a+/" "aa") "/a+/ was not found in aa"
  holds (regexFind "a+" "caab") "a+ was not found in caab"
  holds (!regexFind "a+" "cb") "a+ was found in cb"
  holds (!regexFind "a+?" "caab") "a+? was found in caab"
  holds (!regexFind "" "") "an empty source was found"

def testFormBeforeGate : Except String Unit := do
  let between (gap : String) : String × String := (s!"/a{gap}+?/", s!"x/A{gap}+?/x")
  for (want, text) in [("/a+?/", "/a+?/"), ("a+?", "xA+?x"), between "\n", between "\r",
      between "\u2028", between "\u2029", ("//", "a//b")] do
    holds (finds want text) s!"{jsonstr (some (jstr want))} was not found in {text}"

def testCheckpattern : Except String Unit := do
  holds (checkpattern "a+" == none) "a+ is in the subset"
  holds (checkpattern "a+?" == some (outside lazyquant 2 "a+?")) "a+? is refused"
  holds (checkpattern "" == some (outside "an empty pattern" 0 "")) "an empty source is refused"

def testGateEdges : Except String Unit := do
  let many (count : Nat) (text : String) : String := String.join (List.replicate count text)
  let nest (opening : String) (depth : Nat) : String := many depth opening ++ "a" ++ many depth ")"
  let long := many 70000 "a"
  for source in ["a{0999}", "a{1000}", "a{0,1000}", "a{1000,}", "((a{10}){10}){10}",
      "(a{0}){1000}", "(a{1000}){0}", "(a?){1000}", "(a{1000})*", nest "(" 50, nest "(?:" 50,
      long ++ "b", "\\xff", "\\uffff", "\\u0000", "[\\x00-\\uffff]", "\\ud7ff\\ue000"] do
    holds (checkpattern source == none) s!"refused: {(checkpattern source).getD ""}"
  let past := "a count past 1000"
  for (source, what, index) in [("a{1001}", past, 1), ("a{01000}", past, 1),
      ("a{1000,1001}", past, 1), ("a{4294967297}", past, 1), ("a{9223372036854775807}", past, 1),
      ("a{9223372036854775808}", past, 1), ("a{18446744073709551615}", past, 1),
      ("a{18446744073709551617}", past, 1), ("a{99999999999999999999}", past, 1),
      ("a{" ++ many 70000 "9" ++ "}", past, 1), ("a{2,1}", "a count out of order", 1),
      ("((a{10}){10}){11}", "counts that multiply past 1000", 0),
      ("(a{2}){501}", "counts that multiply past 1000", 0),
      (nest "(" 51, "groups nested past 50", 50), (long ++ "+?", lazyquant, 70001)] do
    holds (checkpattern source == some (outside what index source))
      s!"expected {what} at {index}, got: {(checkpattern source).getD "nothing"}"

  let thousand := many 1000 "a"
  holds (finds "/^a{1000}$/" thousand) "a thousand of a"
  holds (!finds "/^a{1000}$/" (many 999 "a")) "one short of a thousand"
  holds (!finds "/^a{1000}$/" (many 1001 "a")) "one past a thousand"
  holds (finds "/^((a{10}){10}){10}$/" thousand) "counts that multiply to a thousand"

/-- A matcher that tries again from each failure, or calls itself once a unit,
does not end on a text of this size. -/
def testLongText (size : Nat) : Except String Unit := do
  let text := String.mk ('a' :: (List.replicate size 'x' ++ ['b']))
  for (want, found) in [("/^a.*b$/", true), ("/(a|x)*b/", true), ("/^[^b]*b$/", true),
      ("/^(ax*)+b$/", true), ("/^a(x|y)*b$/", true), ("/\\d/", false), ("/^a[\\s\\S]*b$/", true),
      ("/^a.*c$/", false)] do
    holds (finds want text == found) s!"{want} on the long text"

def testKeyOrder : Except String Unit := do
  let got := jsonstr (some (jmap [("b", jnum 1), ("a", jnum 2), ("\uffee", jnum 3), ("😀", jnum 4),
    ("10", jnum 5), ("9", jnum 6), ("\u00e9", jnum 7), ("e\u0301", jnum 8), ("Z", jnum 9)]))
  let want := "{\"10\":5,\"9\":6,\"Z\":9,\"a\":2,\"b\":1,\"e\u0301\":8,\"\u00e9\":7," ++
    "\"😀\":4,\"\uffee\":3}"
  holds (got == want) s!"expected {want}, got {got}"

def main (argv : List String) : IO UInt32 := do
  let only := argv.head?
  let counts ← IO.mkRef ({} : Counts)
  let run := testcase only counts

  let path ← specfile "fib.json"
  let pack ← makeRunner path (fibprovider 0.0) "fib"
  let codedpack ← makeRunner path fibcodedprovider "fib"

  run "basic" (pack.runset (pack.set "basic") (some FIB))
  run "seq" (pack.runset (pack.set "seq") (some FIBSEQ))
  run "range" (pack.runset (pack.set "range") (some FIBRANGE))
  run "info" (pack.runset (pack.set "info") (some FIBINFO))
  run "nulls" (pack.runsetflags (pack.set "nulls") Flags.nonull (some FIBINFO))
  run "error" (pack.runset (pack.set "error") (some FIB))
  run "errcode" (codedpack.runset (codedpack.set "errcode") (some FIB))
  run "match" (pack.runset (pack.set "match") (some FIB))
  run "matchinfo" (pack.runset (pack.set "matchinfo") (some FIBINFO))
  run "client" (pack.runset (pack.set "client") (some FIB))
  run "context" (pack.runset (pack.set "context") (some FIBCTX))

  run "detects wrong result" (expectfail "wrongout" FIB)
  run "detects missing error" (expectfail "wrongerr" FIB)
  run "detects failed match" (expectfail "wrongmatch" FIB)
  run "a literal __UNDEF__ in the data is not the absent sentinel"
    (expectfail "wrongundef" FIBLITERALUNDEF)
  run "detects absent key" (expectfail "missing" FIBINFO)
  run "a concrete match leaf does not match a missing key" (expectfail "matchabsent" FIBINFO)
  run "__UNDEF__ does not match a present null" (expectfail "undefonnull" FIBINFO)
  run "__NULL__ does not match an absent key" (expectfail "nullonabsent" FIBINFO)
  run "an empty-string match leaf is not a wildcard" (expectfail "emptystr" FIBINFO)
  run "reports entry index and id" checkmessage

  run "rejects an unsupported spec version" testUnsupportedVersion
  run "rejects an unknown required capability" testUnknownCapability
  run "rejects a malformed version block" testMalformedVersion
  run "rejects a null OMNI block, but accepts an absent one" testNullOmniBlock
  run "strict: an unknown entry field fails instead of passing vacuously" testStrictUnknownField
  run "strict: more than one of in, args, ctx fails" testStrictMultipleArgSources
  run "strict: err together with out fails" testStrictErrWithOut
  run "strict: a null id fails even under null-normalisation" testStrictNullId
  run "strict: an empty set fails unless marked empty" testStrictEmptySet
  run "a legacy spec (no OMNI block) stays lenient" testLegacyLenient
  run "deepequal is structural: numbers by value (Lean JSON has no NaN)"
    testDeepEqualNumbers
  run "numstr: a number's text is JavaScript's" testNumStr

  let unicodespec ←
    try Except.ok <$> loadspec "test/unicode.json" catch err => pure (.error (toString err))
  run "parse: an escaped surrogate pair is the literal character" (testUnicodePair unicodespec)
  run "parse: a lone surrogate escape is refused" testUnicodeLone

  -- Read at run time, from a file, so that the time taken is this run's.
  let start ← IO.monoMsNow
  let exponentspec ←
    try Except.ok <$> loadspec "test/exponent.json" catch err => pure (.error (toString err))
  let took := (← IO.monoMsNow) - start
  run "parse: an exponent far out is zero, or past the range" (testFarExponent exponentspec)
  run "parse: an exponent far out is read at once"
    (if took < 5000 then pure () else throw s!"omni: test/exponent.json took {took} ms to read")

  let nearestspec ←
    try Except.ok <$> loadspec "test/nearest.json" catch err => pure (.error (toString err))
  run "parse: a decimal is read as the double nearest to it" (testNearestDouble nearestspec)

  run "a subject may hand back a number with an exponent far out" testSubjectNumber

  let extpack ← makeRunner (← specfile "ext.json") (fibprovider 0.0) "fib"

  run "ext capabilities" testExtCapabilities
  run "ext ctxargs" (extpack.runset (extpack.set "ctxargs") (some FIBSHIFTED))
  run "ext fn" (extpack.runset (extpack.set "fn") (some FIB))
  run "ext wait" (extpack.runset (extpack.set "wait") (some FIB))

  run "ext runner: a waiting entry that passes fails the set" testExtStaleWait
  run "ext runner: the wait flag holds an entry by id" testExtWaitFlagHolds
  run "ext runner: the wait flag fails when its entry passes" testExtWaitFlagStale
  run "ext runner: the wait flag must name an entry" testExtWaitFlagNamesEntry
  run "ext runner: a wait needs a cause" testExtWaitCause
  run "ext runner: wait and fn are unknown fields unless required" testExtUnrequiredFields
  run "ext runner: an unknown fn is a spec error" testExtUnknownFn
  run "ext runner: ctx with args needs ctxargs, and never takes in" testExtCtxArgs
  run "ext runner: a legacy spec ignores fn and wait" testExtLegacy
  run "ext runner: fn needs no default subject, but an entry without fn does" testExtFnNoDefault
  run "ext runner: a wait is found by an id the entry owns, never an inherited one"
    testExtWaitOwnId
  run "ext runner: all reports every failure at once" testExtAll

  run "pattern" (testPattern (← loadspec (← specfile "ext.json")))
  run "a want outside the subset fails its entry, with the gate's sentence" testOutsideFailsEntry
  run "matchval and regexFind answer no for a pattern outside the subset" testOutsideAnswersNo
  run "equality and the form of a want come before the gate" testFormBeforeGate
  run "checkpattern answers with nothing or one sentence" testCheckpattern
  run "the gate holds at the edges of a count, a depth and a length" testGateEdges
  run "jsonstr: the keys of a map built in code go by UTF-16 unit" testKeyOrder

  -- The size comes out of a reference, so that the work is done between the two
  -- readings of the clock.
  let size ← IO.mkRef 1000000
  let longstart ← IO.monoMsNow
  run "a text of a million units is matched in one pass" (testLongText (← size.get))
  let longtook := (← IO.monoMsNow) - longstart
  run "a text of a million units is matched inside a minute"
    (if longtook < 60000 then pure () else throw s!"omni: the long text took {longtook} ms")

  let final ← counts.get
  IO.println s!"\n{final.pass} passed, {final.fail} failed"

  pure (if final.fail == 0 then 0 else 1)
