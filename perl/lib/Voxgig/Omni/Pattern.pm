package Voxgig::Omni::Pattern;

# The pattern subset: its gate, and the pattern perl's engine is handed.
#
# DOCS.md gives the grammar. A source and a text are read by UTF-16 unit, as
# a RegExp reads them: a character past the BMP is two.

use strict;
use warnings;

use List::Util qw(max min);

use Voxgig::Omni::Util qw(units);

use Exporter 'import';
our @EXPORT_OK = qw(checkpattern search);

use constant MAXCOUNT => 1000;
use constant MAXDEPTH => 50;

# The units perl's engine is never handed as themselves, with where the
# first of each run stands in plane 15 instead. Half of a character past the
# BMP is moved so that a character of perl is one unit. U+0130 and U+0131
# are moved because, in a Turkish locale, the engine finds them in a class
# that holds `i` or `I`.
my @MOVED = ( [ 0x130, 0x131, 0xf0800 ], [ 0xd800, 0xdfff, 0xf0000 ] );

my @DIGIT = ( [ 0x30, 0x39 ] );
my @WORD  = ( [ 0x30, 0x39 ], [ 0x41, 0x5a ], [ 0x5f, 0x5f ], [ 0x61, 0x7a ] );
my @SPACE = (
    [ 0x09,   0x0d ],   [ 0x20,   0x20 ],   [ 0xa0,   0xa0 ],   [ 0x1680, 0x1680 ],
    [ 0x2000, 0x200a ], [ 0x2028, 0x2029 ], [ 0x202f, 0x202f ], [ 0x205f, 0x205f ],
    [ 0x3000, 0x3000 ], [ 0xfeff, 0xfeff ],
);
my @LINEEND = ( [ 0x0a, 0x0a ], [ 0x0d, 0x0d ], [ 0x2028, 0x2029 ] );

# The set an escape names, and whether its capital negates it.
my %SETS = (
    ord('d') => [ \@DIGIT, 0 ],
    ord('D') => [ \@DIGIT, 1 ],
    ord('w') => [ \@WORD,  0 ],
    ord('W') => [ \@WORD,  1 ],
    ord('s') => [ \@SPACE, 0 ],
    ord('S') => [ \@SPACE, 1 ],
);
my %CONTROL =
  ( ord('t') => 0x09, ord('n') => 0x0a, ord('v') => 0x0b, ord('f') => 0x0c, ord('r') => 0x0d );

# What a backslash may stand before to mean the character itself. In a
# class the hyphen joins them.
my %SYNTAX = map { ( ord($_) => 1 ) } split //, '^$\\.*+?()[]{}|/';

my %ASSERTION = ( start => 1, end   => 1, boundary => 1 );
my %COUNTABLE = ( char  => 1, class => 1, group    => 1 );

my $NOCOUNT = 'a { that opens no count (write \\{)';

my $WORDSET = '[0-9A-Za-z_]';

# A boundary is spelled out: perl's own takes every letter Unicode has once
# it holds the text as characters. The second is the negated one.
my @AROUND = (
    "(?:(?<=$WORDSET)(?!$WORDSET)|(?<!$WORDSET)(?=$WORDSET))",
    "(?:(?<=$WORDSET)(?=$WORDSET)|(?<!$WORDSET)(?!$WORDSET))",
);

# Why a source is outside the subset, and at which unit.
sub refuse {
    my ( $what, $at ) = @_;
    die [ $what, $at ];
}

sub ishigh { my ($unit) = @_; return 0xd800 <= $unit && $unit <= 0xdbff }
sub islow  { my ($unit) = @_; return 0xdc00 <= $unit && $unit <= 0xdfff }
sub ishalf { my ($unit) = @_; return 0xd800 <= $unit && $unit <= 0xdfff }

sub complement {
    my ($ranges) = @_;
    my @out;
    my $from = 0;
    for my $range (@$ranges) {
        my ( $lo, $hi ) = @$range;
        push @out, [ $from, $lo - 1 ] if $from < $lo;
        $from = $hi + 1;
    }
    push @out, [ $from, 0xffff ] if $from <= 0xffff;
    return \@out;
}

