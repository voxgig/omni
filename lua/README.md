# omni - Lua

Lua 5.4 port of the canonical TypeScript implementation.

```sh
lua5.4 test/run.lua
```

## Use

```lua
local runner = require('runner')

local provider = { subject = function(name) return subjects[name] end }

local R = runner.makeRunner(specpath, provider)('fib')

R.runset(R.set('basic'), FIB)
R.runsetflags(R.set('nulls'), { null = false }, FIBINFO)
```

A failing check raises an OmniError table, which busted or luaunit reports
as a failure. Use `runner.isomnierror(err)` to tell a test failure from a
subject error.

## Layout

| File | Contents |
|---|---|
| `src/runner.lua` | the runner |
| `src/util.lua` | clone, deep equality, path lookup, walk, stringify |
| `src/json.lua` | the JSON value model and parser |
| `src/regex.lua` | the gate of the pattern subset, and the engine that matches a pattern |
| `test/fib.lua` | the system under test |
| `test/run.lua` | the shared conformance suite |
| `test/ext.lua` | the extension corpus, its `pattern` section included |

## Notes

- **No dependencies at all.** Lua has neither JSON nor regular expressions
  (its patterns have no alternation or grouping), so the port carries both.
- Lua tables cannot hold `nil`, and cannot tell an empty list from an empty
  map. The value model is therefore explicit: `u.NULL` and `u.ABSENT` are
  sentinel values, and every container is tagged by `u.map{}` / `u.list{}`.
  A subject that returns a map or list must build it with those.
- A `/pattern/` want is matched by the port's own engine, after
  `runner.checkpattern` has taken its source. A Lua string is bytes: the
  engine reads a pattern and a text as UTF-8 and matches by UTF-16 unit,
  as a `RegExp` with no flag does, so `.` takes half of a character past
  the BMP and `\w` does not match `é`. A run of bytes that is no UTF-8 is
  read as one U+FFFD, as a browser's decoder reads it. The engine reads a
  text once, from left to right, holding the set of steps the pattern
  could be at, with no recursion on the text and no backtracking. A
  source outside the subset is refused with one sentence: `matchval`
  raises it in an OmniError, `regex.find` answers no, and the runner
  fails the entry with it. The subset is in `DOCS.md`, section 2.8.
- A text want ignores the case of the letters A to Z only, whatever the
  locale, as in the canonical: `string.lower` would follow the locale.
- A number is written with `.`, in the fewest digits that read back,
  whatever the process's locale. A pattern's classes and ranges go by
  the number of a UTF-16 unit, and so does the order `jsonstr` writes a
  map's keys in, as in the canonical, so neither follows the locale's
  letters or its collation. `make test` runs the suite a second time in
  a locale with a decimal comma, which `tools/comma_locale.sh` builds
  where the system has none, along with a single-byte one that a test
  adopts. Where neither the system nor the script has a single-byte
  one, that test prints that it was not run and why, and the summary
  counts it apart from the tests that passed.
