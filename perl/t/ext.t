# RUN: prove -Ilib -It t/
# RUN-SOME: perl -Ilib -It t/ext.t
#
# The capability suite: spec/ext.json requires ctxargs, fn and wait, and
# every port that carries them runs it, beside the runner flag `all`.

use strict;
use warnings;

use File::Basename qw(dirname);
use File::Spec;
use File::Temp ();
use JSON::PP ();
use Test::More tests => 33;

use Voxgig::Omni::Runner qw(makeRunner CAPABILITIES);
use Fib qw(fib fibinfo fibrange fibseq);

sub specfile {
    my ($name) = @_;
    my $dir = dirname( File::Spec->rel2abs(__FILE__) );
    for ( 1 .. 8 ) {
        my $cand = File::Spec->catfile( $dir, 'spec', $name );
        return $cand if -e $cand;
        $dir = dirname($dir);
    }
    die "omni: spec not found: $name";
}

# How often the two pattern subjects ran.
my $patterncalls = 0;

sub fibprovider {
    my %subjects = (
        fib      => sub { fib( $_[0] ) },
        fibseq   => sub { fibseq( $_[0] ) },
        fibrange => sub { fibrange( $_[0], $_[1] ) },
        fibinfo  => sub { fibinfo( $_[0] ) },
        matchval => sub {
            $patterncalls++;
            return Voxgig::Omni::Runner::matchval( $_[0], $_[1] ) ? JSON::PP::true : JSON::PP::false;
        },
        checkpattern => sub {
            $patterncalls++;
            my $said = Voxgig::Omni::Runner::checkpattern( $_[0] );
            return defined $said ? $said : '';
        },
    );

    return {
        subject    => sub { return $subjects{ $_[0] } },
        contextify => sub { return { %{ $_[0] }, mark => 'CTX' } },
    };
}

# The ctxargs subject: the context comes first, and must arrive
# contextified with its client attached.
my $FIBSHIFTED = sub {
    my ( $ctx, $start, $end ) = @_;
    die "fib: context not delivered\n"
      if !defined $ctx->{mark} || 'CTX' ne $ctx->{mark} || !defined $ctx->{client};
    return fibrange( $start + $ctx->{shift}, $end + $ctx->{shift} );
};

my $FIB = sub { fib( $_[0] ) };

sub runner {
    my ( $spec, $name ) = @_;
    return makeRunner( $spec, fibprovider() )->( defined $name ? $name : 'fib' );
}

# The entries of a loaded spec that go to one of the two pattern subjects.
sub patternentries {
    my ($val) = @_;
    my $count = 0;
    if ( 'ARRAY' eq ref $val ) {
        $count += patternentries($_) for @$val;
    }
    elsif ( 'HASH' eq ref $val ) {
        my $fn = $val->{fn};
        $count++ if defined $fn && !ref $fn && ( 'matchval' eq $fn || 'checkpattern' eq $fn );
        $count += patternentries( $val->{$_} ) for keys %$val;
    }
    return $count;
}

sub v1 {
    my ( $requires, $set ) = @_;
    return { OMNI => { version => 1, requires => $requires }, fib => { g => { set => $set } } };
}

sub group {
    my ( $name, $body ) = @_;
    my $ok = eval { $body->(); 1 };
    if ($ok) {
        pass($name);
    }
    else {
        fail($name);
        diag("$@");
    }
}

sub refuses {
    my ( $name, $run, $pattern ) = @_;
    my $ok  = eval { $run->(); 1 };
    my $err = $ok ? '' : $@;
    ok( !$ok && Voxgig::Omni::Runner::is_omni_error($err) && "$err" =~ $pattern, $name )
      or diag( $ok ? 'the run passed' : "$err" );
}

# What a run died with, or nothing.
sub raised {
    my ($run) = @_;
    my $ok = eval { $run->(); 1 };
    return $ok ? undef : $@;
}

# A text with each character past ASCII, and each control, as its number:
# a test's name and a failure's report stay ASCII.
sub shown {
    my ($text) = @_;
    return 'undef' if !defined $text;
    return join '', map { ( 0x20 <= $_ && $_ < 0x7f ) ? chr : sprintf '\\x{%X}', $_ } unpack 'W*', $text;
}

