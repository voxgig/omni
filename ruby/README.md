# omni - Ruby

Ruby port of the canonical TypeScript implementation.

```sh
ruby test/test_fib.rb
```

## Use

```ruby
require 'voxgig_omni'

provider = { subject: ->(name) { SUBJECTS[name] } }

R = VoxgigOmni.make_runner('spec/fib.json', provider).call('fib')

R[:runset].call(R[:spec]['basic'], FIB)
R[:runsetflags].call(R[:spec]['nulls'], { null: false }, FIBINFO)
```

A failing check raises `VoxgigOmni::OmniError`, which minitest, RSpec, and
Test::Unit all report as a failure.

## struct compatibility

[`lib/voxgig_omni/compat/struct.rb`](lib/voxgig_omni/compat/struct.rb)
exposes omni behind the exact runner API used by `voxgig/struct`'s Ruby
port, so that port switches over by changing one require:

```diff
-require_relative 'voxgig_runner'
+require_relative 'omni'
```

where `omni.rb` resolves the local omni checkout and mixes the shim into
struct's own `VoxgigRunner` namespace. The shim also translates the two
places where the ports' value models differ: struct's Ruby tests write
flags with string keys (`{ 'null' => false }`) where omni uses symbols,
and struct models absence with `VoxgigStruct::UNDEF` where omni uses
`VoxgigOmni::ABSENT`.

## Layout

| File | Contents |
|---|---|
| `lib/voxgig_omni/runner.rb` | the runner |
| `lib/voxgig_omni/pattern.rb` | the pattern subset: the gate `checkpattern`, and the pattern `Regexp` is handed |
| `lib/voxgig_omni/util.rb` | clone, deep equality, path lookup, walk, stringify |
| `lib/voxgig_omni.rb` | the public API |
| `lib/voxgig_omni/compat/struct.rb` | drop-in replacement for struct's runner |
| `test/fib.rb` | the system under test |
| `test/test_fib.rb` | the shared conformance suite |

`lib/voxgig_omni/runner.rb` requires `lib/voxgig_omni/pattern.rb`, so a
consumer that copies this port's files takes that file too.

## Notes

- Standard library only (`json`, `minitest`).
- Spec data uses string keys; flags and the provider use symbol keys, which
  is the idiomatic Ruby split between data and options.
- Absence is the `VoxgigOmni::ABSENT` singleton - `nil` means a real JSON
  null.
- `Regexp` matches a `/pattern/`, though never the one the author wrote.
  `VoxgigOmni::Runner.checkpattern` takes the source first: one outside
  the subset is refused with one sentence, which `matchval` raises as a
  `VoxgigOmni::OmniError`. From a source inside it the runner writes a new
  pattern, with every class as explicit ranges, and reads the text by
  UTF-16 code unit. So `^` and `$` are the two ends of the text, `\w` does
  not match `é`, and `.` takes half of a character past the BMP.
- Where the program sets `Regexp.timeout`, a match that outlasts it is
  refused in the same way, with `pattern the engine refuses: /<source>/`.
- A text is its bytes, read as UTF-8 whatever encoding the String names.
  A pattern reads a run of bytes that is no UTF-8 as one U+FFFD, as a
  browser does, and a text want is searched for by its bytes, as they are.
  So a match on such a text answers and does not raise.
