package Voxgig::Omni::Util;

# Omni internal JSON utilities.
#
# This module is deliberately self-contained: the omni runner must be able
# to test *any* library, including libraries that provide these same
# operations, so it can never borrow them from the system under test.
# Core modules only, by design.
#
# NOTE: a Perl scalar has no type, but its flags say how Perl made it. So the
# number 5 and the text "5" are two values here, save where `_madeas` cannot
# tell.

use strict;
use warnings;

use B            ();
use JSON::PP     ();
use Scalar::Util qw(blessed looks_like_number refaddr);

use Exporter 'import';

our @EXPORT_OK = qw(
  ABSENT NULLMARK UNDEFMARK EXISTSMARK
  clone deepequal getpath isabsent isbool islist ismap isnode isnum istext
  jsonstr numstr pathify stringify units walk
);

use constant NULLMARK   => '__NULL__';      # Value is JSON null.
use constant UNDEFMARK  => '__UNDEF__';     # Value is not present.
use constant EXISTSMARK => '__EXISTS__';    # Value exists (not undefined).

# Perl has undef for null, so absence needs its own marker.
{
    package Voxgig::Omni::Absent;
    use overload '""' => sub { 'ABSENT' }, 'bool' => sub { 0 }, fallback => 1;
    my $instance;
    sub mark { $instance ||= bless {}, __PACKAGE__; return $instance }
}

sub ABSENT { return Voxgig::Omni::Absent::mark() }

sub isabsent { my ($val) = @_; return blessed($val) && $val->isa('Voxgig::Omni::Absent') ? 1 : 0 }

# A map (JSON object)?
sub ismap { my ($val) = @_; return ref($val) eq 'HASH' ? 1 : 0 }

# A list (JSON array)?
sub islist { my ($val) = @_; return ref($val) eq 'ARRAY' ? 1 : 0 }

# A container (map or list)?
sub isnode { my ($val) = @_; return ismap($val) || islist($val) }

# A JSON boolean?
sub isbool { my ($val) = @_; return JSON::PP::is_bool($val) ? 1 : 0 }

use constant { NUMBER => 1, TEXT => 2 };

# What Perl made a scalar as: a number, a text, or both where it cannot tell.
# An older Perl may leave the same flags on a number that has been written and
# on a text that has been counted with. A newer one leaves all of them on two
# constants of its own: the 0 that counts an empty list, and a true, which an
# older JSON::PP takes for no boolean.
sub _madeas {
    my ($val) = @_;
    return 0 if !defined $val || ref $val || isbool($val);

    my $flags = B::svref_2object( \$val )->FLAGS;
    my ( $whole, $float ) = map { 0 != ( $flags & $_ ) } B::SVf_IOK(), B::SVf_NOK();
    return TEXT   if !$whole && !$float;
    return NUMBER if !( $flags & B::SVf_POK() );

    my $unsure = $] < 5.036 || $whole && $float && ( '0' eq $val || '1' eq $val );
    return $unsure && $val eq ( 0 + $val ) ? NUMBER | TEXT : TEXT;
}

# A JSON number? A text that reads as a number is not one.
sub isnum { return 0 != ( _madeas( $_[0] ) & NUMBER ) ? 1 : 0 }

# A JSON string?
sub istext { return 0 != ( _madeas( $_[0] ) & TEXT ) ? 1 : 0 }

# Deep copy a JSON value. Other values pass through by reference.
sub clone {
    my ($val) = @_;

    if ( islist($val) ) {
        return [ map { clone($_) } @$val ];
    }

    if ( ismap($val) ) {
        my %out;
        for my $key ( keys %$val ) {
            $out{$key} = clone( $val->{$key} );
        }
        return \%out;
    }

    return $val;
}

# Read a value by path. Returns ABSENT when any step is missing.
sub getpath {
    my ( $val, $path ) = @_;
    my $current = $val;

    for my $part (@$path) {
        if ( islist($current) ) {
            return ABSENT() if !looks_like_number($part);
            my $index = int($part);
            return ABSENT() if $index < 0 || $index >= scalar(@$current);
            $current = $current->[$index];
        }
        elsif ( ismap($current) ) {
            my $key = "$part";
            return ABSENT() if !exists $current->{$key};
            $current = $current->{$key};
        }
        else {
            return ABSENT();
        }
    }

    return $current;
}