# The value of $count hex digits at $at, or -1.
sub hexval {
    my ( $src, $at, $count ) = @_;
    my $val = 0;
    for my $step ( 0 .. $count - 1 ) {
        my $unit = $at + $step < @$src ? $src->[ $at + $step ] : -1;
        my $digit =
            0x30 <= $unit && $unit <= 0x39 ? $unit - 0x30
          : 0x41 <= $unit && $unit <= 0x46 ? $unit - 0x37
          : 0x61 <= $unit && $unit <= 0x66 ? $unit - 0x57
          :                                  -1;
        return -1 if $digit < 0;
        $val = $val * 16 + $digit;
    }
    return $val;
}

sub sees {
    my ( $reader, $char, $offset ) = @_;
    my $where = $reader->{pos} + ( $offset || 0 );
    return $where < @{ $reader->{src} } && $reader->{src}[$where] == ord $char;
}

sub ended {
    my ($reader) = @_;
    return @{ $reader->{src} } <= $reader->{pos};
}

# One escaped character: its unit, or -1 when the escape names a set or an
# assertion, which is left unread.
sub escapedchar {
    my ( $reader, $inclass ) = @_;
    my $src = $reader->{src};
    my $at  = $reader->{pos} - 1;
    refuse( 'a backslash at the end', $at ) if ended($reader);
    my $unit = $src->[ $reader->{pos} ];
    if ( exists $CONTROL{$unit} ) {
        $reader->{pos}++;
        return $CONTROL{$unit};
    }
    if ( ord('x') == $unit ) {
        my $val = hexval( $src, $reader->{pos} + 1, 2 );
        refuse( '\\x without two hex digits', $at ) if $val < 0;
        $reader->{pos} += 3;
        return $val;
    }
    if ( ord('u') == $unit ) {
        my $val = hexval( $src, $reader->{pos} + 1, 4 );
        refuse( '\\u without four hex digits',      $at ) if $val < 0;
        refuse( 'half of a character past the BMP', $at ) if ishalf($val);
        $reader->{pos} += 5;
        return $val;
    }
    if ( $SYNTAX{$unit} || ( $inclass && ord('-') == $unit ) ) {
        $reader->{pos}++;
        return $unit;
    }
    return -1 if exists $SETS{$unit};
    return -1 if !$inclass && ( ord('b') == $unit || ord('B') == $unit );
    if ( $inclass && ord('b') == $unit ) {
        $reader->{pos}++;
        return 0x08;
    }

    # A character past the BMP is named whole: both of its units.
    my $named =
      ishigh($unit)
      ? 0x10000 + ( ( $unit - 0xd800 ) << 10 ) + ( $src->[ $reader->{pos} + 1 ] - 0xdc00 )
      : $unit;
    return refuse( 'the escape \\' . chr($named), $at );
}

# One member of a class: a unit, or the ranges of a set.
sub member {
    my ( $reader, $opened ) = @_;
    my $at = $reader->{pos};
    refuse( 'a class that does not end', $opened ) if ended($reader);
    my $unit = $reader->{src}[$at];
    refuse( 'a [ in a class (write \\[)',          $at ) if ord('[') == $unit;
    refuse( 'a character past the BMP in a class', $at ) if ishigh($unit);
    $reader->{pos}++;
    return $unit if ord('\\') != $unit;
    my $got = escapedchar( $reader, 1 );
    return $got if 0 <= $got;
    my ( $ranges, $negated ) = @{ $SETS{ $reader->{src}[ $reader->{pos}++ ] } };
    return $negated ? complement($ranges) : $ranges;
}

sub parseclass {
    my ($reader) = @_;
    my $opened   = $reader->{pos}++;
    my $negated  = 0;
    if ( sees( $reader, '^' ) ) {
        $negated = 1;
        $reader->{pos}++;
    }
    my @ranges;
    refuse( 'a class with no member, or with ] as its first', $opened ) if sees( $reader, ']' );

    my $first = 1;
    while ( !sees( $reader, ']' ) ) {
        refuse( 'a class that does not end', $opened ) if ended($reader);
        if ( sees( $reader, '-' ) ) {

            # A hyphen stands for itself only as the first member or the last.
            refuse( 'a hyphen in a class that is neither first, last nor between two characters',
                $reader->{pos} )
              if !$first && !sees( $reader, ']', 1 );
            $reader->{pos}++;
            push @ranges, [ 0x2d, 0x2d ];
            $first = 0;
            next;
        }
        $first = 0;

        my $at  = $reader->{pos};
        my $low = member( $reader, $opened );
        if ( sees( $reader, '-' ) && !sees( $reader, ']', 1 ) ) {
            refuse( 'a range from a class escape', $at ) if ref $low;
            $reader->{pos}++;
            refuse( 'a class that does not end',      $opened )        if ended($reader);
            refuse( 'a range to an unescaped hyphen', $reader->{pos} ) if sees( $reader, '-' );
            my $toat = $reader->{pos};
            my $high = member( $reader, $opened );
            refuse( 'a range to a class escape', $toat ) if ref $high;
            refuse( 'a range out of order',      $at )   if $high < $low;
            push @ranges, [ $low, $high ];

            # What follows a range starts a new member, so a hyphen there would be a third end.
            refuse( 'a hyphen after a range', $reader->{pos} )
              if sees( $reader, '-' ) && !sees( $reader, ']', 1 );
        }
        elsif ( ref $low ) {
            push @ranges, @$low;
        }
        else {
            push @ranges, [ $low, $low ];
        }
    }
    $reader->{pos}++;
    return [ 'class', \@ranges, $negated ];
}

