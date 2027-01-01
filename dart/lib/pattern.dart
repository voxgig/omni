// The gate of the pattern subset: which sources a /pattern/ want may hold.
//
// Port of the canonical TypeScript implementation
// (typescript/src/Pattern.ts). A source is read by code unit, as a RegExp
// reads it.

const int _MAXCOUNT = 1000;
const int _MAXDEPTH = 50;

const String _CONTROL = 'tnvfr';
const List<int> _CONTROLUNITS = [0x09, 0x0a, 0x0b, 0x0c, 0x0d];
const String _SETS = 'dDwWsS';
const String _SYNTAX = r'^$\.*+?()[]{}|/';

const String _NOCOUNT = r'(write \{)';

class _Refusal {
  final String what;
  final int at;

  const _Refusal(this.what, this.at);
}

class _Atom {
  final int weight;
  final bool assertion;

  const _Atom(this.weight, this.assertion);
}

const _Atom _PLAIN = _Atom(1, false);
const _Atom _ASSERTION = _Atom(1, true);

bool _ishigh(int unit) => 0xd800 <= unit && unit <= 0xdbff;

bool _islow(int unit) => 0xdc00 <= unit && unit <= 0xdfff;

Never _refuse(String what, int at) => throw _Refusal(what, at);

class _Reader {
  final List<int> src;
  int pos = 0;
  int depth = 0;
  bool heavy = false;

  _Reader(this.src);

  // The unit at an offset from the position, or -1 past the end.
  int unit([int offset = 0]) => pos + offset < src.length ? src[pos + offset] : -1;

  bool isat(String ch, [int offset = 0]) => unit(offset) == ch.codeUnitAt(0);

  // The character at `at` as a sentence names it: both halves of one past the BMP.
  String named(int at) {
    final end = _ishigh(src[at]) && at + 1 < src.length ? at + 2 : at + 1;
    return String.fromCharCodes(src, at, end);
  }

  // The value of `count` hex digits at `at`, or -1.
  int hexval(int at, int count) {
    var val = 0;
    for (var step = 0; step < count; step++) {
      final digit = at + step < src.length ? src[at + step] : -1;
      var got = -1;
      if (0x30 <= digit && digit <= 0x39) {
        got = digit - 0x30;
      } else if (0x41 <= digit && digit <= 0x46) {
        got = digit - 0x37;
      } else if (0x61 <= digit && digit <= 0x66) {
        got = digit - 0x57;
      }
      if (got < 0) {
        return -1;
      }
      val = val * 16 + got;
    }
    return val;
  }

  // The unit an escape stands for, or -1 for a set or a boundary, left unread.
  int escaped(bool inclass) {
    final at = pos - 1;
    if (src.length <= pos) {
      _refuse('a backslash at the end', at);
    }
    final got = src[pos];
    final ch = String.fromCharCode(got);

    final control = _CONTROL.indexOf(ch);
    if (0 <= control) {
      pos++;
      return _CONTROLUNITS[control];
    }
    if ('x' == ch || 'u' == ch) {
      final count = 'x' == ch ? 2 : 4;
      final val = hexval(pos + 1, count);
      if (val < 0) {
        _refuse('x' == ch ? r'\x without two hex digits' : r'\u without four hex digits', at);
      }
      if (_ishigh(val) || _islow(val)) {
        _refuse('half of a character past the BMP', at);
      }
      pos += 1 + count;
      return val;
    }
    if (_SYNTAX.contains(ch) || (inclass && '-' == ch)) {
      pos++;
      return got;
    }
    if (_SETS.contains(ch) || (!inclass && ('b' == ch || 'B' == ch))) {
      return -1;
    }
    if (inclass && 'b' == ch) {
      pos++;
      return 0x08;
    }
    return _refuse('the escape \\${named(pos)}', at);
  }

  // One member of a class: its unit, or -1 for a set.
  int member(int open) {
    final at = pos;
    if (src.length <= pos) {
      _refuse('a class that does not end', open);
    }
    final got = src[pos];
    if (isat('[')) {
      _refuse(r'a [ in a class (write \[)', at);
    }
    if (_ishigh(got)) {
      _refuse('a character past the BMP in a class', at);
    }
    pos++;
    if (0x5c != got) {
      return got;
    }
    final val = escaped(true);
    if (val < 0) {
      pos++;
    }
    return val;
  }

  void readclass() {
    final open = pos;
    pos++;
    if (isat('^')) {
      pos++;
    }
    if (isat(']')) {
      _refuse('a class with no member, or with ] as its first', open);
    }

    var first = true;
    while (!isat(']')) {
      if (src.length <= pos) {
        _refuse('a class that does not end', open);
      }
      if (isat('-')) {
        if (!first && !isat(']', 1)) {
          _refuse('a hyphen in a class that is neither first, last nor between two characters', pos);
        }
        pos++;
        first = false;
        continue;
      }
      first = false;

      final at = pos;
      final from = member(open);
      if (!isat('-') || isat(']', 1)) {
        continue;
      }
      if (from < 0) {
        _refuse('a range from a class escape', at);
      }
      pos++;
      if (src.length <= pos) {
        _refuse('a class that does not end', open);
      }
      if (isat('-')) {
        _refuse('a range to an unescaped hyphen', pos);
      }
      final toat = pos;
      final to = member(open);
      if (to < 0) {
        _refuse('a range to a class escape', toat);
      }
      if (to < from) {
        _refuse('a range out of order', at);
      }
      if (isat('-') && !isat(']', 1)) {
        _refuse('a hyphen after a range', pos);
      }
    }
    pos++;
  }

