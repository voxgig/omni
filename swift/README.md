# omni - Swift

Swift port of the canonical TypeScript implementation.

```sh
swift build && ./.build/debug/omnitest
```

## Use

```swift
let provider = Provider(subject: { name in subjects[name] })

let R = try makeRunner(specpath, provider).runner("fib")

try R.runset(R.set("basic"), FIB)
try R.runsetflags(R.set("nulls"), Flags.nonull(), FIBINFO)
```

A failing check throws `OmniError`, which XCTest reports as a failure.
`Sources/OmniTest/main.swift` is a dependency-free harness so that
`make test` needs no test target.

A subject is `([Json]) throws -> Json`.

## Layout

| File | Contents |
|---|---|
| `Sources/Omni/Runner.swift` | the runner |
| `Sources/Omni/Util.swift` | clone, deep equality, path lookup, walk, stringify |
| `Sources/Omni/Json.swift` | the JSON value model and parser |
| `Sources/Omni/Pattern.swift` | the gate of the pattern subset, and the pattern `NSRegularExpression` is given |
| `Sources/OmniTest/Fib.swift` | the system under test |
| `Sources/OmniTest/main.swift` | the shared conformance suite |
| `Sources/OmniTest/Ext.swift` | the extended corpus, with every group of its `pattern` section |
| `Sources/OmniTest/Pattern.swift` | what the corpus cannot hold about a pattern and a map's keys |

`Sources/Omni/Runner.swift` calls into `Sources/Omni/Pattern.swift`, so a
consumer that copies this port's files takes that file too.

## Notes

- The port carries its own `Json` enum and parser rather than using
  `JSONSerialization`, whose `NSNumber` bridge does not keep booleans and
  numbers distinct on every platform.
- The parser reads its text by Unicode scalar, so CR LF line ends and a
  string that begins with a combining mark read as JSON reads them. It
  takes JSON's grammar for a number, and refuses a raw control character
  in a string.
- A `/pattern/` want is matched by `NSRegularExpression` (Foundation),
  after `checkpattern` has taken its source. The engine reads a pattern
  its own way, and its `\d`, `\w` and `\b` take every digit and letter
  Unicode has, so it is never given the author's source. The port writes
  a pattern from what the gate read, each character by number and each
  class as its ranges: `\w` does not match `é`.
- A source outside the subset is refused with one sentence. `checkpattern`
  returns it, and `nil` for a source inside. `matchval` returns a `Bool`
  and nothing else, so it answers `false` for such a want, and the runner
  fails the entry with the sentence. The subset is in `DOCS.md`,
  section 2.8.
- A pattern and a text are read by UTF-16 unit, as the canonical port
  reads them, where a `String` counts graphemes. A want is a pattern by
  its first unit and its last, and `.` takes one half of a character past
  the BMP.
- `jsonstr` writes a map's keys in the order of their UTF-16 units. Keys
  and texts are compared by scalar, and a text want is searched for by its
  bytes, so two spellings of one letter are two keys and two texts: a
  `String`'s own `==` takes `é` and `e` with a combining accent for one.
- `Json.absent` is a case of the value model, so "absent" and "null" are
  distinct by construction.
