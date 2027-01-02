<?php

/**
 * The pattern subset: its gate, and the pattern PCRE is handed.
 *
 * DOCS.md gives the grammar. A source and a text are read by UTF-16 unit,
 * as a RegExp reads them: a character past the BMP is two.
 */

declare(strict_types=1);

namespace Voxgig\Omni;

/** Why a source is outside the subset, and at which unit. */
final class Outside extends \Exception
{
    public function __construct(public readonly string $what, public readonly int $at)
    {
        parent::__construct($what . ' at ' . $at);
    }
}

/** One source, read into a tree. A refusal is thrown as Outside. */
final class Pattern
{
    private const MAXCOUNT = 1000;
    private const MAXDEPTH = 50;

    private const DIGIT = [[0x30, 0x39]];
    private const WORD = [[0x30, 0x39], [0x41, 0x5a], [0x5f, 0x5f], [0x61, 0x7a]];
    private const SPACE = [
        [0x09, 0x0d], [0x20, 0x20], [0xa0, 0xa0], [0x1680, 0x1680], [0x2000, 0x200a],
        [0x2028, 0x2029], [0x202f, 0x202f], [0x205f, 0x205f], [0x3000, 0x3000], [0xfeff, 0xfeff],
    ];
    private const LINEEND = [[0x0a, 0x0a], [0x0d, 0x0d], [0x2028, 0x2029]];

    /** The set an escape names, by its small letter. The capital negates it. */
    private const SETS = ['d' => self::DIGIT, 'w' => self::WORD, 's' => self::SPACE];
    private const CONTROL = ['t' => 0x09, 'n' => 0x0a, 'v' => 0x0b, 'f' => 0x0c, 'r' => 0x0d];

    /**
     * What a backslash may stand before to mean the character itself. In a
     * class the hyphen joins them.
     */
    private const SYNTAX = '^$\\.*+?()[]{}|/';

    /** The bounds of a quantifier of one character. No upper bound is null. */
    private const BOUNDS = ['*' => [0, null], '+' => [1, null], '?' => [0, 1]];

    private const NOCOUNT = 'a { that opens no count (write \\{)';

    private const WORDSET = '[0-9A-Za-z_]';

    /**
     * A boundary is spelled out: under `u` the one PCRE has follows every
     * letter Unicode has.
     */
    private const BOUNDARY = '(?:(?<=' . self::WORDSET . ')(?!' . self::WORDSET . ')'
        . '|(?<!' . self::WORDSET . ')(?=' . self::WORDSET . '))';
    private const NOBOUNDARY = '(?:(?<=' . self::WORDSET . ')(?=' . self::WORDSET . ')'
        . '|(?<!' . self::WORDSET . ')(?!' . self::WORDSET . '))';

    /**
     * Added to half of a character past the BMP, it gives where the half
     * stands in plane 15, so that a character of PCRE is one unit.
     */
    private const HALF = 0xf0000 - 0xd800;

    private int $pos = 0;
    private int $depth = 0;

    private function __construct(private readonly array $src)
    {
    }

    /**
     * The UTF-16 units of a text, its bytes read as UTF-8. A run of bytes
     * that is no UTF-8 is one U+FFFD, and the byte that ended the run is read
     * again, as a browser reads it.
     */
    private static function units(string $text): \Generator
    {
        $len = strlen($text);
        $at = 0;
        while ($at < $len) {
            $lead = ord($text[$at]);
            $at++;
            if ($lead < 0x80) {
                yield $lead;
                continue;
            }

            // How many bytes the lead asks for, and the range of the first.
            $more = match (true) {
                0xc2 <= $lead && $lead <= 0xdf => 1,
                0xe0 <= $lead && $lead <= 0xef => 2,
                0xf0 <= $lead && $lead <= 0xf4 => 3,
                default => 0,
            };
            $low = [0xe0 => 0xa0, 0xf0 => 0x90][$lead] ?? 0x80;
            $high = [0xed => 0x9f, 0xf4 => 0x8f][$lead] ?? 0xbf;

            $code = 0 < $more ? $lead & (0x3f >> $more) : 0xfffd;
            for (; 0 < $more; $more--) {
                $next = $at < $len ? ord($text[$at]) : 0;
                if ($next < $low || $high < $next) {
                    $code = 0xfffd;
                    break;
                }
                $code = ($code << 6) | ($next & 0x3f);
                $low = 0x80;
                $high = 0xbf;
                $at++;
            }

            if ($code < 0x10000) {
                yield $code;
            } else {
                yield 0xd800 + (($code - 0x10000) >> 10);
                yield 0xdc00 + ($code & 0x3ff);
            }
        }
    }

