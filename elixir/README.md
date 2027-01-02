# omni - Elixir

Elixir port of the canonical TypeScript implementation.

```sh
make test
```

## Use

```elixir
provider = %{subject: fn name -> subjects[name] end}

pack = Runner.make_runner(specpath, provider).("fib", nil)

pack.runset.(pack.set.("basic"), fib)
pack.runsetflags.(pack.set.("nulls"), %{null: false}, fibinfo)
```

A failing check raises `Voxgig.Omni.OmniError`, which ExUnit reports as a
failure. `test/run.exs` is a dependency-free harness so that `make test`
needs no mix project.

A subject is `fn args -> ... end` over a list of JSON values.

## Layout

| File | Contents |
|---|---|
| `lib/runner.ex` | the runner, and the pattern subset: the gate `checkpattern`, and the pattern `:re` is handed |
| `lib/util.ex` | clone, deep equality, path lookup, walk, stringify |
| `lib/json.ex` | the JSON parser |
| `lib/fib.ex` | the system under test |
| `test/run.exs` | the shared conformance suite |

## Notes

- No Jason, no Poison: `json.ex` parses into native maps (string keys),
  lists, floats, booleans and nil. Elixir gained a built-in JSON module
  only in 1.18; omni supports older releases too.
- Erlang's `:re` matches a `/pattern/`, though never the one the author
  wrote. `Runner.checkpattern` takes the source first: one outside the
  subset is refused with one sentence, which `matchval` raises as an
  `OmniError`. From a source inside it the runner writes a new pattern, with
  every class as explicit ranges, and reads the text by UTF-16 code unit. So
  `^` and `$` are the two ends of the text, `\w` does not match `é`, and `.`
  takes half of a character past the BMP.
- A text is a binary, read as UTF-8. A pattern reads a run of bytes that is
  no UTF-8 as one U+FFFD, as a browser does, and a text want is searched
  for by its bytes, as they are.
- `:re` compiles a pattern up to a size of its own, and gives up on a match
  that backtracks too often. Either one is an error, whose message says
  `pattern the engine refuses`, and never a no.
- Erlang has no infinite float. A number past the double range, such as
  `1e999`, which the canonical reads as `Infinity`, is read as the whole
  number 2^1024, or its negative. It is a number, every float is below it,
  it equals only itself, and `jsonstr` writes it `null`, as it writes any
  whole number that large. Arithmetic that mixes it with a float raises.
- Absence is the `:"$omni_absent"` atom; `nil` is a real JSON null.
