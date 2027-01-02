// RUN: npm test
//
// The capability suite: spec/ext.json requires ctxargs, fn and wait, and
// every port that carries them runs it, beside the runner flag `all`.

import { existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { before, describe, test } from 'node:test'
import assert from 'node:assert'

import {
  CAPABILITIES, OmniError, Provider, RunPack, Subject, checkpattern, jsonstr, loadspec, makeRunner, matchval,
} from '../src'
import { fib, fibinfo, fibrange, fibseq } from './fib'

function specfile(name: string): string {
  let dir = __dirname
  for (let i = 0; i < 8; i++) {
    const cand = join(dir, 'spec', name)
    if (existsSync(cand)) {
      return cand
    }
    dir = dirname(dir)
  }
  throw new Error('omni: spec not found: ' + name)
}

// The pattern pins reach matchval and checkpattern through these subjects,
// which count their calls so that the suite can tell a skipped entry.
let patterncalls = 0

function matchvalsubject(want: any, base: any): boolean {
  patterncalls++
  return matchval(want, base)
}

function checkpatternsubject(source: any): string {
  patterncalls++
  return checkpattern(source) ?? ''
}

function patternentries(val: any): number {
  if (null == val || 'object' !== typeof val) {
    return 0
  }
  let count = 'matchval' === val.fn || 'checkpattern' === val.fn ? 1 : 0
  for (const key of Object.keys(val)) {
    count += patternentries(val[key])
  }
  return count
}

function fibprovider(): Provider {
  const subjects: Record<string, Subject> = {
    fib, fibseq, fibrange, fibinfo, matchval: matchvalsubject, checkpattern: checkpatternsubject,
  }
  return {
    subject: (name: string) => subjects[name],
    contextify: (val: any) => ({ ...val, mark: 'CTX' }),
  }
}

// The ctxargs subject: the context comes first, and must arrive
// contextified with its client attached.
function fibshifted(ctx: any, start: any, end: any): number[] {
  if ('CTX' !== ctx.mark || null == ctx.client) {
    throw new Error('fib: context not delivered')
  }
  return fibrange(start + ctx.shift, end + ctx.shift)
}

async function runner(spec: any, name = 'fib'): Promise<RunPack> {
  return (await makeRunner(spec, fibprovider()))(name)
}

async function refuses(run: () => Promise<any>, pattern: RegExp) {
  await assert.rejects(run, (err: any) => err instanceof OmniError && pattern.test(err.message))
}

describe('ext', () => {
  let R: RunPack

  before(async () => {
    R = await runner(specfile('ext.json'))
  })

  test('capabilities', () => {
    for (const cap of ['ctxargs', 'fn', 'wait']) {
      assert.ok(CAPABILITIES.includes(cap), cap)
    }
  })

  test('ctxargs', async () => {
    await R.runset(R.spec.ctxargs, fibshifted)
  })

  test('fn', async () => {
    await R.runset(R.spec.fn, fib)
  })

  test('wait', async () => {
    await R.runset(R.spec.wait, fib)
  })

  test('pattern', async () => {
    const P = await runner(specfile('ext.json'), 'pattern')
    patterncalls = 0
    for (const name of Object.keys(P.spec)) {
      await P.runset(P.spec[name])
    }
    const entries = patternentries(loadspec(specfile('ext.json')))
    assert.ok(0 < entries)
    assert.strictEqual(patterncalls, entries)
  })
})

describe('ext runner', () => {
  const v1 = (requires: string[], set: any[]) =>
    ({ OMNI: { version: 1, requires }, fib: { g: { set } } })

  test('a waiting entry that passes fails the set', async () => {
    const R = await runner(v1(['wait'], [{ in: 5, out: 5, wait: { cause: 'gone#1' } }]))
    await refuses(() => R.runset(R.spec.g, fib), /\[0\]: stale wait: gone#1/)
  })

  test('the wait flag holds an entry by id', async () => {
    const R = await runner(v1([], [{ id: 'a', in: 6, out: 9 }, { in: 7, out: 13 }]))
    await R.runsetflags(R.spec.g, { wait: { a: { cause: 'flag#1' } } }, fib)
  })

  test('the wait flag fails when its entry passes', async () => {
    const R = await runner(v1([], [{ id: 'a', in: 6, out: 8 }]))
    await refuses(() => R.runsetflags(R.spec.g, { wait: { a: { cause: 'flag#1' } } }, fib),
      /stale wait: flag#1/)
  })

  test('the wait flag must name an entry', async () => {
    const R = await runner(v1([], [{ id: 'a', in: 6, out: 8 }]))
    await refuses(() => R.runsetflags(R.spec.g, { wait: { zz: { cause: 'c' } } }, fib),
      /wait names no entry: zz/)
  })

  test('a wait needs a cause', async () => {
    const R = await runner(v1(['wait'], [{ in: 6, out: 9, wait: {} }]))
    await refuses(() => R.runset(R.spec.g, fib), /entry wait has no cause/)
  })

  test('wait and fn are unknown fields unless required', async () => {
    const W = await runner(v1([], [{ in: 6, out: 9, wait: { cause: 'c' } }]))
    await refuses(() => W.runset(W.spec.g, fib), /unknown entry field: wait/)
    const F = await runner(v1([], [{ fn: 'fib', in: 6, out: 8 }]))
    await refuses(() => F.runset(F.spec.g, fib), /unknown entry field: fn/)
  })

  test('an unknown fn is a spec error', async () => {
    const R = await runner(v1(['fn'], [{ fn: 'nope', in: 6, out: 8 }]))
    await refuses(() => R.runset(R.spec.g, fib), /unknown fn: nope/)
  })

  test('ctx with args needs ctxargs, and never takes in', async () => {
    const N = await runner(v1([], [{ ctx: { shift: 0 }, args: [0, 1], out: [0, 1] }]))
    await refuses(() => N.runset(N.spec.g, fibshifted), /more than one of in, args, ctx/)
    const I = await runner(v1(['ctxargs'], [{ in: 1, ctx: { shift: 0 }, out: [0] }]))
    await refuses(() => I.runset(I.spec.g, fibshifted), /entry has in beside args or ctx/)
  })

  test('a legacy spec ignores fn and wait', async () => {
    const R = await runner({ fib: { g: { set: [{ in: 6, out: 8, fn: 'nope', wait: { cause: 'c' } }] } } })
    await R.runset(R.spec.g, fib)
  })

  test('a raising hook is the entry\'s error, not the set\'s', async () => {
    const boom = (): any => { throw new Error('contextify boom') }
    const provider: Provider = { subject: () => fib, contextify: boom }
    const run = async (spec: any) => (await makeRunner(spec, provider))('fib')
    const E = await run(v1([], [{ ctx: { n: 6 }, err: 'contextify boom' }]))
    await E.runset(E.spec.g, fib)
    const U = await run(v1([], [{ ctx: { n: 6 }, out: 8 }]))
    await refuses(() => U.runset(U.spec.g, fib), /\[0\]: unexpected error\n\s+actual:\s+contextify boom/)
    const W = await run(v1(['wait'], [{ ctx: { n: 6 }, out: 8, wait: { cause: 'hook#1' } }]))
    await W.runset(W.spec.g, fib)
    const F = await (await makeRunner(v1(['fn'], [{ fn: 'boom', in: 6, err: 'subject boom' }]), {
      subject: (name: string) => {
        if ('boom' === name) {
          throw new Error('subject boom')
        }
        return fib
      },
    }))('fib')
    await F.runset(F.spec.g, fib)
  })

  test('a waiting entry holds a hook\'s error raised before the subject starts', async () => {
    const provider: Provider = {
      subject: (name: string) => {
        if ('boom' === name) {
          throw new Error('subject boom')
        }
        return 'fib' === name ? fib : undefined
      },
    }
    const run = async (spec: any) => (await makeRunner(spec, provider))('fib')
    const H = await run(v1(['fn', 'wait'], [{ fn: 'boom', in: 6, out: 8, wait: { cause: 'hook#2' } }]))
    await H.runset(H.spec.g, fib)
    const S = await run(v1(['fn', 'wait'], [{ fn: 'boom', in: 6, err: 'subject boom', wait: { cause: 'hook#3' } }]))
    await refuses(() => S.runset(S.spec.g, fib), /\[0\]: stale wait: hook#3/)
  })

  test('fn needs no default subject, but an entry without fn does', async () => {
    const provider: Provider = { subject: (name: string) => ('fibx' === name ? fib : undefined) }
    const R = await (await makeRunner(v1(['fn'], [{ fn: 'fibx', in: 6, out: 8 }]), provider))('fib')
    await R.runset(R.spec.g)
    const N = await (await makeRunner(v1(['fn'], [{ fn: 'fibx', in: 6, out: 8 }, { in: 6, out: 8 }]),
      provider))('fib')
    await refuses(() => N.runset(N.spec.g), /^omni: no test subject for: fib$/)
    const L = await (await makeRunner(v1([], [{ in: 6, out: 8 }]), provider))('fib')
    await refuses(() => L.runset(L.spec.g), /^omni: no test subject for: fib$/)
  })

  test('a wait is found by an id the entry owns, never an inherited one', async () => {
    const R = await runner(v1([], [{ id: 'constructor', in: 6, out: 8 }, { id: 'toString', in: 7, out: 13 }]))
    await R.runset(R.spec.g, fib)
    await R.runsetflags(R.spec.g, { wait: {} }, fib)
  })

  test('all reports every failure at once', async () => {
    const R = await runner(v1([], [{ in: 5, out: 6 }, { in: 6, out: 8 }, { in: 7, out: 14 }]))
    await refuses(() => R.runsetflags(R.spec.g, { all: true }, fib),
      /^omni: fib: 2 of 3 entries failed\n[^]*fib\[0\]: result mismatch[^]*fib\[2\]: result mismatch/)
    await refuses(() => R.runset(R.spec.g, fib), /^omni: fib\[0\]: result mismatch/)
  })

  test('an entry whose want is a pattern outside the subset fails, with the gate\'s sentence', async () => {
    const R = await runner(v1([], [
      { in: -3, err: '/index+?/' },
      { in: 5, out: 5, match: { out: '/5{,2}/' } },
      { in: 6, out: 8 },
    ]))
    const lazy = 'fib[0]: ' + OUTSIDE + 'a lazy quantifier (the greedy one matches the same texts) at 6: /index+?/\n'
    const count = 'fib[1]: ' + OUTSIDE + 'a { that opens no count (write \\{) at 1: /5{,2}/\n'
    await assert.rejects(() => R.runsetflags(R.spec.g, { all: true }, fib), (err: any) =>
      err instanceof OmniError && err.message.startsWith('omni: fib: 2 of 3 entries failed\n') &&
      err.message.includes(lazy) && err.message.includes(count))
    await assert.rejects(() => R.runset(R.spec.g, fib), (err: any) =>
      err instanceof OmniError && err.message.startsWith('omni: ' + lazy))
  })

  test('a pattern, or a text, that the engine gives up on fails its entry, and the run goes on', async () => {
    const long = 'a' + 'x'.repeat(20000000) + 'c'
    const subject = (n: number) => {
      if (n < 0) {
        throw new Error(long)
      }
      return 0 === n ? long : n
    }
    for (const want of ['/' + 'a'.repeat(100000) + '/', '/^a(x|y)*b$/']) {
      const refused = 'pattern the engine refuses: ' + want
      assert.strictEqual(checkpattern(want.slice(1, -1)), undefined)
      assert.throws(() => matchval(want, long), (err: any) =>
        err instanceof OmniError && 'omni: ' + refused === err.message)

      const R = await runner(v1(['wait'], [
        { in: -1, err: want },
        { in: -1, err: true, match: { err: { message: want } } },
        { in: 0, match: { out: want } },
        { in: -1, err: want, wait: { cause: 'engine#1' } },
        { in: 1, out: 1 },
      ]))
      await assert.rejects(() => R.runsetflags(R.spec.g, { all: true }, subject), (err: any) =>
        err instanceof OmniError && err.message.startsWith('omni: fib: 3 of 5 entries failed\n') &&
        [0, 1, 2].every((index) => err.message.includes('fib[' + index + ']: ' + refused + '\n')))
      await assert.rejects(() => R.runset(R.spec.g, subject), (err: any) =>
        err instanceof OmniError && err.message.startsWith('omni: fib[0]: ' + refused + '\n'))
    }
  })
})

const OUTSIDE = 'pattern outside the subset: '

describe('pattern', () => {
  const lazy = OUTSIDE + 'a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/'

  test('matchval raises on a pattern outside the subset', () => {
    assert.throws(() => matchval('/a+?/', 'aa'), (err: any) =>
      err instanceof OmniError && 'omni: ' + lazy === err.message)
    assert.throws(() => matchval('/a{,3}/', 'a{,3}'), (err: any) =>
      err instanceof OmniError && 'omni: ' + OUTSIDE + 'a { that opens no count (write \\{) at 1: /a{,3}/' === err.message)
  })

  test('equality and the form of a want come before the gate', () => {
    assert.strictEqual(matchval('/a+?/', '/a+?/'), true)
    assert.strictEqual(matchval('a+?', 'xA+?x'), true)
    assert.strictEqual(matchval('/a\n+?/', 'x/A\n+?/x'), true)
    assert.strictEqual(matchval('/a\r+?/', 'x/A\r+?/x'), true)
    assert.strictEqual(matchval('/a\u2028+?/', 'x/A\u2028+?/x'), true)
    assert.strictEqual(matchval('/a\u2029+?/', 'x/A\u2029+?/x'), true)
    assert.strictEqual(matchval('//', 'a//b'), true)
  })

  test('a want that is a mark stands for null, and is no text', () => {
    for (const want of ['__NULL__', '__UNDEF__', null, undefined]) {
      for (const base of [null, undefined, '__NULL__']) {
        assert.strictEqual(matchval(want, base), true)
      }
      for (const base of ['', 'null', 'a __null__ b', 'a __undef__ b', 0, false]) {
        assert.strictEqual(matchval(want, base), false)
      }
    }
    assert.strictEqual(matchval(null, '__UNDEF__'), false)
  })

  test('checkpattern answers with nothing or one sentence', () => {
    assert.strictEqual(checkpattern('a+'), undefined)
    assert.strictEqual(checkpattern('a+?'), lazy)
    assert.strictEqual(checkpattern(''), OUTSIDE + 'an empty pattern at 0: //')
  })

  test('half of a character past the BMP is outside, wherever it stands', () => {
    const half = OUTSIDE + 'half of a character past the BMP at '
    assert.strictEqual(checkpattern('\ud83d'), half + '0: /\ud83d/')
    assert.strictEqual(checkpattern('a\ude00'), half + '1: /a\ude00/')
    assert.strictEqual(checkpattern('\ude00\ud83d'), half + '0: /\ude00\ud83d/')
    assert.strictEqual(checkpattern('\\\ud83d'), half + '1: /\\\ud83d/')
    assert.strictEqual(checkpattern('(?:\ud83d\ude00)+'), undefined)
  })

  test('half of a character past the BMP in a text is a unit like any other', () => {
    const high = '\ud83d'
    const low = '\ude00'
    const rows: [string, string, boolean][] = [
      ['/^.$/', high, true], ['/^.$/', low, true], ['/^..$/', high + low, true], ['/^.$/', high + low, false],
      ['/^..$/', low + high, true], ['/^[^a]$/', high, true], ['/^\\W$/', low, true], ['/^\\w$/', low, false],
      ['/^\\S$/', high, true], ['/a.b/', 'a' + high + 'b', true], ['/^a.b$/', 'a' + high + low + 'b', false],
      ['/\\bx/', high + 'x', true], ['/^\\D\\D$/', low + low, true], ['x', high + 'X' + low, true],
      [high, high, true], [high, 'a' + high + 'b', true],
    ]
    for (const [want, text, found] of rows) {
      assert.strictEqual(matchval(want, text), found, JSON.stringify([want, text]))
    }
    assert.throws(() => matchval('/' + high + '/', 'a' + high), (err: any) =>
      err instanceof OmniError &&
      'omni: ' + OUTSIDE + 'half of a character past the BMP at 0: /' + high + '/' === err.message)
  })

  test('a count and a nesting are held at their bounds, whatever the digits', () => {
    for (const source of ['a{0999}', 'a{1000}', 'a{0,1000}', 'a{1000,}', '((a{10}){10}){10}', '(a{0}){1000}',
      '(a{1000}){0}', '(a?){1000}', '(a{1000})*', '\\xff', '\\uffff', '\\u0000', '[\\x00-\\uffff]',
      '\\ud7ff\\ue000']) {
      assert.strictEqual(checkpattern(source), undefined, source)
    }
    for (const source of ['a{1001}', 'a{01000}', 'a{1000,1001}', 'a{4294967297}', 'a{18446744073709551617}',
      'a{99999999999999999999}']) {
      assert.strictEqual(checkpattern(source), OUTSIDE + 'a count past 1000 at 1: /' + source + '/')
    }
    for (const source of ['((a{10}){10}){11}', '(a{2}){501}']) {
      assert.strictEqual(checkpattern(source), OUTSIDE + 'counts that multiply past 1000 at 0: /' + source + '/')
    }

    const nest = (open: string, depth: number) => open.repeat(depth) + 'a' + ')'.repeat(depth)
    assert.strictEqual(checkpattern(nest('(', 50)), undefined)
    assert.strictEqual(checkpattern(nest('(?:', 50)), undefined)
    assert.strictEqual(checkpattern(nest('(', 51)), OUTSIDE + 'groups nested past 50 at 50: /' + nest('(', 51) + '/')

    const long = 'a'.repeat(70000)
    assert.strictEqual(checkpattern(long + 'b'), undefined)
    assert.strictEqual(checkpattern(long + '+?'),
      OUTSIDE + 'a lazy quantifier (the greedy one matches the same texts) at 70001: /' + long + '+?/')

    const text = 'a' + 'x'.repeat(1000) + 'b'
    assert.strictEqual(matchval('/^a[^b]{1000}b$/', text), true)
    assert.strictEqual(matchval('/^a[^b]{999}b$/', text), false)
    assert.strictEqual(matchval('/^(?:ax*)+b$/', text), true)
  })
})

describe('keys', () => {
  test('jsonstr writes the keys of a map in the order of their code units', () => {
    const map: Record<string, number> = {}
    for (const key of ['b', 'a', '\uffee', '\ud83d\ude00', '10', '9', '\u00e9', 'e\u0301', 'Z']) {
      map[key] = 1
    }
    assert.strictEqual(jsonstr(map),
      '{"10":1,"9":1,"Z":1,"a":1,"b":1,"e\u0301":1,"\u00e9":1,"\ud83d\ude00":1,"\uffee":1}')
  })
})