# The digits at $scan, read one by one: their value, or -1 for none, and
# where they end. A fifth digit is refused unread.
sub number {
    my ( $reader, $scan, $at ) = @_;
    my $src = $reader->{src};
    my ( $val, $digits ) = ( 0, 0 );
    while ( $scan < @$src && 0x30 <= $src->[$scan] && $src->[$scan] <= 0x39 ) {
        $digits++;
        refuse( 'a count past ' . MAXCOUNT(), $at ) if 4 < $digits;
        $val = $val * 10 + ( $src->[$scan] - 0x30 );
        $scan++;
    }
    return ( 0 < $digits ? $val : -1, $scan );
}

# A count at {: {m}, {m,} or {m,n}, digits only. No upper bound is undef.
sub parsecount {
    my ($reader) = @_;
    my $src      = $reader->{src};
    my $at       = $reader->{pos};
    my ( $low, $scan ) = number( $reader, $at + 1, $at );
    refuse( $NOCOUNT, $at ) if $low < 0;
    my $high = $low;
    if ( $scan < @$src && 0x2c == $src->[$scan] ) {
        $scan++;
        if ( $scan < @$src && 0x7d == $src->[$scan] ) {
            $high = undef;
        }
        else {
            ( $high, $scan ) = number( $reader, $scan, $at );
            refuse( $NOCOUNT, $at ) if $high < 0;
        }
    }
    refuse( $NOCOUNT,               $at ) if !( $scan < @$src && 0x7d == $src->[$scan] );
    refuse( 'a count out of order', $at ) if defined $high && $high < $low;
    refuse( 'a count past ' . MAXCOUNT(), $at )
      if MAXCOUNT() < $low || ( defined $high && MAXCOUNT() < $high );
    $reader->{pos} = $scan + 1;
    return ( $low, $high );
}

sub parseatom {
    my ($reader) = @_;
    my $src      = $reader->{src};
    my $at       = $reader->{pos};
    if ( sees( $reader, '(' ) ) {
        $reader->{pos}++;
        if ( sees( $reader, '?' ) ) {
            refuse( 'a group that opens with (? and is not (?:', $at ) if !sees( $reader, ':', 1 );
            $reader->{pos} += 2;
        }
        $reader->{depth}++;
        refuse( 'groups nested past ' . MAXDEPTH(), $at ) if MAXDEPTH() < $reader->{depth};
        my $inner = parsealt($reader);
        $reader->{depth}--;
        refuse( 'a group that does not close', $at ) if !sees( $reader, ')' );
        $reader->{pos}++;
        return [ 'group', $inner ];
    }
    return parseclass($reader) if sees( $reader, '[' );
    if ( sees( $reader, '.' ) ) {
        $reader->{pos}++;
        return [ 'class', \@LINEEND, 1 ];
    }
    if ( sees( $reader, '^' ) ) {
        $reader->{pos}++;
        return ['start'];
    }
    if ( sees( $reader, '$' ) ) {
        $reader->{pos}++;
        return ['end'];
    }
    if ( sees( $reader, '\\' ) ) {
        $reader->{pos}++;
        my $unit = escapedchar( $reader, 0 );
        return [ 'char', $unit ] if 0 <= $unit;
        my $name = $src->[ $reader->{pos}++ ];
        return [ 'boundary', 0 ] if ord('b') == $name;
        return [ 'boundary', 1 ] if ord('B') == $name;
        return [ 'class', @{ $SETS{$name} } ];
    }
    refuse( 'a quantifier with nothing to repeat', $at )
      if sees( $reader, '*' ) || sees( $reader, '+' ) || sees( $reader, '?' );
    refuse( 'a { with nothing to repeat (write \\{)', $at ) if sees( $reader, '{' );
    refuse( 'a ' . chr( $src->[$at] ) . ' that closes nothing (write it with a backslash)', $at )
      if sees( $reader, '}' ) || sees( $reader, ']' );
    $reader->{pos}++;
    return [ 'char', $src->[$at] ] if !ishigh( $src->[$at] );

    # Its two units, in order. A quantifier here would repeat the second alone.
    $reader->{pos}++;
    refuse( 'a quantifier on a character past the BMP (group it)', $reader->{pos} )
      if sees( $reader, '*' ) || sees( $reader, '+' ) || sees( $reader, '?' ) || sees( $reader, '{' );
    return [ 'seq', [ [ 'char', $src->[$at] ], [ 'char', $src->[ $at + 1 ] ] ] ];
}

