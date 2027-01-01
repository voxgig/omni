# omni - OCaml

OCaml port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```ocaml
let pack = (make_runner specpath provider) "fib" None in
pack.runset (pack.set "basic") (Some fibsub);
pack.runsetflags (pack.set "nulls") nonull_flags (Some fibinfosub)
```

A failing check raises `Omni_error`, which alcotest and ounit report as a
failure. `test/run.ml` is a dependency-free harness so that `make test`
needs no opam install.

A subject is `json list -> json`, reporting failure by raising.

## Layout

| File | Contents |
|---|---|
| `src/omni.ml` | everything: value model, parser, utilities, the pattern gate and engine, runner |
| `test/fib.ml` | the system under test |
| `test/run.ml` | the shared conformance suite |

## Notes

- **No dependencies at all** - not even Str: the port carries its own JSON
  parser and its own pattern engine.
- A `/pattern/` want is matched by that engine, after `checkpattern` has
  taken its source. An OCaml string is bytes: the engine reads a pattern
  and a text as UTF-8 and matches by UTF-16 unit, as a `RegExp` with no
  flag does, so `.` takes half of a character past the BMP and `\w` does
  not match `é`. A run of bytes that is no UTF-8 is read as one U+FFFD, as
  a browser's decoder reads it. The engine reads a text once, from left to
  right, holding the set of steps the pattern could be at, with no
  recursion on the text and no backtracking. A source outside the subset
  is refused with one sentence: `matchval` raises it in an `Omni_error`,
  `regex_find` answers no, and the runner fails the entry with it. The
  subset is in `DOCS.md`, section 2.8.
- `jsonstr` writes the keys of a map in the order of their UTF-16 units,
  as the canonical does, which puts a key past the BMP before one from
  U+E000 up.
- The runner reads a subject's message with `Printexc.to_string`, so a
  custom exception should register a printer:
  `Printexc.register_printer (function Fib_error m -> Some m | _ -> None)`.
  That is the idiomatic OCaml way to give an exception a message.
- `Absent` is a constructor of the `json` type, so "absent" and "null" are
  distinct by construction.
