# RUN: prove -Ilib -It t/live.t
#
# Live-object safety: a runner driven with live values rather than pure
# JSON meets cyclic values and error-shaped maps, which no JSON spec can
# carry, so these are pinned here rather than in the shared corpus.

use strict;
use warnings;

use Test::More tests => 9;

use Voxgig::Omni::Runner qw(makeRunner errify);
use Voxgig::Omni::Util qw(jsonstr);

# A parent that reaches a child, and a child that reaches the parent again.
sub cyclic {
    my $client = { name => 'client' };
    my $ctx    = { client => $client, opname => 'load' };
    $client->{rootctx} = $ctx;
    return $ctx;
}

ok( eval { Voxgig::Omni::Runner::match( {}, 0, {}, { opname => 'load' }, cyclic() ); 1 },
    'match reads a cyclic base' );

ok( !eval { Voxgig::Omni::Runner::match( {}, 0, {}, { opname => 'save' }, cyclic() ); 1 }
      && ref($@) && $@->isa('Voxgig::Omni::OmniError'),
    'match still fails a mismatch on a cyclic base' );

my $out = jsonstr( cyclic() );
like( $out, qr/\[Circular\]/,    'jsonstr renders a cycle' );
like( $out, qr/"opname":"load"/, 'jsonstr renders the rest of a cyclic value' );

my $shared = { a => 1 };
is( jsonstr( { x => $shared, y => $shared } ), '{"x":{"a":1},"y":{"a":1}}',
    'jsonstr renders a shared map in full' );
is( jsonstr( [ $shared, $shared ] ), '[{"a":1},{"a":1}]', 'jsonstr renders a shared list entry in full' );

my $err = errify( { name => 'HttpError', message => 'not found', status => 404 } );
is_deeply( $err, { name => 'HttpError', message => 'not found', status => 404 },
    'errify keeps an error-shaped map' );

is_deeply( errify('plain string'), { name => 'Error', message => 'plain string' },
    'errify is unchanged for a bare value' );

# A subject may die with a hash, and its fields reach `match.err`.
my $spec = { OMNI => { version => 1 }, live => { g => { set => [
    { in => 1, err => 'not found', match => { err => { name => 'HttpError', status => 404 } } },
] } } };
my $run = makeRunner( $spec, { subject => sub { undef } } )->('live');
ok( eval {
        $run->{runset}->( $run->{spec}{g},
            sub { die { name => 'HttpError', message => 'not found', status => 404 } } );
        1;
    },
    'a hash a subject dies with keeps its message and fields' ) or diag($@);
