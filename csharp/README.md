# omni - C#

C# port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```csharp
var provider = new Provider { SubjectFor = name => subjects[name] };

RunPack R = Runner.MakeRunner(specpath, provider).Run("fib");

R.RunSet(R.Set("basic"), FIB);
R.RunSetFlags(R.Set("nulls"), Flags.NoNull(), FIBINFO);
```

A failing check throws `OmniError`, which xUnit, NUnit, and MSTest all
report as a failure. `test/Program.cs` is a dependency-free harness so that
`make test` needs no test package.

A subject is `delegate object Subject(params object[] args)`.

## Layout

| File | Contents |
|---|---|
| `src/Runner.cs` | the runner |
| `src/Util.cs` | clone, deep equality, path lookup, walk, stringify, JSON parsing |
| `src/Pattern.cs` | the gate of the pattern subset, and the pattern `Regex` is given |
| `src/Fib.cs` | the system under test |
| `test/Program.cs` | the shared conformance suite |
| `test/Ext.cs` | the extended corpus, with every group of its `pattern` section |
| `test/Pattern.cs` | what the corpus cannot hold about a pattern |

`src/Runner.cs` calls into `src/Pattern.cs`, so a consumer that copies this
port's files takes that file too.

## Notes

- BCL only: `System.Text.Json` for parsing,
  `System.Text.RegularExpressions` for `/pattern/` matching.
- A `/pattern/` want is matched by `Regex`, after `Runner.CheckPattern` has
  taken its source. `Regex` reads a pattern its own way, and its `\d`, `\w`
  and `\b` take every digit and letter Unicode has, so it is never given
  the author's source. The port writes a pattern from what the gate read,
  each character by number and each class as its ranges: `\w` does not
  match `é`.
- A source outside the subset is refused with one sentence.
  `Runner.CheckPattern` returns it, and `null` for a source inside,
  `Runner.MatchVal` throws it in an `OmniError`, and the runner fails the
  entry with it. The subset is in `DOCS.md`, section 2.8.
- Where the program gives `Regex` a time limit for the whole process,
  `REGEX_DEFAULT_MATCH_TIMEOUT`, a match that outlasts it is refused in the
  same way, with `pattern the engine refuses: /<source>/`.
- A C# string is UTF-16, as a JavaScript string is, so a pattern and a
  text are read by the same units. Half of a character past the BMP is a
  unit like any other in a text, and is refused in a source.
- Numbers are compared by `double` value, so `int`, `long` and `double`
  results all work.
- Absence is the `Absent` singleton; `GetPath` returns it for a missing
  step.
- `make test` runs the built binary rather than `dotnet run`, which
  forwards its own trailing flags to the program as arguments.
