# omni - C

C99 port of the canonical TypeScript implementation.

```sh
make test
```

Builds with `-Wall -Wextra -Werror`.

## Use

```c
omni_pool *pool = omni_pool_new();
char *err = NULL;

omni_runner *runner = omni_make_runner(pool, "spec/fib.json", NULL, provider, &err);
omni_runpack *pack = omni_runner_run(runner, "fib", NULL, &err);

if (0 != omni_runset(pack, omni_set(pack, "basic"), subject, &err)) {
  printf("%s\n", err);
}

omni_pool_free(pool);
```

C has no exceptions: `omni_runset` returns non-zero and sets `*errout` to
the failure message. A subject returns `omni_result { val, err }` - a
non-NULL `err` is the message an `err` expectation matches.

## Memory

Every value comes from an `omni_pool` and is freed by one
`omni_pool_free`. Nothing else needs freeing, and nothing is freed twice.
A test runner is exactly the workload an arena suits: allocate freely,
release once at the end.

## Layout

| File | Contents |
|---|---|
| `src/omni.h` | the public API |
| `src/runner.c` | the runner |
| `src/util.c` | clone, deep equality, path lookup, walk, and the pattern subset: its gate, `omni_checkpattern`, and the engine that matches a pattern |
| `src/json.c` | the pool allocator, JSON value model, parser and printer |
| `test/fib.c` | the system under test |
| `test/run.c` | the shared conformance suite |

## Notes

- The library is C99 and its standard library alone. No third-party
  libraries.
- A `/pattern/` want is matched by the port's own engine, after
  `omni_checkpattern` has taken its source. The engine reads the pattern
  and the text as UTF-16 units, as a `RegExp` with no flag does: a
  character past ASCII is its one or two units, not its bytes. It reads a
  text once, from left to right, holding the set of steps the pattern
  could be at, with no recursion on the text and no backtracking. A
  source outside the subset is refused with one sentence:
  `omni_matchval` answers no, and the runner fails the entry with the
  sentence. The subset is in `DOCS.md`, section 2.8.
- A text that is not UTF-8 is read by the rule of the WHATWG decoder: a
  run of bytes that is no character is one U+FFFD, and the byte that
  ended the run is read again. A byte order mark is a character and is
  kept.
- There is no `OmniError` type - failures are messages. This is the one
  documented parity exemption (see `tools/check_parity.py`).
- `OMNI_ABSENT` is a value type, so "absent" and "null" are distinct.
- A string is NUL-terminated, so the parser refuses a `\u0000` escape
  rather than drop it. A lone surrogate escape is refused too, as in the
  other UTF-8 ports; see `DOCS.md`, per-port variance.
- A number is read and written with `.`, in the fewest digits that read
  back, whatever the process's locale, and a text `err` expectation
  ignores the case of ASCII letters only. A pattern matches the same text
  whatever the process's locale, and the engine leaves the locale alone.
  `make test` runs the suite a second time in a locale with a decimal
  comma, which `tools/comma_locale.sh` builds where the system has none.
- `omni_jsonstr` writes the keys of a map in the order of their UTF-16
  units, as the canonical does, which puts a key past the BMP before one
  from U+E000 up.
