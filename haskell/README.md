# omni - Haskell

Haskell port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```haskell
pack <- makeRunner specpath (fibprovider 0) "fib"

runset pack (packSet pack "basic") (Just fibsub)
runsetflags pack (packSet pack "nulls") nonullFlags (Just fibinfosub)
```

A failing check throws `OmniError`, which hspec and tasty report as a
failure. `test/Run.hs` is a dependency-free harness so that `make test`
needs no cabal or stack project.

A subject is `[Json] -> IO Json`, reporting failure by throwing.

## Layout

| File | Contents |
|---|---|
| `src/Omni.hs` | everything: value model, parser, utilities, the pattern gate and engine, runner |
| `test/Fib.hs` | the system under test |
| `test/Run.hs` | the shared conformance suite |

## Notes

- **base only** - no aeson, no regex-tdfa: the port carries its own JSON
  parser and its own pattern engine.
- A `/pattern/` want is matched by that engine, after `checkpattern` has
  taken its source. The engine matches by UTF-16 unit, as a `RegExp` with
  no flag does: a `Char` past the BMP is two units, so `.` takes half of
  it, and `\w` does not match `é`. A `String` can also hold half of such a
  character: in a text it is a unit like any other, and in a pattern it
  is refused. The engine reads a text once, from left to right, holding
  the set of steps the pattern could be at: it does not backtrack, and a
  longer text takes no more stack. A source outside the subset is refused
  with one sentence: `checkpattern` gives it, `matchval` and `regexFind`
  answer no, and the runner fails the entry with it. The subset is in
  `DOCS.md`, section 2.8.
- `jsonstr` writes the keys of a map in the order of their UTF-16 units,
  as the canonical does, which puts a key past the BMP before one from
  U+E000 up.
- `test/Run.hs` writes its report as UTF-8 whatever the locale, so a
  failed entry that holds a character past ASCII is reported where the
  locale is `C`. `make test` runs the suite a second time there.
- A subject's message is `displayException`, so a custom exception should
  define `show` to return the message (as `FibError` does).
- `Absent` is a constructor of the `Json` type, so "absent" and "null" are
  distinct by construction.
