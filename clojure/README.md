# omni - Clojure

Clojure port of the canonical TypeScript implementation.

```sh
clojure -M -m voxgig.omni.test.main
```

## Use

```clojure
(def provider {:subject (fn [name] (get subjects name))})

(def R ((runner/make-runner specpath provider) "fib"))

((:runset R) ((:set R) "basic") FIB)
((:runsetflags R) ((:set R) "nulls") {:null false} FIBINFO)
```

A failing check throws an `ExceptionInfo` carrying `:omni true`, which
clojure.test reports as an error. Use `runner/omni-error?` to tell a test
failure from anything else.

A subject is `(fn [args] ...)` over a vector of JSON values.

## Layout

| File | Contents |
|---|---|
| `src/voxgig/omni/runner.clj` | the runner |
| `src/voxgig/omni/util.clj` | clone, deep equality, path lookup, walk, stringify |
| `src/voxgig/omni/json.clj` | the JSON parser |
| `src/voxgig/omni/subset.clj` | the pattern subset: the gate behind `checkpattern`, and the translator for `java.util.regex` |
| `test/voxgig/omni/test/fib.clj` | the system under test |
| `test/voxgig/omni/test/main.clj` | the shared conformance suite |

`src/voxgig/omni/runner.clj` requires `src/voxgig/omni/subset.clj`, so a
consumer that copies this port's files takes that file too.

## Notes

- No `clojure.data.json`, no cheshire: `json.clj` parses into native maps
  (string keys), vectors, doubles, booleans and nil.
- `(= 5 5.0)` is false in Clojure, so `deepequal` compares numbers with
  `==`.
- Absence is the `::u/absent` keyword; `nil` is a real JSON null.
- A `/pattern/` want is matched by `java.util.regex` with no flag, after
  `runner/checkpattern` has taken its source. `subset.clj` writes the
  source again for that engine, and hands it the text with each half of a
  character past the BMP as a character of its own, so that a pattern and
  a text are read by UTF-16 unit, as in the canonical. A source outside
  the subset is refused with one sentence: `runner/matchval` throws it in
  an `omni-error`, and the runner fails the entry with it. The subset is
  in `DOCS.md`, section 2.8.
- `java.util.regex` uses the stack of the thread that calls it, and can run
  out of it on a long pattern or a long text. `matchval` and the runner then
  answer in the same way, with `pattern the engine refuses: /<source>/`. A
  thread with a larger stack goes further.
