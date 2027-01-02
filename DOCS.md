# omni - the guide

omni runs one JSON test spec against a library in any of twenty-four
languages.
This document defines the spec format, the runner semantics, and the API
each port exposes. For a quick overview see [`README.md`](README.md).

TypeScript is canonical. A change in behaviour starts in
[`typescript/src/Runner.ts`](typescript/src/Runner.ts), is pinned in
[`spec/fib.aon`](spec/fib.aon), and is then carried to every port; a port
that disagrees with the spec is the thing that is wrong.

- [1. Concepts](#1-concepts)
- [2. The spec format](#2-the-spec-format)
- [3. Runner semantics](#3-runner-semantics)
- [4. The provider](#4-the-provider)
- [5. Flags](#5-flags)
- [6. Failure messages](#6-failure-messages)
- [7. The API, per port](#7-the-api-per-port)
- [8. Replacing struct's in-situ runners](#8-replacing-structs-in-situ-runners)
- [9. Per-port variance](#9-per-port-variance)


## 1. Concepts

**Spec.** A JSON file. Contains named sections; each section contains
named groups; each group contains a `set` of entries.

**Entry.** One test case: arguments in, expected result (or error) out.

**Subject.** The function under test. omni calls it with the entry's
arguments and compares what comes back.

**Runner.** The engine. Resolves a section, then runs groups against
subjects. One implementation per language, all behaving identically.

**Provider.** Optional. Supplies the runner with subjects by name, with
the clients a spec declares, and with the wrapping of context arguments.
A spec that names its subjects explicitly needs no provider.

The runner never imports the library under test, and never uses it to
implement itself. Each port carries its own JSON parsing, deep equality,
path lookup and regex, so that omni can test a JSON library, an equality
library, or a regex library without circularity.


## 2. The spec format

A runner reads plain JSON — that is all a port ever needs, and it is why a
port in any language can run the corpus with no toolchain beyond its own.

How that JSON is *written* is a separate question. omni's own corpus is
written in [aontu](https://github.com/aontu-lang/aontu) — see
[`spec/fib.aon`](spec/fib.aon) — and compiled to
[`spec/fib.json`](spec/fib.json) by `make spec`, which is what lets it carry
comments and share definitions. Your specs can be authored however you like;
the runner reads only the JSON.

### 2.1 Shape

```jsonc
{
  "primary": {
    "<section>": {
      "DEF": { "client": { "<name>": { "test": { "options": {} } } } },
      "<group>": {
        "set": [ /* entries */ ]
      }
    }
  }
}
```

Section resolution, for `runner("fib")`:

1. `primary.fib` if present,
2. otherwise `fib` if present,
3. otherwise the whole spec.

The `primary` wrapper exists so one file can hold several independent
suites. `DEF` is metadata, not a group; it is read before any group runs.

A spec may also carry a top-level `OMNI` block, a sibling of `primary`,
declaring its format version — see [2.7](#27-format-versions). `OMNI`,
like `DEF`, is a reserved metadata key, never a section.

A group is any map with a `set` list. Groups may be nested under other
keys - the runner only ever reads the group you hand to `runset`.

Specs are plain JSON. Any authoring format that compiles to JSON works;
`voxgig/struct` writes `.aon` files (JSON with comments and imports) and
compiles them to `test.json`.

### 2.2 Entries

| Field | Type | Meaning |
|---|---|---|
| `in` | any | Single argument. Deep-cloned before the call, so a subject may mutate it. |
| `args` | list | Explicit argument list. Not cloned - a `match` can then assert on in-place mutation. |
| `ctx` | map | Single context argument, passed through `provider.contextify`. |
| `out` | any | Expected result, compared with deep equality. |
| `err` | `true` or string | An error is expected. See [2.4](#24-errors). |
| `match` | any | Partial structure check. See [2.5](#25-match). |
| `client` | string | Resolve the subject from this `DEF.client` entry instead. |
| `id` | string | Identifier, echoed in failure messages. |
| `doc` | bool | Marks an entry as documentation-worthy. Ignored by the runner. |
| `fn` | string | Call the subject the provider names this, not the group's. Needs the `fn` capability. |
| `wait` | map | Hold the entry to an upstream cause: `{ cause: "<issue>" }`. Needs the `wait` capability. See [3](#3-runner-semantics). |

One of `in`, `args` and `ctx` determines the arguments, resolved in the
order `ctx`, `args`, `in`. A version-1 spec ([2.7](#27-format-versions))
rejects an entry carrying more than one of them; a legacy spec silently
uses the highest-precedence field. An entry with none of them calls the
subject with a single absent value. A spec that requires `ctxargs` may
give an entry both `ctx` and `args`: the subject then receives the context
first and each argument after it. `in` never joins them.

Fields outside this table are rejected by a version-1 spec — an
unrecognised key is almost always a mistyped assertion — and silently
ignored by a legacy spec.

An entry with no `out` expects a null (or absent) result - see
[5. Flags](#5-flags).

### 2.3 Sentinels

JSON cannot distinguish "the value null" from "no value", and a spec has
to. Three string sentinels do it:

| Sentinel | Meaning |
|---|---|
| `"__NULL__"` | A real JSON `null`. Every null in a result is normalised to this before comparison. |
| `"__UNDEF__"` | Absent: no value at all. Only meaningful inside `match`. |
| `"__EXISTS__"` | Present, whatever the value. Only meaningful inside `match`. |

So an expected map with a null field is written:

```json
{ "in": 0, "out": { "n": 0, "prev": "__NULL__" } }
```

Run the same group with `{"null": false}` and it is written the natural
way, with a real `null`. Both are in [`spec/fib.json`](spec/fib.json) - as
the `info` and `nulls` groups - precisely so that every port proves it
handles both.

The sentinel strings are **reserved words of the format**: a spec must not
use them as data values, and a subject whose real output can legitimately
contain them must be run with `{"null": false}`, where result nulls stay
null and the collision disappears. Note also that `nullmodifier` - the
helper that converts sentinels back into real nulls inside inputs -
rewrites occurrences *inside* string values too (`"a__NULL__b"` becomes
`"anullb"`), so the reservation applies to substrings as well as whole
values.

### 2.4 Errors

`err` says the subject must fail.

```json
{ "in": -1,  "err": true }
{ "in": -5,  "err": "negative" }
{ "in": -2,  "err": "fib: negative index: -2" }
{ "in": -3,  "err": "/negative index: -3$/" }
```

- `true` - any error passes.
- `"/pattern/"` - the error message must match the pattern, a regular
  expression of the subset in [2.8](#28-patterns).
- any other string - case-insensitive substring of the error message.

A sentinel ([2.3](#23-sentinels)) is no text to look for. `"__NULL__"` and
`"__UNDEF__"` both stand for null here, and no error message is null: an
entry with either as its `err` fails whatever the message says, unless the
message is itself one of the two strings. Write `true` where any error will
do. `"__EXISTS__"` has its meaning inside `match` alone, and is a text here
like any other.

If no error occurs, the entry fails with `expected error did not occur`.
If an error occurs where none was expected, the entry fails with
`unexpected error`.

Error messages are part of a library's contract. Because the match is a
substring by default, a spec can pin the meaningful part of a message
without pinning its full text in every port.

### 2.5 Match

`match` is a partial check: every *leaf* of the match structure must be
present, and must match, in the result base. Keys not mentioned are not
checked.

The base is:

```jsonc
{
  "in":   /* the entry's in */,
  "args": /* the argument list, after the call */,
  "out":  /* the result */,
  "ctx":  /* the context argument, after the call */,
  "err":  /* {name, message}, when the subject failed - or whatever
             `Provider.errify` returns, when the host supplies one */
}
```

```json
{ "in": 6, "match": { "out": { "val": 8, "even": true } } }
{ "in": 6, "match": { "out": { "label": "/^fib\\(6\\)=8$/" } } }
{ "in": 6, "match": { "out": { "nosuchkey": "__UNDEF__" } } }
{ "in": -1, "err": true, "match": { "err": { "message": "negative index" } } }
```

Leaf matching rules, in order:

1. `"__UNDEF__"` against an absent value;
2. `"__NULL__"` against a present null;
3. `"__EXISTS__"` against any present value, including null;
4. deep equality;
5. `"/pattern/"` as a pattern ([2.8](#28-patterns)) over the stringified
   base value;
6. any other string as a case-insensitive substring of the stringified
   base value;
7. otherwise, deep equality of the two values.

The three sentinels are tested **before** deep equality, and that order
is deliberate. Were equality first, a subject returning the literal
string `"__UNDEF__"` as ordinary data would satisfy an assertion that the
key is *absent* - two mutually exclusive states passing one check. A
sentinel that accepts its own literal cannot distinguish what it exists to
distinguish.

The consequence is that a match leaf cannot currently assert a literal
sentinel string in the data: `match: { out: { a: "__UNDEF__" } }` always
means *absent*, never *the four-character-plus string*, in either null
mode. There is no escape for that yet; `__RAW__` is the planned one.
`"__NULL__"` keeps a second, narrower ambiguity for the same reason: under
the default `null` flag a real null has already been rewritten to that
string before the comparison, so a literal `"__NULL__"` and a genuine null
are indistinguishable at the leaf.

The base differs by outcome: on success it carries `in`, `args`, `out`
and `ctx`; when the subject fails it carries `in`, `out`, `ctx` and `err`
- and **not** `args`, so an in-place mutation assertion is only possible
on the success path.

Because `args` is in the success base and is *not* cloned, a match can
assert that a subject mutated its argument in place:

```json
{ "args": [ {"a": 1}, {"b": 2} ], "match": { "args": [ {"a":1,"b":2} ] } }
```

An entry with a `match` and no `out` is fully checked by the match alone.

### 2.6 Clients

`DEF.client` declares named clients. An entry that names one has its
subject resolved from that client instead of the default provider:

```json
"DEF": { "client": { "shift": { "test": { "options": { "shift": 2 } } } } },
"client": { "set": [
  { "in": 5, "out": 5 },
  { "client": "shift", "in": 5, "out": 13 }
] }
```

The runner passes `test.options` to `provider.client(options)` and uses the
returned provider to resolve the subject for that entry. If the provider
has no `client` hook, declared clients are simply not built - a spec may
declare clients that a given run never uses.

### 2.7 Format versions

A spec may declare its format version in a top-level `OMNI` block:

```json
{
  "OMNI": { "version": 1, "requires": [] },
  "primary": { }
}
```

**No block - version 0.** The original, lenient format, frozen forever:
unknown entry fields are ignored, an entry may carry several of
`in`/`args`/`ctx` (precedence decides), `err` beside `out` leaves the
`out` dead, and an empty `set` passes vacuously. Existing corpora keep
this behaviour untouched.

**`version: 1` - strict validation.** The runner rejects, with the entry
named in the failure:

- an entry field outside `in`, `args`, `ctx`, `out`, `err`, `match`,
  `client`, `id`, `doc`;
- more than one of `in`, `args`, `ctx`;
- `err` together with `out`;
- a non-string `id`;
- an empty `set` - unless the group carries `empty: true`, making the
  emptiness a stated fact rather than an accident.

Each of these is a mistake the lenient format converts into a silent pass
or a dead field; version 1 makes them loud.

**`requires`.** A list of capability strings beyond the version baseline.
A runner that does not recognise a listed capability refuses the whole
spec at load time (`spec requires unsupported capability`), so a port on
an older omni fails loudly instead of silently mis-running a spec whose
features it does not know. A capability takes effect only in a spec that
requires it, so a spec that requires none runs exactly as before.

| Capability | What a requiring spec may do |
|---|---|
| `ctxargs` | Give an entry both `ctx` and `args`; the subject receives the context, then each argument. |
| `fn` | Name the subject of one entry with `fn`, resolved through `provider.subject`. An unknown name is a spec error. |
| `wait` | Hold an entry to a cause with `wait`. See [3](#3-runner-semantics). |

[`spec/ext.aon`](spec/ext.aon) requires all three, and a port runs it
once it carries them; `spec/fib.aon` requires none.

A `version` newer than the runner's `SPECVERSION` is refused at load.

[`spec/def/omni-spec.aon`](spec/def/omni-spec.aon) expresses the
version-1 entry shape **in aontu**, the language the corpus is written in,
so checking a spec is unifying it with the shape rather than consulting a
separate description that can drift. `make spec-check` runs it (and
proves it can still go red); a violation is an ordinary aontu conflict,
reported with an error code, the exact spec path, and the source file.

It covers what a unifier can decide from the shape alone: the nine
permitted entry fields (the mistyped-key class — `matches:` silently
replacing `match:`) and the field types, including rejecting `id: null`. The
cross-field rules — at most one of `in`/`args`/`ctx`, `err` never beside
`out`, and a non-empty `set` — need `must()` and `length()`, which aontu
0.48.2 does not yet implement; the runner enforces those at run time and
remains the authority on spec semantics either way.

### 2.8 Patterns

A string want, in `err` or at a `match` leaf, is a **pattern** when all of
these hold:

- its first UTF-16 code unit and its last are `/`;
- at least one unit stands between them;
- none of the units between them is a line end: U+000A, U+000D, U+2028,
  or U+2029.

What stands between the two slashes is the pattern's *source*. Every other
string but the empty one is a **text**: it is found when it occurs in the
value once both are lowered. So `"//"` is a text, and so is a want with a
raw line end between its slashes, whose slashes are then searched for with
the rest. The empty want is neither, and matches the empty string alone.

In a JSON spec a backslash is written twice: `"/\\d+/"` holds the source
`\d+`. `"\n"` there is a raw line end, so a pattern that means one spells
it `"\\n"`.

A text folds the letters A to Z in every port. A letter past ASCII is
lowered as the port's language lowers it, or not at all
([9](#9-per-port-variance)), so a text that every port must find holds no
such letter that has a case.

**Meaning.** A pattern is found when `new RegExp(source).test(text)` is
true in JavaScript, with no flag. The text is the value itself when it is
a string, and otherwise what `stringify` writes. Source and text are read
as UTF-16 code units in every port, whatever the port's own strings are
made of. A character past the Basic Multilingual Plane (BMP) is a *pair*
of units, a high *half* and then a low one, so `/^..$/` matches the one
character U+1F600 and `/^.$/` does not.

**The subset.** A source must lie inside one subset of that language, the
same in every port. It leaves out every source that `RegExp` reads one way
with its `u` flag and another way without it, such as a brace that opens
no count or an escaped letter that is no escape, and what the engines of
other languages read in a way of their own or not at all. Terminals are
UTF-16 units, and `HEX` is one hexadecimal digit of either case:

```
pattern     = alt
alt         = seq *( "|" seq )                 ; a branch may be empty
seq         = *term
term        = assertion / atom [ count ]
assertion   = "^" / "$" / "\b" / "\B"
atom        = char / pair / "." / classescape / class / group
group       = "(" alt ")" / "(?:" alt ")"
count       = "*" / "+" / "?"
            / "{" num "}" / "{" num ",}" / "{" num "," num "}"
num         = 1*4DIGIT
char        = rawchar / escape
rawchar     = any unit but  ^ $ \ . * + ? ( ) [ ] { } |  and a half
pair        = a high half, then a low half     ; takes no count
escape      = "\t" / "\n" / "\v" / "\f" / "\r"
            / "\x" 2HEX
            / "\u" 4HEX                        ; not a half
            / "\" one of  ^ $ \ . * + ? ( ) [ ] { } | /
classescape = "\d" / "\D" / "\w" / "\W" / "\s" / "\S"
class       = "[" [ "^" ] 1*member "]"
member      = classchar [ "-" classchar ]      ; a range, its ends in order
            / classescape
            / "-"                              ; first or last member only
classchar   = any unit but  \ ] [ -  and a half
            / escape / "\-" / "\b"             ; "\b" is U+0008 here
```

A `/` inside a source stands for itself, with a backslash before it or
without.

Three bounds keep a pattern small. A count is at most 1000, in at most
four digits. Groups nest at most 50 deep. The counts of nested repeats
multiply to at most 1000, where `{m}` and `{m,n}` weigh their largest
number, `{m,}` weighs `m`, and `*`, `+`, `?`, and a count of 0 weigh 1:
`(a{10}){100}` is inside the subset and `(a{100}){11}` is not.

| Construct | Meaning |
|---|---|
| the whole pattern | found when it matches at some position of the text; nothing is anchored unless the pattern says so |
| a `char` | that unit; case is never folded |
| a `pair` | its two units, in order |
| `.` | any unit but U+000A, U+000D, U+2028, and U+2029 |
| `\d`, `\D` | `0` to `9`; every other unit |
| `\w`, `\W` | `A` to `Z`, `a` to `z`, `0` to `9`, and `_`; every other unit, so every letter past ASCII |
| `\s`, `\S` | U+0009 to U+000D, U+0020, U+00A0, U+1680, U+2000 to U+200A, U+2028, U+2029, U+202F, U+205F, U+3000, and U+FEFF; every other unit |
| a class | the set of its members; with `^`, every unit not in the set, line ends and halves included |
| `^`, `$` | the start and the end of the text; a line end inside the text is neither |
| `\b`, `\B` | `\b` is where a `\w` unit stands on one side and none on the other, the two ends of the text counting as none; `\B` is everywhere else |
| a group | what is inside it; `(x)` and `(?:x)` mean the same, since nothing reads a capture |
| `x\|y` | either branch |
| a count | that many of what it follows; only whether a match exists is reported, so greed cannot be seen. A turn that takes nothing ends the repeat, so `/^(a*)+$/` matches the empty text |

The groups `escape`, `class`, `escapeclass`, `dot`, `anchor`, `boundary`,
`group`, `count`, and `units` of the `pattern` section of
[`spec/ext.aon`](spec/ext.aon) pin the meaning. Its `form`, `fold`, and
`keys` groups pin what is a pattern, how a text folds, and the order a map
is written in ([6](#6-failure-messages)).

**Outside the subset.** Every port but boru carries the gate of the subset
as a public function, `checkpattern` ([7](#7-the-api-per-port)). It takes
a source and returns nothing when the source is inside the subset, and
otherwise one sentence:

```
pattern outside the subset: <what> at <index>: /<source>/
```

`<index>` counts UTF-16 units from 0, and `<source>` is the source as it
was handed over. The function never raises. A source with several faults
gets one sentence, for the first fault the gate meets as it reads from the
left, with two exceptions: a half that is not part of a pair is reported
before anything else, and counts that multiply past 1000 are reported
last, at index 0.

`checkpattern` is handed a source, not a want. It looks for no slashes and
takes any text: a raw line end is a character to it like any other, and
is counted in the index. A want with a raw line end between its slashes is
never a pattern, so the two differ only for a direct caller of
`checkpattern`.

| Outside | `<what>` |
|---|---|
| a lazy quantifier: `*?`, `+?`, `??`, `{m,n}?` | `a lazy quantifier (the greedy one matches the same texts)` |
| lookaround, a named group, an inline flag: every group that opens with `(?` other than `(?:` | `a group that opens with (? and is not (?:` |
| a backreference such as `\1` or `\k<n>`; `\0`; `\cX`; every other escaped letter or digit, such as `\a`, `\e`, `\z`, `\A`, `\h`, or `\p{L}`; an escaped punctuation mark that is no syntax character, such as `\#`, `\"`, or `\-` outside a class | `the escape \1`, with the character that was escaped |
| `\x` without two hexadecimal digits after it; `\u` without four, so `\u{1F600}` too | `\x without two hex digits`, `\u without four hex digits` |
| a half alone, raw or escaped as `\ud83d`; a pair escaped as `\ud83d\ude00` | `half of a character past the BMP` |
| a pair in a class; a count directly after a pair | `a character past the BMP in a class`, `a quantifier on a character past the BMP (group it)` |
| `{,n}`, and every other `{` after an atom that opens no count | `a { that opens no count (write \{)` |
| a `{` with nothing before it to repeat | `a { with nothing to repeat (write \{)` |
| a `}` or a `]` outside a class that closes nothing | `a } that closes nothing (write it with a backslash)`, `a ] that closes nothing (write it with a backslash)` |
| a `)` that closes nothing; a group that does not close | `a ) that closes nothing`, `a group that does not close` |
| `[]`, `[^]`, and a class whose first member is `]` | `a class with no member, or with ] as its first` |
| a `[` inside a class, so a POSIX class such as `[[:alpha:]]` too | `a [ in a class (write \[)` |
| a class that does not end | `a class that does not end` |
| in a class, a hyphen that is not the first member, the last, or between two characters | `a hyphen in a class that is neither first, last nor between two characters`, `a hyphen after a range`, `a range to an unescaped hyphen` |
| a range with a class escape at either end; a range whose ends are out of order | `a range from a class escape`, `a range to a class escape`, `a range out of order` |
| a count on `^`, `$`, `\b`, or `\B`; on another count; on nothing | `a quantifier on an assertion`, `a quantifier on a quantifier`, `a quantifier with nothing to repeat` |
| a count past 1000, or of more than four digits; `{m,n}` with `n` below `m`; nested counts that multiply past 1000 | `a count past 1000`, `a count out of order`, `counts that multiply past 1000` |
| groups nested more than 50 deep | `groups nested past 50` |
| a backslash as the last unit; the empty source | `a backslash at the end`, `an empty pattern` |

The `refused` group pins every sentence, and `taken` pins sources at the
edges of the subset that are inside it. An author writes the greedy
quantifier for a lazy one, `\xHH` for a control character, `{0,n}` where
`{,n}` was meant as a count, and a backslash before a brace or a bracket
that stands for itself.

**What a refusal does.** For a want that is a pattern outside the subset,
`matchval` raises the port's error with `omni: ` before the sentence. Seven
ports cannot raise there and answer no ([9](#9-per-port-variance)). The
runner fails the entry, with the sentence as the reason
([3](#3-runner-semantics), [6](#6-failure-messages)). boru has no gate, and
hands a source to its engine as written; section 9 says what follows from
that.

An engine can also refuse a pattern that is inside the subset, by a limit
of its own on the size of a pattern or on how far a match may backtrack.
The gate does not know those limits. Where an engine reports one, the
port answers as it does for a pattern outside the subset, with the
sentence `pattern the engine refuses: /<source>/`. That holds for a
pattern that is too large and for a text on which the match runs too far.
[Section 9](#9-per-port-variance) gives the limits measured in each port.

**Checking a spec.** `make spec-check` runs
[`tools/check-spec-patterns.js`](tools/check-spec-patterns.js) over omni's
own specs. It reads every `err` and every text leaf of a `match`, and
reports a pattern outside the subset in the gate's words, a want in
slashes that holds a line end, and a text that holds a letter past ASCII
that has a case. It takes spec files as arguments, so it checks any other
spec the same way:

```sh
node tools/check-spec-patterns.js path/to/spec.json
```


## 3. Runner semantics

The order of operations for one `runsetflags(group, flags, subject)` call.
Every port does exactly this.

1. **Resolve flags.** `null` defaults to true; `name` defaults to the
   runner's section name.
2. **Normalise the group.** The whole group is deep-copied and, when
   `null` is set, every null becomes `"__NULL__"` - including nulls inside
   `in` and `args`. A group can therefore be run repeatedly, with different
   flags, without contamination.
3. **Check the set.** The group must be a map with a `set` list. In a
   version-1 spec ([2.7](#27-format-versions)) the *authored* group is
   then validated up front, before any subject runs: an empty `set`
   (without `empty: true`), an unknown entry field, multiple argument
   sources, `err` with `out`, and a non-string `id` all fail here.
   Validation reads the original entries, not the normalised copies, so
   null-normalisation cannot mask an authored null.
4. For each entry, in order:
   1. **Default the expectation.** No `out` and `null` set means
      `out = "__NULL__"`.
   2. **Resolve the subject.** `entry.client` overrides the default, and
      `entry.fn` overrides both, through the entry's provider's `subject`
      hook. An `fn` that hook does not know fails as `unknown fn`. In a
      spec that requires `fn`, a group needs no default subject; an
      entry that names no `fn` and finds none fails as `no test subject`.
   3. **Resolve the arguments.** `ctx`, else `args`, else `[clone(in)]`.
      Under `ctxargs`, an entry with both is `[ctx, ...args]`. For
      `ctx`/`args`, a leading map argument is cloned and passed through
      `provider.contextify`.
   4. **Call the subject.**
   5. **On failure** - go to `err` handling ([2.4](#24-errors)), then the
      `match` check against a base carrying `err`. An error a provider
      hook raises in steps 2 and 3, such as a `contextify` that throws, is
      the entry's failure too, so `err` can expect it.
   6. **On success** - normalise the result the same way as the group,
      record it as `entry.res`, then:
      - if `err` was expected, fail;
      - if `match` is present, run it;
      - if the result deep-equals `out`, pass;
      - if a match ran and `out` is absent or `"__NULL__"`, pass;
      - otherwise fail with `result mismatch`.

**Waiting entries.** An entry's own `wait`, or the `wait` flag's
declaration for its `id`, holds the entry to a cause. It runs like any
other, and its failure is set aside rather than raised. If it passes, the
group fails with `stale wait: <cause>`, so a cause that has been fixed
cannot go unnoticed. Any failure of the entry is held, a hook's error
from steps 2 and 3 included. Errors from the runner itself, such as
`unknown fn` or `no test subject`, are never set aside.

**Patterns.** A want that is a pattern outside the subset
([2.8](#28-patterns)) fails its entry, with the gate's sentence as the
reason. The want is read where it is used, in step 5 or at a `match` leaf,
so after the subject has run and not when the spec loads. An `err` pattern
is not read at all when no error occurs. The failure is the entry's own,
like any other: `all` collects it and a `wait` holds it.

**Ordering.** Entries run in spec order and the first failure stops the
group, unless the `all` flag is set. Map key order is never significant
for equality.

**Numbers.** Compared by value: `1` and `1.0` are equal. Booleans are never
equal to numbers.

**Errors from the runner itself** (unknown client, malformed spec) are
distinguishable from errors thrown by the subject - the runner raises its
own error type, and never treats it as a candidate for an `err`
expectation.


## 4. The provider

Every hook is optional.

| Hook | Signature | Purpose |
|---|---|---|
| `subject` | `(name) => Subject` | Resolve the default subject for a section, and the per-client subject for an entry with `client`. |
| `client` | `(options) => Provider` | Build a provider for a `DEF.client` entry. |
| `contextify` | `(val) => val` | Wrap a map argument before it is passed as `ctx`/`args[0]`. |
| `inject` | `(options, store) => void` | Resolve references in client options against the runner store, **mutating `options` in place** - the return value is ignored. |
| `errify` | `(err) => Json` | Build the `match.err` base, **replacing** the runner's own `errify`. |

The runner sets `client` on a contextified map argument, so a subject can
reach the provider that owns it.

**`errify` is how a library asserts on structured errors.** The default
base is `{name, message}` and nothing more, so a spec can only reach an
error's *prose*. A library whose errors carry a `code` (or a `status`, or
a `path`) supplies this hook and asserts on the field instead:

```json
{ "in": -1, "err": true, "match": { "err": { "code": "fib_negative" } } }
```

It **replaces** the default rather than adding to it, so a hook must
supply `name` and `message` too if the spec asserts on them.

What the hook receives is the most the port has at that point, and the
ports divide in two. TypeScript, JavaScript, Python, Ruby, PHP, Perl, Go,
Java, C#, Kotlin, Scala, Clojure, Swift, Dart, Elixir, and boru hand over
the **raised error**. Rust, C, C++, Zig, OCaml, Haskell, and Lean report a
subject failure as a message string and have nothing else to hand over,
so those receive the **message**. Lua sits with the first group. The
distinction is a property of each language's failure channel, not a
choice: widening it would change `Subject` in seven ports and break
consumers outside this repository.

Only JavaScript would otherwise get any of this for free, by spreading an
`Error`'s own enumerable properties into the base - which is why
`errify`'s spread is documented in the canonical as a contract rather
than left as an accident.

Providers are per-language values: a map of closures in the dynamic
languages, a struct of function fields in Go, C, C++, Java, and Rust.


## 5. Flags

| Flag | Default | Effect |
|---|---|---|
| `null` | `true` | Convert every JSON null - in the spec and in the result - to `"__NULL__"`. With `false`, nulls stay null and expectations are written literally. |
| `name` | section name | The label used in failure messages. |
| `all` | `false` | Run every entry, then fail once, listing every failure. |
| `wait` | none | A map from entry `id` to `{ cause }`, holding those entries as an entry's own `wait` does. An `id` that names no entry of the group is an error. |

`runset(group, subject)` is `runsetflags(group, {}, subject)`.

Turn `null` off when a group's inputs or outputs contain meaningful nulls
that the subject must receive as real nulls - as in the `nulls` group of
the Fibonacci spec.

`wait` is a flag as well as a field because which entries wait is often a
property of one port, while the spec is shared by all of them.

Three ports spell the new flags differently: Scala names the `wait` flag
`waits`, OCaml takes `all` and `wait` as optional arguments, and Haskell
takes them in a record of their own. See [9](#9-per-port-variance).


## 6. Failure messages

One format, every port:

```
omni: <label>[<index>] (<id>): <reason>
  expected: <expected>
  actual:   <actual>
  entry:    <the spec entry>
```

The `(<id>)` part appears only when the entry has an `id`. Reasons are
`result mismatch`, `error mismatch`, `expected error did not occur`,
`unexpected error`, `match failed at <path>`, `stale wait: <cause>`, and
`pattern outside the subset: <what> at <index>: /<source>/`
([2.8](#28-patterns)). A port whose engine keeps limits of its own
([9](#9-per-port-variance)) has one more,
`pattern the engine refuses: /<source>/`, in which Go puts the engine's own
words before the source. These last two carry neither an `expected` nor an
`actual` line, since the sentence names the want:

```
omni: fib[0]: pattern outside the subset: a lazy quantifier (the greedy one matches the same texts) at 6: /index+?/
  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}
```

Under the `all` flag the group raises one error whose first line is
`omni: <label>: <n> of <m> entries failed`, followed by each failure in
the preceding format.

Values are rendered by `stringify`: strings verbatim, everything else as
compact JSON with map keys sorted. Sorting means the same failure prints
the same text in a language with ordered maps and one without.

Keys are sorted by their UTF-16 code units, in every port but boru
([9](#9-per-port-variance)). So `"10"` comes before `"9"`, `"Z"` before
`"a"`, and a key past the BMP, whose first unit is a half, before one
from U+E000 up. Two spellings of one letter, such as U+00E9 and `e`
followed by U+0301, are two keys. A pattern over a map relies on that
order: the `keys` group of the `pattern` section of
[`spec/ext.aon`](spec/ext.aon) pins it through `matchval`. A compiled spec
reaches a port with its keys already in order, so each port's own test
also pins it on a map built in code.


## 7. The API, per port

The canonical API is the TypeScript export list
([`typescript/src/index.ts`](typescript/src/index.ts)). Every port defines
every name, in local casing;
[`tools/check_parity.py`](tools/check_parity.py) enforces it.

Runner: `makeRunner`, `runset`, `runsetflags`, `loadspec`, `resolvespec`,
`fixjson`, `errify`, `match`, `matchval`, `checkpattern`, `nullmodifier`,
`OmniError`, `SPECVERSION`, `CAPABILITIES`,
`NULLMARK`, `UNDEFMARK`, `EXISTSMARK`. Ports that cannot express one of
these are listed, with a reason, in the tool's `EXEMPT` table - today
`OmniError`, in C, Zig and Lean, which all return failures rather than
throwing them, and `checkpattern` in boru, which carries no gate
([9](#9-per-port-variance)).
Utilities: `clone`, `deepequal`, `getpath`, `walk`, `jsonstr`,
`stringify`, `pathify`.

`checkpattern` takes the source of a pattern ([2.8](#28-patterns)) and
returns nothing, or the sentence that refuses it. It is public wherever
`matchval` is, and never raises. Its call and its nothing, port by port:

| Port | Call | Nothing |
|---|---|---|
| TypeScript, JavaScript | `checkpattern(source)` | `undefined` |
| Python | `checkpattern(source)` | `None` |
| Ruby | `VoxgigOmni::Runner.checkpattern(source)` | `nil` |
| PHP | `Runner::checkpattern($source)` | `null` |
| Perl | `Voxgig::Omni::Runner::checkpattern($source)` | `undef` |
| Go | `omni.CheckPattern(source)` | `""`: a sentence is never empty |
| Rust | `checkpattern(source)`, an `Option<String>` | `None` |
| Java | `Runner.checkpattern(source)` | `null` |
| C | `omni_checkpattern(pool, source)`, the sentence from the pool | `NULL` |
| C++ | `omni::checkpattern(source)`, a `std::optional<std::string>` | `std::nullopt` |
| C# | `Runner.CheckPattern(source)` | `null` |
| Kotlin | `checkpattern(source)` | `null` |
| Scala | `Runner.checkpattern(source)`, an `Option[String]` | `None` |
| Clojure | `(runner/checkpattern source)` | `nil` |
| Lua | `runner.checkpattern(source)` | `nil` |
| Zig | `checkpattern(alloc, source)`, a `!?[]const u8` whose one error comes from the allocator | `null` |
| Swift | `checkpattern(source)` | `nil` |
| Dart | `checkpattern(source)` | `null` |
| Elixir | `Runner.checkpattern(source)` | `nil` |
| OCaml | `checkpattern source`, a `string option` | `None` |
| Haskell | `checkpattern source`, a `Maybe String` | `Nothing` |
| Lean 4 | `checkpattern source`, an `Option String` | `none` |
| boru | none | |

Where a port keeps its gate in a source file of its own, the port's README
names that file in its list of files. A consumer that copies a port's
files, and does not take the port whole, takes that file too.

### TypeScript / JavaScript

```ts
const runner = await makeRunner('spec/fib.json', provider)
const R = await runner('fib')
await R.runset(R.spec.basic, fib)
await R.runsetflags(R.spec.nulls, { null: false }, fibinfo)
```

Failures throw `OmniError`. Subjects may be async.

### Python

```python
R = makeRunner('spec/fib.json', provider)('fib')
R['runset'](R['spec']['basic'], fib)
R['runsetflags'](R['spec']['nulls'], {'null': False}, fibinfo)
```

`OmniError` extends `AssertionError`, so unittest and pytest report it as a
failure rather than an error. The provider is a dict of callables.

### Ruby

```ruby
R = VoxgigOmni.make_runner('spec/fib.json', provider).call('fib')
R[:runset].call(R[:spec]['basic'], FIB)
R[:runsetflags].call(R[:spec]['nulls'], { null: false }, FIBINFO)
```

### PHP

```php
$R = (Runner::makeRunner('spec/fib.json', $provider))('fib');
($R['runset'])($R['spec']['basic'], $fib);
($R['runsetflags'])($R['spec']['nulls'], ['null' => false], $fibinfo);
```

### Perl

```perl
my $R = makeRunner('spec/fib.json', $provider)->('fib');
$R->{runset}->( $R->{spec}{basic}, $FIB );
$R->{runsetflags}->( $R->{spec}{nulls}, { null => 0 }, $FIBINFO );
```

### Go

```go
runner, err := omni.MakeRunner("spec/fib.json", provider)
R, err := runner("fib", nil)
if err := R.RunSet(R.Set("basic"), FIB); nil != err { t.Fatal(err) }
if err := R.RunSetFlags(R.Set("nulls"), omni.Flags{"null": false}, FIBINFO); nil != err { t.Fatal(err) }
```

Go has no exceptions: failures are returned as `*omni.OmniError`, and a
subject is `func(args ...any) (any, error)`. Panics in a subject are
recovered and treated as errors.

### Rust

```rust
let runner = make_runner("spec/fib.json", provider)?;
let pack = runner.runner("fib", None)?;
pack.runset(&pack.set("basic"), Some(&fibsub))?;
pack.runsetflags(&pack.set("nulls"), &Flags::nonull(), Some(&infosub))?;
```

Failures are `Err(OmniError)`; a subject is
`Rc<dyn Fn(&[Json]) -> Result<Json, String>>`. The crate carries its own
JSON parser and regex engine, because the standard library has neither.

### Java

```java
RunPack R = Runner.makeRunner(specpath, provider).runner("fib");
R.runset(R.set("basic"), FIB);
R.runsetflags(R.set("nulls"), Runner.flags("null", false), FIBINFO);
```

Failures throw `Runner.OmniError` (a `RuntimeException`), which JUnit
reports as a failure. JSON parses to `LinkedHashMap`/`ArrayList`/`Double`.

### C

```c
omni_pool *pool = omni_pool_new();
omni_runner *runner = omni_make_runner(pool, path, NULL, provider, &err);
omni_runpack *pack = omni_runner_run(runner, "fib", NULL, &err);

if (0 != omni_runset(pack, omni_set(pack, "basic"), subject, &err)) {
  printf("%s\n", err);
}

omni_pool_free(pool);
```

Every value is allocated from the pool and freed in one call. A subject
returns `omni_result { val, err }`.

### C++

```cpp
omni::RunPack R = omni::makeRunner(specpath, provider).runner("fib");
R.runset(R.set("basic"), FIB);
R.runsetflags(R.set("nulls"), omni::Flags::nonull(), FIBINFO);
```

Header-only. Failures throw `omni::OmniError`; a subject is
`std::function<Json(const std::vector<Json>&)>`.

### C#

```csharp
RunPack R = Runner.MakeRunner(specpath, provider).Run("fib");
R.RunSet(R.Set("basic"), FIB);
R.RunSetFlags(R.Set("nulls"), Flags.NoNull(), FIBINFO);
```

Failures throw `OmniError`; a subject is `object Subject(params object[])`.

### Kotlin

```kotlin
val R = makeRunner(specpath, provider).runner("fib")
R.runset(R.set("basic"), FIB)
R.runsetflags(R.set("nulls"), Flags.nonull(), FIBINFO)
```

Failures throw `OmniError`; a subject is `(List<Json>) -> Json`.

### Scala

```scala
val R = Runner.makeRunner(specpath, provider).runner("fib")
R.runset(R.set("basic"), Some(FIB))
R.runsetflags(R.set("nulls"), Flags.nonull(), Some(FIBINFO))
```

Failures throw `OmniError`; a subject is `List[Json] => Json`. Values are
immutable, so the runner rebuilds each entry rather than mutating it.

### Clojure

```clojure
(def R ((runner/make-runner specpath provider) "fib"))
((:runset R) ((:set R) "basic") FIB)
((:runsetflags R) ((:set R) "nulls") {:null false} FIBINFO)
```

Failures throw an `ExceptionInfo` carrying `:omni true` - test for it with
`runner/omni-error?`. A subject is `(fn [args] ...)`.

### Lua

```lua
local R = runner.makeRunner(specpath, provider)('fib')
R.runset(R.set('basic'), FIB)
R.runsetflags(R.set('nulls'), { null = false }, FIBINFO)
```

Failures raise an OmniError table (`runner.isomnierror`). Lua tables cannot
hold `nil` and cannot tell an empty list from an empty map, so `u.NULL` and
`u.ABSENT` are explicit sentinels and containers are built with `u.map{}` /
`u.list{}`.

### Zig

```zig
const pack = try runner.runner("fib", null);
if (try pack.runset(pack.set("basic"), &FIB)) |failure| { ... }
```

Zig error values carry no payload, so a failure is **returned** as
`?[]const u8`. Zig has no closures, so a `Subject` is a function pointer
plus its own `data` pointer, as in C.

### Swift

```swift
let R = try makeRunner(specpath, provider).runner("fib")
try R.runset(R.set("basic"), FIB)
try R.runsetflags(R.set("nulls"), Flags.nonull(), FIBINFO)
```

Failures throw `OmniError`; a subject is `([Json]) throws -> Json`.

### Dart

```dart
final R = makeRunner(specpath, provider).runner('fib');
R.runset(R.set('basic'), FIB);
R.runsetflags(R.set('nulls'), Flags.nonull, FIBINFO);
```

Failures throw `OmniError`; a subject is `dynamic Function(List<dynamic>)`.

### Elixir

```elixir
pack = Runner.make_runner(specpath, provider).("fib", nil)
pack.runset.(pack.set.("basic"), fib)
pack.runsetflags.(pack.set.("nulls"), %{null: false}, fibinfo)
```

Failures raise `Voxgig.Omni.OmniError`; a subject is `fn args -> ... end`.

### OCaml

```ocaml
let pack = (make_runner specpath provider) "fib" None in
pack.runset (pack.set "basic") (Some fibsub)
```

Failures raise `Omni_error`; a subject is `json list -> json`. A custom
exception should register a printer, which is how the runner reads its
message.

### Haskell

```haskell
pack <- makeRunner specpath provider "fib"
runset pack (packSet pack "basic") (Just fibsub)
runsetflags pack (packSet pack "nulls") nonullFlags (Just fibinfosub)
```

Failures throw `OmniError`; a subject is `[Json] -> IO Json`, whose message
is `displayException`.

### Lean 4

```lean
let pack ← makeRunner path provider "fib"
match pack.runset (pack.set "basic") (some FIB) with
| .ok () => pure () | .error message => IO.println message
```

Lean's checks are pure, so a failure is **returned** as
`Except.error message`; a subject is `List Json → Except String Json`.

### boru

```boru
import "../src/omni.boru"

def rn (Omni.makeRunner "spec/fib.json" provider)
def pack (Omni.runner rn "fib" none)
(Omni.runset pack (Omni.set pack "basic") [fibsub/v]) drop
(Omni.runsetflags pack (Omni.set pack "nulls") (flex {null: false}) [infosub/v]) drop
```

The module exports every public name in its canonical spelling, as a field
of one `Omni` namespace. `Omni.loadspec` reads a path through `boru:io`,
which parses JSON by file extension, and hands back an already-parsed spec
unchanged. Failures raise an error whose `code` is the atom `omni_fail`;
`Omni.errmessage` reads its text. A subject is a lambda, `[av:Any] => [...]`,
handed over boxed in a one-element list, since a bare function-valued word
is a call. It receives its arguments as one list, and it runs in the
runner's registry rather than its author's, so it calls only the functions
it captured as values.


## 8. Replacing struct's in-situ runners

Every `voxgig/struct` port carries `<lang>/test/runner.*`: the same
algorithm, hand-ported more than twenty times. omni is that algorithm as a
library, so each struct port can delete its copy.

### 8.1 What struct's runner does that omni must do

| struct | omni |
|---|---|
| `makeRunner(testfile, client)` | `makeRunner(specref, provider)` |
| `runner(name, store)` → `{spec, runset, runsetflags, subject, client}` | same |
| subject from `client.utility()[name]` or `.struct[name]` | `provider.subject(name)` |
| clients from `spec.DEF.client[*].test.options` via `client.tester(opts)` | `provider.client(options)` |
| `utility.contextify(ctxmap)` | `provider.contextify(val)` |
| `structUtils.inject(copts, store)` | `provider.inject(options, store)` |
| `NULLMARK`/`UNDEFMARK`/`EXISTSMARK` | identical |
| `nullModifier` | `nullmodifier` |

The one structural difference: struct's runner implements `clone`, `walk`,
`getpath` and `stringify` by calling *the library under test*. omni carries
its own, so a bug in struct cannot hide itself by breaking the runner that
would have caught it.

### 8.2 The JavaScript shim

[`javascript/compat/struct.js`](javascript/compat/struct.js) exposes omni
behind struct's exact runner API. A struct port switches over by changing
one import:

```diff
-const { makeRunner, nullModifier, NULLMARK } = require('./runner')
+const { makeRunner, nullModifier, NULLMARK } = require('./omni')
```

where `./omni` is a ~20-line resolver that locates the local omni checkout
(see [8.3](#83-porting-the-rest)) and re-exports
`<checkout>/javascript/compat/struct.js`.

omni is **server-side only** — every port reads spec files from disk and
runs a system under test in-process, so no port targets a browser and
neither npm package carries a `browser` export condition.

The two Node ports are also published to npm, as `@voxgig/omni-js` and
`@voxgig/omni`, and for those the resolver is optional: the shim is a
declared subpath, so a consumer that adds omni as a **devDependency**
writes `require('@voxgig/omni-js/compat/struct')` (or, from TypeScript,
`require('@voxgig/omni/compat/struct')`) and needs no checkout at all.
The existing consumers all still resolve a checkout; moving any of them
over is a separate change, port by port. See
[8.3](#83-porting-the-rest) for the other twenty-two.

The shim wraps struct's SDK as an omni provider, and forwards `utility()`
and `tester()`, so test code that reaches through the returned `client`
keeps working.

The provider is built by prototype delegation over the SDK instance
(`Object.assign(Object.create(sdk), hooks)`), so every SDK member reads
through it: a subject that reaches `ctx.client.options()` or a field such
as `ctx.client._mode` gets the one the SDK holds. A `DEF.client` entry's provider is
built the same way over the instance `tester()` returns. The hooks the shim
sets — `subject`, `client`, `contextify`, `inject`, `utility`, `tester` and
`sdk` — take precedence over SDK members of the same name, and an omni hook
the shim does not set, such as `errify`, is read from the SDK when it has
one.

Delegation forwards reads, not writes. An assignment through the provider,
such as `client._features = ...`, sets a property on the provider and leaves
the SDK unchanged, and an SDK method called through the provider runs with
the provider as `this`, so a method that assigns to `this` writes to the
provider too. The `sdk` member is the instance itself: write through
`client.sdk` when the SDK must see the change.

Verify with:

```sh
make struct-compat STRUCT=../struct
```

which copies struct's own `struct.test.js` and `client.test.js`, rewrites
that single import, and runs them against struct's JavaScript library and
the real `build/test/test.json`. All 95 tests pass - the same 95 that pass
with struct's own runner.

### 8.3 Porting the rest

For each struct port:

1. Wire omni in as a **local checkout**. Only the two Node ports are
   published to a registry so far - the rest have no published
   artifact, not because they could not have one (python, rust and dart
   all have obvious homes) but because nobody has done the packaging
   work - so for them the checkout is the only mechanism. It is also the
   one `voxgig/sekreto` already uses in all ten of its ports: resolve
   the checkout from `$OMNI_HOME`, then sibling paths (`../../omni`,
   `../../../omni`), taking the first directory that contains
   `spec/fib.json`. Compiled languages link it without putting a
   machine-specific path in a checked-in file: Go generates a `go.work`,
   Rust symlinks `vendor/omni`, C# passes `-p:OmniPath=`, Java puts it on
   the classpath - all gitignored. A JavaScript or TypeScript consumer
   may instead take `@voxgig/omni-js` or `@voxgig/omni` from npm; there
   the isolation device is the **`devDependencies` block itself**, since
   npm never installs a devDependency transitively, and `npm ls --omit=dev`
   is what proves it.

   **Five ports can also be pinned by git ref.** `go`, `clojure`, `rust`,
   `dart` and `lean` carry release tags of the form `<port>/vX.Y.Z`, so a
   consumer may declare omni through that ecosystem's own package manager
   instead of resolving a checkout:

   | port | declaration |
   |---|---|
   | `go` | `require github.com/voxgig/omni/go vX.Y.Z` |
   | `rust` | `voxgig_omni = { git = "https://github.com/voxgig/omni", tag = "rust/vX.Y.Z" }` |
   | `dart` | `voxgig_omni: { git: { url: ..., ref: dart/vX.Y.Z, path: dart } }` |
   | `clojure` | `{:git/url ... :git/tag "clojure/vX.Y.Z" :git/sha "<40 chars>" :deps/root "clojure"}` |
   | `lean` | `[[require]] name = "omni", git = ..., rev = "lean/vX.Y.Z", subDir = "lean"` |

   The prefix is not cosmetic: Go **requires** a subdirectory module's tags
   to be named `<subdir>/vX.Y.Z` and ignores every tag without it. The other
   four impose no naming rule at all and follow the same shape for
   consistency; each can equally pin a bare commit SHA and skip tags
   entirely.

   `swift` is deliberately **not** in that list and cannot be. SwiftPM loads
   a source-control dependency's manifest from the repository ROOT
   (`packagePath: .root` is hard-coded, and no `.package(...)` overload takes
   a subdirectory), so serving `omni/swift` by ref would mean a
   `Package.swift` at `/` - making this polyglot repository read as "a Swift
   package" to every consumer of every other language. SwiftPM also rejects a
   prefixed tag, accepting only `1.2.3` or `v1.2.3`, which would collide with
   the scheme Go mandates. The remaining sixteen ports have no published
   artifact of any kind; the checkout is their only route.

   **A Go tag is a one-way door.** proxy.golang.org and sum.golang.org cache
   a version permanently, and moving or deleting a tag surfaces to users as a
   *security error*, not a missing version. Withdrawal is only via `retract`
   in a NEW version. Get the number right the first time.

   CI checks out `voxgig/omni` beside the
   consuming repository and exports `OMNI_HOME`. Only the *tests* depend on
   omni; the shipped library never does, so struct's zero-runtime-
   dependency rule is untouched.
2. Write the provider adapter - about 30 lines, mapping the four hooks in
   the table in [8.1](#81-what-structs-runner-does-that-omni-must-do) onto
   that port's SDK.
3. Replace the runner import in the port's test file.
4. Delete `<lang>/test/runner.*`.
5. Run the port's suite. Any difference is a real behavioural difference
   and worth understanding before it is papered over.

Do this one port at a time, keeping the corpus and the SDK untouched, so
that a failure can only mean "the runners disagree here".


## 9. Per-port variance

Places where a language cannot express what the spec can. Each is a
deliberate, documented limitation, not a bug to be fixed by diverging.

| Port | Variance |
|---|---|
| PHP | JSON decodes to associative arrays, so an empty map and an empty list are the same value. |
| Perl | A scalar has no type of its own, so the port asks Perl how it made one. The number `5` and the text `"5"` are two values, as in the canonical. What a subject takes out of a text is a text too, by a pattern, `split`, `sprintf`, or as the key of a hash: `0 + $text` is the number. Perl marks a few scalars as both, and such a one equals the number and the text alike. In Perl 5.38 the count of an empty list is marked so. In Perl 5.34 a whole number that has been written is as well, and a text that has been counted with. Booleans come from `JSON::PP`. |
| C | Failures are messages, not an error type - there is no `OmniError`. A string is NUL-terminated, so a `\u0000` escape is a parse error rather than a character the value model would drop. |
| Go | Map key order is not preserved (`encoding/json`). Order is never significant for equality. |
| C, C++, Rust, Zig, Lua, OCaml, Haskell, Elixir, Swift, Lean | A lone surrogate escape, such as `"\ud800"` or a high surrogate with no low one after it, is a parse error: `bad JSON unicode escape (lone surrogate)`, or `error.SyntaxError` in Zig. Canonical `JSON.parse` keeps it as a lone UTF-16 unit, which a UTF-8 string cannot hold, so these ports refuse it rather than substitute U+FFFD or keep bytes that are not UTF-8. Java, Kotlin, Scala, Clojure and Dart hold UTF-16 strings and keep it, as canonical does. An escaped pair such as `"\ud83d\ude00"` is one character in all of them, equal to the literal. |
| TypeScript, JavaScript, Dart, Java, Kotlin, Scala, Clojure, C#, Python, Perl, Haskell | A string can hold half of a pair alone. To a pattern it is a unit of the text like any other: `.`, `\W`, `\S`, `\D`, and a negated class take it. In a source the gate refuses it ([2.8](#28-patterns)). A spec that every port loads cannot hold one, as the preceding row says, so each of these ports pins both in its own test. |
| Rust | Maps are `BTreeMap`, so key order is sorted rather than insertion order. |
| Java, C++, C#, Kotlin, Swift | Numbers are all doubles, matching JSON. |
| Python, Ruby, PHP | A whole number in a spec is read as an integer, not a double, and written as one: `9007199254740993` stays itself, where the canonical reads the nearest double and writes `9007199254740992`. PHP does so within 64 bits. A fraction or an exponent makes the number a double in all three. One past the double range is infinite where a spec holds it, as in the canonical, and written `null`. A subject in Python or Ruby can hand one back as an integer: Ruby writes its digits, and Python `null`. Python refuses to give the text of a whole number of more digits than a limit, which is 4,300 unless the program sets another. So where a key of a map or the message of an error is a text that Python refuses, the port writes `null` for it as well, and never changes the limit. |
| Python, Ruby, PHP, Lua, Dart, Perl, Lean | Negative zero. Canonical `JSON.parse` reads `-0`, `-0.0`, `-0e0`, and a number too small for a double, such as `-1e-400`, as negative zero. No function of omni shows the sign, in any port: `jsonstr` writes `0`, and `deepequal` holds the two zeros equal. A subject that is handed the number can see the sign, and there these seven ports part from the canonical. In Python, Ruby, PHP, Lua, and Dart a whole `-0` is the integer 0, which has no sign, and the other three spellings keep theirs. Perl keeps the sign of `-0.0` alone. Lean holds a number as a whole mantissa and an exponent, which has no negative zero: `-0`, `-0.0`, and `-0e0` are plain zero there, and `-1e-400` is held as written, so the float that `asnum` makes of it is negative zero. The other fifteen ports that run hand a subject the sign the canonical does. |
| Elixir | Erlang has no infinite float. A number past the double range, such as `1e999`, which the canonical reads as `Infinity`, is read as the whole number 2^1024, or its negative. It is a number, every float is below it, it equals only itself, and `jsonstr` writes it `null`, as it writes any whole number that large. Arithmetic that mixes it with a float raises. |
| Lua | Tables cannot hold `nil`, and an empty list and an empty map are the same table, so the port uses explicit `NULL`/`ABSENT` sentinels and tags every container with a metatable. |
| C, C++, PHP, Lua, Zig, OCaml, Lean | A text want folds the letters A to Z and no other. Canonical `toLowerCase` lowers every letter Unicode has, so `ÉTÉ` is found in `été` there and not in these seven. PHP's fold is that of `stripos`. PHP's manual says that `stripos` folds A to Z alone from PHP 8.2, whatever the locale, and folded by the locale the program had adopted before that. It was run on PHP 8.3.6, 8.5.14, and 8.6.1, with and without a locale adopted, and on no earlier PHP. |
| Ruby, Perl, Elixir, Go, Haskell, C#, Dart, Swift | A text want is lowered as the port's language lowers a string, which parts from canonical `toLowerCase` on a few letters. In all eight a capital sigma becomes `σ` wherever it stands, where the canonical writes `ς` at the end of a word: `ΟΔΥΣΣΕΎΣ` is found in `οδυσσεύς` there and not in these. Go, Haskell, and Dart lower U+0130, the capital dotted i, to `i` alone, where the canonical writes `i` and U+0307; C# leaves it as it is. Dart leaves the Cherokee capitals from U+13A0 and the Georgian capitals from U+1C90 as they are. Swift also searches by grapheme and takes canonically equivalent spellings for equal: U+00E9 is found in `e` followed by U+0301, and `e` alone is not, nor is `i` found in U+0130. That holds for this search alone. `deepequal`, `getpath`, and every look-up of a key compare by code point in Swift, so the two spellings of a letter are two texts and two keys, as in the canonical. JavaScript, Python, Java, Kotlin, Scala, Clojure, and Rust gave the same answer as the canonical for every letter tried. |
| Go, Rust, Swift, Haskell, Lean, C, Zig | `matchval` gives back a yes or a no and nothing else: a `bool`, an `int` in C, and in Zig a `!bool` whose error values carry no text. For a want that is a pattern outside the subset ([2.8](#28-patterns)) it answers no, where the other ports raise their error with the gate's sentence. `checkpattern` gives the sentence in these seven as everywhere, and the runner fails the entry with it. |
| C, C++, Lua, Zig, OCaml, PHP, Elixir, Ruby, Go | A string is bytes, and a subject can hand back bytes that are not UTF-8. Ruby reads a string's bytes as UTF-8 here, whatever encoding the string names. A pattern reads such a text, and `checkpattern` such a source, by the rule of the WHATWG decoder: a well-formed sequence is its one or two units, and an ill-formed run is one U+FFFD, the byte that ended the run being read again as a new start. So the bytes `E2 82` are one U+FFFD, and `ED A0 80`, a half spelled in three bytes, is three of them. A byte order mark is a character and is kept. No such text traps, raises, or loops, in a pattern or in a text want. A spec is UTF-8 and cannot hold such a text, so each of these ports holds one table of byte sequences in its own test. |
| PHP, Elixir, Java, Kotlin, Scala, Clojure, Swift, Go, Dart, TypeScript, JavaScript, Ruby, C# | The engine that these ports hand a pattern to keeps limits of its own, which the gate does not know. Past one that the engine reports, the port says `pattern the engine refuses: /<source>/`. The runner fails the entry with that sentence, and `matchval` raises the port's error with it, or answers no in the ports that cannot raise there. One text measured is `a`, then `x` many times, then `b`. PCRE, which the PHP and Elixir ports hand a pattern to, gives up on a match that backtracks past its limits: on `/(a\|x)*b/` and `/^a(x\|y)*b$/` against that text from 8,193 and 8,194 units in PHP, though not against a million in Elixir, and on `/^(.*;){n}$/` against `ab;` written n times from 57 units in PHP and from 63 in Elixir. It also compiles a pattern only up to a size of its own, the same in both, so that `/^(\w\s){595}$/`, `/^(\bx ){361}$/`, and a row of 32,761 letters are the largest of their shapes that it takes (PHP 8.3.6, 8.5.14, and 8.6.1, and Elixir 1.17.3 and 1.18.6 on OTP 27). `java.util.regex` uses the stack of the thread that calls it, so its limits move with that stack, and with how much of the engine the JVM has compiled by then. With the stack of 1 MB that Java 21 gives a thread on Linux, it gave up on the first two from 1,550 `x`, and from some 3,900 later in the same process, and on a source of `[ab]` from 14,736 of them. With a stack of 16 MB, it gave up on the first two from 27,520 `x`. `NSRegularExpression` answers no for the first two and for `/^(ax*)+b$/` against a million units (Swift 6.4.1 and 5.10.1 on Linux), though not against 100,000 (6.4.1). Go's `regexp` compiles up to some 3,355,443 instructions. A group of 3,347 branches of two letters with a count of 1000 is past that: the sentence is then `pattern the engine refuses: expression too large: /<source>/` (Go 1.24.7). Node compiles a row of 32,767 letters and no longer one, and Dart one of 32,766. On `/^a(x\|y)*b$/` against `a`, many `x`, and a `c`, Node gave up at 5,000,000 `x` and not at 4,000,000, and Dart at 2,000,000 and not at 1,000,000 (Node 22.23.5 and 24.22.3, Dart 3.14.4). Ruby's `Regexp` and .NET's `Regex` give up where the program sets a time limit for every match in the process: `Regexp.timeout`, and `REGEX_DEFAULT_MATCH_TIMEOUT` (Ruby 3.3.6, .NET 8.0.34). Node gives up on a match in silence as well, and the answer is then no: `/^(.*;){n}$/` is true of `ab;` written n times at every n, and was answered yes at n = 31, and no at 32 and at 40 (Node 22.23.5). Dart was not asked that one. Against a million units of the first text, Go, Dart, TypeScript, JavaScript, Ruby, and C#, and every port but boru that this row does not name, find the match of the first two and of `/^(ax*)+b$/`. No entry of the corpus reaches any of these limits. |
| Zig | Error values carry no payload, so failures are returned as messages - there is no `OmniError`. For the same reason, spec-load refusals ([2.7](#27-format-versions)) surface as distinct typed errors (`error.MalformedOmniVersion`, `error.UnsupportedSpecVersion`, `error.MalformedOmniRequires`, `error.UnsupportedCapability`) rather than the canonical message strings. The failure modes are one-for-one; only the rendering differs. |
| Lean | Checks are pure: failures are returned as `Except String`, so there is no `OmniError`. The gate and the matcher of a pattern hold functions written with `partial def`: they end, and Lean is not asked to prove it. |
| Clojure, Elixir, Scala, Lean | Map key order is not preserved (or is sorted). Order is never significant for equality. |
| OCaml, Haskell | An exception carries no message by default: OCaml registers a printer, Haskell defines `show`. |
| OCaml | `all` and `wait` are optional arguments of `runsetflags` and `runsetflags_args` (`~all:true`, `~wait:...`), not fields of `flags`, so a `flags` record written as a literal still compiles. |
| Haskell | `all` and `wait` are the `RunFlags` record (`defaultRunFlags` is both off), passed through `runsetWith` and `runsetWithArgs`, not fields of `Flags`, so a `Flags` record written as a literal still constructs in full. |
| Scala | The `wait` flag is the `Flags` field `waits`: `wait` is a final method of `java.lang.Object`, which a case-class field cannot shadow. |
| Go, Rust, C, Zig, Swift, Lean | A provider hook returns a plain value and has no way to fail: a panic or an abort is a crash, not an error. So the case in [3](#3-runner-semantics) step 5, a hook that raises, cannot arise, and these ports carry no test for it. |
| Go, Perl, Lua, Rust, Elixir | The `wait` flag's keys are checked in sorted order, not insertion order. When several of its ids are wrong, the first one named can differ. |
| PHP | An array is a value, not an object, and a PHP reference shows its target only while a second name holds it, so `jsonstr` has no cycle guard: an array that reaches itself through a reference exhausts memory rather than rendering `"[Circular]"`. `match` reads its base directly and `errify` keeps an error-shaped array, as canonical. |
| Haskell | A value tied in a knot (`let ctx = JMap [("self", ctx)]`) is cyclic, but pure code cannot tell it from an infinite tree, so `jsonstr` renders it without end. A spec value is never built that way. |
| Rust, C++, Swift, Scala, Clojure, Elixir, Lean | A value owns its children or is immutable, so it cannot reach itself: `jsonstr` carries no cycle guard because no cycle can arise. In Rust, C++, Zig, OCaml, Haskell, Lean and C, `errify` receives a message ([4](#4-the-provider)), and in Swift, Scala and Kotlin a subject can throw only an error type, so an error-shaped map never reaches it there. |
| C, Zig, OCaml | `jsonstr` distinguishes ancestors by address: the node pointer in C, the address of the storage a copied array or object header shares in Zig, and physical equality in OCaml, where a recursive value definition builds the cycle. |
| boru | One `none` plays both JSON null and "no value", so under `null: false` an entry with no `out` is satisfied by a null result as well as by no result - canonical `deepequal` holds those apart (*"undefined and null are distinct"*) and reports a mismatch for the first. Under `null: true` the question does not arise: both sides become `__NULL__` first. The port is out of the test sweep until its engine has a release, and carries no gate: it has no `checkpattern`. A want of more than two characters with a slash at each end is a pattern there, whether or not a line end stands between them, and its source goes as written to `mini re`, whose engine is RE2. So a pattern outside the subset ([2.8](#28-patterns)) is not refused: what boru answers for any pattern, inside the subset or outside it, is RE2's reading of the source. A text is lowered by `StringUtil.lower` and a map's keys are ordered by boru's `sort`; neither was measured against the canonical. |

**Why a pattern is held to a subset.** A `/pattern/` used to go to each
port's own engine as written, and no two of those engines read the same
language. One source was a count in one port and a text in the next, a
class took a letter past ASCII in some and not in others, and a text was
matched by code point, by byte, or by UTF-16 unit. A spec could pass in
one port and fail in another with neither being wrong by its own rules.

The subset of [2.8](#28-patterns) is what can be made to mean one thing
everywhere. TypeScript, JavaScript, and Dart hand the source to `RegExp`,
whose language the subset is cut from. Python, Perl, Ruby, PHP, Elixir,
Go, Java, Kotlin, Scala, Clojure, C#, and Swift write a new pattern for
their language's engine from the parsed source, so that no engine's own
reading of an escape, a class, or a brace reaches the answer. C, C++,
Rust, Zig, Haskell, Lean, Lua, and OCaml have no engine that will do, and
carry one small matcher that walks the text once and never backtracks.
What is outside the subset is refused and not matched, because a refusal
is the same in every port and a guess is not.

Everything else - entry semantics, sentinels, match rules, flag behaviour,
failure text - is *intended* to be identical across all twenty-four ports,
and the Fibonacci suite proves it **only for the cases the corpus actually
exercises**.

That qualifier is the whole claim, and it is the limit of what is
checked. It is narrower than it may first appear, in two stacked ways.
First, the corpus is JSON, so a value JSON has no literal for cannot appear
in an entry at all, and port behaviour on such a value is unproven by
construction. Second - and this is the larger gap - `fib.aon` is a finite
set of entries, not an enumeration of JSON: a port can diverge on a
perfectly JSON-expressible value, magnitude, or nesting shape that simply is
not in the corpus, and every suite stays green. `tools/check_parity.py` does not close the gap either: it is
a NAME check by design and says so in its own docstring - it confirms each
canonical identifier appears as a token in a port's source, and a port
whose `deepequal` was `return true` would pass it.

**NaN is the worked example.** `deepequal(NaN, NaN)` must be `true` -
deepequal is structural, not IEEE - and six ports silently disagreed:
`php`, `ruby`, `lua`, `perl`, `clojure`, and `zig`. Every suite stayed
green throughout, because `spec/fib.json` contains no NaN and cannot: JSON
has no NaN literal, and the sentinel set (`__NULL__`, `__UNDEF__`,
`__EXISTS__`) has no member for it. Ruby was the sharpest case - it returned `true` for
`deepequal(Float::NAN, Float::NAN)` and `false` for two *distinct* NaNs,
because `Float::NAN` is a single constant object caught by an identity
fast-path. A test written the obvious way would have passed and proved
nothing.

The divergence is fixed. The structural point is not: where neither the
corpus nor the name check reaches, ports can drift silently. The ports' own
suites call `deepequal` on NaN and `jsonstr` on a map built in code, and a
few values beside them. The rest of the utility surface, `clone`,
`getpath`, `walk`, `stringify`, and `pathify`, is exercised for the most
part through JSON-expressible values alone.