# Depth-first walk: children first, then the containing node.
sub walk {
    my ( $val, $apply, $key, $parent, $path ) = @_;
    my $curpath = $path || [];

    if ( isnode($val) ) {
        if ( islist($val) ) {
            for my $index ( 0 .. $#$val ) {
                $val->[$index] =
                  walk( $val->[$index], $apply, $index, $val, [ @$curpath, $index ] );
            }
        }
        else {
            for my $childkey ( keys %$val ) {
                $val->{$childkey} =
                  walk( $val->{$childkey}, $apply, $childkey, $val, [ @$curpath, $childkey ] );
            }
        }
    }

    return $apply->( $key, $val, $parent, $curpath );
}

# Deep structural equality: numbers by value, bools never numbers.
sub deepequal {
    my ( $a, $b ) = @_;

    if ( isbool($a) || isbool($b) ) {
        return ( isbool($a) && isbool($b) && ( $a ? 1 : 0 ) == ( $b ? 1 : 0 ) ) ? 1 : 0;
    }

    if ( isabsent($a) || isabsent($b) ) {
        return ( isabsent($a) && isabsent($b) ) ? 1 : 0;
    }

    if ( !defined $a || !defined $b ) {
        return ( !defined $a && !defined $b ) ? 1 : 0;
    }

    if ( islist($a) && islist($b) ) {
        return 0 if scalar(@$a) != scalar(@$b);
        for my $index ( 0 .. $#$a ) {
            return 0 if !deepequal( $a->[$index], $b->[$index] );
        }
        return 1;
    }

    if ( ismap($a) && ismap($b) ) {
        return 0 if scalar( keys %$a ) != scalar( keys %$b );
        for my $key ( keys %$a ) {
            return 0 if !exists $b->{$key};
            return 0 if !deepequal( $a->{$key}, $b->{$key} );
        }
        return 1;
    }

    return 0 if ref($a) ne ref($b);

    if ( isnum($a) && isnum($b) ) {

        # NaN equals NaN: deepequal is structural, not IEEE (as canonical).
        # NaN is the only value that is not equal to itself.
        return 1 if $a != $a && $b != $b;

        return ( $a == $b ) ? 1 : 0;
    }

    return 0 if isnum($a) && !istext($a) || isnum($b) && !istext($b);

    return ( "$a" eq "$b" ) ? 1 : 0;
}

# mant * 10**scale as Perl reads it. The text has no decimal point, so the
# locale has no say in it.
sub _numread {
    my ( $mant, $scale ) = @_;
    return 0 + "${mant}e${scale}";
}

# The fewest digits that read back as $num, laid out as JavaScript's
# String($num) lays them out, with '.' for the point whatever the locale.
sub _shortest {
    my ($num) = @_;

    # An integer past 2**53 is written as the double JavaScript holds it as.
    $num = unpack 'd', pack 'd', $num;
    my $mag = abs($num);
    my ( $mant, $scale );

    for my $prec ( 0 .. 16 ) {
        my ( $head, $exp ) = sprintf( '%.*e', $prec, $mag ) =~ /^(.*)e([-+]\d+)$/;
        ( $mant = $head ) =~ s/\D//g;
        $mant  = 0 + $mant;
        $scale = $exp - $prec;

        my $read = _numread( $mant, $scale );
        last if $read == $mag;

        # The nearest text of this length is not always one that reads back:
        # the doubles below a power of two lie closer than those above it, so
        # the text one step the other way may, where the nearest does not.
        my $near = $read < $mag ? $mant + 1 : $mant - 1;
        if ( _numread( $near, $scale ) == $mag ) {
            $mant = $near;
            last;
        }
    }

    my $digits = "$mant";
    my $point  = $scale + length $digits;
    $digits =~ s/0+$//;
    my $count = length $digits;

    my $out;
    if ( $count <= $point && $point <= 21 ) {
        $out = $digits . ( '0' x ( $point - $count ) );
    }
    elsif ( 0 < $point && $point <= 21 ) {
        $out = substr( $digits, 0, $point ) . '.' . substr( $digits, $point );
    }
    elsif ( -6 < $point && $point <= 0 ) {
        $out = '0.' . ( '0' x -$point ) . $digits;
    }
    else {
        $out = substr( $digits, 0, 1 ) . ( 1 < $count ? '.' . substr( $digits, 1 ) : '' )
          . ( 1 > $point ? 'e-' : 'e+' ) . abs( $point - 1 );
    }

    return ( $num < 0 ? '-' : '' ) . $out;
}

