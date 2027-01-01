# omni - Rust

Rust port of the canonical TypeScript implementation.

```sh
cargo test
```

## Use

```rust
use std::rc::Rc;
use voxgig_omni::{make_runner, Flags, Json, Provider, Subject};

let provider = Provider {
    subject: Some(Rc::new(|name: &str| subjects(name))),
    ..Provider::default()
};

let runner = make_runner("spec/fib.json", provider)?;
let pack = runner.runner("fib", None)?;

pack.runset(&pack.set("basic"), Some(&fibsub))?;
pack.runsetflags(&pack.set("nulls"), &Flags::nonull(), Some(&infosub))?;
```

Rust has no exceptions, so a failing check is returned as `Err(OmniError)`.
A subject is `Rc<dyn Fn(&[Json]) -> Result<Json, String>>` - the `Err`
string is the message an `err` expectation matches.

## Layout

| File | Contents |
|---|---|
| `src/runner.rs` | the runner |
| `src/util.rs` | clone, deep equality, path lookup, walk, stringify |
| `src/json.rs` | the JSON value model and parser |
| `src/regex.rs` | the gate of the pattern subset, `checkpattern`, and the engine that matches a pattern |
| `src/lib.rs` | the public API |
| `tests/common/mod.rs` | the system under test |
| `tests/fib.rs` | the shared conformance suite |
| `tests/ext.rs` | the extension corpus, its `pattern` section included |

## Notes

- **No dependencies at all** - not even serde. The standard library has
  neither a JSON parser nor a regex engine, so the crate carries both.
- A `/pattern/` want is matched by the crate's own engine, after
  `checkpattern` has taken its source. The engine reads the pattern and
  the text by UTF-16 unit, as a `RegExp` with no flag does, so `.` takes
  half of a character past the BMP and `\w` does not match `é`. It reads
  a text once, from left to right, holding the set of steps the pattern
  could be at, with no recursion on the text and no backtracking. A
  source outside the subset is refused with one sentence: `matchval`
  answers no, `Regex::new` returns the sentence as its `Err`, and the
  runner fails the entry with it. The subset is in `DOCS.md`, section
  2.8.
- `Json::Absent` is a variant of the value model, so "absent" and "null"
  are distinct by construction.
- Maps are `BTreeMap`, so key order is sorted rather than insertion order.
  Order is never significant for equality. `jsonstr` writes the keys in
  the order of their UTF-16 units, as the canonical does, which puts a
  key past the BMP before one from U+E000 up.