sub parseterm {
    my ($reader) = @_;
    my $atom     = parseatom($reader);
    my $at       = $reader->{pos};
    my ( $low, $high );
    if ( sees( $reader, '*' ) ) {
        $reader->{pos}++;
        ( $low, $high ) = ( 0, undef );
    }
    elsif ( sees( $reader, '+' ) ) {
        $reader->{pos}++;
        ( $low, $high ) = ( 1, undef );
    }
    elsif ( sees( $reader, '?' ) ) {
        $reader->{pos}++;
        ( $low, $high ) = ( 0, 1 );
    }
    elsif ( sees( $reader, '{' ) ) {
        ( $low, $high ) = parsecount($reader);
    }
    else {
        return $atom;
    }
    refuse( 'a quantifier on an assertion', $at ) if $ASSERTION{ $atom->[0] };
    refuse( 'a lazy quantifier (the greedy one matches the same texts)', $reader->{pos} )
      if sees( $reader, '?' );
    refuse( 'a quantifier on a quantifier', $reader->{pos} )
      if sees( $reader, '*' ) || sees( $reader, '+' ) || sees( $reader, '{' );
    return [ 'repeat', $atom, $low, $high ];
}

sub parseseq {
    my ($reader) = @_;
    my @nodes;
    while ( !ended($reader) && !sees( $reader, '|' ) && !sees( $reader, ')' ) ) {
        push @nodes, parseterm($reader);
    }
    return [ 'seq', \@nodes ];
}

sub parsealt {
    my ($reader) = @_;
    my @branches = ( parseseq($reader) );
    while ( sees( $reader, '|' ) ) {
        $reader->{pos}++;
        push @branches, parseseq($reader);
    }
    return 1 == @branches ? $branches[0] : [ 'alt', \@branches ];
}

# Counts multiply through nesting, and the product has a ceiling of its own.
sub weigh {
    my ( $node, $room ) = @_;

    # A tree is a few nodes deep for each group: bounded, and past the depth perl warns at.
    no warnings 'recursion';
    my $kind = $node->[0];
    if ( 'repeat' eq $kind ) {
        my $most = defined $node->[3] ? $node->[3] : $node->[2];
        refuse( 'counts that multiply past ' . MAXCOUNT(), 0 ) if $room < $most;
        weigh( $node->[1], 0 < $most ? int( $room / $most ) : $room );
    }
    elsif ( 'group' eq $kind ) {
        weigh( $node->[1], $room );
    }
    elsif ( 'seq' eq $kind || 'alt' eq $kind ) {
        for my $kid ( @{ $node->[1] } ) {
            weigh( $kid, $room );
        }
    }
    return;
}

# The tree of a source in the subset, or nothing and the sentence that says
# why not.
sub parse {
    my ($source) = @_;
    my $src = units($source);
    my ( $root, $refusal );
    {
        # A refusal is the gate's own: the caller's $@ and die handler never meet it.
        local $@;
        local $SIG{__DIE__};
        $root = eval {
            my $at = 0;
            while ( $at < @$src ) {
                if ( ishigh( $src->[$at] ) && $at + 1 < @$src && islow( $src->[ $at + 1 ] ) ) {
                    $at += 2;
                    next;
                }
                refuse( 'half of a character past the BMP', $at ) if ishalf( $src->[$at] );
                $at++;
            }
            refuse( 'an empty pattern', 0 ) if 0 == @$src;

            my $reader = { src => $src, pos => 0, depth => 0 };
            my $tree   = parsealt($reader);
            refuse( 'a ) that closes nothing', $reader->{pos} ) if !ended($reader);
            weigh( $tree, MAXCOUNT );
            $tree;
        };
        $refusal = $@ if !defined $root;
    }
    return $root if defined $root;
    die $refusal if 'ARRAY' ne ref $refusal;
    my ( $what, $at ) = @$refusal;
    return ( undef, 'pattern outside the subset: ' . $what . ' at ' . $at . ': /' . $source . '/' );
}

