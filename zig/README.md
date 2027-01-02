# omni - Zig

Zig 0.16 port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```zig
const runner = try omni.makeRunner(alloc, io, path, provider);
const pack = try runner.runner("fib", null);

if (try pack.runset(pack.set("basic"), &FIB)) |failure| {
    std.debug.print("{s}\n", .{failure});
}
```

Zig has no exceptions, and its error values carry no payload, so a failing
check is **returned** as a message (`?[]const u8`, null when the set
passes). A subject reports failure the same way, with
`SubjectResult{ .err = message }`.

Zig has no closures either, so a `Subject` is a function pointer plus its
own `data` pointer - the same shape as the C port.

## Memory

Everything the runner allocates comes from the allocator passed to
`makeRunner`. Use an arena and free it once at the end; that is exactly the
shape of a test run.

## Layout

| File | Contents |
|---|---|
| `src/omni.zig` | the runner, plus clone/deep equality/path lookup/walk/stringify |
| `src/regex.zig` | the gate of the pattern subset: `checkpattern`, and the engine that matches a pattern |
| `test/fib.zig` | the system under test |
| `test/run.zig` | the shared conformance suite |

## Notes

- `std.json` provides parsing and the value model. Zig's standard library
  has no regular expressions, so the port carries its own engine.
- A `/pattern/` want is matched by that engine, after `checkpattern` has
  taken its source. The engine reads the pattern and the text as UTF-16
  units, as a `RegExp` with no flag does: a character past ASCII is its
  one or two units, not its bytes. It reads a text once, from left to
  right, holding the set of steps the pattern could be at, with no
  recursion on the text and no backtracking. A source outside the subset
  is refused with one sentence: `matchval` and `regex.find` answer no,
  `checkpattern` returns the sentence, and the runner fails the entry
  with it. The subset is in `DOCS.md`, section 2.8.
- A text that is not UTF-8 is read by the rule of the WHATWG decoder: a
  run of bytes that is no character is one U+FFFD, and the byte that
  ended the run is read again. A byte order mark is a character and is
  kept.
- A Zig build with safety checks ends a program that reads past the end
  of a slice or overflows an integer. The engine checks every index it
  takes from a pattern or a text, and reads a count digit by digit,
  refusing it at its fifth digit, so neither a pattern nor a text can end
  the program that way.
- `jsonstr` writes the keys of a map in the order of their UTF-16 units,
  as the canonical does, which puts a key past the BMP before one from
  U+E000 up.
- `std.json` keeps the text of a number that is not finite, or is whole and
  past 64 bits, as `.number_string`. `isnum` takes one for a number, and
  `asnum` gives the double that its text spells, so a subject may hand one
  back. `loadspec` makes each a `.float`.
- Absence is the Zig optional: `?Json` with `null` meaning absent, as
  distinct from `Json{ .null = {} }`, a JSON null.
- Zig 0.16 needs cross-directory imports declared as named modules, so the
  Makefile builds with `--dep omni -Mroot=... -Momni=...`.
