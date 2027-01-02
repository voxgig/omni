# omni - Lean 4

Lean 4 port of the canonical TypeScript implementation.

```sh
lake build && ./.lake/build/bin/omnitest
```

## Use

```lean
let pack ← makeRunner path (fibprovider 0.0) "fib"

match pack.runset (pack.set "basic") (some FIB) with
| .ok () => IO.println "ok"
| .error message => IO.println message
```

Lean's checks are pure, so a failing check is **returned** as
`Except.error message` rather than thrown. A subject reports failure the
same way: `Subject := List Json → Except String Json`.

## Layout

| File | Contents |
|---|---|
| `Omni.lean` | everything: value helpers, utilities, the pattern gate and engine, runner |
| `Fib.lean` | the system under test |
| `Main.lean` | the shared conformance suite |

## Notes

- `Lean.Data.Json` provides the value model and parser; the pattern engine
  is in-tree, because Lean's standard library has none.
- A `/pattern/` want is matched by that engine, after `checkpattern` has
  taken its source. The engine matches by UTF-16 unit, as a `RegExp` with
  no flag does: a `Char` past the BMP is two units, so `.` takes half of
  it, and `\w` does not match `é`. The engine reads a text once, from left
  to right, holding the set of steps the pattern could be at: it does not
  backtrack, and a longer text takes no more stack. A source outside the
  subset is refused with one sentence: `checkpattern` gives it, `matchval`
  and `regexFind` answer no, and the runner fails the entry with it. The
  subset is in `DOCS.md`, section 2.8.
- `jsonstr` writes the keys of a map in the order of their UTF-16 units,
  as the canonical does, which puts a key past the BMP before one from
  U+E000 up. `Lean.Json` holds them by code point.
- `Lean.Json` holds a number as a whole mantissa and an exponent, and Lean's
  `Json.parse` bounds neither. A number that a subject hands back with an
  exponent far out is zero at once: `asnum`, `jsonstr`, and `deepequal` do
  not raise ten to it.
- Absence is `Option Json` with `none` meaning absent, as distinct from
  `some Json.null`, a JSON null.
- The gate and the engine call themselves on the groups of a pattern, which
  nest no more than 50 deep, and on a list of steps. Those functions are
  written with `partial def`: they terminate, but not structurally, so
  Lean's termination checker is not asked to prove it.
- A `Provider` is recursive (a client hook yields another provider), so it
  is an `inductive` with hand-written accessors rather than a `structure`.