    /** A code point as UTF-8. */
    private static function character(int $code): string
    {
        if ($code < 0x80) {
            return chr($code);
        }
        $last = chr(0x80 | ($code & 0x3f));
        if ($code < 0x800) {
            return chr(0xc0 | ($code >> 6)) . $last;
        }
        $last = chr(0x80 | (($code >> 6) & 0x3f)) . $last;
        if ($code < 0x10000) {
            return chr(0xe0 | ($code >> 12)) . $last;
        }
        return chr(0xf0 | ($code >> 18)) . chr(0x80 | (($code >> 12) & 0x3f)) . $last;
    }

    private static function ishigh(int $unit): bool
    {
        return 0xd800 <= $unit && $unit <= 0xdbff;
    }

    private static function ishalf(int $unit): bool
    {
        return 0xd800 <= $unit && $unit <= 0xdfff;
    }

    private static function complement(array $ranges): array
    {
        $out = [];
        $from = 0;
        foreach ($ranges as [$low, $high]) {
            if ($from < $low) {
                $out[] = [$from, $low - 1];
            }
            $from = $high + 1;
        }
        if ($from <= 0xffff) {
            $out[] = [$from, 0xffff];
        }
        return $out;
    }

    /** The unit at $at, or -1 past the end. */
    private function unit(int $at): int
    {
        return $this->src[$at] ?? -1;
    }

    private function sees(string $char, int $offset = 0): bool
    {
        return ord($char) === $this->unit($this->pos + $offset);
    }

    private function ended(): bool
    {
        return count($this->src) <= $this->pos;
    }

    /** Whether a quantifier of one character stands here. */
    private function seesrepeat(): bool
    {
        return $this->sees('*') || $this->sees('+') || $this->sees('?');
    }

    /** The value of $count hex digits at $at, or -1. */
    private function hexval(int $at, int $count): int
    {
        $val = 0;
        for ($step = 0; $step < $count; $step++) {
            $unit = $this->unit($at + $step);
            if (0x30 <= $unit && $unit <= 0x39) {
                $digit = $unit - 0x30;
            } elseif (0x41 <= $unit && $unit <= 0x46) {
                $digit = $unit - 0x37;
            } elseif (0x61 <= $unit && $unit <= 0x66) {
                $digit = $unit - 0x57;
            } else {
                return -1;
            }
            $val = $val * 16 + $digit;
        }
        return $val;
    }

    /**
     * One escaped character: its unit, or -1 when the escape names a set or
     * an assertion, which is left unread.
     */
    private function escapedchar(bool $inclass): int
    {
        $at = $this->pos - 1;
        if ($this->ended()) {
            throw new Outside('a backslash at the end', $at);
        }
        $unit = $this->src[$this->pos];
        $char = $unit < 0x80 ? chr($unit) : '';
        if (isset(self::CONTROL[$char])) {
            $this->pos++;
            return self::CONTROL[$char];
        }
        if ('x' === $char) {
            $val = $this->hexval($this->pos + 1, 2);
            if ($val < 0) {
                throw new Outside('\\x without two hex digits', $at);
            }
            $this->pos += 3;
            return $val;
        }
        if ('u' === $char) {
            $val = $this->hexval($this->pos + 1, 4);
            if ($val < 0) {
                throw new Outside('\\u without four hex digits', $at);
            }
            if (self::ishalf($val)) {
                throw new Outside('half of a character past the BMP', $at);
            }
            $this->pos += 5;
            return $val;
        }
        if (('' !== $char && str_contains(self::SYNTAX, $char)) || ($inclass && '-' === $char)) {
            $this->pos++;
            return $unit;
        }
        if (isset(self::SETS[strtolower($char)])) {
            return -1;
        }
        if (!$inclass && ('b' === $char || 'B' === $char)) {
            return -1;
        }
        if ($inclass && 'b' === $char) {
            $this->pos++;
            return 0x08;
        }
        // A character past the BMP is named whole: both of its units.
        $named = self::ishigh($unit)
            ? 0x10000 + (($unit - 0xd800) << 10) + ($this->src[$this->pos + 1] - 0xdc00) : $unit;
        throw new Outside('the escape \\' . self::character($named), $at);
    }

