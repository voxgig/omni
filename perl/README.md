# omni - Perl

Perl port of the canonical TypeScript implementation. Core modules only.

```sh
prove -Ilib -It t/
```

## Use

```perl
use Voxgig::Omni::Runner qw(makeRunner);

my $provider = { subject => sub { $SUBJECTS{ $_[0] } } };

my $R = makeRunner( 'spec/fib.json', $provider )->('fib');

$R->{runset}->( $R->{spec}{basic}, $FIB );
$R->{runsetflags}->( $R->{spec}{nulls}, { null => 0 }, $FIBINFO );
```

A failing check dies with a `Voxgig::Omni::OmniError` object, which
`Test::More` reports through the enclosing test.

## Layout

| File | Contents |
|---|---|
| `lib/Voxgig/Omni/Runner.pm` | the runner |
| `lib/Voxgig/Omni/Pattern.pm` | the pattern subset: the gate `checkpattern`, and the pattern Perl's engine is handed |
| `lib/Voxgig/Omni/Util.pm` | clone, deep equality, path lookup, walk, stringify |
| `lib/Voxgig/Omni.pm` | the public API |
| `t/Fib.pm` | the system under test |
| `t/fib.t` | the shared conformance suite |

`lib/Voxgig/Omni/Runner.pm` loads `lib/Voxgig/Omni/Pattern.pm`, so a consumer
that copies this port's files takes that file too.

## Notes

- Core modules only: `B`, `JSON::PP`, `Scalar::Util`, `Test::More`.
- A Perl scalar has no type of its own, so the port asks Perl how it made
  one, by the flags that `B` reads. A number of a spec is a number, however
  long, and a string is a text, so `5` does not equal `"5"`. What a subject
  hands back goes by the same rule. A number that it takes out of a text is
  a text, whether by a pattern, `split`, or `sprintf`, or as the key of a
  hash. `0 + $text` is the number.
- Perl marks some scalars as a number and a text at once. The port cannot
  tell which one was meant, and lets such a scalar equal both. In Perl 5.38
  that is the count of an empty list, `scalar @empty`. In Perl 5.34 it is
  also a whole number that has been written, as by `"$count"`, a text that
  has been counted with, and Perl's own true, `1 == 1`. The suite was run
  with 5.38.2 and 5.34.0.
- Booleans are `JSON::PP::Boolean` objects, and a subject that returns a
  boolean must return `JSON::PP::true`/`false`. The `JSON::PP` of Perl 5.38
  takes Perl's own true and false for booleans as well. The one of Perl
  5.34 does not.
- Absence is the `Voxgig::Omni::Absent` singleton; `undef` is a real null.
- Perl's engine matches a `/pattern/`, though never the one the author
  wrote. `checkpattern` takes the source first: one outside the subset is
  refused with one sentence, which `matchval` dies with as a
  `Voxgig::Omni::OmniError`. From a source inside it the runner writes a
  new pattern, with every class as explicit ranges, and reads the text by
  UTF-16 code unit. So `\w` does not match `é`, `.` takes half of a
  character past the BMP, and the answer is the same whether Perl holds
  the text as bytes or as characters.
- That answer is the same in every locale. In a Turkish one Perl's engine
  finds `İ` and `ı` in a class that holds neither, so the runner hands it
  a stand-in for each, in the pattern and in the text.
- A spec file is read as UTF-8, so a subject is handed characters: `é` is
  one character, written raw or as `\u00e9`.
- Error messages are stripped of Perl's ` at FILE line N.` suffix before
  matching, so `err` expectations stay portable.
- A number is written with `.`, in the fewest digits that read back,
  whatever the process's locale. `make test` runs `t/fib.t` a second time
  in a locale with a decimal comma, which `tools/comma_locale.sh` builds
  where the system has none.