  // The most a count asks for: {m}, {m,} or {m,n}, digits only.
  int readcount() {
    final at = pos;
    var scan = pos + 1;

    int digitat(int index) => index < src.length ? src[index] : -1;

    int number() {
      var val = 0;
      var digits = 0;
      while (0x30 <= digitat(scan) && digitat(scan) <= 0x39) {
        if (4 < ++digits) {
          _refuse('a count past $_MAXCOUNT', at);
        }
        val = val * 10 + (digitat(scan) - 0x30);
        scan++;
      }
      return 0 == digits ? -1 : val;
    }

    final min = number();
    if (min < 0) {
      _refuse('a { that opens no count $_NOCOUNT', at);
    }
    var max = min;
    var open = false;
    if (0x2c == digitat(scan)) {
      scan++;
      if (0x7d == digitat(scan)) {
        open = true;
      } else {
        max = number();
        if (max < 0) {
          _refuse('a { that opens no count $_NOCOUNT', at);
        }
      }
    }
    if (0x7d != digitat(scan)) {
      _refuse('a { that opens no count $_NOCOUNT', at);
    }
    if (max < min) {
      _refuse('a count out of order', at);
    }
    if (_MAXCOUNT < min || _MAXCOUNT < max) {
      _refuse('a count past $_MAXCOUNT', at);
    }
    pos = scan + 1;
    return open ? min : max;
  }

  _Atom readatom() {
    final at = pos;
    if (isat('(')) {
      pos++;
      if (isat('?')) {
        if (!isat(':', 1)) {
          _refuse('a group that opens with (? and is not (?:', at);
        }
        pos += 2;
      }
      if (_MAXDEPTH < ++depth) {
        _refuse('groups nested past $_MAXDEPTH', at);
      }
      final weight = readalt();
      depth--;
      if (!isat(')')) {
        _refuse('a group that does not close', at);
      }
      pos++;
      return _Atom(weight, false);
    }
    if (isat('[')) {
      readclass();
      return _PLAIN;
    }
    if (isat('.')) {
      pos++;
      return _PLAIN;
    }
    if (isat('^') || isat(r'$')) {
      pos++;
      return _ASSERTION;
    }
    if (isat(r'\')) {
      pos++;
      if (0 <= escaped(false)) {
        return _PLAIN;
      }
      final boundary = isat('b') || isat('B');
      pos++;
      return boundary ? _ASSERTION : _PLAIN;
    }
    if (isat('*') || isat('+') || isat('?')) {
      _refuse('a quantifier with nothing to repeat', at);
    }
    if (isat('{')) {
      _refuse('a { with nothing to repeat $_NOCOUNT', at);
    }
    if (isat('}') || isat(']')) {
      _refuse('a ${named(at)} that closes nothing (write it with a backslash)', at);
    }
    pos++;
    if (_ishigh(src[at])) {
      // A quantifier here would repeat the second half alone.
      pos++;
      if (isat('*') || isat('+') || isat('?') || isat('{')) {
        _refuse('a quantifier on a character past the BMP (group it)', pos);
      }
    }
    return _PLAIN;
  }

  // The largest product of counts nested in the term, which has a ceiling of its own.
  int readterm() {
    final atom = readatom();
    final at = pos;
    var most = -1;
    if (isat('*')) {
      pos++;
      most = 0;
    } else if (isat('+') || isat('?')) {
      pos++;
      most = 1;
    } else if (isat('{')) {
      most = readcount();
    }
    if (most < 0) {
      return atom.weight;
    }
    if (atom.assertion) {
      _refuse('a quantifier on an assertion', at);
    }
    if (isat('?')) {
      _refuse('a lazy quantifier (the greedy one matches the same texts)', pos);
    }
    if (isat('*') || isat('+') || isat('{')) {
      _refuse('a quantifier on a quantifier', pos);
    }
    final weight = (0 < most ? most : 1) * atom.weight;
    if (_MAXCOUNT < weight) {
      heavy = true;
      return _MAXCOUNT + 1;
    }
    return weight;
  }

  int readseq() {
    var weight = 1;
    while (pos < src.length && !isat('|') && !isat(')')) {
      final term = readterm();
      weight = weight < term ? term : weight;
    }
    return weight;
  }

  int readalt() {
    var weight = readseq();
    while (isat('|')) {
      pos++;
      final seq = readseq();
      weight = weight < seq ? seq : weight;
    }
    return weight;
  }

  void read() {
    for (var at = 0; at < src.length; at++) {
      if (_ishigh(src[at]) && at + 1 < src.length && _islow(src[at + 1])) {
        at++;
      } else if (_ishigh(src[at]) || _islow(src[at])) {
        _refuse('half of a character past the BMP', at);
      }
    }
    if (src.isEmpty) {
      _refuse('an empty pattern', 0);
    }
    readalt();
    if (pos < src.length) {
      _refuse('a ) that closes nothing', pos);
    }
    // Reported last, so that any other refusal of the source comes first.
    if (heavy) {
      _refuse('counts that multiply past $_MAXCOUNT', 0);
    }
  }
}

/// Nothing when the source is in the subset, otherwise one sentence that
/// says why not.
String? checkpattern(String source) {
  try {
    _Reader(source.codeUnits).read();
  } on _Refusal catch (err) {
    return 'pattern outside the subset: ${err.what} at ${err.at}: /$source/';
  }
  return null;
}
