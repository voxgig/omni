# omni - Scala

Scala 3 port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```scala
val provider = Provider(subject = Some(name => subjects.get(name)))

val R = Runner.makeRunner(specpath, provider).runner("fib")

R.runset(R.set("basic"), Some(FIB))
R.runsetflags(R.set("nulls"), Flags.nonull(), Some(FIBINFO))
```

A failing check throws `OmniError`, which ScalaTest and munit report as a
failure. `test/Main.scala` is a dependency-free harness so that `make test`
needs no sbt.

A subject is `List[Json] => Json`.

## Layout

| File | Contents |
|---|---|
| `src/Runner.scala` | the runner |
| `src/Util.scala` | clone, deep equality, path lookup, walk, stringify |
| `src/Json.scala` | the JSON value model and parser |
| `src/Subset.scala` | the pattern subset: the gate behind `checkpattern`, and the translator for `java.util.regex` |
| `test/Fib.scala` | the system under test |
| `test/Main.scala` | the shared conformance suite |

`src/Runner.scala` calls into `src/Subset.scala`, so a consumer that copies
this port's files takes that file too.

## Notes

- Standard library only. `Json` is an `enum` with its own parser; maps are
  `ListMap`, so key order is insertion order.
- A `/pattern/` want is matched by `java.util.regex` with no flag, after
  `Runner.checkpattern` has taken its source. `Subset.scala` writes the
  source again for that engine, and hands it the text with each half of a
  character past the BMP as a character of its own, so that a pattern and
  a text are read by UTF-16 unit, as in the canonical. A source outside
  the subset is refused with one sentence: `Runner.matchval` throws it in
  an `OmniError`, and the runner fails the entry with it. The subset is in
  `DOCS.md`, section 2.8.
- `java.util.regex` uses the stack of the thread that calls it, and can run
  out of it on a long pattern or a long text. `matchval` and the runner then
  answer in the same way, with `pattern the engine refuses: /<source>/`. A
  thread with a larger stack goes further.
- Values are immutable throughout: the runner rebuilds an entry rather than
  mutating it, which is why `runsetflags` threads the entry through.
- The Scala 3 launcher is a project runner, so `make test` uses
  `scala run --classpath build --main-class ...`.
