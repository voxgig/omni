# omni - PHP

PHP port of the canonical TypeScript implementation.

```sh
php test/run.php
```

## Use

```php
use Voxgig\Omni\Runner;

$provider = ['subject' => fn(string $name) => $subjects[$name] ?? null];

$R = (Runner::makeRunner('spec/fib.json', $provider))('fib');

($R['runset'])($R['spec']['basic'], $fib);
($R['runsetflags'])($R['spec']['nulls'], ['null' => false], $fibinfo);
```

A failing check throws `Voxgig\Omni\OmniError`, which PHPUnit reports as a
failure. `test/run.php` is a dependency-free harness so that `make test`
needs no composer install.

## Layout

| File | Contents |
|---|---|
| `src/Runner.php` | the runner |
| `src/Pattern.php` | the pattern subset: the gate `checkpattern`, and the pattern PCRE is handed |
| `src/Util.php` | clone, deep equality, path lookup, walk, stringify |
| `test/Fib.php` | the system under test |
| `test/run.php` | the shared conformance suite |

`src/Runner.php` requires `src/Pattern.php`, so a consumer that copies this
port's files takes that file too.

## Notes

- Standard library only; PHP 8.1+ (`array_is_list`).
- JSON decodes to associative arrays, so an empty map and an empty list are
  the same PHP value. This is the one spec distinction the PHP port cannot
  make; see `DOCS.md`, per-port variance.
- Absence is the `Voxgig\Omni\Absent` singleton.
- PCRE matches a `/pattern/`, though never the one the author wrote.
  `Runner::checkpattern` takes the source first: one outside the subset is
  refused with one sentence, which `matchval` throws as an `OmniError`.
  From a source inside it the runner writes a new pattern, with every
  class as explicit ranges, and reads the text by UTF-16 code unit. So `^`
  and `$` are the two ends of the text, `\w` does not match `é`, and `.`
  takes half of a character past the BMP. A locale the program has adopted
  has no say in the answer.
- A text is bytes, read as UTF-8. A pattern reads a run of bytes that is no
  UTF-8 as one U+FFFD, as a browser does, and a text want is searched for
  by its bytes, as they are.
- PCRE compiles a pattern up to a size of its own, and gives up on a match
  that backtracks past `pcre.backtrack_limit` or fills the stack of its
  JIT. Each of these is an error that says `pattern the engine refuses`,
  and never a no.
- A number is written with `.`, in the fewest digits that read back,
  whatever the process's locale.
- `make test` runs the suite a second time in a locale with a decimal
  comma, which `tools/comma_locale.sh` builds where the system has none,
  along with a single-byte one that a test adopts. Where there is no
  single-byte one, that test says that it was not run, and the summary
  counts it apart.