my $OUTSIDE = 'pattern outside the subset: ';

# The two halves of a character past the BMP, and the character.
my $HIGH = chr 0xD83D;
my $LOW  = chr 0xDE00;
my $PAIR = chr 0x1F600;

sub matchval     { return Voxgig::Omni::Runner::matchval(@_) }
sub checkpattern { return Voxgig::Omni::Runner::checkpattern(@_) }

# What matchval answers: 1, 0, or what it died with.
sub answer {
    my ( $want, $base ) = @_;
    my $got = eval { matchval( $want, $base ) ? 1 : 0 };
    return defined $got ? $got : shown("$@");
}

subtest 'capabilities' => sub {
    plan tests => 3;
    for my $cap (qw(ctxargs fn wait)) {
        ok( ( grep { $_ eq $cap } @{ CAPABILITIES() } ), $cap );
    }
};

my $R = runner( specfile('ext.json') );

group( 'ctxargs', sub { $R->{runset}->( $R->{spec}{ctxargs}, $FIBSHIFTED ) } );
group( 'fn',      sub { $R->{runset}->( $R->{spec}{fn},      $FIB ) } );
group( 'wait',    sub { $R->{runset}->( $R->{spec}{wait},    $FIB ) } );

{
    my $W = runner( v1( ['wait'], [ { 'in' => 5, out => 5, wait => { cause => 'gone#1' } } ] ) );
    refuses( 'a waiting entry that passes fails the set',
        sub { $W->{runset}->( $W->{spec}{g}, $FIB ) }, qr/\[0\]: stale wait: gone#1/ );
}

{
    my $W = runner( v1( [], [ { id => 'a', 'in' => 6, out => 9 }, { 'in' => 7, out => 13 } ] ) );
    group( 'the wait flag holds an entry by id',
        sub { $W->{runsetflags}->( $W->{spec}{g}, { wait => { a => { cause => 'flag#1' } } }, $FIB ) } );
}

{
    my $W = runner( v1( [], [ { id => 'a', 'in' => 6, out => 8 } ] ) );
    refuses( 'the wait flag fails when its entry passes',
        sub { $W->{runsetflags}->( $W->{spec}{g}, { wait => { a => { cause => 'flag#1' } } }, $FIB ) },
        qr/stale wait: flag#1/ );
}

{
    my $W = runner( v1( [], [ { id => 'a', 'in' => 6, out => 8 } ] ) );
    refuses( 'the wait flag must name an entry',
        sub { $W->{runsetflags}->( $W->{spec}{g}, { wait => { zz => { cause => 'c' } } }, $FIB ) },
        qr/wait names no entry: zz/ );
}

{
    my $W = runner( v1( ['wait'], [ { 'in' => 6, out => 9, wait => {} } ] ) );
    refuses( 'a wait needs a cause',
        sub { $W->{runset}->( $W->{spec}{g}, $FIB ) }, qr/entry wait has no cause/ );
}

subtest 'wait and fn are unknown fields unless required' => sub {
    plan tests => 2;
    my $W = runner( v1( [], [ { 'in' => 6, out => 9, wait => { cause => 'c' } } ] ) );
    refuses( 'wait', sub { $W->{runset}->( $W->{spec}{g}, $FIB ) }, qr/unknown entry field: wait/ );
    my $F = runner( v1( [], [ { fn => 'fib', 'in' => 6, out => 8 } ] ) );
    refuses( 'fn', sub { $F->{runset}->( $F->{spec}{g}, $FIB ) }, qr/unknown entry field: fn/ );
};

{
    my $U = runner( v1( ['fn'], [ { fn => 'nope', 'in' => 6, out => 8 } ] ) );
    refuses( 'an unknown fn is a spec error',
        sub { $U->{runset}->( $U->{spec}{g}, $FIB ) }, qr/unknown fn: nope/ );
}

subtest 'a name, an id and a cause are texts, and a version is a number' => sub {
    plan tests => 5;
    for my $row (
        [ { id => 5, 'in' => 6, out => 8 }, 'entry id is not a string' ],
        [ { fn => 5, 'in' => 6, out => 8 }, 'entry fn is not a name' ],
        [ { 'in' => 6, out => 9, wait => { cause => 5 } }, 'entry wait has no cause' ],
      )
    {
        my ( $entry, $reason ) = @$row;
        my $N = runner( v1( [ 'fn', 'wait' ], [$entry] ) );
        refuses( $reason, sub { $N->{runset}->( $N->{spec}{g}, $FIB ) }, qr/\Q$reason\E/ );
    }

    my $T = runner( v1( ['wait'], [ { id => '5', 'in' => 6, out => 9, wait => { cause => '7' } } ] ) );
    group( 'a text of digits is a text', sub { $T->{runset}->( $T->{spec}{g}, $FIB ) } );

    my $spec = { OMNI => { version => '1' }, fib => { g => { set => [] } } };
    refuses( 'a version that is a text', sub { runner($spec) }, qr/malformed OMNI version block/ );
};

subtest 'ctx with args needs ctxargs, and never takes in' => sub {
    plan tests => 2;
    my $N = runner( v1( [], [ { ctx => { shift => 0 }, args => [ 0, 1 ], out => [ 0, 1 ] } ] ) );
    refuses( 'ctx with args', sub { $N->{runset}->( $N->{spec}{g}, $FIBSHIFTED ) },
        qr/more than one of in, args, ctx/ );
    my $I = runner( v1( ['ctxargs'], [ { 'in' => 1, ctx => { shift => 0 }, out => [0] } ] ) );
    refuses( 'in with ctx', sub { $I->{runset}->( $I->{spec}{g}, $FIBSHIFTED ) },
        qr/entry has in beside args or ctx/ );
};

{
    my $L = runner(
        { fib => { g => { set => [ { 'in' => 6, out => 8, fn => 'nope', wait => { cause => 'c' } } ] } } }
    );
    group( 'a legacy spec ignores fn and wait', sub { $L->{runset}->( $L->{spec}{g}, $FIB ) } );
}

subtest "a raising hook is the entry's error, not the set's" => sub {
    plan tests => 4;
    my $hooked = { subject => sub { $FIB }, contextify => sub { die "contextify boom\n" } };
    my $run    = sub { makeRunner( $_[0], $hooked )->('fib') };

    my $E = $run->( v1( [], [ { ctx => { n => 6 }, err => 'contextify boom' } ] ) );
    group( 'err expects it', sub { $E->{runset}->( $E->{spec}{g}, $FIB ) } );

    my $U = $run->( v1( [], [ { ctx => { n => 6 }, out => 8 } ] ) );
    refuses( 'unexpected without err', sub { $U->{runset}->( $U->{spec}{g}, $FIB ) },
        qr/\[0\]: unexpected error\n\s+actual:\s+contextify boom/ );

    my $W = $run->( v1( ['wait'], [ { ctx => { n => 6 }, out => 8, wait => { cause => 'hook#1' } } ] ) );
    group( 'a waiting entry holds it', sub { $W->{runset}->( $W->{spec}{g}, $FIB ) } );

    my $F = makeRunner(
        v1( ['fn'], [ { fn => 'boom', 'in' => 6, err => 'subject boom' } ] ),
        { subject => sub { die "subject boom\n" if 'boom' eq $_[0]; return $FIB } }
    )->('fib');
    group( 'a raising subject hook', sub { $F->{runset}->( $F->{spec}{g}, $FIB ) } );
};

subtest "a waiting entry holds a hook's error raised before the subject starts" => sub {
    plan tests => 2;
    my $hooked = {
        subject => sub {
            die "subject boom\n" if 'boom' eq $_[0];
            return 'fib' eq $_[0] ? $FIB : undef;
        },
    };
    my $run = sub { makeRunner( $_[0], $hooked )->('fib') };

    my $H = $run->(
        v1( [ 'fn', 'wait' ], [ { fn => 'boom', 'in' => 6, out => 8, wait => { cause => 'hook#2' } } ] ) );
    group( 'held', sub { $H->{runset}->( $H->{spec}{g}, $FIB ) } );

    my $S = $run->(
        v1( [ 'fn', 'wait' ],
            [ { fn => 'boom', 'in' => 6, err => 'subject boom', wait => { cause => 'hook#3' } } ] ) );
    refuses( 'stale', sub { $S->{runset}->( $S->{spec}{g}, $FIB ) }, qr/\[0\]: stale wait: hook#3/ );
};

subtest 'fn needs no default subject, but an entry without fn does' => sub {
    plan tests => 3;
    my $fibx = { subject => sub { return 'fibx' eq $_[0] ? $FIB : undef } };

    my $R = makeRunner( v1( ['fn'], [ { fn => 'fibx', 'in' => 6, out => 8 } ] ), $fibx )->('fib');
    group( 'fn alone', sub { $R->{runset}->( $R->{spec}{g} ) } );

    my $N = makeRunner( v1( ['fn'], [ { fn => 'fibx', 'in' => 6, out => 8 }, { 'in' => 6, out => 8 } ] ),
        $fibx )->('fib');
    refuses( 'an entry without fn', sub { $N->{runset}->( $N->{spec}{g} ) },
        qr/\Aomni: no test subject for: fib\z/ );

    my $L = makeRunner( v1( [], [ { 'in' => 6, out => 8 } ] ), $fibx )->('fib');
    refuses( 'no fn capability', sub { $L->{runset}->( $L->{spec}{g} ) },
        qr/\Aomni: no test subject for: fib\z/ );
};

subtest 'a wait is found by an id the entry owns, never an inherited one' => sub {
    plan tests => 2;
    my $R = runner( v1( [], [ { id => 'constructor', 'in' => 6, out => 8 }, { id => 'toString', 'in' => 7, out => 13 } ] ) );
    group( 'no flag',    sub { $R->{runset}->( $R->{spec}{g}, $FIB ) } );
    group( 'empty flag', sub { $R->{runsetflags}->( $R->{spec}{g}, { wait => {} }, $FIB ) } );
};

subtest 'all reports every failure at once' => sub {
    plan tests => 2;
    my $A = runner( v1( [], [ { 'in' => 5, out => 6 }, { 'in' => 6, out => 8 }, { 'in' => 7, out => 14 } ] ) );
    refuses( 'all',
        sub { $A->{runsetflags}->( $A->{spec}{g}, { all => JSON::PP::true }, $FIB ) },
        qr/\Aomni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch/s );
    refuses( 'first failure alone',
        sub { $A->{runset}->( $A->{spec}{g}, $FIB ) }, qr/\Aomni: fib\[0\]: result mismatch/ );
};

# Booleans are not numbers: `all => 1` is not `true`, as in canonical.
{
    my $A = runner( v1( [], [ { 'in' => 5, out => 6 }, { 'in' => 7, out => 14 } ] ) );
    refuses( 'the all flag is a boolean, never a number',
        sub { $A->{runsetflags}->( $A->{spec}{g}, { all => 1 }, $FIB ) },
        qr/\Aomni: fib\[0\]: result mismatch/ );
}

subtest 'pattern: every group of the corpus, through the two subjects' => sub {
    my $P     = runner( specfile('ext.json'), 'pattern' );
    my @names = sort keys %{ $P->{spec} };
    plan tests => 2 + scalar @names;

    $patterncalls = 0;
    group( $_, sub { $P->{runset}->( $P->{spec}{$_} ) } ) for @names;

    my $entries = patternentries( Voxgig::Omni::Runner::loadspec( specfile('ext.json') ) );
    cmp_ok( $entries, '>', 0, 'the spec holds entries for the two subjects' );
    is( $patterncalls, $entries, 'and each of them ran' );
};

subtest 'a pattern outside the subset fails the entry' => sub {
    plan tests => 4;
    my $R = runner(
        v1( [],
            [
                { 'in' => -3, err   => '/index+?/' },
                { 'in' => 5,  out   => 5, match => { out => '/5{,2}/' } },
                { 'in' => 6,  out   => 8 },
            ] )
    );
    my $lazy =
        "omni: fib[0]: ${OUTSIDE}a lazy quantifier (the greedy one matches the same texts)"
      . " at 6: /index+?/\n"
      . '  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}';
    my $count = "omni: fib[1]: ${OUTSIDE}a { that opens no count (write \\{) at 1: /5{,2}/\n"
      . '  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}';

    my $all = raised( sub { $R->{runsetflags}->( $R->{spec}{g}, { all => JSON::PP::true }, $FIB ) } );
    is( ref $all, 'Voxgig::Omni::OmniError', 'all: the set fails' );
    is( "$all", "omni: fib: 2 of 3 entries failed\n$lazy\n$count", 'all: with both entries' );

    my $first = raised( sub { $R->{runset}->( $R->{spec}{g}, $FIB ) } );
    is( ref $first, 'Voxgig::Omni::OmniError', 'the set fails' );
    is( "$first", $lazy, 'at the first entry' );
};

subtest 'matchval dies on a pattern outside the subset' => sub {
    plan tests => 4;
    for my $row (
        [ '/a+?/',   'aa',    'a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/' ],
        [ '/a{,3}/', 'a{,3}', 'a { that opens no count (write \\{) at 1: /a{,3}/' ],
      )
    {
        my ( $want, $base, $said ) = @$row;
        my $err = raised( sub { matchval( $want, $base ) } );
        is( ref $err, 'Voxgig::Omni::OmniError', "$want dies" );
        is( "$err", "omni: $OUTSIDE$said", "$want says why" );
    }
};

subtest 'equality and the form of a want come before the gate' => sub {
    my @rows = (
        [ '/a+?/',         '/a+?/' ],
        [ 'a+?',           'xA+?x' ],
        [ "/a\n+?/",       "x/A\n+?/x" ],
        [ "/a\r+?/",       "x/A\r+?/x" ],
        [ "/a\x{2028}+?/", "x/A\x{2028}+?/x" ],
        [ "/a\x{2029}+?/", "x/A\x{2029}+?/x" ],
        [ '//',            'a//b' ],
    );
    plan tests => scalar @rows;
    is( answer(@$_), 1, shown( $_->[0] ) . ' is found in ' . shown( $_->[1] ) ) for @rows;
};

subtest 'a want that is a mark stands for null, and is no text' => sub {
    my $ABSENT = Voxgig::Omni::Util::ABSENT();
    my $json   = \&Voxgig::Omni::Util::jsonstr;
    plan tests => 37;
    for my $want ( '__NULL__', '__UNDEF__', undef, $ABSENT ) {
        is( answer( $want, $_ ), 1, $json->($want) . ' is found in ' . $json->($_) )
          for undef, $ABSENT, '__NULL__';
        is( answer( $want, $_ ), 0, $json->($want) . ' is not found in ' . $json->($_) )
          for '', 'null', 'a __null__ b', 'a __undef__ b', 0, JSON::PP::false();
    }
    is( answer( undef, '__UNDEF__' ), 0, 'null is not found in the other mark' );
};

subtest 'checkpattern answers with nothing or one sentence' => sub {
    plan tests => 3;
    is( checkpattern('a+'), undef, 'nothing for a source in the subset' );
    is( checkpattern('a+?'),
        "${OUTSIDE}a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/",
        'a sentence for one outside' );
    is( checkpattern(''), "${OUTSIDE}an empty pattern at 0: //", 'and for the empty source' );
};

subtest 'half of a character past the BMP is outside wherever it stands' => sub {
    my $half = 'half of a character past the BMP at ';
    my @rows = (
        [ $HIGH,             $half . '0' ],
        [ $LOW,              $half . '0' ],
        [ 'a' . $LOW,        $half . '1' ],
        [ $LOW . $HIGH,      $half . '0' ],
        [ '\\' . $HIGH,      $half . '1' ],
        [ '[' . $HIGH . ']', $half . '1' ],
        [ 'a' . $HIGH . '+', $half . '1' ],
        [ '\\ud83d',         $half . '0' ],
        [ '\\ud83d\\ude00',  $half . '0' ],
        [ $PAIR . '+',       'a quantifier on a character past the BMP (group it) at 2' ],
        [ '[' . $PAIR . ']', 'a character past the BMP in a class at 1' ],
    );
    plan tests => 3 + scalar @rows;
    for my $row (@rows) {
        my ( $source, $what ) = @$row;
        is( shown( checkpattern($source) ), shown("$OUTSIDE$what: /$source/"), shown($source) );
    }
    is( checkpattern("(?:$PAIR)+"), undef, 'a whole character in a group may be counted' );

    my $err = raised( sub { matchval( "/$HIGH/", "a$HIGH" ) } );
    is( ref $err, 'Voxgig::Omni::OmniError', 'matchval dies on a want that holds a half' );
    is( shown("$err"), shown("omni: $OUTSIDE${half}0: /$HIGH/"), 'and says why' );
};

subtest 'half of a character past the BMP in a text is a unit like any other' => sub {
    my @rows = (
        [ '/^.$/',      $HIGH,           1 ],
        [ '/^.$/',      $LOW,            1 ],
        [ '/^..$/',     $PAIR,           1 ],
        [ '/^.$/',      $PAIR,           0 ],
        [ '/^..$/',     $LOW . $HIGH,    1 ],
        [ '/^[^a]$/',   $HIGH,           1 ],
        [ '/^\\W$/',    $LOW,            1 ],
        [ '/^\\w$/',    $LOW,            0 ],
        [ '/^\\S$/',    $HIGH,           1 ],
        [ '/a.b/',      "a${HIGH}b",     1 ],
        [ '/^a.b$/',    "a${PAIR}b",     0 ],
        [ '/\\bx/',     "${HIGH}x",      1 ],
        [ '/^\\D\\D$/', $LOW . $LOW,     1 ],
        [ $HIGH,        $HIGH,           1 ],
    );

    # A want that is a text goes to the fold, whose lc warns of a half: the
    # answer is what these two hold.
    my @folded = ( [ 'x', "${HIGH}X$LOW", 1 ], [ $HIGH, "a${HIGH}b", 1 ] );
    plan tests => 1 + scalar(@rows) + scalar(@folded);

    my @warned;
    {
        local $SIG{__WARN__} = sub { push @warned, $_[0] };
        for my $row (@rows) {
            my ( $want, $base, $found ) = @$row;
            is( answer( $want, $base ), $found, shown($want) . ' on ' . shown($base) );
        }
    }
    is( scalar @warned, 0, 'and nothing is warned' ) or diag(@warned);

    local $SIG{__WARN__} = sub { };
    for my $row (@folded) {
        my ( $want, $base, $found ) = @$row;
        is( answer( $want, $base ), $found, shown($want) . ' on ' . shown($base) );
    }
};

subtest 'a count and a nesting are held at their bounds, whatever the digits' => sub {
    my @inside = (
        'a{0999}',           'a{1000}',      'a{0,1000}',    'a{1000,}',
        '((a{10}){10}){10}', '(a{0}){1000}', '(a{1000}){0}', '(a?){1000}',
        '(a{1000})*',        '\\xff',        '\\uffff',      '\\u0000',
        '[\\x00-\\uffff]',   '\\ud7ff\\ue000',
    );
    my @past = (
        'a{1001}',      'a{01000}',               'a{1000,1001}',
        'a{4294967297}', 'a{18446744073709551617}', 'a{99999999999999999999}',
    );
    my @multiplied = ( '((a{10}){10}){11}', '(a{2}){501}' );
    plan tests => scalar(@inside) + scalar(@past) + scalar(@multiplied) + 6;

    is( checkpattern($_), undef, "$_ is inside" ) for @inside;
    is( checkpattern($_), "${OUTSIDE}a count past 1000 at 1: /$_/", "$_ is past 1000" ) for @past;
    is( checkpattern('a{2,1}'), "${OUTSIDE}a count out of order at 1: /a{2,1}/", 'a{2,1} is out of order' );
    is( checkpattern($_), "${OUTSIDE}counts that multiply past 1000 at 0: /$_/", "$_ multiplies past 1000" )
      for @multiplied;

    my $nest = sub { my ( $opening, $depth ) = @_; return ( $opening x $depth ) . 'a' . ( ')' x $depth ) };
    is( checkpattern( $nest->( '(', 50 ) ),   undef, 'fifty groups deep' );
    is( checkpattern( $nest->( '(?:', 50 ) ), undef, 'fifty of the other spelling' );
    is( checkpattern( $nest->( '(', 51 ) ),
        "${OUTSIDE}groups nested past 50 at 50: /" . $nest->( '(', 51 ) . '/',
        'fifty-one' );

    my $long = 'a' x 70000;
    is( checkpattern( $long . 'b' ), undef, 'a source of 70,001 units' );
    ok( checkpattern( $long . '+?' ) eq
          "${OUTSIDE}a lazy quantifier (the greedy one matches the same texts) at 70001: /$long+?/",
        'an index past 65,535' );
};

subtest 'a text is matched whole, from the empty one to a thousand units' => sub {
    plan tests => 7;
    is( answer( '/^$/', '' ), 1, 'the empty text has a start and an end' );
    is( answer( '/a/',  '' ), 0, 'and nothing else' );

    my $text = 'a' . ( 'x' x 1000 ) . 'b';
    is( answer( '/^a[^b]{1000}b$/', $text ), 1, 'a thousand between the ends' );
    is( answer( '/^a[^b]{999}b$/',  $text ), 0, 'not one fewer' );
    is( answer( '/^(?:ax*)+b$/',    $text ), 1, 'a group that repeats' );

    my $pairs = $PAIR x 500;
    is( answer( '/^.{1000}$/', $pairs ), 1, 'five hundred characters past the BMP are a thousand units' );
    is( answer( '/^.{999}$/',  $pairs ), 0, 'not one fewer' );
};

subtest q{a pattern is weighed and matched without a warning, and a refusal is the gate's own} => sub {
    plan tests => 7;
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, $_[0] };

    # Perl warns of a count on what may match nothing, and of a sub that
    # calls itself a hundred deep: four nodes of the tree for each of these.
    is( answer( '/^(^)+a(\\b)+$/', 'a' ), 1, 'a counted group that matches nothing' );
    my $deep = ( '(?:b|' x 50 ) . 'a' . ( ')?' x 50 );
    is( checkpattern($deep), undef, 'fifty counted groups deep is inside' );
    is( answer( "/^$deep\$/", 'a' ), 1, 'and is matched' );
    is( scalar @warned, 0, 'nothing is warned' ) or diag(@warned);

    my $heard = 0;
    local $SIG{__DIE__} = sub { $heard++ };
    $@ = "the caller's own";
    is( checkpattern('a+?'),
        "${OUTSIDE}a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/",
        'a refusal is an answer' );
    is( $heard, 0,                  'that no die handler hears' );
    is( $@,     "the caller's own", 'and that leaves $@ as it was' );
};

subtest 'jsonstr writes the keys of a map in the order of their code units' => sub {
    plan tests => 1;
    my %made = map { $_ => 1 } ( 'b', 'a', "\x{FFEE}", $PAIR, '10', '9', "\x{E9}", "e\x{301}", 'Z' );
    is( shown( Voxgig::Omni::Util::jsonstr( \%made ) ),
        shown(qq({"10":1,"9":1,"Z":1,"a":1,"b":1,"e\x{301}":1,"\x{E9}":1,"$PAIR":1,"\x{FFEE}":1})),
        'a key past the BMP comes before one from U+E000 up' );
};

subtest 'a spec file is read as characters, raw or escaped' => sub {
    plan tests => 4;

    # U+00E9, U+4E2D and U+1F600: as their UTF-8 bytes, then escaped.
    my $raw = "\xC3\xA9\xE4\xB8\xAD\xF0\x9F\x98\x80";
    my ( $handle, $path ) = File::Temp::tempfile( UNLINK => 1 );
    binmode $handle;
    print {$handle} qq({"raw":"$raw","escaped":"\\u00e9\\u4e2d\\ud83d\\ude00",)
      . qq("fib":{"g":{"set":[{"in":"$raw","out":3}]}}});
    close $handle;

    my $spec = Voxgig::Omni::Runner::loadspec($path);
    is( shown( $spec->{raw} ), '\\x{E9}\\x{4E2D}\\x{1F600}', 'raw, each is one character' );
    is( shown( $spec->{escaped} ), shown( $spec->{raw} ), 'escaped, the same text' );
    ok( $spec->{raw} eq $spec->{escaped}, 'and the two are equal' );

    my $R = makeRunner( $path, { subject => sub { return sub { return length $_[0] } } } )->('fib');
    group( 'a subject is handed characters', sub { $R->{runset}->( $R->{spec}{g} ) } );
};
