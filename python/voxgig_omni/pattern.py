"""The pattern subset: its gate, and the pattern `re` is handed.

DOCS.md gives the grammar. A source and a text are read by UTF-16 unit, as
a RegExp reads them: a character past the BMP is two.
"""

import re
import struct
from typing import Any, Optional, Union

MAXCOUNT = 1000
MAXDEPTH = 50

DIGIT = [(0x30, 0x39)]
WORD = [(0x30, 0x39), (0x41, 0x5a), (0x5f, 0x5f), (0x61, 0x7a)]
SPACE = [(0x09, 0x0d), (0x20, 0x20), (0xa0, 0xa0), (0x1680, 0x1680), (0x2000, 0x200a),
         (0x2028, 0x2029), (0x202f, 0x202f), (0x205f, 0x205f), (0x3000, 0x3000), (0xfeff, 0xfeff)]
LINEEND = [(0x0a, 0x0a), (0x0d, 0x0d), (0x2028, 0x2029)]
SETS = {'d': DIGIT, 'w': WORD, 's': SPACE}
CONTROL = {'t': 0x09, 'n': 0x0a, 'v': 0x0b, 'f': 0x0c, 'r': 0x0d}
# What a backslash may stand before to mean the character itself. In a
# class the hyphen joins them.
SYNTAX = '^$\\.*+?()[]{}|/'

NOCOUNT = 'a { that opens no count (write \\{)'

WORDSET = '[0-9A-Za-z_]'
# A boundary is spelled out: the one re has follows every letter Unicode has.
AROUND = {
    False: '(?:(?<=' + WORDSET + ')(?!' + WORDSET + ')|(?<!' + WORDSET + ')(?=' + WORDSET + '))',
    True: '(?:(?<=' + WORDSET + ')(?=' + WORDSET + ')|(?<!' + WORDSET + ')(?!' + WORDSET + '))',
}


class Outside(Exception):
    """Why a source is outside the subset, and at which unit."""

    def __init__(self, what: str, at: int):
        super().__init__(what + ' at ' + str(at))
        self.what = what
        self.at = at


