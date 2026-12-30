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
| `lib/runner.ex` | the runner |
| `lib/util.ex` | clone, deep equality, path lookup, walk, stringify |
| `lib/json.ex` | the JSON parser |
| `lib/fib.ex` | the system under test |
| `test/run.exs` | the shared conformance suite |

## Notes

- No Jason, no Poison: `json.ex` parses into native maps (string keys),
  lists, floats, booleans and nil. Elixir gained a built-in JSON module
  only in 1.18; omni supports older releases too.
- `Regex` provides `/pattern/` matching, over the bytes of the text. Its
  `\w` and `\b` take the letters of Latin-1, where the canonical port takes
  ASCII's alone, so the runner spells those two out before a pattern is
  compiled: `\w` does not match `é`.
- Erlang has no infinite float. A number past the double range, such as
  `1e999`, which the canonical reads as `Infinity`, is read as the whole
  number 2^1024, or its negative. It is a number, every float is below it,
  it equals only itself, and `jsonstr` writes it `null`, as it writes any
  whole number that large. Arithmetic that mixes it with a float raises.
- Absence is the `:"$omni_absent"` atom; `nil` is a real JSON null.
