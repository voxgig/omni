// RUN: dart run test/ext.dart
// RUN-SOME: dart run test/ext.dart fn
//
// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

import 'dart:io';

import '../lib/omni.dart';
import 'fib.dart';
import 'run.dart'
    show FIB, FIBINFO, FIBRANGE, FIBSEQ, ONLY, failcount, passcount, specfile, testcase;

// The pattern pins reach matchval and checkpattern through these subjects,
// which count their calls so that the suite can tell a skipped entry.
int patterncalls = 0;

dynamic MATCHVAL(List<dynamic> args) {
  patterncalls++;
  return matchval(args[0], args[1]);
}

dynamic CHECKPATTERN(List<dynamic> args) {
  patterncalls++;
  return checkpattern(args[0] as String) ?? '';
}

int patternentries(dynamic val) {
  var count = 0;
  if (val is Map) {
    if ('matchval' == val['fn'] || 'checkpattern' == val['fn']) {
      count++;
    }
    for (final sub in val.values) {
      count += patternentries(sub);
    }
  } else if (val is List) {
    for (final sub in val) {
      count += patternentries(sub);
    }
  }
  return count;
}

Provider extprovider() {
  final subjects = <String, Subject>{
    'fib': FIB,
    'fibseq': FIBSEQ,
    'fibrange': FIBRANGE,
    'fibinfo': FIBINFO,
    'matchval': MATCHVAL,
    'checkpattern': CHECKPATTERN,
  };

  return Provider(
    subject: (name) => subjects[name],
    contextify: (val) => {...(val as Map), 'mark': 'CTX'},
  );
}

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
dynamic FIBSHIFTED(List<dynamic> args) {
  final ctx = args[0] as Map;
  if ('CTX' != ctx['mark'] || null == ctx['client']) {
    throw Exception('fib: context not delivered');
  }
  final shift = ctx['shift'] as num;
  return fibrange((args[1] as num) + shift, (args[2] as num) + shift);
}

RunPack extrunner(dynamic spec, [String name = 'fib']) =>
    makeRunner(spec, extprovider()).runner(name);

void refuses(void Function() run, String pattern) {
  try {
    run();
  } on OmniError catch (err) {
    if (!RegExp(pattern).hasMatch(err.message)) {
      throw StateError('omni: message does not match [$pattern]: ${err.message}');
    }
    return;
  }

  throw StateError('omni: expected OmniError matching [$pattern]');
}

// The message of the OmniError that a run raises.
String refusal(void Function() run) {
  try {
    run();
  } on OmniError catch (err) {
    return err.message;
  }

  throw StateError('omni: expected an OmniError');
}

void same(dynamic want, dynamic got) {
  if (want != got) {
    throw StateError('omni: expected $want, got $got');
  }
}

Map<String, dynamic> v1(List<String> requires, List<dynamic> set) => {
      'OMNI': {'version': 1, 'requires': requires},
      'fib': {
        'g': {'set': set},
      },
    };

void extsuite() {
  final R = extrunner(specfile('ext.json'));

  testcase('capabilities', () {
    for (final cap in ['ctxargs', 'fn', 'wait']) {
      if (!CAPABILITIES.contains(cap)) {
        throw StateError('omni: missing capability: $cap');
      }
    }
  });

  testcase('ctxargs', () => R.runset(R.set('ctxargs'), FIBSHIFTED));
  testcase('fn', () => R.runset(R.set('fn'), FIB));
  testcase('wait', () => R.runset(R.set('wait'), FIB));

  testcase('pattern', () {
    final P = extrunner(specfile('ext.json'), 'pattern');
    patterncalls = 0;
    for (final name in (P.spec as Map).keys) {
      P.runset(P.set('$name'));
    }
    final entries = patternentries(loadspec(specfile('ext.json')));
    if (0 == entries || entries != patterncalls) {
      throw StateError('omni: $patterncalls of $entries pattern entries ran');
    }
  });
}

