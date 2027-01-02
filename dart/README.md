# omni - Dart

Dart port of the canonical TypeScript implementation.

```sh
dart run test/run.dart
```

## Use

```dart
final provider = Provider(subject: (name) => subjects[name]);

final R = makeRunner(specpath, provider).runner('fib');

R.runset(R.set('basic'), FIB);
R.runsetflags(R.set('nulls'), Flags.nonull, FIBINFO);
```

A failing check throws `OmniError`, which `package:test` reports as a
failure. `test/run.dart` is a dependency-free harness so that `make test`
needs no pub install.

A subject is `dynamic Function(List<dynamic> args)`.

## Layout

| File | Contents |
|---|---|
| `lib/runner.dart` | the runner |
| `lib/util.dart` | clone, deep equality, path lookup, walk, stringify |
| `lib/pattern.dart` | the gate of the pattern subset: `checkpattern` |
| `lib/omni.dart` | the public API |
| `test/fib.dart` | the system under test |
| `test/run.dart` | the shared conformance suite |

`lib/runner.dart` imports `lib/pattern.dart`, so a consumer that copies
this port's files takes that file too.

## Notes

- Standard library only: `dart:convert` for parsing, `RegExp` for
  `/pattern/` matching.
- A `/pattern/` want is matched by `RegExp` with no flag, after
  `checkpattern` has taken its source. A Dart string is UTF-16, as a
  JavaScript string is, so a pattern and a text are read by the same
  units. A source outside the subset is refused with one sentence:
  `matchval` throws it in an `OmniError`, and the runner fails the entry
  with it. The subset is in `DOCS.md`, section 2.8.
- `RegExp` keeps limits of its own, on the size of a pattern and on how far
  a match may backtrack. Past one, `matchval` and the runner answer in the
  same way, with `pattern the engine refuses: /<source>/`.
- Absence is the `Absent` singleton (`ABSENT`); `null` is a real JSON null.
- `int` and `double` results both work: numbers compare by value.
