# omni - Go

Go port of the canonical TypeScript implementation.

```sh
go test -count=1 ./...
```

`-count=1` turns the test cache off. The corpus is outside the module, so
the cache does not see a change to it, and `go test ./...` would answer
from an earlier run.

## Use

```go
provider := &omni.Provider{
    Subject: func(name string) omni.Subject { return subjects[name] },
}

runner, err := omni.MakeRunner("spec/fib.json", provider)
R, err := runner("fib", nil)

if err := R.RunSet(R.Set("basic"), FIB); nil != err {
    t.Fatal(err)
}
if err := R.RunSetFlags(R.Set("nulls"), omni.Flags{"null": false}, FIBINFO); nil != err {
    t.Fatal(err)
}
```

Go has no exceptions, so a failing check is **returned**, as an
`*omni.OmniError`. Check `omni.IsOmniError(err)` to tell a test failure
from a spec error.

A subject is `func(args ...any) (any, error)`. A panic inside a subject is
recovered and treated as an error, so a spec can pin panicking behaviour
with `err`.

## Layout

| File | Contents |
|---|---|
| `omni.go` | the runner |
| `util.go` | clone, deep equality, path lookup, walk, stringify |
| `pattern.go` | the gate of the pattern subset, `CheckPattern`, and the pattern `regexp` is given |
| `fib/fib.go` | the system under test |
| `fib_test.go` | the shared conformance suite |
| `ext_test.go` | the extended corpus, with every group of its `pattern` section |
| `pattern_test.go` | what the corpus cannot hold about a pattern |

`omni.go` calls into `pattern.go`, so a consumer that copies this port's files
takes that file too.

## Notes

- Standard library only (`encoding/json`, `regexp`).
- Results are normalised through `FixJson`, which converts any Go container
  - including `[]int` or `map[string]int` - into the JSON model by
  reflection, so subjects can return natural Go types.
- Numbers compare by value across every numeric type: `int(5)`,
  `int64(5)` and `float64(5)` are equal. A `json.Number`, which a spec
  decoded with `json.Decoder.UseNumber` holds, is a number too: it equals
  `float64(5)` and prints unquoted, as `5`.
- `encoding/json` does not preserve map key order; order is never
  significant for equality, and `JsonStr` sorts keys for messages. It
  sorts them by UTF-16 unit, as the canonical does, and not by byte: a key
  that starts past the BMP stands before one that starts at U+FFEE.
- A `/pattern/` want is matched by `regexp`, after `CheckPattern` has
  taken its source. `regexp` is RE2 and reads a pattern its own way, so it
  is never given the author's source: the port writes a pattern from what
  the gate read, each character by number and each class as its ranges.
  A source outside the subset is refused with one sentence.
  `CheckPattern` returns it, `MatchVal` answers `false`, and the runner
  fails the entry with it. The subset is in `DOCS.md`, section 2.8.
- `regexp` bounds the size of a compiled pattern, and the gate does not.
  A source of some ten thousand units can pass that bound with a count of
  1000, inside the subset. The runner fails such an entry with the
  engine's reason, and `MatchVal` answers `false`.
- A pattern and a text are read by UTF-16 unit, as the canonical reads
  them, so a character past the BMP is two and `.` takes one half of it.
  Bytes that are no UTF-8 are read as JavaScript's decoder reads them: one
  U+FFFD for each ill-formed run. A text want is searched for by its bytes,
  as they are.