void extrunnersuite() {
  testcase('a waiting entry that passes fails the set', () {
    final R = extrunner(v1(['wait'], [
      {'in': 5, 'out': 5, 'wait': {'cause': 'gone#1'}},
    ]));
    refuses(() => R.runset(R.set('g'), FIB), r'\[0\]: stale wait: gone#1');
  });

  testcase('the wait flag holds an entry by id', () {
    final R = extrunner(v1([], [
      {'id': 'a', 'in': 6, 'out': 9},
      {'in': 7, 'out': 13},
    ]));
    final flags = Flags(wait: {'a': {'cause': 'flag#1'}});
    R.runsetflags(R.set('g'), flags, FIB);
  });

  testcase('the wait flag fails when its entry passes', () {
    final R = extrunner(v1([], [
      {'id': 'a', 'in': 6, 'out': 8},
    ]));
    final flags = Flags(wait: {'a': {'cause': 'flag#1'}});
    refuses(() => R.runsetflags(R.set('g'), flags, FIB), r'stale wait: flag#1');
  });

  testcase('the wait flag must name an entry', () {
    final R = extrunner(v1([], [
      {'id': 'a', 'in': 6, 'out': 8},
    ]));
    final flags = Flags(wait: {'zz': {'cause': 'c'}});
    refuses(() => R.runsetflags(R.set('g'), flags, FIB), r'wait names no entry: zz');
  });

  testcase('a wait needs a cause', () {
    final R = extrunner(v1(['wait'], [
      {'in': 6, 'out': 9, 'wait': {}},
    ]));
    refuses(() => R.runset(R.set('g'), FIB), r'entry wait has no cause');
  });

  testcase('wait and fn are unknown fields unless required', () {
    final W = extrunner(v1([], [
      {'in': 6, 'out': 9, 'wait': {'cause': 'c'}},
    ]));
    refuses(() => W.runset(W.set('g'), FIB), r'unknown entry field: wait');
    final F = extrunner(v1([], [
      {'fn': 'fib', 'in': 6, 'out': 8},
    ]));
    refuses(() => F.runset(F.set('g'), FIB), r'unknown entry field: fn');
  });

  testcase('an unknown fn is a spec error', () {
    final R = extrunner(v1(['fn'], [
      {'fn': 'nope', 'in': 6, 'out': 8},
    ]));
    refuses(() => R.runset(R.set('g'), FIB), r'unknown fn: nope');
  });

  testcase('ctx with args needs ctxargs, and never takes in', () {
    final N = extrunner(v1([], [
      {'ctx': {'shift': 0}, 'args': [0, 1], 'out': [0, 1]},
    ]));
    refuses(() => N.runset(N.set('g'), FIBSHIFTED), r'more than one of in, args, ctx');
    final I = extrunner(v1(['ctxargs'], [
      {'in': 1, 'ctx': {'shift': 0}, 'out': [0]},
    ]));
    refuses(() => I.runset(I.set('g'), FIBSHIFTED), r'entry has in beside args or ctx');
  });

  testcase('a legacy spec ignores fn and wait', () {
    final R = extrunner({
      'fib': {
        'g': {
          'set': [
            {'in': 6, 'out': 8, 'fn': 'nope', 'wait': {'cause': 'c'}},
          ]
        }
      }
    });
    R.runset(R.set('g'), FIB);
  });

  testcase('a raising hook is the entry\'s error, not the set\'s', () {
    final provider = Provider(
      subject: (name) => FIB,
      contextify: (val) => throw Exception('contextify boom'),
    );
    RunPack run(dynamic spec) => makeRunner(spec, provider).runner('fib');
    final E = run(v1([], [
      {'ctx': {'n': 6}, 'err': 'contextify boom'},
    ]));
    E.runset(E.set('g'), FIB);
    final U = run(v1([], [
      {'ctx': {'n': 6}, 'out': 8},
    ]));
    refuses(() => U.runset(U.set('g'), FIB),
        r'\[0\]: unexpected error\n\s+actual:\s+contextify boom');
    final W = run(v1(['wait'], [
      {'ctx': {'n': 6}, 'out': 8, 'wait': {'cause': 'hook#1'}},
    ]));
    W.runset(W.set('g'), FIB);
    final F = makeRunner(
        v1(['fn'], [
          {'fn': 'boom', 'in': 6, 'err': 'subject boom'},
        ]),
        Provider(subject: (name) {
          if ('boom' == name) {
            throw Exception('subject boom');
          }
          return FIB;
        })).runner('fib');
    F.runset(F.set('g'), FIB);
  });

  testcase('a waiting entry holds a hook\'s error raised before the subject starts', () {
    final provider = Provider(subject: (name) {
      if ('boom' == name) {
        throw Exception('subject boom');
      }
      return 'fib' == name ? FIB : null;
    });
    RunPack run(dynamic spec) => makeRunner(spec, provider).runner('fib');
    final H = run(v1(['fn', 'wait'], [
      {'fn': 'boom', 'in': 6, 'out': 8, 'wait': {'cause': 'hook#2'}},
    ]));
    H.runset(H.set('g'), FIB);
    final S = run(v1(['fn', 'wait'], [
      {'fn': 'boom', 'in': 6, 'err': 'subject boom', 'wait': {'cause': 'hook#3'}},
    ]));
    refuses(() => S.runset(S.set('g'), FIB), r'\[0\]: stale wait: hook#3');
  });

  testcase('fn needs no default subject, but an entry without fn does', () {
    final provider = Provider(subject: (name) => 'fibx' == name ? FIB : null);
    final R = makeRunner(
        v1(['fn'], [
          {'fn': 'fibx', 'in': 6, 'out': 8},
        ]),
        provider).runner('fib');
    R.runset(R.set('g'));
    final N = makeRunner(
        v1(['fn'], [
          {'fn': 'fibx', 'in': 6, 'out': 8},
          {'in': 6, 'out': 8},
        ]),
        provider).runner('fib');
    refuses(() => N.runset(N.set('g')), r'^omni: no test subject for: fib$');
    final L = makeRunner(
        v1([], [
          {'in': 6, 'out': 8},
        ]),
        provider).runner('fib');
    refuses(() => L.runset(L.set('g')), r'^omni: no test subject for: fib$');
  });

  testcase('a wait is found by an id the entry owns, never an inherited one', () {
    final R = extrunner(v1([], [
      {'id': 'constructor', 'in': 6, 'out': 8},
      {'id': 'toString', 'in': 7, 'out': 13},
    ]));
    R.runset(R.set('g'), FIB);
    R.runsetflags(R.set('g'), const Flags(wait: {}), FIB);
  });

  testcase('all reports every failure at once', () {
    final R = extrunner(v1([], [
      {'in': 5, 'out': 6},
      {'in': 6, 'out': 8},
      {'in': 7, 'out': 14},
    ]));
    refuses(
        () => R.runsetflags(R.set('g'), const Flags(all: true), FIB),
        r'^omni: fib: 2 of 3 entries failed\n[\s\S]*fib\[0\]: result mismatch'
        r'[\s\S]*fib\[2\]: result mismatch');
    refuses(() => R.runset(R.set('g'), FIB), r'^omni: fib\[0\]: result mismatch');
  });

  testcase('an entry whose want is a pattern outside the subset fails, with the gate\'s sentence', () {
    final R = extrunner(v1([], [
      {'in': -3, 'err': '/index+?/'},
      {'in': 5, 'out': 5, 'match': {'out': '/5{,2}/'}},
      {'in': 6, 'out': 8},
    ]));
    final lazy =
        'fib[0]: ${OUTSIDE}a lazy quantifier (the greedy one matches the same texts) at 6: /index+?/\n';
    final count = 'fib[1]: ${OUTSIDE}a { that opens no count (write \\{) at 1: /5{,2}/\n';
    final all = refusal(() => R.runsetflags(R.set('g'), const Flags(all: true), FIB));
    same(true, all.startsWith('omni: fib: 2 of 3 entries failed\n'));
    same(true, all.contains(lazy));
    same(true, all.contains(count));
    same(true, refusal(() => R.runset(R.set('g'), FIB)).startsWith('omni: $lazy'));
  });

  testcase('a pattern, or a text, that the engine gives up on fails its entry, and the run goes on', () {
    final long = 'a${'x' * 20000000}c';
    dynamic subject(List<dynamic> args) {
      final n = args[0] as num;
      if (n < 0) {
        throw Exception(long);
      }
      return 0 == n ? long : n;
    }

    for (final source in ['a' * 100000, r'^a(x|y)*b$']) {
      final refused = 'pattern the engine refuses: /$source/';
      same(null, checkpattern(source));
      same('omni: $refused', refusal(() => matchval('/$source/', long)));

      final R = extrunner(v1(['wait'], [
        {'in': -1, 'err': '/$source/'},
        {'in': -1, 'err': true, 'match': {'err': {'message': '/$source/'}}},
        {'in': 0, 'match': {'out': '/$source/'}},
        {'in': -1, 'err': '/$source/', 'wait': {'cause': 'engine#1'}},
        {'in': 1, 'out': 1},
      ]));
      final all = refusal(() => R.runsetflags(R.set('g'), const Flags(all: true), subject));
      same(true, all.startsWith('omni: fib: 3 of 5 entries failed\n'));
      for (final index in [0, 1, 2]) {
        same(true, all.contains('fib[$index]: $refused\n'));
      }
      same(true, refusal(() => R.runset(R.set('g'), subject)).startsWith('omni: fib[0]: $refused\n'));
    }
  });
}

