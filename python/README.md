# omni - Python

Python port of the canonical TypeScript implementation.

```sh
PYTHONPATH=.:tests python3 -m unittest discover -s tests
```

## Use

```python
from voxgig_omni import makeRunner

provider = {'subject': lambda name: subjects.get(name)}

R = makeRunner('spec/fib.json', provider)('fib')

R['runset'](R['spec']['basic'], fib)
R['runsetflags'](R['spec']['nulls'], {'null': False}, fibinfo)
```

`OmniError` extends `AssertionError`, so unittest and pytest report a
failing entry as a *failure* rather than an error.

## Layout

| File | Contents |
|---|---|
| `voxgig_omni/runner.py` | the runner |
| `voxgig_omni/util.py` | clone, deep equality, path lookup, walk, stringify |
| `voxgig_omni/pattern.py` | the pattern subset: the gate `checkpattern`, and the pattern `re` is handed |
| `voxgig_omni/__init__.py` | the public API |
| `tests/fib.py` | the system under test |
| `tests/test_fib.py` | the shared conformance suite |

`voxgig_omni/runner.py` imports `voxgig_omni/pattern.py`, so a consumer that
copies this port's files takes that file too.

## Notes

- Standard library only.
- `re` matches a `/pattern/`, though never the one the author wrote.
  `checkpattern` takes the source first: one outside the subset is refused
  with one sentence, which `matchval` raises as an `OmniError`. From a
  source inside it the runner writes a new pattern, with every class as
  explicit ranges, and hands `re` the text as UTF-16 code units. So `\w`
  does not match `é`, and `.` takes half of a character past the BMP.
- `bool` is a subclass of `int` in Python, so `deepequal` and `isnum`
  check for booleans first: `True` never equals `1`.
- A whole number that rounds past the double range is written `null`, as
  the canonical writes the `Infinity` it reads from such a numeral. Python
  refuses to give the text of a whole number of more than 4,300 digits,
  unless the program sets another limit. A text refused so, of a map's key
  or an error, is `null` too. The port never changes the limit
  (`DOCS.md`, section 9).
- Python has no `undefined`, so absence is the `ABSENT` singleton in
  `util.py`. `getpath` returns it for a missing step.
- The provider is a plain dict of callables.
