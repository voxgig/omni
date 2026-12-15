// RUN: dart run test/live.dart
//
// Live-object safety: a runner driven with live values rather than pure
// JSON meets cyclic values and error-shaped maps, which no JSON spec can
// carry, so these are pinned here rather than in the shared corpus.

import 'dart:io';

import '../lib/omni.dart';
import 'run.dart' show ONLY, failcount, passcount, testcase;

// A parent that reaches a child, and a child that reaches the parent again.
Map<String, dynamic> cyclic() {
  final client = <String, dynamic>{'name': 'client'};
  final ctx = <String, dynamic>{'client': client, 'opname': 'load'};
  client['rootctx'] = ctx;
  return ctx;
}

// The contextify hook hands back a live, cyclic context, which the entry's
// `match.ctx` then reads.
void liverun(String opname) {
  final spec = {
    'OMNI': {'version': 1},
    'live': {
      'g': {
        'set': [
          {
            'ctx': <String, dynamic>{},
            'out': 1,
            'match': {
              'ctx': {'opname': opname},
            },
          },
        ],
      },
    },
  };
  final pack = makeRunner(spec, Provider(contextify: (_) => cyclic())).runner('live');
  pack.runset(pack.set('g'), (args) => 1);
}

void same(dynamic want, dynamic got) {
  if (want != got) {
    throw StateError('expected $want, got $got');
  }
}

void main(List<String> args) {
  if (args.isNotEmpty) {
    ONLY = args[0];
  }

  testcase('live match reads a cyclic base', () => liverun('load'));

  testcase('live match still fails a mismatch on a cyclic base', () {
    try {
      liverun('save');
    } on OmniError {
      return;
    }
    throw StateError('a mismatch passed');
  });

  testcase('live jsonstr renders a cycle', () {
    final out = jsonstr(cyclic());
    same(true, out.contains('[Circular]'));
    same(true, out.contains('"opname":"load"'));
  });

  testcase('live jsonstr renders a shared value in full', () {
    final shared = {'a': 1};
    same('{"x":{"a":1},"y":{"a":1}}', jsonstr({'x': shared, 'y': shared}));
    same('[{"a":1},{"a":1}]', jsonstr([shared, shared]));
  });

  testcase('live errify keeps an error-shaped map', () {
    final out = errify({'name': 'HttpError', 'message': 'not found', 'status': 404});
    same('HttpError', out['name']);
    same('not found', out['message']);
    same(404, out['status']);
  });

  testcase('live a map a subject throws keeps its message and fields', () {
    final spec = {
      'OMNI': {'version': 1},
      'live': {
        'g': {
          'set': [
            {
              'in': 1,
              'err': 'not found',
              'match': {
                'err': {'name': 'HttpError', 'status': 404},
              },
            },
          ],
        },
      },
    };
    final pack = makeRunner(spec, const Provider()).runner('live');
    pack.runset(pack.set('g'), (args) => throw {'name': 'HttpError', 'message': 'not found', 'status': 404});
  });

  print('\n$passcount passed, $failcount failed');

  exit(0 == failcount ? 0 : 1);
}