const String OUTSIDE = 'pattern outside the subset: ';

void patternsuite() {
  const lazy = '${OUTSIDE}a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/';
  final high = String.fromCharCode(0xd83d);
  final low = String.fromCharCode(0xde00);

  testcase('matchval raises on a pattern outside the subset', () {
    same('omni: $lazy', refusal(() => matchval('/a+?/', 'aa')));
    same('omni: ${OUTSIDE}a { that opens no count (write \\{) at 1: /a{,3}/',
        refusal(() => matchval('/a{,3}/', 'a{,3}')));
  });

  testcase('equality and the form of a want come before the gate', () {
    same(true, matchval('/a+?/', '/a+?/'));
    same(true, matchval('a+?', 'xA+?x'));
    same(true, matchval('/a\n+?/', 'x/A\n+?/x'));
    same(true, matchval('/a\r+?/', 'x/A\r+?/x'));
    same(true, matchval('/a\u2028+?/', 'x/A\u2028+?/x'));
    same(true, matchval('/a\u2029+?/', 'x/A\u2029+?/x'));
    same(true, matchval('//', 'a//b'));
  });

  testcase('checkpattern answers with nothing or one sentence', () {
    same(null, checkpattern('a+'));
    same(lazy, checkpattern('a+?'));
    same('${OUTSIDE}an empty pattern at 0: //', checkpattern(''));
  });

  testcase('half of a character past the BMP is outside, wherever it stands', () {
    const half = '${OUTSIDE}half of a character past the BMP at ';
    same('${half}0: /$high/', checkpattern(high));
    same('${half}1: /a$low/', checkpattern('a$low'));
    same('${half}0: /$low$high/', checkpattern('$low$high'));
    same('${half}1: /\\$high/', checkpattern('\\$high'));
    same(null, checkpattern('(?:$high$low)+'));
  });

  testcase('half of a character past the BMP in a text is a unit like any other', () {
    final rows = <List<dynamic>>[
      [r'/^.$/', high, true], [r'/^.$/', low, true], [r'/^..$/', '$high$low', true],
      [r'/^.$/', '$high$low', false], [r'/^..$/', '$low$high', true], [r'/^[^a]$/', high, true],
      [r'/^\W$/', low, true], [r'/^\w$/', low, false], [r'/^\S$/', high, true],
      ['/a.b/', 'a${high}b', true], [r'/^a.b$/', 'a$high${low}b', false], [r'/\bx/', '${high}x', true],
      [r'/^\D\D$/', '$low$low', true], ['x', '${high}X$low', true], [high, high, true],
      [high, 'a${high}b', true],
    ];
    for (final row in rows) {
      if (row[2] != matchval(row[0], row[1])) {
        throw StateError('omni: ${row[0]} on ${(row[1] as String).codeUnits}');
      }
    }
    same('omni: ${OUTSIDE}half of a character past the BMP at 0: /$high/',
        refusal(() => matchval('/$high/', 'a$high')));
  });

  testcase('a count and a nesting are held at their bounds, whatever the digits', () {
    for (final source in [
      'a{0999}', 'a{1000}', 'a{0,1000}', 'a{1000,}', '((a{10}){10}){10}', '(a{0}){1000}', '(a{1000}){0}',
      '(a?){1000}', '(a{1000})*', r'\xff', r'\uffff', r'\u0000', r'[\x00-\uffff]', r'\ud7ff\ue000',
    ]) {
      same(null, checkpattern(source));
    }
    for (final source in [
      'a{1001}', 'a{01000}', 'a{1000,1001}', 'a{4294967297}', 'a{18446744073709551617}',
      'a{99999999999999999999}',
    ]) {
      same('${OUTSIDE}a count past 1000 at 1: /$source/', checkpattern(source));
    }
    for (final source in ['((a{10}){10}){11}', '(a{2}){501}']) {
      same('${OUTSIDE}counts that multiply past 1000 at 0: /$source/', checkpattern(source));
    }

    String nest(String open, int depth) => '${open * depth}a${')' * depth}';
    same(null, checkpattern(nest('(', 50)));
    same(null, checkpattern(nest('(?:', 50)));
    same('${OUTSIDE}groups nested past 50 at 50: /${nest('(', 51)}/', checkpattern(nest('(', 51)));

    final long = 'a' * 70000;
    same(null, checkpattern('${long}b'));
    same('${OUTSIDE}a lazy quantifier (the greedy one matches the same texts) at 70001: /$long+?/',
        checkpattern('$long+?'));

    final text = 'a${'x' * 1000}b';
    same(true, matchval(r'/^a[^b]{1000}b$/', text));
    same(false, matchval(r'/^a[^b]{999}b$/', text));
    same(true, matchval(r'/^(?:ax*)+b$/', text));
  });

  testcase('jsonstr writes the keys of a map in the order of their code units', () {
    final map = <String, dynamic>{};
    for (final key in ['b', 'a', '\uffee', '$high$low', '10', '9', '\u00e9', 'e\u0301', 'Z']) {
      map[key] = 1;
    }
    same('{"10":1,"9":1,"Z":1,"a":1,"b":1,"e\u0301":1,"\u00e9":1,"$high$low":1,"\uffee":1}', jsonstr(map));
  });
}

void main(List<String> args) {
  if (args.isNotEmpty) {
    ONLY = args[0];
  }

  extsuite();
  extrunnersuite();
  patternsuite();

  print('\n$passcount passed, $failcount failed');

  exit(0 == failcount ? 0 : 1);
}
