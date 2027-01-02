# omni - C++

Header-only C++17 port of the canonical TypeScript implementation.

```sh
make test
```

Builds with `-Wall -Wextra -Werror`.

## Use

```cpp
#include "omni.hpp"

auto provider = std::make_shared<omni::Provider>();
provider->subject = [](const std::string& name) { return subjects.at(name); };

omni::RunPack R = omni::makeRunner("spec/fib.json", provider).runner("fib");

R.runset(R.set("basic"), FIB);
R.runsetflags(R.set("nulls"), omni::Flags::nonull(), FIBINFO);
```

A failing check throws `omni::OmniError`, which Catch2 and GoogleTest both
report as a failure. `test/run.cpp` is a dependency-free harness so that
`make test` needs no test framework.

A subject is `std::function<Json(const std::vector<Json>&)>`, and reports
failure by throwing - `what()` is the message an `err` expectation matches.

## Layout

| File | Contents |
|---|---|
| `src/omni.hpp` | the runner (include this) |
| `src/pattern.hpp` | the gate of the pattern subset: `checkpattern`, and the engine that matches a pattern |
| `src/util.hpp` | clone, deep equality, path lookup, walk, stringify |
| `src/json.hpp` | the JSON value model and parser |
| `test/fib.hpp` | the system under test |
| `test/run.cpp` | the shared conformance suite |

`src/omni.hpp` includes `src/pattern.hpp`, so a consumer that copies this
port's files takes that file too.

## Notes

- Standard library only - no nlohmann/json, no Boost.
- A `/pattern/` want is matched by the port's own engine, after
  `omni::checkpattern` has taken its source. The engine reads the pattern
  and the text as UTF-16 units, as a `RegExp` with no flag does: a
  character past ASCII is its one or two units, not its bytes. It reads a
  text once, from left to right, holding the set of steps the pattern
  could be at, with no recursion on the text and no backtracking. A
  source outside the subset is refused with one sentence: `matchval`
  throws an `OmniError` that holds it, and the runner fails the entry
  with it. The subset is in `DOCS.md`, section 2.8.
- A text that is not UTF-8 is read by the rule of the WHATWG decoder: a
  run of bytes that is no character is one U+FFFD, and the byte that
  ended the run is read again. A byte order mark is a character and is
  kept.
- `omni::Json` has value semantics: copy, compare and pass by value.
  Maps preserve insertion order (`std::vector<std::pair<...>>`), and
  `jsonstr` sorts keys for messages, in the order of their UTF-16 units,
  as the canonical does: a key past the BMP comes before one from U+E000
  up.
- `Json::Type::Absent` is a variant of the value model, so "absent" and
  "null" are distinct by construction.
- A number is read and written with `.`, in the fewest digits that read
  back, whatever the process's locale, and a text `err` expectation
  ignores the case of ASCII letters only. A pattern asks no locale what
  a letter is, so it matches the same text whatever locale the program
  has set. `make test` runs the suite a second time in a locale with a
  decimal comma, which `tools/comma_locale.sh` builds where the system
  has none, along with a single-byte one that a test adopts. Where that
  one cannot be built, the test says that it was not run, and the last
  line counts it apart from the tests that passed.