    /** One member of a class: a unit, or the ranges of a set. */
    private function member(int $opened): int|array
    {
        $at = $this->pos;
        if ($this->ended()) {
            throw new Outside('a class that does not end', $opened);
        }
        $unit = $this->src[$at];
        if ($this->sees('[')) {
            throw new Outside('a [ in a class (write \\[)', $at);
        }
        if (self::ishigh($unit)) {
            throw new Outside('a character past the BMP in a class', $at);
        }
        $this->pos++;
        if (0x5c !== $unit) {
            return $unit;
        }
        $got = $this->escapedchar(true);
        if (0 <= $got) {
            return $got;
        }
        $name = chr($this->src[$this->pos]);
        $this->pos++;
        $ranges = self::SETS[strtolower($name)];
        return strtolower($name) === $name ? $ranges : self::complement($ranges);
    }

    private function parseclass(): array
    {
        $opened = $this->pos;
        $this->pos++;
        $negated = $this->sees('^');
        if ($negated) {
            $this->pos++;
        }
        $ranges = [];
        if ($this->sees(']')) {
            throw new Outside('a class with no member, or with ] as its first', $opened);
        }

        $first = true;
        while (!$this->sees(']')) {
            if ($this->ended()) {
                throw new Outside('a class that does not end', $opened);
            }
            if ($this->sees('-')) {
                // A hyphen stands for itself only as the first member or the last.
                if (!$first && !$this->sees(']', 1)) {
                    throw new Outside(
                        'a hyphen in a class that is neither first, last nor between two characters',
                        $this->pos
                    );
                }
                $this->pos++;
                $ranges[] = [0x2d, 0x2d];
                $first = false;
                continue;
            }
            $first = false;

            $at = $this->pos;
            $low = $this->member($opened);
            if ($this->sees('-') && !$this->sees(']', 1)) {
                if (!is_int($low)) {
                    throw new Outside('a range from a class escape', $at);
                }
                $this->pos++;
                if ($this->ended()) {
                    throw new Outside('a class that does not end', $opened);
                }
                if ($this->sees('-')) {
                    throw new Outside('a range to an unescaped hyphen', $this->pos);
                }
                $toat = $this->pos;
                $high = $this->member($opened);
                if (!is_int($high)) {
                    throw new Outside('a range to a class escape', $toat);
                }
                if ($high < $low) {
                    throw new Outside('a range out of order', $at);
                }
                $ranges[] = [$low, $high];
                // What follows a range starts a new member, so a hyphen there would be a third end.
                if ($this->sees('-') && !$this->sees(']', 1)) {
                    throw new Outside('a hyphen after a range', $this->pos);
                }
            } elseif (is_int($low)) {
                $ranges[] = [$low, $low];
            } else {
                array_push($ranges, ...$low);
            }
        }
        $this->pos++;
        return ['class', $ranges, $negated];
    }

    /**
     * The digits at $scan, read one by one: their value, or -1 for none.
     * $scan is left where they end. A fifth digit is refused unread.
     */
    private function number(int &$scan, int $at): int
    {
        $val = 0;
        $digits = 0;
        while (0x30 <= $this->unit($scan) && $this->unit($scan) <= 0x39) {
            $digits++;
            if (4 < $digits) {
                throw new Outside('a count past ' . self::MAXCOUNT, $at);
            }
            $val = $val * 10 + $this->unit($scan) - 0x30;
            $scan++;
        }
        return 0 < $digits ? $val : -1;
    }

    /** A count at `{`: {m}, {m,} or {m,n}, digits only. No upper bound is null. */
    private function parsecount(): array
    {
        $at = $this->pos;
        $scan = $at + 1;
        $low = $this->number($scan, $at);
        if ($low < 0) {
            throw new Outside(self::NOCOUNT, $at);
        }
        $high = $low;
        if (0x2c === $this->unit($scan)) {
            $scan++;
            if (0x7d === $this->unit($scan)) {
                $high = null;
            } else {
                $high = $this->number($scan, $at);
                if ($high < 0) {
                    throw new Outside(self::NOCOUNT, $at);
                }
            }
        }
        if (0x7d !== $this->unit($scan)) {
            throw new Outside(self::NOCOUNT, $at);
        }
        if (null !== $high && $high < $low) {
            throw new Outside('a count out of order', $at);
        }
        if (self::MAXCOUNT < max($low, $high ?? 0)) {
            throw new Outside('a count past ' . self::MAXCOUNT, $at);
        }
        $this->pos = $scan + 1;
        return [$low, $high];
    }

