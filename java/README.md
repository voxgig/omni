# omni - Java

Java port of the canonical TypeScript implementation. JDK only.

```sh
make test
```

## Use

```java
Runner.Provider provider = new Runner.Provider();
provider.subject = subjects::get;

RunPack R = Runner.makeRunner(specpath, provider).runner("fib");

R.runset(R.set("basic"), FIB);
R.runsetflags(R.set("nulls"), Runner.flags("null", false), FIBINFO);
```

A failing check throws `Runner.OmniError`, a `RuntimeException`, which
JUnit reports as a failure. `test/FibTest.java` is a dependency-free
harness so that `make test` needs no Maven or Gradle.

A subject is `Object call(Object... args) throws Exception`.

## Layout

| File | Contents |
|---|---|
| `src/com/voxgig/omni/Runner.java` | the runner |
| `src/com/voxgig/omni/Util.java` | clone, deep equality, path lookup, walk, stringify |
| `src/com/voxgig/omni/Json.java` | the JSON parser |
| `src/com/voxgig/omni/Subset.java` | the pattern subset: the gate behind `checkpattern`, and the translator for `java.util.regex` |
| `test/Fib.java` | the system under test |
| `test/FibTest.java` | the shared conformance suite |

`Runner.java` calls into `Subset.java`, so a consumer that copies this port's
files takes that file too.

## Notes

- No Gson, no Jackson, no JUnit. `Json.java` parses into
  `LinkedHashMap` / `ArrayList` / `String` / `Double` / `Boolean` / `null`.
- Numbers compare by `doubleValue()`, so `Long`, `Integer` and `Double`
  results all work; `Util.numstr` prints `5.0` as `5` so that messages
  match the other ports.
- Absence is `Json.ABSENT`; `getpath` returns it for a missing step.
- A `/pattern/` want is matched by `java.util.regex` with no flag, after
  `Runner.checkpattern` has taken its source. `Subset.java` writes the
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