def units(text: str) -> list:
    """The UTF-16 units of a text. Half of a character is a unit like any other."""
    raw = text.encode('utf-16-le', 'surrogatepass')
    return list(struct.unpack('<%dH' % (len(raw) // 2), raw))


def unittext(text: str) -> str:
    """The text as `re` is handed it: one character a unit."""
    return ''.join(map(chr, units(text)))


def ishigh(unit: int) -> bool:
    return 0xd800 <= unit <= 0xdbff


def islow(unit: int) -> bool:
    return 0xdc00 <= unit <= 0xdfff


def complement(ranges: list) -> list:
    out = []
    low = 0
    for lo, hi in ranges:
        if low < lo:
            out.append((low, lo - 1))
        low = hi + 1
    if low <= 0xffff:
        out.append((low, 0xffff))
    return out


def hexval(src: list, at: int, count: int) -> int:
    """The value of `count` hex digits at `at`, or -1."""
    val = 0
    for step in range(count):
        unit = src[at + step] if at + step < len(src) else -1
        if 0x30 <= unit <= 0x39:
            digit = unit - 0x30
        elif 0x41 <= unit <= 0x46:
            digit = unit - 0x37
        elif 0x61 <= unit <= 0x66:
            digit = unit - 0x57
        else:
            return -1
        val = val * 16 + digit
    return val


class Reader:
    """One source, read into a tree. A refusal is raised as Outside."""

    def __init__(self, src: list):
        self.src = src
        self.pos = 0
        self.depth = 0

    def sees(self, ch: str, offset: int = 0) -> bool:
        where = self.pos + offset
        return where < len(self.src) and self.src[where] == ord(ch)

    def ended(self) -> bool:
        return len(self.src) <= self.pos

    def escapedchar(self, inclass: bool) -> int:
        """One escaped character: its unit, or -1 when the escape names a set
        or an assertion, which is left unread."""
        src = self.src
        at = self.pos - 1
        if self.ended():
            raise Outside('a backslash at the end', at)
        unit = src[self.pos]
        ch = chr(unit)
        if ch in CONTROL:
            self.pos += 1
            return CONTROL[ch]
        if 'x' == ch:
            val = hexval(src, self.pos + 1, 2)
            if val < 0:
                raise Outside('\\x without two hex digits', at)
            self.pos += 3
            return val
        if 'u' == ch:
            val = hexval(src, self.pos + 1, 4)
            if val < 0:
                raise Outside('\\u without four hex digits', at)
            if ishigh(val) or islow(val):
                raise Outside('half of a character past the BMP', at)
            self.pos += 5
            return val
        if ch in SYNTAX or (inclass and '-' == ch):
            self.pos += 1
            return unit
        if ch in 'dDwWsS':
            return -1
        if not inclass and ch in 'bB':
            return -1
        if inclass and 'b' == ch:
            self.pos += 1
            return 0x08
        # A character past the BMP is named whole: both of its units.
        named = src[self.pos:self.pos + (2 if ishigh(unit) else 1)]
        raise Outside('the escape \\' + struct.pack('<%dH' % len(named), *named).decode(
            'utf-16-le', 'surrogatepass'), at)

    def member(self, opened: int) -> Any:
        """One member of a class: a unit, or the ranges of a set."""
        at = self.pos
        if self.ended():
            raise Outside('a class that does not end', opened)
        unit = self.src[self.pos]
        if self.sees('['):
            raise Outside('a [ in a class (write \\[)', at)
        if ishigh(unit):
            raise Outside('a character past the BMP in a class', at)
        self.pos += 1
        if 0x5c != unit:
            return unit
        got = self.escapedchar(True)
        if 0 <= got:
            return got
        name = chr(self.src[self.pos])
        self.pos += 1
        ranges = SETS[name.lower()]
        return ranges if name == name.lower() else complement(ranges)

    def parseclass(self) -> tuple:
        opened = self.pos
        self.pos += 1
        negated = False
        if self.sees('^'):
            negated = True
            self.pos += 1
        ranges = []
        if self.sees(']'):
            raise Outside('a class with no member, or with ] as its first', opened)

        first = True
        while not self.sees(']'):
            if self.ended():
                raise Outside('a class that does not end', opened)
            if self.sees('-'):
                # A hyphen stands for itself only as the first member or the last.
                if not first and not self.sees(']', 1):
                    raise Outside('a hyphen in a class that is neither first, last nor between two'
                                  ' characters', self.pos)
                self.pos += 1
                ranges.append((0x2d, 0x2d))
                first = False
                continue
            first = False

            at = self.pos
            low = self.member(opened)
            if self.sees('-') and not self.sees(']', 1):
                if not isinstance(low, int):
                    raise Outside('a range from a class escape', at)
                self.pos += 1
                if self.ended():
                    raise Outside('a class that does not end', opened)
                if self.sees('-'):
                    raise Outside('a range to an unescaped hyphen', self.pos)
                toat = self.pos
                high = self.member(opened)
                if not isinstance(high, int):
                    raise Outside('a range to a class escape', toat)
                if high < low:
                    raise Outside('a range out of order', at)
                ranges.append((low, high))
                # What follows a range starts a new member, so a hyphen there would be a third end.
                if self.sees('-') and not self.sees(']', 1):
                    raise Outside('a hyphen after a range', self.pos)
            elif isinstance(low, int):
                ranges.append((low, low))
            else:
                ranges.extend(low)
        self.pos += 1
        return ('class', ranges, negated)

    def number(self, scan: int, at: int) -> tuple:
        """The digits at `scan`, read one by one: their value, or -1 for
        none, and where they end. A fifth digit is refused unread."""
        val = 0
        digits = 0
        while scan < len(self.src) and 0x30 <= self.src[scan] <= 0x39:
            digits += 1
            if 4 < digits:
                raise Outside('a count past ' + str(MAXCOUNT), at)
            val = val * 10 + (self.src[scan] - 0x30)
            scan += 1
        return (val if 0 < digits else -1), scan

    def parsecount(self) -> tuple:
        """A count at `{`: {m}, {m,} or {m,n}, digits only. No upper bound is None."""
        src = self.src
        at = self.pos
        low, scan = self.number(self.pos + 1, at)
        if low < 0:
            raise Outside(NOCOUNT, at)
        high = low
        if scan < len(src) and 0x2c == src[scan]:
            scan += 1
            if scan < len(src) and 0x7d == src[scan]:
                high = None
            else:
                high, scan = self.number(scan, at)
                if high < 0:
                    raise Outside(NOCOUNT, at)
        if not (scan < len(src) and 0x7d == src[scan]):
            raise Outside(NOCOUNT, at)
        if high is not None and high < low:
            raise Outside('a count out of order', at)
        if MAXCOUNT < low or (high is not None and MAXCOUNT < high):
            raise Outside('a count past ' + str(MAXCOUNT), at)
        self.pos = scan + 1
        return low, high

    def parseatom(self) -> tuple:
        src = self.src
        at = self.pos
        if self.sees('('):
            self.pos += 1
            if self.sees('?'):
                if not self.sees(':', 1):
                    raise Outside('a group that opens with (? and is not (?:', at)
                self.pos += 2
            self.depth += 1
            if MAXDEPTH < self.depth:
                raise Outside('groups nested past ' + str(MAXDEPTH), at)
            inner = self.parsealt()
            self.depth -= 1
            if not self.sees(')'):
                raise Outside('a group that does not close', at)
            self.pos += 1
            return ('group', inner)
        if self.sees('['):
            return self.parseclass()
        if self.sees('.'):
            self.pos += 1
            return ('class', LINEEND, True)
        if self.sees('^'):
            self.pos += 1
            return ('start',)
        if self.sees('$'):
            self.pos += 1
            return ('end',)
        if self.sees('\\'):
            self.pos += 1
            unit = self.escapedchar(False)
            if 0 <= unit:
                return ('char', unit)
            name = chr(src[self.pos])
            self.pos += 1
            if 'b' == name:
                return ('boundary', False)
            if 'B' == name:
                return ('boundary', True)
            return ('class', SETS[name.lower()], name != name.lower())
        if self.sees('*') or self.sees('+') or self.sees('?'):
            raise Outside('a quantifier with nothing to repeat', at)
        if self.sees('{'):
            raise Outside('a { with nothing to repeat (write \\{)', at)
        if self.sees('}') or self.sees(']'):
            raise Outside('a ' + chr(src[at]) + ' that closes nothing (write it with a backslash)', at)
        self.pos += 1
        if ishigh(src[at]):
            # Its two units, in order. A quantifier here would repeat the second alone.
            self.pos += 1
            if self.sees('*') or self.sees('+') or self.sees('?') or self.sees('{'):
                raise Outside('a quantifier on a character past the BMP (group it)', self.pos)
            return ('seq', [('char', src[at]), ('char', src[at + 1])])
        return ('char', src[at])

    def parseterm(self) -> tuple:
        atom = self.parseatom()
        at = self.pos
        if self.sees('*'):
            self.pos += 1
            bounds = (0, None)
        elif self.sees('+'):
            self.pos += 1
            bounds = (1, None)
        elif self.sees('?'):
            self.pos += 1
            bounds = (0, 1)
        elif self.sees('{'):
            bounds = self.parsecount()
        else:
            return atom
        if atom[0] in ('start', 'end', 'boundary'):
            raise Outside('a quantifier on an assertion', at)
        if self.sees('?'):
            raise Outside('a lazy quantifier (the greedy one matches the same texts)', self.pos)
        if self.sees('*') or self.sees('+') or self.sees('{'):
            raise Outside('a quantifier on a quantifier', self.pos)
        return ('repeat', atom, bounds[0], bounds[1])

    def parseseq(self) -> tuple:
        nodes = []
        while not self.ended() and not self.sees('|') and not self.sees(')'):
            nodes.append(self.parseterm())
        return ('seq', nodes)

    def parsealt(self) -> tuple:
        branches = [self.parseseq()]
        while self.sees('|'):
            self.pos += 1
            branches.append(self.parseseq())
        return branches[0] if 1 == len(branches) else ('alt', branches)


def weigh(node: tuple, room: int) -> None:
    """Counts multiply through nesting, and the product has a ceiling of its own."""
    kind = node[0]
    if 'repeat' == kind:
        most = node[2] if node[3] is None else node[3]
        if room < most:
            raise Outside('counts that multiply past ' + str(MAXCOUNT), 0)
        weigh(node[1], room // most if 0 < most else room)
    elif 'group' == kind:
        weigh(node[1], room)
    elif kind in ('seq', 'alt'):
        for kid in node[1]:
            weigh(kid, room)


def parse(source: str) -> tuple:
    """The tree of a source in the subset. Any other source raises Outside."""
    src = units(source)

    at = 0
    while at < len(src):
        if ishigh(src[at]) and at + 1 < len(src) and islow(src[at + 1]):
            at += 2
            continue
        if ishigh(src[at]) or islow(src[at]):
            raise Outside('half of a character past the BMP', at)
        at += 1

    if 0 == len(src):
        raise Outside('an empty pattern', 0)
    reader = Reader(src)
    root = reader.parsealt()
    if not reader.ended():
        raise Outside('a ) that closes nothing', reader.pos)
    weigh(root, MAXCOUNT)
    return root


def emit(root: tuple) -> str:
    """The tree written out for `re`, so that none of its own readings of an
    escape, a class or a brace reaches the answer."""

    def one(value: int) -> str:
        alnum = 0x30 <= value <= 0x39 or 0x41 <= value <= 0x5a or 0x61 <= value <= 0x7a
        return chr(value) if alnum else '\\u%04X' % value

    def span(lo: int, hi: int) -> str:
        return one(lo) if lo == hi else one(lo) + '-' + one(hi)

    def write(node: tuple) -> str:
        kind = node[0]
        if 'char' == kind:
            return one(node[1])
        if 'class' == kind:
            return '[' + ('^' if node[2] else '') + ''.join(span(lo, hi) for lo, hi in node[1]) + ']'
        if 'start' == kind:
            return '\\A'
        if 'end' == kind:
            return '\\Z'
        if 'boundary' == kind:
            return AROUND[node[1]]
        if 'group' == kind:
            return '(?:' + write(node[1]) + ')'
        if 'seq' == kind:
            return ''.join(write(kid) for kid in node[1])
        if 'alt' == kind:
            return '|'.join(write(kid) for kid in node[1])

        inner, low, high = node[1], node[2], node[3]
        body = write(inner) if inner[0] in ('char', 'class', 'group') else '(?:' + write(inner) + ')'
        if 0 == low and high is None:
            return body + '*'
        if 1 == low and high is None:
            return body + '+'
        if 0 == low and 1 == high:
            return body + '?'
        if low == high:
            return body + '{%d}' % low
        return body + ('{%d,}' % low if high is None else '{%d,%d}' % (low, high))

    # One group, so that an alternation at the top stays whole.
    return '(?:' + write(root) + ')'


def sentence(refusal: Outside, source: str) -> str:
    return 'pattern outside the subset: ' + refusal.what + ' at ' + str(refusal.at) + ': /' + source + '/'


def checkpattern(source: str) -> Optional[str]:
    """Nothing when the source is in the subset, otherwise one sentence that
    says why not. It never raises."""
    try:
        parse(source)
    except Outside as refusal:
        return sentence(refusal, source)
    return None


def search(source: str, text: str) -> Union[bool, str]:
    """Whether the pattern is found anywhere in the text, or the gate's
    sentence for a source outside the subset."""
    try:
        root = parse(source)
    except Outside as refusal:
        return sentence(refusal, source)
    return re.search(emit(root), unittext(text)) is not None


__all__ = ['checkpattern']