    private function parsegroup(): array
    {
        $at = $this->pos;
        $this->pos++;
        if ($this->sees('?')) {
            if (!$this->sees(':', 1)) {
                throw new Outside('a group that opens with (? and is not (?:', $at);
            }
            $this->pos += 2;
        }
        $this->depth++;
        if (self::MAXDEPTH < $this->depth) {
            throw new Outside('groups nested past ' . self::MAXDEPTH, $at);
        }
        $inner = $this->parsealt();
        $this->depth--;
        if (!$this->sees(')')) {
            throw new Outside('a group that does not close', $at);
        }
        $this->pos++;
        return ['group', $inner];
    }

    private function parseescape(): array
    {
        $this->pos++;
        $unit = $this->escapedchar(false);
        if (0 <= $unit) {
            return ['char', $unit];
        }
        $name = chr($this->src[$this->pos]);
        $this->pos++;
        $small = strtolower($name);
        return 'b' === $small ? ['boundary', $small !== $name] : ['class', self::SETS[$small], $small !== $name];
    }

    private function parseatom(): array
    {
        $at = $this->pos;
        if ($this->sees('(')) {
            return $this->parsegroup();
        }
        if ($this->sees('[')) {
            return $this->parseclass();
        }
        if ($this->sees('\\')) {
            return $this->parseescape();
        }
        if ($this->seesrepeat()) {
            throw new Outside('a quantifier with nothing to repeat', $at);
        }
        if ($this->sees('{')) {
            throw new Outside('a { with nothing to repeat (write \\{)', $at);
        }
        if ($this->sees('}') || $this->sees(']')) {
            throw new Outside('a ' . chr($this->src[$at]) . ' that closes nothing (write it with a backslash)', $at);
        }

        $unit = $this->src[$at];
        $this->pos++;
        if (self::ishigh($unit)) {
            // Its two units, in order. A quantifier here would repeat the second alone.
            $this->pos++;
            if ($this->seesrepeat() || $this->sees('{')) {
                throw new Outside('a quantifier on a character past the BMP (group it)', $this->pos);
            }
            return ['seq', [['char', $unit], ['char', $this->src[$at + 1]]]];
        }
        return match ($unit) {
            0x2e => ['class', self::LINEEND, true],
            0x5e => ['start'],
            0x24 => ['end'],
            default => ['char', $unit],
        };
    }

    private function parseterm(): array
    {
        $atom = $this->parseatom();
        $at = $this->pos;
        if ($this->seesrepeat()) {
            $bounds = self::BOUNDS[chr($this->src[$at])];
            $this->pos++;
        } elseif ($this->sees('{')) {
            $bounds = $this->parsecount();
        } else {
            return $atom;
        }
        if (in_array($atom[0], ['start', 'end', 'boundary'], true)) {
            throw new Outside('a quantifier on an assertion', $at);
        }
        if ($this->sees('?')) {
            throw new Outside('a lazy quantifier (the greedy one matches the same texts)', $this->pos);
        }
        if ($this->seesrepeat() || $this->sees('{')) {
            throw new Outside('a quantifier on a quantifier', $this->pos);
        }
        return ['repeat', $atom, $bounds[0], $bounds[1]];
    }

    private function parseseq(): array
    {
        $nodes = [];
        while (!$this->ended() && !$this->sees('|') && !$this->sees(')')) {
            $nodes[] = $this->parseterm();
        }
        return ['seq', $nodes];
    }

    private function parsealt(): array
    {
        $branches = [$this->parseseq()];
        while ($this->sees('|')) {
            $this->pos++;
            $branches[] = $this->parseseq();
        }
        return 1 === count($branches) ? $branches[0] : ['alt', $branches];
    }

    /** Counts multiply through nesting, and the product has a ceiling of its own. */
    private static function weigh(array $node, int $room): void
    {
        switch ($node[0]) {
            case 'repeat':
                $most = $node[3] ?? $node[2];
                if ($room < $most) {
                    throw new Outside('counts that multiply past ' . self::MAXCOUNT, 0);
                }
                self::weigh($node[1], 0 < $most ? intdiv($room, $most) : $room);
                break;
            case 'group':
                self::weigh($node[1], $room);
                break;
            case 'seq':
            case 'alt':
                foreach ($node[1] as $kid) {
                    self::weigh($kid, $room);
                }
        }
    }