# Render a number the same way in every port: 5.0 prints as 5.
sub numstr {
    my ($val) = @_;
    my $num = 0 + $val;

    # Neither an infinity nor NaN has a zero multiple.
    return 'null' if $num * 0 != 0;

    if ( $num == int($num) && abs($num) < 2**53 ) {
        return sprintf( '%d', $num );
    }

    return _shortest($num);
}

sub quote {
    my ($val) = @_;
    my $text = defined $val ? "$val" : '';
    my $out  = '"';
    for my $char ( split //, $text ) {
        if    ( $char eq '"' )  { $out .= '\\"' }
        elsif ( $char eq "\\" ) { $out .= '\\\\' }
        elsif ( $char eq "\n" ) { $out .= '\\n' }
        elsif ( $char eq "\r" ) { $out .= '\\r' }
        elsif ( $char eq "\t" ) { $out .= '\\t' }
        elsif ( ord($char) < 0x20 ) { $out .= sprintf( '\\u%04x', ord($char) ) }
        else                        { $out .= $char }
    }
    return $out . '"';
}

# The UTF-16 units of a text, as a RegExp counts it: a character past the
# BMP is two, and half of one is a unit like any other.
sub units {
    my ($text) = @_;
    my @out;
    for my $code ( unpack 'W*', $text ) {
        if ( $code < 0x10000 ) {
            push @out, $code;
        }
        elsif ( 0x10ffff < $code ) {

            # Perl holds code points Unicode has none for: each is read as U+FFFD.
            push @out, 0xfffd;
        }
        else {
            my $past = $code - 0x10000;
            push @out, 0xd800 + ( $past >> 10 ), 0xdc00 + ( $past & 0x3ff );
        }
    }
    return \@out;
}

# Keys in the order of their UTF-16 units, so one past the BMP comes before
# one from U+E000 up, as the canonical sorts them.
sub unitsorted {
    my @keys  = @_;
    my %order = map { $_ => pack( 'n*', @{ units($_) } ) } @keys;
    return sort { $order{$a} cmp $order{$b} } @keys;
}

# Compact JSON text with map keys sorted, identical in every port.
# `$seen` holds the ancestors of `$val` only, so a cycle renders as
# "[Circular]" while a value shared by two siblings renders in full.
sub jsonstr {
    my ( $val, $seen ) = @_;

    return 'undefined' if isabsent($val);
    return 'null'      if !defined $val;
    return ( $val ? 'true' : 'false' ) if isbool($val);

    if ( islist($val) || ismap($val) ) {
        $seen ||= {};
        my $addr = refaddr($val);
        return quote('[Circular]') if $seen->{$addr};

        $seen->{$addr} = 1;
        my $out =
          islist($val)
          ? '[' . join( ',', map { jsonstr( $_, $seen ) } @$val ) . ']'
          : '{'
          . join( ',', map { quote($_) . ':' . jsonstr( $val->{$_}, $seen ) } unitsorted( keys %$val ) )
          . '}';
        delete $seen->{$addr};
        return $out;
    }

    return '[Function]' if ref($val) eq 'CODE';

    return numstr($val) if isnum($val);

    return quote($val);
}

# Strings verbatim, everything else as compact JSON.
sub stringify {
    my ($val) = @_;
    return istext($val) && !isnum($val) ? "$val" : jsonstr($val);
}

# Render a path as a dotted string.
sub pathify {
    my ($path) = @_;
    return join( '.', map { "$_" } @{ $path || [] } );
}

1;
