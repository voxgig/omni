/-
Omni: the shared multi-language test runner (Lean 4 port).

A test spec is plain JSON. The same spec file drives the same tests in
every language that ships an omni port.

Port of the canonical TypeScript implementation
(typescript/src/Runner.ts). Behaviour must match, case for case.

Lean has no exceptions in pure code, so a subject reports failure as
`Except.error message`, and a failing check is returned the same way.
-/

import Lean.Data.Json

open Lean

namespace Omni

/-- Value is JSON null. -/
def nullmark : String := "__NULL__"
/-- Value is not present. -/
def undefmark : String := "__UNDEF__"
/-- Value exists (not undefined). -/
def existsmark : String := "__EXISTS__"

/-- A JSON value, or absence. `none` is the marker for "no value at all",
as distinct from `some Json.null`.

`Lean.Json` stores objects in a SORTED tree, so key order is not preserved:
a spec whose maps are written out of key order reaches a consumer reordered.
Every map in voxgig/struct's corpus happens to be key-sorted, so nothing
notices today - but a consumer whose own maps are insertion-ordered (most
are) cannot rely on that. omni-swift carried the same defect and its value
model was its own to change (#32); this one is Lean's. -/
abbrev Val := Option Json

def ismap (val : Val) : Bool :=
  match val with
  | some (.obj _) => true
  | _ => false

def islist (val : Val) : Bool :=
  match val with
  | some (.arr _) => true
  | _ => false

def isnode (val : Val) : Bool := ismap val || islist val

def isabsent (val : Val) : Bool := val.isNone

def isnull (val : Val) : Bool :=
  match val with
  | some .null => true
  | _ => false

def isnone (val : Val) : Bool := isabsent val || isnull val

def isnum (val : Val) : Bool :=
  match val with
  | some (.num _) => true
  | _ => false

def isstr (val : Val) : Bool :=
  match val with
  | some (.str _) => true
  | _ => false

/-- The double nearest a JSON number, a tie going to the even one, worked out
in whole numbers. `JsonNumber.toFloat` cuts the quotient short and rounds what
is left, which puts some decimals on the double beside the nearest.

Ten to `e` is at least two to `3e`. Digits that fall 1100 bits short of that
make a zero, and there the power is not raised: a far one takes minutes, or
ends the process. -/
private def tofloat (num : JsonNumber) : Float :=
  let mag := num.mantissa.natAbs
  if mag == 0 || mag.log2 + 1100 < 3 * num.exponent then
    if num.mantissa < 0 then -0.0 else 0.0
  else
    let den := 10 ^ num.exponent
    let scaled (exp : Int) : Nat × Nat := (mag <<< (-exp).toNat, den <<< exp.toNat)
    -- The quotient has 53 bits, or fewer where the double is below the normal range.
    let rough : Int := (mag.log2 : Int) - (den.log2 : Int) - 52
    let (top, bot) := scaled rough
    let exp := max (if top / bot < 2 ^ 52 then rough - 1 else rough) (-1074)
    let (top, bot) := scaled exp
    let quot := top / bot
    let rest := top % bot
    let up := bot < 2 * rest || (bot == 2 * rest && quot % 2 == 1)
    let val := (Float.ofNat (if up then quot + 1 else quot)).scaleB exp
    if num.mantissa < 0 then -val else val

def asnum (val : Val) : Option Float :=
  match val with
  | some (.num n) => some (tofloat n)
  | _ => none

def asstr (val : Val) : Option String :=
  match val with
  | some (.str s) => some s
  | _ => none

def aslist (val : Val) : Option (Array Json) :=
  match val with
  | some (.arr a) => some a
  | _ => none

def asmap (val : Val) : Option (List (String × Json)) :=
  match val with
  | some (.obj kvs) => some (kvs.toArray.map (fun kv => (kv.1, kv.2))).toList
  | _ => none

/-- Read a map entry. Returns `none` (absent) when missing.

`getObjVal?` rather than reaching into the `.obj` payload directly: the
container behind it is Lean's own business and it has already changed once
(`RBNode` through v4.16, `Std.TreeMap.Raw` by v4.32), taking `find`'s
signature with it. A consumer pinned to a newer toolchain than this one -
struct/lean is on v4.32 - could not compile the runner at all. -/
def jget (val : Val) (key : String) : Val :=
  match val with
  | some json => (json.getObjVal? key).toOption
  | _ => none

/-- Is a map key present at all (even with a null value)? -/
def jhas (val : Val) (key : String) : Bool := (jget val key).isSome

/-- A copy of a map with one entry set (no-op for non-maps). -/
def jset (val : Json) (key : String) (entry : Json) : Json :=
  match val with
  | .obj _ => val.setObjVal! key entry
  | other => other

def jnum (val : Int) : Json := Json.num (JsonNumber.fromInt val)
def jstr (val : String) : Json := Json.str val
def jbool (val : Bool) : Json := Json.bool val
def jlist (entries : List Json) : Json := Json.arr entries.toArray
def jmap (entries : List (String × Json)) : Json := Json.mkObj entries

/-- The fewest digits that read back as a finite double above zero, as a whole
number and the power of ten that scales it. Lean prints a Float to six places
and no further, so the digits are worked out here, in whole numbers. -/
private def shortest (mag : Float) : Nat × Int := Id.run do
  let bits : Nat := mag.toBits.toNat
  let frac : Nat := bits % 2 ^ 52
  let bexp : Nat := bits / 2 ^ 52 % 2 ^ 11
  let mant : Nat := if bexp == 0 then frac else frac + 2 ^ 52
  let exp : Int := (if bexp == 0 then 1 else (bexp : Int)) - 1075
  -- Counted in 10^scale, the double is `whole` and the next one up is `gap` on.
  let gap : Nat := if exp < 0 then 5 ^ exp.natAbs else 2 ^ exp.natAbs
  let scale : Int := if exp < 0 then exp else 0
  let whole := mant * gap
  -- A text reads back as the double from half way to each neighbour, and from
  -- the half-way mark itself where the double's last bit is even. The
  -- neighbour below a power of two is half as far off. Counted in quarters.
  let low := 4 * whole - (if frac == 0 && 1 < bexp then gap else 2 * gap)
  let high := 4 * whole + 2 * gap
  let reads (text : Nat) : Bool :=
    if mant % 2 == 0 then low <= text && text <= high else low < text && text < high
  let len := (Nat.repr whole).length
  for prec in [1:18] do
    if len <= prec then
      return (whole, scale)
    let step := 10 ^ (len - prec)
    let quot := whole / step
    let rest := whole % step
    let up := step < 2 * rest || (step == 2 * rest && quot % 2 == 1)
    let near := if up then quot + 1 else quot
    if reads (4 * near * step) then
      return (near, scale + (len - prec : Nat))
    -- Below a power of two the nearest text can fall outside while the one a
    -- step the other way reads back.
    let other := if up then quot else quot + 1
    if reads (4 * other * step) then
      return (other, scale + (len - prec : Nat))
  return (whole, scale)

/-- Lay a number out as JavaScript's String(val) does. The digits are a list
of characters: `String.take` and `String.drop` answer a `String.Slice` from
v4.32 on, and a consumer on that toolchain builds this file too. -/
private def jsnum (val : Float) : String :=
  let (num, scale) := shortest val.abs
  let text := (Nat.repr num).toList
  let digits := (text.reverse.dropWhile (· == '0')).reverse
  let count : Int := digits.length
  let point : Int := text.length + scale
  let zeros (many : Int) : List Char := List.replicate many.toNat '0'
  let laid :=
    if count <= point && point <= 21 then
      digits ++ zeros (point - count)
    else if 0 < point && point <= 21 then
      digits.take point.toNat ++ '.' :: digits.drop point.toNat
    else if -6 < point && point <= 0 then
      '0' :: '.' :: (zeros (-point) ++ digits)
    else
      digits.take 1 ++ (if 1 < count then '.' :: digits.drop 1 else []) ++
        (if point < 1 then "e-" else "e+").toList ++ (toString (point - 1).natAbs).toList
  (if val < 0 then "-" else "") ++ String.mk laid

/-- Render a number the same way in every port: 5.0 prints as 5. -/
def numstr (val : Float) : String :=
  if val.isNaN || val.isInf then "null"
  else if val == 0 then "0"
  else jsnum val

/-- Render a string as a JSON string literal. -/
def quote (val : String) : String :=
  let escape (ch : Char) : String :=
    if ch == '"' then "\\\""
    else if ch == '\\' then "\\\\"
    else if ch == '\n' then "\\n"
    else if ch == '\r' then "\\r"
    else if ch == '\t' then "\\t"
    else if ch.toNat < 0x10 then "\\u000" ++ (Nat.toDigits 16 ch.toNat).asString
    else if ch.toNat < 0x20 then "\\u00" ++ (Nat.toDigits 16 ch.toNat).asString
    else ch.toString
  "\"" ++ (val.toList.map escape |> String.join) ++ "\""

/-- The UTF-16 units of a text: a character past the BMP is two of them. -/
private def units (text : String) : Array Nat :=
  text.foldl
    (fun out ch =>
      let past := ch.toNat - 0x10000
      if ch.toNat < 0x10000 then out.push ch.toNat
      else (out.push (0xD800 + past / 0x400)).push (0xDC00 + past % 0x400))
    #[]

/-- Compact JSON text with map keys sorted, identical in every port. -/
partial def jsonstr (val : Val) : String :=
  match val with
  | none => "undefined"
  | some .null => "null"
  | some (.bool flag) => if flag then "true" else "false"
  | some (.num n) => numstr (tofloat n)
  | some (.str text) => quote text
  | some (.arr entries) =>
    "[" ++ String.intercalate "," (entries.toList.map (fun e => jsonstr (some e))) ++ "]"
  | some (.obj kvs) =>
    -- By UTF-16 unit, as JavaScript sorts. Lean's object is ordered by code point.
    let before (one two : String × Json) : Bool := (units one.1).toList < (units two.1).toList
    let sorted := (kvs.toArray.map (fun kv => (kv.1, kv.2))).qsort before
    let pairs := sorted.toList.map (fun (key, entry) => quote key ++ ":" ++ jsonstr (some entry))
    "{" ++ String.intercalate "," pairs ++ "}"

/-- Strings verbatim, everything else as compact JSON. -/
def stringify (val : Val) : String :=
  match asstr val with
  | some text => text
  | none => jsonstr val

/-- Render a path as a dotted string. -/
def pathify (path : List String) : String := String.intercalate "." path

/-- Deep copy a JSON value (Lean values are immutable). -/
def clone (val : Val) : Val := val

/-- Deep structural equality: numbers by value, bools never numbers. -/
partial def deepequal (a b : Val) : Bool :=
  match a, b with
  | none, none => true
  | some x, some y =>
    match x, y with
    | .null, .null => true
    | .bool p, .bool q => p == q
    | .num p, .num q => tofloat p == tofloat q
    | .str p, .str q => p == q
    | .arr p, .arr q =>
      p.size == q.size &&
        (List.range p.size).all (fun index => deepequal (some p[index]!) (some q[index]!))
    | .obj p, .obj q =>
      let pl := p.toArray.toList
      let ql := q.toArray.toList
      pl.length == ql.length &&
        pl.all (fun kv =>
          match (Json.obj q).getObjVal? kv.1 with
          | .ok other => deepequal (some kv.2) (some other)
          | .error _ => false)
    | _, _ => false
  | _, _ => false

/-- Read a value by path. Returns `none` (absent) when a step is missing. -/
def getpath (val : Val) (path : List String) : Val :=
  path.foldl
    (fun current part =>
      match current with
      | some (.arr entries) =>
        match part.toNat? with
        | some index => if index < entries.size then some entries[index]! else none
        | none => none
      | some (.obj _) => jget current part
      | _ => none)
    val

/-- Depth-first walk: children first, then the containing node. -/
partial def walk (val : Json) (apply : Json → List String → Json)
    (path : List String := []) : Json :=
  let next :=
    match val with
    | .arr entries =>
      Json.arr (entries.mapIdx (fun index entry => walk entry apply (path ++ [toString index])))
    | .obj kvs =>
      Json.mkObj (kvs.toArray.toList.map (fun kv => (kv.1, walk kv.2 apply (path ++ [kv.1]))))
    | other => other
  apply next path

/-- Nulls (and absent values) become NULLMARK. Always a fresh copy. -/
partial def fixjson (val : Val) (donull : Bool) : Val :=
  if isnone val then
    -- Canonical returns the value UNCHANGED when donull is false
    -- (typescript/src/Runner.ts): absent stays absent and null stays null.
    -- Answering `Json.null` for both collapsed two states the corpus
    -- distinguishes - and the old return type, `Json`, could not say
    -- "absent" at all. Same defect the other ports carried (#17, #23, #25,
    -- #26, #27, #28, #32).
    (if donull then some (jstr nullmark) else val)
  else
    match val with
    | some (.arr entries) =>
      some (Json.arr (entries.map (fun entry => (fixjson (some entry) donull).getD Json.null)))
    | some (.obj kvs) =>
      some (Json.mkObj (kvs.toArray.toList.map
        (fun kv => (kv.1, (fixjson (some kv.2) donull).getD Json.null))))
    | some other => some other
    | none => none

/-- The JSON form of an error: always at least {name,message}. -/
def errify (message : String) : Json :=
  jmap [("name", jstr "Error"), ("message", jstr message)]

/- ---- the pattern subset ---------------------------------------------

A `/pattern/` want is held to one subset of regular expressions: a gate says
whether a source is inside it, and a step engine finds a source in a text.
Both read UTF-16 units, as a RegExp with no flag does. `DOCS.md` gives the
grammar. -/

private def maxcount : Nat := 1000
private def maxdepth : Nat := 50

private def ishigh (unit : Nat) : Bool := 0xD800 <= unit && unit <= 0xDBFF
private def ishalf (unit : Nat) : Bool := 0xD800 <= unit && unit <= 0xDFFF

/-- A set of units: ranges, with both ends of each in it. -/
private abbrev Ranges := List (Nat × Nat)

private def digitset : Ranges := [(0x30, 0x39)]
private def wordset : Ranges := [(0x30, 0x39), (0x41, 0x5A), (0x5F, 0x5F), (0x61, 0x7A)]
private def spaceset : Ranges :=
  [(0x09, 0x0D), (0x20, 0x20), (0xA0, 0xA0), (0x1680, 0x1680), (0x2000, 0x200A),
   (0x2028, 0x2029), (0x202F, 0x202F), (0x205F, 0x205F), (0x3000, 0x3000), (0xFEFF, 0xFEFF)]
private def lineends : Ranges := [(0x0A, 0x0A), (0x0D, 0x0D), (0x2028, 0x2029)]

private def inranges (ranges : Ranges) (unit : Nat) : Bool :=
  ranges.any (fun (low, high) => low <= unit && unit <= high)

private def complement (ranges : Ranges) : Ranges :=
  let rec gaps (start : Nat) : Ranges → Ranges
    | [] => if start <= 0xFFFF then [(start, 0xFFFF)] else []
    | (low, high) :: rest =>
      (if start < low then [(start, low - 1)] else []) ++ gaps (high + 1) rest
  gaps 0 ranges

/-- The set a set escape names by its letter, and whether the escape takes
what is outside it. -/
private def setof (letter : Char) : Ranges × Bool :=
  (match letter.toLower with
    | 'd' => digitset
    | 'w' => wordset
    | _ => spaceset,
   letter.isUpper)

/-- What a backslash may stand before to mean the character itself. -/
private def syntaxchars : List Char := "^$\\.*+?()[]{}|/".toList

private inductive Pat where
  | char (unit : Nat)
  | cls (ranges : Ranges) (negated : Bool)
  | start
  | stop
  | boundary (negated : Bool)
  | group (inner : Pat)
  | seq (nodes : List Pat)
  | alt (branches : List Pat)
  | count (inner : Pat) (least : Nat) (most : Option Nat)
  deriving Inhabited

/-- What is outside the subset, and the index of the unit it is at. -/
private abbrev Refused := String × Nat

private def refuse {α : Type} (what : String) (index : Nat) : Except Refused α :=
  .error (what, index)

private def is (src : Array Nat) (pos : Nat) (ch : Char) : Bool := src[pos]? == some ch.toNat

/-- The character at `pos` as a sentence names it: both halves of one past
the BMP. -/
private def named (src : Array Nat) (pos : Nat) : String :=
  let unit := src.getD pos 0
  let point :=
    if ishigh unit then 0x10000 + (unit - 0xD800) * 0x400 + (src.getD (pos + 1) 0xDC00 - 0xDC00)
    else unit
  String.singleton (Char.ofNat point)

private def hexdigit (ch : Char) : Option Nat :=
  if '0' ≤ ch && ch ≤ '9' then some (ch.toNat - '0'.toNat)
  else if 'a' ≤ ch && ch ≤ 'f' then some (ch.toNat - 'a'.toNat + 10)
  else if 'A' ≤ ch && ch ≤ 'F' then some (ch.toNat - 'A'.toNat + 10)
  else none

/-- The value of `many` hex digits from `start`, if they are all there. -/
private def hexval (src : Array Nat) (start many : Nat) : Option Nat :=
  (List.range many).foldlM
    (fun value step => do pure (value * 16 + (← hexdigit (Char.ofNat (← src[start + step]?)))))
    0

/-- An escape, read from just past its backslash: the unit of the character it
writes and the index after it, or no unit where it names a set or an assertion,
and the index of its letter. -/
private def escaped (src : Array Nat) (inclass : Bool) (pos : Nat)
    : Except Refused (Option Nat × Nat) :=
  let opened := pos - 1
  match src[pos]?.map Char.ofNat with
  | none => refuse "a backslash at the end" opened
  | some 't' => pure (some 0x09, pos + 1)
  | some 'n' => pure (some 0x0A, pos + 1)
  | some 'v' => pure (some 0x0B, pos + 1)
  | some 'f' => pure (some 0x0C, pos + 1)
  | some 'r' => pure (some 0x0D, pos + 1)
  | some 'x' =>
    match hexval src (pos + 1) 2 with
    | some value => pure (some value, pos + 3)
    | none => refuse "\\x without two hex digits" opened
  | some 'u' =>
    match hexval src (pos + 1) 4 with
    | some value =>
      if ishalf value then refuse "half of a character past the BMP" opened
      else pure (some value, pos + 5)
    | none => refuse "\\u without four hex digits" opened
  | some ch =>
    if syntaxchars.contains ch || (inclass && ch == '-') then pure (some ch.toNat, pos + 1)
    else if ['d', 'D', 'w', 'W', 's', 'S'].contains ch then pure (none, pos)
    else if inclass && ch == 'b' then pure (some 0x08, pos + 1)
    else if !inclass && (ch == 'b' || ch == 'B') then pure (none, pos)
    else refuse ("the escape \\" ++ named src pos) opened

private def unended {α : Type} (opened : Nat) : Except Refused α :=
  refuse "a class that does not end" opened

/-- One member of the class that opened at `opened`: its unit, or the ranges of
a set, and the index after it. -/
private def classmember (src : Array Nat) (opened pos : Nat)
    : Except Refused (Option Nat × Ranges × Nat) := do
  let some unit := src[pos]? | unended opened
  if is src pos '[' then
    refuse "a [ in a class (write \\[)" pos
  if ishigh unit then
    refuse "a character past the BMP in a class" pos
  if !is src pos '\\' then
    return (some unit, [], pos + 1)
  match ← escaped src true (pos + 1) with
  | (some value, next) => return (some value, [], next)
  | (none, letter) =>
    let (set, outside) := setof (Char.ofNat (src.getD letter 0))
    return (none, if outside then complement set else set, letter + 1)

/-- A class, whose `[` is at `opened`. -/
private def parseclass (src : Array Nat) (opened : Nat) : Except Refused (Pat × Nat) := do
  let negated := is src (opened + 1) '^'
  let first := if negated then opened + 2 else opened + 1
  if is src first ']' then
    refuse "a class with no member, or with ] as its first" opened
  -- A hyphen with no class end after it, which would make a range.
  let joins (pos : Nat) : Bool := is src pos '-' && !is src (pos + 1) ']'
  let mut pos := first
  let mut ranges : Ranges := []
  while !is src pos ']' do
    if pos != first && joins pos then
      refuse "a hyphen in a class that is neither first, last nor between two characters" pos
    if is src pos '-' then
      ranges := (0x2D, 0x2D) :: ranges
      pos := pos + 1
    else
      let (unit, set, next) ← classmember src opened pos
      if !joins next then
        ranges := unit.elim set (fun unit => [(unit, unit)]) ++ ranges
        pos := next
      else
        let some low := unit | refuse "a range from a class escape" pos
        if next + 1 == src.size then
          unended opened
        if is src (next + 1) '-' then
          refuse "a range to an unescaped hyphen" (next + 1)
        let (unit, _, after) ← classmember src opened (next + 1)
        let some high := unit | refuse "a range to a class escape" (next + 1)
        if high < low then
          refuse "a range out of order" pos
        -- The next character starts a new member, so a hyphen there would be a third end.
        if joins after then
          refuse "a hyphen after a range" after
        ranges := (low, high) :: ranges
        pos := after
  return (.cls ranges negated, pos + 1)

/-- A count, whose `{` is at `opened`: {m}, {m,} or {m,n}, digits only. -/
private def parsecount (src : Array Nat) (opened : Nat)
    : Except Refused ((Nat × Option Nat) × Nat) := do
  let past := s!"a count past {maxcount}"
  let nocount := "a { that opens no count (write \\{)"
  -- A fifth digit is refused before the digits are read as a number.
  let number (start : Nat) : Except Refused (Nat × Nat) := do
    let mut pos := start
    let mut value := 0
    while inranges digitset (src.getD pos 0) do
      if 4 <= pos - start then
        refuse past opened
      value := value * 10 + (src.getD pos 0 - 0x30)
      pos := pos + 1
    if pos == start then
      refuse nocount opened
    return (value, pos)

  let (least, next) ← number (opened + 1)
  let (most, last) ←
    if !is src next ',' then pure (some least, next)
    else if is src (next + 1) '}' then pure (none, next + 1)
    else do
      let (most, last) ← number (next + 1)
      pure (some most, last)
  if !is src last '}' then
    refuse nocount opened
  if most.getD least < least then
    refuse "a count out of order" opened
  if maxcount < most.getD least then
    refuse past opened
  return ((least, most), last + 1)

mutual

/-- `depth` is how many groups are open. -/
private partial def parsealt (src : Array Nat) (depth start : Nat)
    : Except Refused (Pat × Nat) := do
  let (first, next) ← parseseq src depth start
  let mut branches := [first]
  let mut pos := next
  while is src pos '|' do
    let (branch, next) ← parseseq src depth (pos + 1)
    branches := branch :: branches
    pos := next
  return (if branches.length == 1 then first else .alt branches.reverse, pos)

private partial def parseseq (src : Array Nat) (depth start : Nat)
    : Except Refused (Pat × Nat) := do
  let mut nodes := []
  let mut pos := start
  while pos < src.size && !is src pos '|' && !is src pos ')' do
    let (node, next) ← parseterm src depth pos
    nodes := node :: nodes
    pos := next
  return (.seq nodes.reverse, pos)

private partial def parseterm (src : Array Nat) (depth start : Nat)
    : Except Refused (Pat × Nat) := do
  let (atom, pos) ← parseatom src depth start
  let ((least, most), next) ←
    if is src pos '*' then pure ((0, none), pos + 1)
    else if is src pos '+' then pure ((1, none), pos + 1)
    else if is src pos '?' then pure ((0, some 1), pos + 1)
    else if is src pos '{' then parsecount src pos
    else return (atom, pos)
  if atom matches .start | .stop | .boundary _ then
    refuse "a quantifier on an assertion" pos
  if is src next '?' then
    refuse "a lazy quantifier (the greedy one matches the same texts)" next
  if is src next '*' || is src next '+' || is src next '{' then
    refuse "a quantifier on a quantifier" next
  return (.count atom least most, next)

private partial def parseatom (src : Array Nat) (depth pos : Nat)
    : Except Refused (Pat × Nat) := do
  let unit := src.getD pos 0
  match Char.ofNat unit with
  | '(' =>
    let marked := is src (pos + 1) '?'
    if marked && !is src (pos + 2) ':' then
      refuse "a group that opens with (? and is not (?:" pos
    if maxdepth <= depth then
      refuse s!"groups nested past {maxdepth}" pos
    let (inner, next) ← parsealt src (depth + 1) (if marked then pos + 3 else pos + 1)
    if !is src next ')' then
      refuse "a group that does not close" pos
    return (.group inner, next + 1)
  | '[' => parseclass src pos
  | '.' => return (.cls lineends true, pos + 1)
  | '^' => return (.start, pos + 1)
  | '$' => return (.stop, pos + 1)
  | '\\' =>
    match ← escaped src false (pos + 1) with
    | (some value, next) => return (.char value, next)
    | (none, letter) =>
      if is src letter 'b' || is src letter 'B' then
        return (.boundary (is src letter 'B'), letter + 1)
      let (set, outside) := setof (Char.ofNat (src.getD letter 0))
      return (.cls set outside, letter + 1)
  | '*' | '+' | '?' => refuse "a quantifier with nothing to repeat" pos
  | '{' => refuse "a { with nothing to repeat (write \\{)" pos
  | '}' | ']' =>
    refuse ("a " ++ named src pos ++ " that closes nothing (write it with a backslash)") pos
  | _ =>
    if !ishigh unit then
      return (.char unit, pos + 1)
    -- Its two units, in order. A quantifier here would repeat the second alone.
    if ['*', '+', '?', '{'].any (is src (pos + 2)) then
      refuse "a quantifier on a character past the BMP (group it)" (pos + 2)
    return (.seq [.char unit, .char (src.getD (pos + 1) 0)], pos + 2)

end

/-- Counts multiply through nesting, and the product has a ceiling of its own. -/
private partial def weigh (room : Nat) : Pat → Except Refused Unit
  | .count inner least most => do
    let times := most.getD least
    if room < times then
      refuse s!"counts that multiply past {maxcount}" 0
    weigh (if 0 < times then room / times else room) inner
  | .group inner => weigh room inner
  | .seq nodes | .alt nodes => nodes.forM (weigh room)
  | _ => pure ()

/-- The tree of a source given as units, or what is outside the subset. -/
private def readunits (src : Array Nat) : Except Refused Pat := do
  if src.isEmpty then
    refuse "an empty pattern" 0
  let (root, pos) ← parsealt src 0 0
  if pos < src.size then
    refuse "a ) that closes nothing" pos
  weigh maxcount root
  return root

/-- The tree of a source, or the sentence that says why it is outside the
subset. -/
private def readpattern (source : String) : Except String Pat :=
  (readunits (units source)).mapError fun (what, index) =>
    s!"pattern outside the subset: {what} at {index}: /{source}/"

/-- Nothing when the source is in the pattern subset, otherwise one sentence
that says why not. -/
def checkpattern (source : String) : Option String :=
  match readpattern source with
  | .ok _ => none
  | .error sentence => some sentence

private inductive Step where
  | char (unit : Nat)
  | cls (ranges : Ranges) (negated : Bool)
  | start
  | stop
  | boundary (negated : Bool)
  | split (one other : Nat)
  | jump (target : Nat)
  | found
  deriving Inhabited

/-- The steps of a tree, after those already in `prog`. A count is written out
turn by turn, and a split before the step it jumps past is known. -/
private partial def steps (prog : Array Step) : Pat → Array Step
  | .char unit => prog.push (.char unit)
  | .cls ranges negated => prog.push (.cls ranges negated)
  | .start => prog.push .start
  | .stop => prog.push .stop
  | .boundary negated => prog.push (.boundary negated)
  | .group inner => steps prog inner
  | .seq nodes => nodes.foldl steps prog
  | .alt branches => Id.run do
    let mut prog := prog
    let mut jumps := []
    for branch in branches.dropLast do
      let split := prog.size
      prog := steps (prog.push .found) branch
      jumps := prog.size :: jumps
      prog := prog.push .found
      prog := prog.set! split (.split (split + 1) prog.size)
    prog := steps prog (branches.getLastD (.seq []))
    for jump in jumps do
      prog := prog.set! jump (.jump prog.size)
    return prog
  | .count inner least most => Id.run do
    let mut prog := prog
    for _ in [0:least] do
      prog := steps prog inner
    let mut splits := []
    for _ in [least:most.getD (least + 1)] do
      splits := prog.size :: splits
      prog := steps (prog.push .found) inner
    if most.isNone then
      prog := prog.push (.jump (splits.headD 0))
    for split in splits do
      prog := prog.set! split (.split (split + 1) prog.size)
    return prog

private def isword (text : Array Nat) (pos : Nat) : Bool :=
  text[pos]?.any (inranges wordset)

/-- `live` with the steps on `stack` added at a position, and those they lead to
that take no character: none once the last step is one of them. A step is marked
with the position after the one it was last added at. -/
private partial def addsteps (prog : Array Step) (text : Array Nat) (pos : Nat)
    (stack : List Nat) (mark live : Array Nat) : Option (Array Nat × Array Nat) :=
  match stack with
  | [] => some (mark, live)
  | pc :: rest =>
    if mark[pc]! == pos + 1 then addsteps prog text pos rest mark live
    else
      let mark := mark.set! pc (pos + 1)
      let passing (passes : Bool) : List Nat := if passes then (pc + 1) :: rest else rest
      match prog[pc]! with
      | .found => none
      | .jump target => addsteps prog text pos (target :: rest) mark live
      | .split one other => addsteps prog text pos (one :: other :: rest) mark live
      | .start => addsteps prog text pos (passing (pos == 0)) mark live
      | .stop => addsteps prog text pos (passing (pos == text.size)) mark live
      | .boundary negated =>
        let atedge := (0 < pos && isword text (pos - 1)) != isword text pos
        addsteps prog text pos (passing (atedge != negated)) mark live
      | .char _ | .cls _ _ => addsteps prog text pos rest mark (live.push pc)

private def takes (step : Step) (unit : Nat) : Bool :=
  match step with
  | .char want => unit == want
  | .cls ranges negated => inranges ranges unit != negated
  | _ => false

/-- Is the pattern found anywhere in the text? The units are read once, left to
right, holding the steps that are live. -/
private def finds (root : Pat) (text : Array Nat) : Bool := Id.run do
  let prog := (steps #[] root).push .found
  let mut mark := prog.map (fun _ => 0)
  let mut live := #[]
  for pos in [0:text.size + 1] do
    -- A new thread at every position: the pattern may be found anywhere.
    let some (started, now) := addsteps prog text pos [0] mark live | return true
    mark := started
    live := #[]
    if let some unit := text[pos]? then
      for pc in now do
        if takes prog[pc]! unit then
          let some (moved, next) := addsteps prog text (pos + 1) [pc + 1] mark live | return true
          mark := moved
          live := next
  return false

/-- Is the pattern found anywhere in the text? No for a source outside the
subset. -/
def regexFind (pattern text : String) : Bool :=
  match readpattern pattern with
  | .ok root => finds root (units text)
  | .error _ => false

/-- The source of a want that has the form of a pattern: a slash at each end, a
character or more between them, and no line end among those. -/
private def sourceof (want : String) : Option String :=
  match want.toList with
  | '/' :: rest =>
    let source := rest.dropLast
    if rest.getLast? == some '/' && !source.isEmpty &&
        !source.any (fun ch => inranges lineends ch.toNat) then
      some (String.mk source)
    else none
  | _ => none

/-- Whether the want is found in the value, or the gate's sentence for a pattern
outside the subset. -/
private def matchleaf (check base : Val) : Except String Bool :=
  if deepequal check base then pure true
  else
    let want :=
      match asstr check with
      | some text => if text == undefmark || text == nullmark then none else check
      | none => check
    if isnone want then
      pure (isnone base || asstr base == some nullmark)
    else
      match asstr want with
      -- An empty want is not a wildcard: the empty string is a substring of
      -- everything, so `match:{out:""}` (or `err:""`) would accept any value.
      | some "" => pure (asstr base == some "")
      | some text =>
        let basestr := stringify base
        match sourceof text with
        | some source => do pure (finds (← readpattern source) (units basestr))
        | none => pure ((basestr.toLower.splitOn text.toLower).length > 1)
      | none => pure (deepequal want base)

/-- Match one leaf: for a string, a /pattern/, or a substring that ignores the
case of A to Z. A pattern outside the subset is found in nothing:
`checkpattern` says why. -/
def matchval (check base : Val) : Bool :=
  match matchleaf check base with
  | .ok verdict => verdict
  | .error _ => false

/-- Convert NULLMARK sentinels back into real nulls. -/
def nullmodifier (val : Val) : Val :=
  match asstr val with
  | some text =>
    if text == nullmark then some Json.null
    else some (jstr (String.intercalate "null" (text.splitOn nullmark)))
  | none => val

/- ---- runner --------------------------------------------------------- -/

/-- The newest spec format version this runner understands. A spec with no
`OMNI` block is version 0: the original, lenient format, frozen forever.
Version 1 turns on strict entry validation (see `checkentry`). -/
def SPECVERSION : Nat := 1

/-- Capability strings this runner supports beyond the version baseline. A
spec's `OMNI.requires` list is checked against this: an unknown capability
refuses the spec loudly at load time, instead of a lagging port silently
mis-running it. A spec turns each on only by requiring it. -/
def CAPABILITIES : List String := ["ctxargs", "fn", "wait"]

/-- The complete set of fields an entry may carry. Under version 1 anything
else is an error: an unrecognised key is almost always a typo'd assertion,
and a typo'd assertion is a test that silently stopped testing. -/
private def ENTRYFIELDS : List String :=
  ["in", "args", "ctx", "out", "err", "match", "client", "id", "doc"]

/-- Entry fields a capability adds, permitted only in a spec that requires it. -/
private def CAPFIELDS : List (String × String) := [("fn", "fn"), ("wait", "wait")]

-- A capability that is not a string, or not in CAPABILITIES, is one this
-- runner does not recognise.
private def unsupportedcap (cap : Json) : Bool :=
  match asstr (some cap) with
  | some capstr => !(CAPABILITIES.contains capstr)
  | none => true

/-- The `requires` half of `resolveversion`: a present-but-non-list is
malformed, and any listed capability this runner does not recognise
refuses the whole spec. An absent `requires` is fine - it only narrows,
never widens, what a version already permits. -/
private def checkrequires (requires : Val) (version : Nat) : Except String Nat :=
  if isabsent requires then
    pure version
  else
    match aslist requires with
    | none => throw "omni: malformed OMNI requires list"
    | some caps =>
      match caps.toList.find? unsupportedcap with
      | some badcap =>
        throw s!"omni: spec requires unsupported capability: {stringify (some badcap)}"
      | none => pure version

/-- Read the spec's format version from its optional top-level `OMNI`
block, and refuse a spec this runner cannot faithfully run: a version
newer than `SPECVERSION`, or a required capability not in `CAPABILITIES`.
These are runner refusals, never candidates for an `err` expectation.

Only a genuinely absent `OMNI` key is legacy; a present null (or anything
else that is not a map) is malformed - the presence/definedness
distinction the sentinel system exists to preserve applies to the
runner's own validation too. -/
def resolveversion (alltests : Json) : Except String Nat :=
  -- Not `meta`: that became a reserved token by Lean v4.32, so the binding
  -- fails to parse on a newer toolchain than this file pins.
  let omniblock := jget (some alltests) "OMNI"
  if isabsent omniblock then
    pure 0
  else
    match omniblock with
    | some (.obj _) =>
      match asnum (jget omniblock "version") with
      | some num =>
        if num != num.floor then
          throw "omni: malformed OMNI version block"
        else if num < 0.0 || SPECVERSION.toFloat < num then
          throw s!"omni: unsupported spec version: {numstr num}"
        else
          checkrequires (jget omniblock "requires") num.toUInt64.toNat
      | none => throw "omni: malformed OMNI version block"
    | _ => throw "omni: malformed OMNI version block"

/-- The capabilities a spec requires, which `resolveversion` has already
checked against `CAPABILITIES`. -/
private def resolverequires (alltests : Json) : List String :=
  match aslist (jget (jget (some alltests) "OMNI") "requires") with
  | some caps => caps.toList.filterMap (fun cap => asstr (some cap))
  | none => []

/-- The function under test. Arguments arrive as `Val` - JSON values, or
absence - and failure is reported as `Except.error message`.

`Val`, not `Json`, on both sides. An entry that supplies no `in` means the
subject is called with NO argument, which the corpus distinguishes from one
called with null: struct's `minor/typify` has both `{in: null}` and `{}`
(register 4.12). And a subject that legitimately returns nothing needs to be
able to say so under `{null: false}`. -/
abbrev Subject : Type := List Val → Except String Val

/-- A subject that may REPLACE its arguments, which `match.args` can then
assert on. `minor/setpath` is the case in point: eight of its nine entries
assert that the store was rewritten in place, and `merge/integrity` all six.

Lean is pure, so a consumer's nodes are its own - struct/lean keeps them in a
heap threaded through `SIO` - and nothing it does is visible through this
runner's argument list. Returning the arguments alongside the result is the
only channel there is.

Separate from `Subject` rather than replacing it: a signature change would
break every consumer for a capability most subjects do not need. omni-rust,
-cpp, -ocaml, -elixir, -haskell, -clojure, -scala and -swift carry the same
pair, for the same reason. -/
abbrev SubjectArgs : Type := List Val → Except String (List Val × Val)

/-- Run-time options for a set of test entries. `all` runs every entry, then
fails once listing each failure; `wait` maps an entry id to `{ cause }`,
holding that entry as its own `wait` field would. -/
structure Flags where
  null : Bool := true
  name : Option String := none
  all : Bool := false
  wait : Val := none

def Flags.nonull : Flags := { null := false }

/-- The host of the system under test. Every hook is optional.

A provider is recursive (a client hook yields another provider), so it is
an inductive rather than a structure. -/
inductive Provider : Type where
  | mk (subject : Option (String → Option Subject))
       (client : Option (Json → Provider))
       (contextify : Option (Json → Json))
       -- Build the `match.err` base from the failure, REPLACING `errify`.
       --
       -- Lean reaches this point with a message and nothing else, so a
       -- library whose errors carry a code has no other way to put one in
       -- the base. The hook receives that message and returns the base,
       -- letting a spec assert `match: {err: {code: "x"}}` instead of
       -- pattern-matching prose.
       (errify : Option (String → Json))

def Provider.subject : Provider → Option (String → Option Subject)
  | .mk found _ _ _ => found

def Provider.client : Provider → Option (Json → Provider)
  | .mk _ found _ _ => found

def Provider.contextify : Provider → Option (Json → Json)
  | .mk _ _ found _ => found

def Provider.errify : Provider → Option (String → Json)
  | .mk _ _ _ found => found

/-- Build a provider from the hooks a host supplies. -/
def provider (subject : Option (String → Option Subject) := none)
    (client : Option (Json → Provider) := none)
    (contextify : Option (Json → Json) := none)
    (errify : Option (String → Json) := none) : Provider :=
  .mk subject client contextify errify

/-- A provider with no hooks. -/
def emptyProvider : Provider := provider

instance : Inhabited Provider := ⟨emptyProvider⟩

/-- Find `primary.<name>`, then `<name>`, then the whole spec. -/
def resolvespec (name : String) (alltests : Json) : Json :=
  if name.isEmpty then alltests
  else
    match jget (jget (some alltests) "primary") name with
    | some found => found
    | none =>
      match jget (some alltests) name with
      | some found => found
      | none => alltests

-- The spec-defined part of an entry (drop runner bookkeeping).
private def entrysummary (entry : Json) : Json :=
  match entry with
  | .obj kvs =>
    Json.mkObj ((kvs.toArray.toList.map (fun kv => (kv.1, kv.2))).filter
      (fun kv => kv.1 != "res" && kv.1 != "thrown" && kv.1 != "ctx"))
  | other => other

-- The label of one entry, for failure messages.
private def entryref (label : String) (index : Nat) (entry : Json) : String :=
  let id := jget (some entry) "id"
  let idpart := if isabsent id then "" else s! " ({stringify id})"
  s!"{label}[{index}]{idpart}"

private def failure (label : String) (index : Nat) (entry : Json) (reason : String)
    (expected actual : Option String) : String :=
  let head := s!"omni: {entryref label index entry}: {reason}"
  let head := match expected with
    | some text => head ++ s!"\n  expected: {text}"
    | none => head
  let head := match actual with
    | some text => head ++ s!"\n  actual:   {text}"
    | none => head
  head ++ s!"\n  entry:    {stringify (some (entrysummary entry))}"

/-- The runner's own use of a want: a pattern the gate refuses fails the entry. -/
private def wantfound (label : String) (index : Nat) (entry : Json) (check base : Val)
    : Except String Bool :=
  (matchleaf check base).mapError (fun sentence => failure label index entry sentence none none)

private def iswait (wait : Val) : Bool :=
  match asstr (jget wait "cause") with
  | some cause => cause != ""
  | none => false

-- Strict entry validation, applied when the spec declares version 1 or
-- later. The lenient format converts each of these mistakes into a silent
-- pass or a dead field; here they fail with the entry named.
private def checkentry (label : String) (index : Nat) (entry : Json) (requires : List String)
    : Except String Unit := do
  if !ismap (some entry) then
    throw (failure label index entry "entry is not a map" none none)

  let capfield (key : String) : Bool :=
    CAPFIELDS.any (fun field => field.1 == key && requires.contains field.2)
  let entrykeys := (asmap (some entry)).getD []
  match entrykeys.find? (fun kv => !(ENTRYFIELDS.contains kv.1) && !capfield kv.1) with
  | some badkv => throw (failure label index entry s!"unknown entry field: {badkv.1}" none none)
  | none => pure ()

  let present (key : String) : Bool := jhas (some entry) key
  if requires.contains "ctxargs" then
    if present "in" && (present "args" || present "ctx") then
      throw (failure label index entry "entry has in beside args or ctx" none none)
  else
    let argsources := (["in", "args", "ctx"].filter present).length
    if 1 < argsources then
      throw (failure label index entry "entry has more than one of in, args, ctx" none none)

  let fnval := jget (some entry) "fn"
  if !isabsent fnval && (asstr fnval).getD "" == "" then
    throw (failure label index entry "entry fn is not a name" none none)

  let waitval := jget (some entry) "wait"
  if !isabsent waitval && !iswait waitval then
    throw (failure label index entry "entry wait has no cause" none none)

  -- `err` must be present AND non-null; `out` only needs to be present -
  -- an authored `out: null` still collides with an `err` expectation.
  let errpresent := !isnone (jget (some entry) "err")
  let outpresent := jhas (some entry) "out"
  if errpresent && outpresent then
    throw (failure label index entry "entry has both err and out" none none)

  let idval := jget (some entry) "id"
  if !isabsent idval && (asstr idval).isNone then
    throw (failure label index entry "entry id is not a string" none none)
  else
    pure ()

-- Validate a version-1 group up front, against the AUTHORED entries -
-- null-normalisation would otherwise rewrite an authored null (e.g.
-- `id: null`) into a sentinel string and hide it from validation. A
-- malformed spec is a spec error, not a test result, so it fails before
-- any subject runs.
private def checkset (label : String) (testspec : Json) (normalset : Array Json)
    (requires : List String) : Except String Unit := do
  let origset :=
    match aslist (jget (some testspec) "set") with
    | some entries => entries
    | none => normalset

  let emptyflag := match jget (some testspec) "empty" with
    | some (.bool true) => true
    | _ => false

  if origset.size == 0 && !emptyflag then
    throw s!"omni: empty test set: {label}"

  for index in List.range origset.size do
    checkentry label index origset[index]! requires

-- Check that every leaf of `check` is present, and matches, in `base`.
private partial def matchcheck (label : String) (index : Nat) (entry check base : Json)
    (path : List String) : Except String Unit := do
  let place := if path.isEmpty then "<root>" else pathify path
  match check with
  | .arr entries =>
    for idx in List.range entries.size do
      matchcheck label index entry entries[idx]! base (path ++ [toString idx])
  | .obj kvs =>
    for kv in kvs.toArray.toList do
      matchcheck label index entry kv.2 base (path ++ [kv.1])
  | leaf =>
    let baseval := getpath (some base) path
    let leafval := some leaf
    -- The sentinels are tested BEFORE the identity check below. Otherwise
    -- a subject returning the literal string "__UNDEF__" satisfies an
    -- assertion that the key is absent - two mutually exclusive states
    -- passing one check. A sentinel that accepts its own literal is not a
    -- sentinel. (NULLMARK still accepts NULLMARK: under the default null
    -- flag a real null has already been normalised to it, so the two are
    -- genuinely indistinguishable here - that one needs a raw-value
    -- escape, not an ordering change.)
    -- Explicitly absent: satisfied only by a genuinely missing key, never
    -- by a present null (the distinction the sentinels exist to keep).
    if asstr leafval == some undefmark then
      if isabsent baseval then pure ()
      else throw (failure label index entry s!"expected absent at {place}"
        (some "absent") (some (stringify baseval)))
    -- Explicitly null: satisfied only by a present null.
    else if asstr leafval == some nullmark then
      if isnull baseval || asstr baseval == some nullmark then pure ()
      else throw (failure label index entry s!"expected null at {place}"
        (some "null") (some (stringify baseval)))
    -- Explicitly present: any present value, including null.
    else if asstr leafval == some existsmark then
      if !isabsent baseval then pure ()
      else throw (failure label index entry s!"expected present at {place}"
        (some "present") (some "absent"))
    -- Identical values match. This sits below the sentinel branches on
    -- purpose - see the note above.
    else if deepequal leafval baseval then
      pure ()
    -- A concrete expectation never matches a missing key - a match leaf
    -- against an absent value must fail, not substring-match "undefined".
    else if isabsent baseval then
      throw (failure label index entry s!"match failed at {place}"
        (some (stringify leafval)) (some "absent"))
    else if ← wantfound label index entry leafval baseval then
      pure ()
    else
      throw (failure label index entry s!"match failed at {place}"
        (some (stringify leafval)) (some (stringify baseval)))

private def checkresult (label : String) (index : Nat) (entry : Json) (args : List Val)
    (res : Val) : Except String Unit := do
  let entryerr := jget (some entry) "err"

  if !isnone entryerr then
    throw (failure label index entry "expected error did not occur"
      (some (stringify entryerr)) (some (stringify res)))

  let check := jget (some entry) "match"
  let matched := !isnone check

  if let some checkval := check then
    let base := jmap [
      ("in", (jget (some entry) "in").getD Json.null),
      -- A match block reads arguments as JSON, and an absent one renders as
      -- null there the way canonical's JSON round-trip does.
      ("args", jlist (args.map (fun arg => arg.getD Json.null))),
      ("out", (jget (some entry) "res").getD Json.null),
      ("ctx", (jget (some entry) "ctx").getD Json.null)]
    matchcheck label index entry checkval base []

  let out := jget (some entry) "out"

  if deepequal res out then
    pure ()
  -- NOTE: a match with no explicit out is a complete check on its own.
  else if matched && (isnone out || asstr out == some nullmark) then
    pure ()
  else
    throw (failure label index entry "result mismatch"
      (some (stringify out)) (some (stringify res)))

/-- The error base a `match.err` sees: the provider's own, when it has one. -/
def errbase (message : String) (prov : Provider) : Json :=
  match prov.errify with
  | some hook => hook message
  | none => errify message

private def handleerror (label : String) (index : Nat) (entry : Json) (message : String)
    (prov : Provider) : Except String Unit := do
  let entryerr := jget (some entry) "err"

  if isnone entryerr then
    throw (failure label index entry "unexpected error" none (some message))

  let istrue := match entryerr with
    | some (.bool true) => true
    | _ => false

  let matched ←
    if istrue then pure true else wantfound label index entry entryerr (some (jstr message))

  if matched then
    if let some checkval := jget (some entry) "match" then
      let base := jmap [
        ("in", (jget (some entry) "in").getD Json.null),
        ("out", (jget (some entry) "res").getD Json.null),
        ("ctx", (jget (some entry) "ctx").getD Json.null),
        ("err", errbase message prov)]
      matchcheck label index entry checkval base []
    pure ()
  else
    throw (failure label index entry "error mismatch"
      (some (stringify entryerr)) (some message))

/-- What a runner returns for one named spec section. -/
structure RunPack where
  spec : Json
  subject : Option Subject
  client : Provider
  clients : List (String × Provider)
  name : String
  -- The spec's resolved format version (see `resolveversion`). 0 for a
  -- legacy spec with no `OMNI` block, in which case strict validation
  -- (`checkset`/`checkentry`) never runs.
  specversion : Nat
  -- The capabilities the spec requires (see `resolverequires`).
  requires : List String := []

/-- A named group of the resolved spec. -/
def RunPack.set (pack : RunPack) (setname : String) : Json :=
  (jget (some pack.spec) setname).getD Json.null

/-- The provider and subject one entry runs against. A plain `Subject` runs
lifted, handing its arguments back unchanged. -/
private structure TestPack where
  client : Provider
  subject : Option SubjectArgs

private def liftsubject (subject : Subject) : SubjectArgs :=
  fun args => (subject args).map (fun res => (args, res))

private def resolvesubject (name : String) (prov : Provider) : Option Subject :=
  if name.isEmpty then none
  else match prov.subject with
    | some resolve => resolve name
    | none => none

-- An entry with no `out` expects a null (or absent) result.
private def resolveentry (entry : Json) (flags : Flags) : Json :=
  if flags.null && isnone (jget (some entry) "out") then jset entry "out" (jstr nullmark)
  else entry

private def resolvetestpack (pack : RunPack) (entry : Json) (subject : Option SubjectArgs)
    (fnon : Bool) : Except String TestPack := do
  let mut testpack : TestPack := { client := pack.client, subject := subject }

  if let some clientname := asstr (jget (some entry) "client") then
    match pack.clients.lookup clientname with
    | none => throw s!"omni: unknown client: {clientname}"
    | some client =>
      testpack := { client := client,
                    subject := ((resolvesubject pack.name client).map liftsubject).orElse
                      (fun _ => subject) }

  if fnon then
    if let some fnname := asstr (jget (some entry) "fn") then
      match resolvesubject fnname testpack.client with
      | none => throw s!"omni: unknown fn: {fnname}"
      | some found => testpack := { testpack with subject := some (liftsubject found) }

  pure testpack

-- Build the argument list: `ctx`, `args`, or `in`. Under `ctxargs` an entry
-- with both passes the context first, then each argument.
private def resolveargs (entry : Json) (prov : Provider) (ctxargs : Bool) : List Val × Json :=
  let hasctx := jhas (some entry) "ctx"
  let hasargs := jhas (some entry) "args"

  let listargs : List Val :=
    match aslist (jget (some entry) "args") with
    | some list => list.toList.map some
    | none => [jget (some entry) "args"]

  -- `Val`, so an entry with no `in` reaches the subject as ABSENT rather
  -- than as null - the distinction `minor/typify` asserts (register 4.12).
  let args0 : List Val :=
    if ctxargs && hasctx && hasargs then jget (some entry) "ctx" :: listargs
    else if hasctx then [jget (some entry) "ctx"]
    else if hasargs then listargs
    else [jget (some entry) "in"]

  if (hasctx || hasargs) && !args0.isEmpty && ismap args0.head! then
    let head := args0.head!.getD Json.null
    let contextified := match prov.contextify with
      | some contextify => contextify head
      | none => head
    -- Canonical attaches the resolved client onto ctx/args[0]
    -- (testpack.client) so a context subject can tell it was invoked
    -- through one. Json has no case for a live Provider reference,
    -- and the resolved client is never absent (it defaults to the
    -- root provider), so a boolean marker carries the same
    -- observable meaning the corpus checks for - presence, never
    -- identity.
    let first := jset contextified "client" (jbool true)
    (some first :: args0.tail!, jset entry "ctx" first)
  else (args0, entry)

-- The runner-side waits: entry id to its declaration. Each must name an
-- entry of the set, so a declaration cannot outlive the entry it held.
private def resolvewaits (label : String) (flags : Flags) (origset : Array Json)
    : Except String (List (String × Json)) := do
  if isnone flags.wait then
    return []
  let some waits := asmap flags.wait
    | throw s!"omni: {label}: wait flag is not a map"
  let ids := origset.toList.map (fun entry => asstr (jget (some entry) "id"))
  for (id, wait) in waits do
    if !ids.contains (some id) then
      throw s!"omni: {label}: wait names no entry: {id}"
    if !iswait (some wait) then
      throw s!"omni: {label}: wait for {id} has no cause"
  pure waits

-- An args-subject returns its arguments alongside the result, so
-- `match.args` sees what the subject actually did with them.
private def runentry (label : String) (flags : Flags) (index : Nat) (entry : Json)
    (subject : SubjectArgs) (prov : Provider) (ctxargs : Bool) : Except String Unit :=
  let (args, entry) := resolveargs entry prov ctxargs
  match subject args with
  | .ok (callargs, rawres) =>
    let res := fixjson rawres flags.null
    let done := match res with
      | some value => jset entry "res" value
      | none => entry
    checkresult label index done callargs res
  | .error message => handleerror label index entry message prov

/-- Run one set of test entries with flags, for a subject that may replace
its arguments. See `SubjectArgs`. -/
partial def RunPack.drive (pack : RunPack) (testspec : Json) (flags : Flags)
    (testsubject : Option Subject) (argsubject : Option SubjectArgs)
    : Except String Unit := do
  let label := flags.name.getD (if pack.name.isEmpty then "set" else pack.name)
  let ctxargs := pack.requires.contains "ctxargs"
  let fnon := pack.requires.contains "fn"
  let waiton := pack.requires.contains "wait"

  let usesubject : Option SubjectArgs := match argsubject with
    | some call => some call
    | none => (testsubject.orElse (fun _ => pack.subject)).map liftsubject

  -- Under `fn` each entry may name its own subject, so the check is per entry.
  if usesubject.isNone && !fnon then
    throw s!"omni: no test subject for: {label}"

  let testspecmap := fixjson (some testspec) flags.null

  let testset ← match aslist (jget testspecmap "set") with
    | some entries => pure entries
    | none => throw s!"omni: test spec has no set: {label}"

  -- Validate the AUTHORED group (testspec, not testspecmap) once, before
  -- any subject runs - see checkset for why this must read the
  -- pre-normalisation entries.
  if 1 <= pack.specversion then
    checkset label testspec testset pack.requires

  let origset := (aslist (jget (some testspec) "set")).getD testset
  let waits ← resolvewaits label flags origset

  let runone (index : Nat) (rawentry : Json) : Except String Unit := do
    if !ismap (some rawentry) then
      throw s!"omni: {label}[{index}]: entry is not a map"

    let entry := resolveentry rawentry flags
    let testpack ← resolvetestpack pack entry usesubject fnon
    let some subject := testpack.subject
      | throw s!"omni: no test subject for: {label}"

    let wait : Val :=
      if waiton && jhas (some entry) "wait" then jget (some entry) "wait"
      else match asstr (jget (some entry) "id") with
        | some id => waits.lookup id
        | none => none

    let ran := runentry label flags index entry subject pack.client ctxargs
    match wait, ran with
    | none, _ => ran
    | some _, .error _ => pure ()
    | some held, .ok () =>
      let cause := stringify (jget (some held) "cause")
      throw (failure label index entry s!"stale wait: {cause}" none none)

  let mut failures : Array String := #[]
  for index in List.range testset.size do
    match runone index testset[index]! with
    | .ok () => pure ()
    | .error message =>
      if flags.all then failures := failures.push message
      else throw message

  if 0 < failures.size then
    let listed := String.intercalate "\n" failures.toList
    throw s!"omni: {label}: {failures.size} of {testset.size} entries failed\n{listed}"

/-- Run one set of test entries with flags. Returns the failure message. -/
def RunPack.runsetflags (pack : RunPack) (testspec : Json) (flags : Flags)
    (testsubject : Option Subject) : Except String Unit :=
  pack.drive testspec flags testsubject none

/-- Everything `runsetflags` does, for a subject that may replace its
arguments. See `SubjectArgs`. -/
def RunPack.runsetflagsargs (pack : RunPack) (testspec : Json) (flags : Flags)
    (argsubject : SubjectArgs) : Except String Unit :=
  pack.drive testspec flags none (some argsubject)

/-- Run one set of test entries. Returns the failure message. -/
def RunPack.runset (pack : RunPack) (testspec : Json) (testsubject : Option Subject)
    : Except String Unit :=
  pack.runsetflags testspec {} testsubject

/-- Make a runner for a spec value and a provider. Resolves the spec's
format version first (see `resolveversion`) and refuses to build a runner
at all for a version this port cannot faithfully run - fail fast, before
any group or client is resolved. -/
def makeRunnerSpec (alltests : Json) (provider : Provider) (name : String)
    : Except String RunPack := do
  let specversion ← resolveversion alltests

  let spec := resolvespec name alltests

  -- A spec may define clients that a given test run never references.
  let clients :=
    match asmap (jget (jget (some spec) "DEF") "client"), provider.client with
    | some entries, some clientmaker =>
      entries.map (fun kv =>
        let copts := (jget (jget (some kv.2) "test") "options").getD (jmap [])
        (kv.1, clientmaker copts))
    | _, _ => []

  pure { spec := spec, subject := resolvesubject name provider, client := provider,
         clients := clients, name := name, specversion := specversion,
         requires := resolverequires alltests }

private def hex4 : List Char → Option (Nat × List Char)
  | a :: b :: c :: d :: rest => do
    let digits := [← hexdigit a, ← hexdigit b, ← hexdigit c, ← hexdigit d]
    pure (digits.foldl (fun acc digit => acc * 16 + digit) 0, rest)
  | _ => none

private def loneSurrogate : String := "bad JSON unicode escape (lone surrogate)"

/-- `Json.parse` decodes each `\u` escape alone, so an escaped surrogate pair
becomes two NULs. Rewrite each pair as the character it names, and refuse a
lone surrogate, before the text reaches it. -/
private partial def combineSurrogates (chars : List Char) (out : String) : Except String String :=
  match chars with
  | [] => .ok out
  | '\\' :: 'u' :: rest =>
    match hex4 rest with
    | none => combineSurrogates rest (out ++ "\\u")
    | some (code, more) =>
      if 0xD800 ≤ code && code ≤ 0xDBFF then
        match more with
        | '\\' :: 'u' :: lowtext =>
          match hex4 lowtext with
          | some (low, after) =>
            if 0xDC00 ≤ low && low ≤ 0xDFFF then
              combineSurrogates after
                (out.push (Char.ofNat (0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00))))
            else .error loneSurrogate
          | none => .error "bad JSON unicode escape"
        | _ => .error loneSurrogate
      else if 0xDC00 ≤ code && code ≤ 0xDFFF then .error loneSurrogate
      else combineSurrogates more (out ++ "\\u" ++ String.mk (rest.take 4))
  | '\\' :: ch :: rest => combineSurrogates rest ((out.push '\\').push ch)
  | ch :: rest => combineSurrogates rest (out.push ch)

/-- A number whose exponent is further out than its digits could bring back
is zero, or past the double range, whatever the digits. `Json.parse` raises
ten to the exponent before it looks: that takes seconds at nine digits, and
past 2^32 it stops the process. Such an exponent is handed on as the nearest
one that still reads the same, and the digits before it as they are. -/
private partial def boundExponents (chars : List Char) (instr : Bool) (out : String) : String :=
  match chars with
  | [] => out
  | '\\' :: ch :: rest =>
    if instr then boundExponents rest instr ((out.push '\\').push ch)
    else boundExponents (ch :: rest) instr (out.push '\\')
  | '"' :: rest => boundExponents rest (!instr) (out.push '"')
  | ch :: rest =>
    if instr || !ch.isDigit then boundExponents rest instr (out.push ch)
    else
      let (whole, afterwhole) := (ch :: rest).span Char.isDigit
      let (frac, afterfrac) :=
        match afterwhole with
        | '.' :: more =>
          let (digits, tail) := more.span Char.isDigit
          ('.' :: digits, tail)
        | _ => ([], afterwhole)
      let mantissa := whole ++ frac
      let (mark, aftermark) :=
        match afterfrac with
        | 'e' :: more => (['e'], more)
        | 'E' :: more => (['E'], more)
        | _ => ([], afterfrac)
      let (sign, aftersign) :=
        match aftermark with
        | '-' :: more => (['-'], more)
        | '+' :: more => (['+'], more)
        | _ => ([], aftermark)
      let (power, afterpower) := aftersign.span Char.isDigit
      if mark.isEmpty || power.isEmpty then
        boundExponents afterfrac instr (out ++ String.mk mantissa)
      else
        -- Compared as text: an exponent's digits may run to any length.
        let size := String.mk (power.dropWhile (· == '0'))
        let limit := toString (mantissa.length + 400)
        let far := limit.length < size.length || (limit.length == size.length && limit < size)
        let near := if far then limit.toList else power
        boundExponents afterpower instr (out ++ String.mk (mantissa ++ mark ++ sign ++ near))

/-- Parse JSON text, with escaped surrogate pairs read as JSON.parse reads them. -/
def parse (text : String) : Except String Json :=
  combineSurrogates (boundExponents text.toList false "").toList "" >>= Json.parse

/-- Load a spec: a path to a JSON file. -/
def loadspec (path : String) : IO Json := do
  let text ← IO.FS.readFile path
  match parse text with
  | .ok value => pure value
  | .error message => throw (IO.userError s!"omni: cannot parse spec: {path}: {message}")

/-- Make a runner for a spec file path and a provider. A version refusal
from `makeRunnerSpec` surfaces the same way a spec-load failure already
does: a thrown `IO.userError`, so a caller can guard one `makeRunner` call
regardless of which stage failed. -/
def makeRunner (path : String) (provider : Provider) (name : String) : IO RunPack := do
  let alltests ← loadspec path
  match makeRunnerSpec alltests provider name with
  | .ok pack => pure pack
  | .error message => throw (IO.userError message)

end Omni