    /** The tree of a source in the subset. Any other source throws Outside. */
    private static function parse(string $source): array
    {
        $src = iterator_to_array(self::units($source), false);
        if (0 === count($src)) {
            throw new Outside('an empty pattern', 0);
        }
        $reader = new self($src);
        $root = $reader->parsealt();
        if (!$reader->ended()) {
            throw new Outside('a ) that closes nothing', $reader->pos);
        }
        self::weigh($root, self::MAXCOUNT);
        return $root;
    }

    private static function one(int $value): string
    {
        $alnum = (0x30 <= $value && $value <= 0x39) || (0x41 <= $value && $value <= 0x5a)
            || (0x61 <= $value && $value <= 0x7a);
        return $alnum ? chr($value) : sprintf('\\x{%X}', $value);
    }

    private static function span(int $low, int $high): string
    {
        return $low === $high ? self::one($low) : self::one($low) . '-' . self::one($high);
    }

    /** The ranges of a class, with the halves among them moved as a text's are. */
    private static function spans(array $ranges): string
    {
        $out = '';
        foreach ($ranges as [$low, $high]) {
            if ($low <= 0xd7ff) {
                $out .= self::span($low, min($high, 0xd7ff));
            }
            if (0xd800 <= $high && $low <= 0xdfff) {
                $out .= self::span(max($low, 0xd800) + self::HALF, min($high, 0xdfff) + self::HALF);
            }
            if (0xe000 <= $high) {
                $out .= self::span(max($low, 0xe000), $high);
            }
        }
        return $out;
    }

    private static function count(int $low, ?int $high): string
    {
        return match (true) {
            0 === $low && null === $high => '*',
            1 === $low && null === $high => '+',
            0 === $low && 1 === $high => '?',
            $low === $high => '{' . $low . '}',
            default => '{' . $low . ',' . $high . '}',
        };
    }

    private static function write(array $node): string
    {
        switch ($node[0]) {
            case 'char':
                return self::one(self::ishalf($node[1]) ? $node[1] + self::HALF : $node[1]);
            case 'class':
                return '[' . ($node[2] ? '^' : '') . self::spans($node[1]) . ']';
            case 'start':
                return '\\A';
            case 'end':
                return '\\z';
            case 'boundary':
                return $node[1] ? self::NOBOUNDARY : self::BOUNDARY;
            case 'group':
                return '(?:' . self::write($node[1]) . ')';
            case 'seq':
                return implode('', array_map(self::write(...), $node[1]));
            case 'alt':
                return implode('|', array_map(self::write(...), $node[1]));
            default:
                $inner = self::write($node[1]);
                $whole = in_array($node[1][0], ['char', 'class', 'group'], true);
                return ($whole ? $inner : '(?:' . $inner . ')') . self::count($node[2], $node[3]);
        }
    }

    /**
     * The tree written out for PCRE, so that none of its own readings of an
     * escape, a class or a brace reaches the answer.
     */
    private static function emit(array $root): string
    {
        // One group, so that an alternation at the top stays whole.
        return '(?:' . self::write($root) . ')';
    }

    /**
     * The text as PCRE is handed it: one character a unit, with half of a
     * character past the BMP where the written pattern looks for it.
     */
    private static function maptext(string $text): string
    {
        $out = '';
        foreach (self::units($text) as $unit) {
            $out .= self::character(self::ishalf($unit) ? $unit + self::HALF : $unit);
        }
        return $out;
    }

    private static function sentence(Outside $refusal, string $source): string
    {
        return 'pattern outside the subset: ' . $refusal->what . ' at ' . $refusal->at . ': /' . $source . '/';
    }

    /**
     * Nothing when the source is in the subset, otherwise one sentence that
     * says why not. It never throws.
     */
    public static function checkpattern(string $source): ?string
    {
        try {
            self::parse($source);
        } catch (Outside $refusal) {
            return self::sentence($refusal, $source);
        }
        return null;
    }

    /**
     * Whether the pattern is found anywhere in the text, or a sentence: the
     * gate's for a source outside the subset, or that PCRE gives no answer.
     */
    public static function search(string $source, string $text): bool|string
    {
        try {
            $root = self::parse($source);
        } catch (Outside $refusal) {
            return self::sentence($refusal, $source);
        }
        $found = @preg_match('~' . self::emit($root) . '~u', self::maptext($text));
        // False is no answer: PCRE compiles a pattern up to a size of its own,
        // and gives up on a match that backtracks too often.
        return false === $found ? 'pattern the engine refuses: /' . $source . '/' : 1 === $found;
    }
}
