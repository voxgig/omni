# omni - F#

F# port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```fsharp
open Voxgig.Omni

let provider = { Provider.Empty with Subject = subjects.TryFind }

let R = (Runner.makeRunner specpath provider).Run "fib"

R.RunSet(R.Set "basic", FIB)
R.RunSetFlags(R.Set "nulls", Flags.NoNull, FIBINFO)
```

A failing check raises `OmniError`, which xUnit, NUnit, and MSTest all
report as a failure. `test/Main.fs` is a dependency-free harness so that
`make test` needs no test package.

A subject is an `obj[] -> obj`. A function of any other shape is wrapped
where it is handed over:

```fsharp
let FIB: Subject = fun args -> fib (Convert.ToInt32 args[0])
```

## Layout

| File | Contents |
|---|---|
| `src/Util.fs` | clone, deep equality, path lookup, walk, stringify, JSON parsing |
| `src/Runner.fs` | the runner |
| `test/Fib.fs` | the system under test |
| `test/Suite.fs` | the shared conformance suite |
| `test/Ext.fs` | format version 1, `all`, and `wait` |
| `test/Live.fs` | live objects, cycles, numbers, and text |
| `test/Main.fs` | the harness, and the checks that the runner can fail |

## Notes

- .NET and `FSharp.Core` only: `System.Text.Json` for reading,
  `System.Text.RegularExpressions` for `/pattern/` matching.
- .NET reads `\d`, `\w`, `\s`, `\b`, `.`, and `$` differently from the
  canonical port: its `\w` takes every letter Unicode has, for example. So
  the runner spells them out before `Regex` compiles a pattern.
- A JSON map is a `Dictionary<string, obj>` and a JSON list a `List<obj>`.
  A subject may return any dictionary with string keys and any sequence, so
  an F# list, array, or `Map` result works as it is.
- Numbers are compared by `double` value, so `int`, `int64` and `double`
  results all work.
- Absence is the `Absent.Mark` singleton; `getpath` returns it for a
  missing step. A subject with no result returns it too, because `()` is
  null at run time.
- An error is matched on its `Message`. An `exception` declaration's is the
  whole value, `FibError "negative index: -1"`, unless it overrides it, as
  `test/Fib.fs` does.
- `Runner.match` is written with its name in double backticks, because
  `match` is a keyword.
- `make test` runs the built binary rather than `dotnet run`, which
  forwards its own trailing flags to the program as arguments.
