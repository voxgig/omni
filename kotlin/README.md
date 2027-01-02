# omni - Kotlin

Kotlin port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```kotlin
val provider = Provider(subject = { name -> subjects[name] })

val R = makeRunner(specpath, provider).runner("fib")

R.runset(R.set("basic"), FIB)
R.runsetflags(R.set("nulls"), Flags.nonull(), FIBINFO)
```

A failing check throws `OmniError`, which JUnit and kotlin.test report as a
failure. `test/Main.kt` is a dependency-free harness so that `make test`
needs no Gradle or Maven.

A subject is `(List<Json>) -> Json`.

## Layout

| File | Contents |
|---|---|
| `src/Runner.kt` | the runner |
| `src/Util.kt` | clone, deep equality, path lookup, walk, stringify |
| `src/Json.kt` | the JSON value model and parser |
| `src/Subset.kt` | the pattern subset: the gate behind `checkpattern`, and the translator for `java.util.regex` |
| `test/Fib.kt` | the system under test |
| `test/Main.kt` | the shared conformance suite |

`src/Runner.kt` calls into `src/Subset.kt`, so a consumer that copies this
port's files takes that file too.

## Notes

- No kotlinx.serialization, no Gson: `Json.kt` is a sealed class plus a
  small parser, which keeps booleans and numbers distinct by construction.
- A `/pattern/` want is matched by `java.util.regex` with no flag, after
  `checkpattern` has taken its source. `Subset.kt` writes the source again
  for that engine, and hands it the text with each half of a character
  past the BMP as a character of its own, so that a pattern and a text are
  read by UTF-16 unit, as in the canonical. A source outside the subset is
  refused with one sentence: `matchval` throws it in an `OmniError`, and
  the runner fails the entry with it. The subset is in `DOCS.md`, section
  2.8.
- `java.util.regex` uses the stack of the thread that calls it, and can run
  out of it on a long pattern or a long text. `matchval` and the runner then
  answer in the same way, with `pattern the engine refuses: /<source>/`. A
  thread with a larger stack goes further.
- `Json.Absent` is a variant of the value model, so "absent" and "null" are
  distinct.