sub one {
    my ($value) = @_;
    my $alnum =
         ( 0x30 <= $value && $value <= 0x39 )
      || ( 0x41 <= $value && $value <= 0x5a )
      || ( 0x61 <= $value && $value <= 0x7a );
    return $alnum ? chr($value) : sprintf( '\\x{%X}', $value );
}

sub span {
    my ( $lo, $hi ) = @_;
    return $lo == $hi ? one($lo) : one($lo) . '-' . one($hi);
}

# Where a unit stands in what perl's engine is handed.
sub moved {
    my ($unit) = @_;
    for my $run (@MOVED) {
        my ( $first, $last, $to ) = @$run;
        return $to + $unit - $first if $first <= $unit && $unit <= $last;
    }
    return $unit;
}

# The ranges of a class, cut where a run of moved units begins and ends.
sub spans {
    my ($ranges) = @_;
    my $out = '';
    for my $range (@$ranges) {
        my ( $lo, $hi ) = @$range;
        for my $run (@MOVED) {
            my ( $first, $last ) = @$run;
            next if $hi < $first || $last < $lo;
            $out .= span( $lo, $first - 1 ) if $lo < $first;
            $out .= span( moved( max( $lo, $first ) ), moved( min( $hi, $last ) ) );
            $lo = $last + 1;
        }
        $out .= span( $lo, $hi ) if $lo <= $hi;
    }
    return $out;
}

sub emitnode {
    my ($node) = @_;

    # Bounded as weigh is.
    no warnings 'recursion';
    my $kind = $node->[0];
    return one( moved( $node->[1] ) ) if 'char' eq $kind;
    return '[' . ( $node->[2] ? '^' : '' ) . spans( $node->[1] ) . ']' if 'class' eq $kind;
    return '\\A'                                if 'start' eq $kind;
    return '\\z'                                if 'end' eq $kind;
    return $AROUND[ $node->[1] ]                if 'boundary' eq $kind;
    return '(?:' . emitnode( $node->[1] ) . ')' if 'group' eq $kind;
    return join( '',  map { emitnode($_) } @{ $node->[1] } ) if 'seq' eq $kind;
    return join( '|', map { emitnode($_) } @{ $node->[1] } ) if 'alt' eq $kind;

    my ( undef, $inner, $low, $high ) = @$node;
    my $body = $COUNTABLE{ $inner->[0] } ? emitnode($inner) : '(?:' . emitnode($inner) . ')';
    return $body . '*'               if 0 == $low && !defined $high;
    return $body . '+'               if 1 == $low && !defined $high;
    return $body . '{' . $low . ',}' if !defined $high;
    return $body . '?'               if 0 == $low && 1 == $high;
    return $body . '{' . $low . '}'  if $low == $high;
    return $body . '{' . $low . ',' . $high . '}';
}

# The tree written out for perl's engine, so that none of its own readings
# of an escape, a class or a brace reaches the answer.
sub emit {
    my ($root) = @_;

    # One group, so that an alternation at the top stays whole.
    return '(?:' . emitnode($root) . ')';
}

# The text as perl's engine is handed it: one character a unit, each where
# the written pattern looks for it.
sub maptext {
    my ($text) = @_;
    return pack 'W*', map { moved($_) } @{ units($text) };
}

# Nothing when the source is in the subset, otherwise one sentence that says
# why not. It never dies.
sub checkpattern {
    my ($source) = @_;
    my ( undef, $refusal ) = parse($source);
    return $refusal;
}

# Whether the pattern is found anywhere in the text, or nothing and the
# gate's sentence for a source outside the subset.
sub search {
    my ( $source, $text ) = @_;
    my ( $root, $refusal ) = parse($source);
    return ( undef, $refusal ) if !defined $root;
    my $pattern = emit($root);
    my $mapped  = maptext($text);

    # Perl warns of a count on what may match nothing, which the subset allows.
    no warnings 'regexp';
    return $mapped =~ /$pattern/ ? 1 : 0;
}

1;
