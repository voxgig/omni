<?php

/**
 * RUN: php test/ext.php
 * RUN-SOME: php test/ext.php fn
 *
 * The capability suite: spec/ext.json requires ctxargs, fn and wait, and
 * every port that carries them runs it, beside the runner flag `all`.
 */

declare(strict_types=1);

namespace Voxgig\Omni\Test;

use Voxgig\Omni\OmniError;
use Voxgig\Omni\Runner;
use Voxgig\Omni\Util;

require_once __DIR__ . '/../src/Runner.php';
require_once __DIR__ . '/Fib.php';

function specfile(string $name): string
{
    $dir = __DIR__;
    for ($i = 0; $i < 8; $i++) {
        $cand = $dir . '/spec/' . $name;
        if (file_exists($cand)) {
            return $cand;
        }
        $dir = dirname($dir);
    }
    throw new \RuntimeException('omni: spec not found: ' . $name);
}

// The pattern pins reach matchval and checkpattern through two subjects,
// which count their calls so that the suite can tell a skipped entry.
$patterncalls = 0;

function fibprovider(): array
{
    $subjects = [
        'fib' => fn($n) => Fib::fib($n),
        'fibseq' => fn($n) => Fib::fibseq($n),
        'fibrange' => fn($s, $e) => Fib::fibrange($s, $e),
        'fibinfo' => fn($n) => Fib::fibinfo($n),
        'matchval' => function ($want, $base): bool {
            global $patterncalls;
            $patterncalls++;
            return Runner::matchval($want, $base);
        },
        'checkpattern' => function ($source): string {
            global $patterncalls;
            $patterncalls++;
            return Runner::checkpattern($source) ?? '';
        },
    ];

    return [
        'subject' => fn(string $name) => $subjects[$name] ?? null,
        'contextify' => fn(array $val) => array_merge($val, ['mark' => 'CTX']),
    ];
}

/**
 * The ctxargs subject: the context comes first, and must arrive
 * contextified with its client attached.
 */
function fibshifted(array $ctx, $start, $end): array
{
    if ('CTX' !== ($ctx['mark'] ?? null) || null === ($ctx['client'] ?? null)) {
        throw new \RuntimeException('fib: context not delivered');
    }
    return Fib::fibrange($start + $ctx['shift'], $end + $ctx['shift']);
}

function runner($spec, string $name = 'fib'): array
{
    return (Runner::makeRunner($spec, fibprovider()))($name);
}

function v1(array $requires, array $set): array
{
    return ['OMNI' => ['version' => 1, 'requires' => $requires], 'fib' => ['g' => ['set' => $set]]];
}

function refuses(callable $run, string $pattern): void
{
    try {
        $run();
    } catch (OmniError $err) {
        if (1 !== preg_match($pattern, $err->getMessage())) {
            throw new \RuntimeException('omni: message does not match ' . $pattern . ': ' . $err->getMessage());
        }
        return;
    }
    throw new \RuntimeException('omni: expected OmniError matching ' . $pattern);
}

/** The message of the OmniError that $run must throw. */
function message(callable $run): string
{
    try {
        $run();
    } catch (OmniError $err) {
        return $err->getMessage();
    }
    throw new \RuntimeException('omni: expected OmniError');
}

function same($want, $got, string $what): void
{
    if ($want !== $got) {
        $show = fn($val): string => substr(var_export($val, true), 0, 400);
        throw new \RuntimeException("omni: $what\n  expected: " . $show($want) . "\n  actual:   " . $show($got));
    }
}

/** Run with one setting of PHP's changed, and put it back. */
function withini(string $name, string $value, callable $run)
{
    $was = ini_set($name, $value);
    try {
        return $run();
    } finally {
        ini_set($name, $was);
    }
}

/** The entries of a loaded spec that go to one of the two pattern subjects. */
function patternentries($val): int
{
    if (!is_array($val)) {
        return 0;
    }
    $own = in_array($val['fn'] ?? null, ['matchval', 'checkpattern'], true) ? 1 : 0;
    return $own + array_sum(array_map(patternentries(...), $val));
}

const OUTSIDE = 'pattern outside the subset: ';
const LAZY = 'a lazy quantifier (the greedy one matches the same texts)';
const REFUSED = 'pattern the engine refuses: ';

/** A character past the BMP: two units. */
const PAIR = "\u{1F600}";

/**
 * The bytes of a text, a want, and whether the want is found. A pattern reads
 * a run of bytes that is no UTF-8 as one U+FFFD, and the byte that ended the
 * run again. A want that is a text is searched for by its bytes.
 */
const ILLFORMED = [
    ['41', '/^\u0041$/', true],
    ['7F', '/^\u007f$/', true],
    ['C2 80', '/^\u0080$/', true],
    ['C3 A9', '/^\u00e9$/', true],
    ['DF BF', '/^\u07ff$/', true],
    ['E0 A0 80', '/^\u0800$/', true],
    ['E4 B8 AD', '/^\u4e2d$/', true],
    ['ED 9F BF', '/^\ud7ff$/', true],
    ['EE 80 80', '/^\ue000$/', true],
    ['EF BF BD', '/^\ufffd$/', true],
    ['EF BF BF', '/^\uffff$/', true],
    ['F0 90 80 80', "/^\u{10000}\$/", true],
    ['F0 9F 98 80', "/^\u{1F600}\$/", true],
    ['F4 8F BF BF', "/^\u{10FFFF}\$/", true],
    ['EF BB BF 41', '/^\ufeff\u0041$/', true],
    ['80', '/^\ufffd$/', true],
    ['BF', '/^\ufffd$/', true],
    ['C3', '/^\ufffd$/', true],
    ['C3 41', '/^\ufffd\u0041$/', true],
    ['E2 82', '/^\ufffd$/', true],
    ['E2 82 41', '/^\ufffd\u0041$/', true],
    ['F0 9F 98', '/^\ufffd$/', true],
    ['F0 9F 41', '/^\ufffd\u0041$/', true],
    ['C0 80', '/^\ufffd\ufffd$/', true],
    ['C1 BF', '/^\ufffd\ufffd$/', true],
    ['E0 80 80', '/^\ufffd\ufffd\ufffd$/', true],
    ['E0 9F BF', '/^\ufffd\ufffd\ufffd$/', true],
    ['F0 80 80 80', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F0 8F BF BF', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['ED A0 80', '/^\ufffd\ufffd\ufffd$/', true],
    ['ED BF BF', '/^\ufffd\ufffd\ufffd$/', true],
    ['ED A0 BD ED B8 80', '/^\ufffd\ufffd\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F4 90 80 80', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F5 80 80 80', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F8 88 80 80 80', '/^\ufffd\ufffd\ufffd\ufffd\ufffd$/', true],
    ['FE', '/^\ufffd$/', true],
    ['FF', '/^\ufffd$/', true],
    ['41 FF 42', '/^\u0041\ufffd\u0042$/', true],
    [
        '61 F1 80 80 E1 80 C2 62 80 63 80 BF 64',
        '/^\u0061\ufffd\ufffd\ufffd\u0062\ufffd\u0063\ufffd\ufffd\u0064$/',
        true,
    ],
    ['C3', '/^\u00c3$/', false],
    ['C3', '/^$/', false],
    ['C3', '/^\ufffd\ufffd$/', false],
    ['E2 82', '/^\ufffd\ufffd$/', false],
    ['F0 9F 98', '/^\ufffd\ufffd\ufffd$/', false],
    ['ED A0 80', '/^\ufffd$/', false],
    ['ED A0 80', '/^.$/', false],
    ['F0 9F 98 80', '/^.$/', false],
    ['EF BB BF 41', '/^A$/', false],
    ['41 FF 42', '/^AB$/', false],
    ['41 FF 42', 'b', true],
    ['C3', 'a', false],
    ['F0 9F 98', 'x', false],
    ['C3 41', 'a', true],
    ['41 FF 42', "\xffb", true],
    ['E2 82', "\u{FFFD}", false],
    ['FF', "\xfe", false],
];

$only = $argv[1] ?? null;
$pass = 0;
$fail = 0;

function testcase(string $name, callable $body): void
{
    global $only, $pass, $fail;

    if (null !== $only && $name !== $only) {
        return;
    }

    try {
        $body();
        $pass++;
        echo "ok   - $name\n";
    } catch (\Throwable $err) {
        $fail++;
        echo "FAIL - $name\n" . $err->getMessage() . "\n";
    }
}

$fib = fn($n) => Fib::fib($n);
$fibshifted = fn($ctx, $start, $end) => fibshifted($ctx, $start, $end);

$R = runner(specfile('ext.json'));

testcase('capabilities', function () {
    foreach (['ctxargs', 'fn', 'wait'] as $cap) {
        if (!in_array($cap, Runner::CAPABILITIES, true)) {
            throw new \RuntimeException('omni: capability missing: ' . $cap);
        }
    }
});

testcase('ctxargs', fn() => ($R['runset'])($R['spec']['ctxargs'], $fibshifted));
testcase('fn', fn() => ($R['runset'])($R['spec']['fn'], $fib));
testcase('wait', fn() => ($R['runset'])($R['spec']['wait'], $fib));

testcase('pattern', function () {
    global $patterncalls;
    $R = runner(specfile('ext.json'), 'pattern');
    $patterncalls = 0;
    foreach ($R['spec'] as $name => $group) {
        try {
            ($R['runset'])($group);
        } catch (OmniError $err) {
            throw new \RuntimeException($name . ': ' . $err->getMessage());
        }
    }
    $entries = patternentries(Runner::loadspec(specfile('ext.json')));
    if (0 === $entries || $patterncalls !== $entries) {
        throw new \RuntimeException("omni: $patterncalls pattern entries ran of $entries");
    }
});

testcase('a waiting entry that passes fails the set', function () use ($fib) {
    $R = runner(v1(['wait'], [['in' => 5, 'out' => 5, 'wait' => ['cause' => 'gone#1']]]));
    refuses(fn() => ($R['runset'])($R['spec']['g'], $fib), '/\[0\]: stale wait: gone#1/');
});

testcase('the wait flag holds an entry by id', function () use ($fib) {
    $R = runner(v1([], [['id' => 'a', 'in' => 6, 'out' => 9], ['in' => 7, 'out' => 13]]));
    ($R['runsetflags'])($R['spec']['g'], ['wait' => ['a' => ['cause' => 'flag#1']]], $fib);
});

testcase('the wait flag fails when its entry passes', function () use ($fib) {
    $R = runner(v1([], [['id' => 'a', 'in' => 6, 'out' => 8]]));
    refuses(
        fn() => ($R['runsetflags'])($R['spec']['g'], ['wait' => ['a' => ['cause' => 'flag#1']]], $fib),
        '/stale wait: flag#1/'
    );
});

testcase('the wait flag must name an entry', function () use ($fib) {
    $R = runner(v1([], [['id' => 'a', 'in' => 6, 'out' => 8]]));
    refuses(
        fn() => ($R['runsetflags'])($R['spec']['g'], ['wait' => ['zz' => ['cause' => 'c']]], $fib),
        '/wait names no entry: zz/'
    );
});

testcase('a wait needs a cause', function () use ($fib) {
    $R = runner(v1(['wait'], [['in' => 6, 'out' => 9, 'wait' => []]]));
    refuses(fn() => ($R['runset'])($R['spec']['g'], $fib), '/entry wait has no cause/');
});

testcase('wait and fn are unknown fields unless required', function () use ($fib) {
    $W = runner(v1([], [['in' => 6, 'out' => 9, 'wait' => ['cause' => 'c']]]));
    refuses(fn() => ($W['runset'])($W['spec']['g'], $fib), '/unknown entry field: wait/');
    $F = runner(v1([], [['fn' => 'fib', 'in' => 6, 'out' => 8]]));
    refuses(fn() => ($F['runset'])($F['spec']['g'], $fib), '/unknown entry field: fn/');
});

testcase('an unknown fn is a spec error', function () use ($fib) {
    $R = runner(v1(['fn'], [['fn' => 'nope', 'in' => 6, 'out' => 8]]));
    refuses(fn() => ($R['runset'])($R['spec']['g'], $fib), '/unknown fn: nope/');
});

testcase('ctx with args needs ctxargs, and never takes in', function () use ($fibshifted) {
    $N = runner(v1([], [['ctx' => ['shift' => 0], 'args' => [0, 1], 'out' => [0, 1]]]));
    refuses(fn() => ($N['runset'])($N['spec']['g'], $fibshifted), '/more than one of in, args, ctx/');
    $I = runner(v1(['ctxargs'], [['in' => 1, 'ctx' => ['shift' => 0], 'out' => [0]]]));
    refuses(fn() => ($I['runset'])($I['spec']['g'], $fibshifted), '/entry has in beside args or ctx/');
});

testcase('a legacy spec ignores fn and wait', function () use ($fib) {
    $R = runner(['fib' => ['g' => ['set' => [['in' => 6, 'out' => 8, 'fn' => 'nope', 'wait' => ['cause' => 'c']]]]]]);
    ($R['runset'])($R['spec']['g'], $fib);
});

testcase('a raising hook is the entry\'s error, not the set\'s', function () use ($fib) {
    $provider = [
        'subject' => fn($name) => $fib,
        'contextify' => function (array $val) {
            throw new \RuntimeException('contextify boom');
        },
    ];
    $run = fn($spec) => (Runner::makeRunner($spec, $provider))('fib');
    $E = $run(v1([], [['ctx' => ['n' => 6], 'err' => 'contextify boom']]));
    ($E['runset'])($E['spec']['g'], $fib);
    $U = $run(v1([], [['ctx' => ['n' => 6], 'out' => 8]]));
    refuses(fn() => ($U['runset'])($U['spec']['g'], $fib), '/\[0\]: unexpected error\n\s+actual:\s+contextify boom/');
    $W = $run(v1(['wait'], [['ctx' => ['n' => 6], 'out' => 8, 'wait' => ['cause' => 'hook#1']]]));
    ($W['runset'])($W['spec']['g'], $fib);
    $F = (Runner::makeRunner(v1(['fn'], [['fn' => 'boom', 'in' => 6, 'err' => 'subject boom']]), [
        'subject' => function (string $name) use ($fib) {
            if ('boom' === $name) {
                throw new \RuntimeException('subject boom');
            }
            return $fib;
        },
    ]))('fib');
    ($F['runset'])($F['spec']['g'], $fib);
});

testcase('a waiting entry holds a hook\'s error raised before the subject starts', function () use ($fib) {
    $provider = [
        'subject' => function (string $name) use ($fib) {
            if ('boom' === $name) {
                throw new \RuntimeException('subject boom');
            }
            return 'fib' === $name ? $fib : null;
        },
    ];
    $run = fn($spec) => (Runner::makeRunner($spec, $provider))('fib');
    $H = $run(v1(['fn', 'wait'], [['fn' => 'boom', 'in' => 6, 'out' => 8, 'wait' => ['cause' => 'hook#2']]]));
    ($H['runset'])($H['spec']['g'], $fib);
    $S = $run(v1(['fn', 'wait'], [['fn' => 'boom', 'in' => 6, 'err' => 'subject boom', 'wait' => ['cause' => 'hook#3']]]));
    refuses(fn() => ($S['runset'])($S['spec']['g'], $fib), '/\[0\]: stale wait: hook#3/');
});

testcase('fn needs no default subject, but an entry without fn does', function () use ($fib) {
    $provider = ['subject' => fn(string $name) => 'fibx' === $name ? $fib : null];
    $R = (Runner::makeRunner(v1(['fn'], [['fn' => 'fibx', 'in' => 6, 'out' => 8]]), $provider))('fib');
    ($R['runset'])($R['spec']['g']);
    $N = (Runner::makeRunner(v1(['fn'], [['fn' => 'fibx', 'in' => 6, 'out' => 8], ['in' => 6, 'out' => 8]]), $provider))('fib');
    refuses(fn() => ($N['runset'])($N['spec']['g']), '/^omni: no test subject for: fib$/D');
    $L = (Runner::makeRunner(v1([], [['in' => 6, 'out' => 8]]), $provider))('fib');
    refuses(fn() => ($L['runset'])($L['spec']['g']), '/^omni: no test subject for: fib$/D');
});

testcase('a wait is found by an id the entry owns, never an inherited one', function () use ($fib) {
    $R = runner(v1([], [['id' => 'constructor', 'in' => 6, 'out' => 8], ['id' => 'toString', 'in' => 7, 'out' => 13]]));
    ($R['runset'])($R['spec']['g'], $fib);
    ($R['runsetflags'])($R['spec']['g'], ['wait' => []], $fib);
});

testcase('all reports every failure at once', function () use ($fib) {
    $R = runner(v1([], [['in' => 5, 'out' => 6], ['in' => 6, 'out' => 8], ['in' => 7, 'out' => 14]]));
    refuses(
        fn() => ($R['runsetflags'])($R['spec']['g'], ['all' => true], $fib),
        '/^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch/s'
    );
    refuses(fn() => ($R['runset'])($R['spec']['g'], $fib), '/^omni: fib\[0\]: result mismatch/');
});

testcase('pattern: one outside the subset fails its entry', function () use ($fib) {
    $R = runner(v1([], [
        ['in' => -3, 'err' => '/index+?/'],
        ['in' => 5, 'out' => 5, 'match' => ['out' => '/5{,2}/']],
        ['in' => 6, 'out' => 8],
    ]));
    $lazy = 'omni: fib[0]: ' . OUTSIDE . LAZY . " at 6: /index+?/\n"
        . '  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}';
    $count = 'omni: fib[1]: ' . OUTSIDE . "a { that opens no count (write \\{) at 1: /5{,2}/\n"
        . '  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}';
    same(
        "omni: fib: 2 of 3 entries failed\n" . $lazy . "\n" . $count,
        message(fn() => ($R['runsetflags'])($R['spec']['g'], ['all' => true], $fib)),
        'with all'
    );
    same($lazy, message(fn() => ($R['runset'])($R['spec']['g'], $fib)), 'without all');
});

testcase('pattern: matchval throws on one outside the subset', function () {
    foreach ([
        ['/a+?/', 'aa', LAZY . ' at 2: /a+?/'],
        ['/a{,3}/', 'a{,3}', 'a { that opens no count (write \{) at 1: /a{,3}/'],
    ] as [$want, $base, $sentence]) {
        same('omni: ' . OUTSIDE . $sentence, message(fn() => Runner::matchval($want, $base)), $want);
    }
});

testcase('pattern: equality and the form of a want come before the gate', function () {
    foreach ([
        ['/a+?/', '/a+?/'],
        ['a+?', 'xA+?x'],
        ["/a\n+?/", "x/A\n+?/x"],
        ["/a\r+?/", "x/A\r+?/x"],
        ["/a\u{2028}+?/", "x/A\u{2028}+?/x"],
        ["/a\u{2029}+?/", "x/A\u{2029}+?/x"],
        ['//', 'a//b'],
    ] as [$want, $base]) {
        same(true, Runner::matchval($want, $base), $want);
    }
});

testcase('pattern: checkpattern answers with nothing or one sentence', function () {
    same(null, Runner::checkpattern('a+'), 'a+');
    same(OUTSIDE . LAZY . ' at 2: /a+?/', Runner::checkpattern('a+?'), 'a+?');
    same(OUTSIDE . 'an empty pattern at 0: //', Runner::checkpattern(''), 'the empty source');
});

testcase('pattern: a count and a nesting are held at their bounds whatever the digits', function () {
    foreach ([
        'a{0999}', 'a{1000}', 'a{0,1000}', 'a{1000,}', '((a{10}){10}){10}', '(a{0}){1000}', '(a{1000}){0}',
        '(a?){1000}', '(a{1000})*', '\xff', '\uffff', '\u0000', '[\x00-\uffff]', '\ud7ff\ue000',
    ] as $source) {
        same(null, Runner::checkpattern($source), $source);
    }
    foreach ([
        'a{1001}', 'a{01000}', 'a{1000,1001}', 'a{4294967297}', 'a{18446744073709551617}',
        'a{99999999999999999999}',
    ] as $source) {
        same(OUTSIDE . 'a count past 1000 at 1: /' . $source . '/', Runner::checkpattern($source), $source);
    }
    same(OUTSIDE . 'a count out of order at 1: /a{2,1}/', Runner::checkpattern('a{2,1}'), 'a{2,1}');
    foreach (['((a{10}){10}){11}', '(a{2}){501}'] as $source) {
        same(OUTSIDE . 'counts that multiply past 1000 at 0: /' . $source . '/', Runner::checkpattern($source), $source);
    }

    $nest = fn(string $opening, int $depth): string => str_repeat($opening, $depth) . 'a' . str_repeat(')', $depth);
    same(null, Runner::checkpattern($nest('(', 50)), '50 groups');
    same(null, Runner::checkpattern($nest('(?:', 50)), '50 groups of the other spelling');
    same(null, Runner::checkpattern(str_repeat('(a)', 51)), '51 groups side by side');
    $deep = $nest('(', 51);
    same(OUTSIDE . 'groups nested past 50 at 50: /' . $deep . '/', Runner::checkpattern($deep), '51 groups');

    $long = str_repeat('a', 70000);
    same(null, Runner::checkpattern($long . 'b'), 'a long source');
    same(OUTSIDE . LAZY . ' at 70001: /' . $long . '+?/', Runner::checkpattern($long . '+?'), 'the end of a long source');
});

testcase('pattern: a text is matched whole, from the empty one to a thousand units', function () {
    $text = 'a' . str_repeat('x', 1000) . 'b';
    $pairs = str_repeat(PAIR, 500);
    foreach ([
        ['/^$/', '', true],
        ['/a/', '', false],
        ['/^a[^b]{1000}b$/', $text, true],
        ['/^a[^b]{999}b$/', $text, false],
        ['/^(?:ax*)+b$/', $text, true],
        ['/^.{1000}$/', $pairs, true],
        ['/^.{999}$/', $pairs, false],
    ] as [$want, $base, $found]) {
        same($found, Runner::matchval($want, $base), $want);
    }
});

testcase('pattern: a text that is no UTF-8 is read as a browser reads it', function () {
    foreach (ILLFORMED as [$bytes, $want, $found]) {
        same($found, Runner::matchval($want, hex2bin(str_replace(' ', '', $bytes))), "$want on $bytes");
    }
});

testcase('pattern: the sentence holds a source that is no UTF-8 byte for byte', function () {
    same(OUTSIDE . LAZY . " at 2: /\xff+?/", Runner::checkpattern("\xff+?"), 'FF, then +?');
    same(OUTSIDE . "the escape \\\u{FFFD} at 0: /\\\xc3/", Runner::checkpattern("\\\xc3"), 'a backslash, then C3');
    same(OUTSIDE . 'the escape \\' . PAIR . ' at 0: /\\' . PAIR . '/', Runner::checkpattern('\\' . PAIR), 'an escaped pair');
    same(null, Runner::checkpattern("\xff+"), 'FF, then +');
});

// PCRE copies a repeated group out, and compiles no more than 64K.
testcase('pattern: one too large for PCRE fails its entry, and prints nothing', function () use ($fib) {
    $want = '/^(\bx ){1000}$/';
    $R = runner(v1([], [['in' => 5, 'match' => ['out' => $want]]]));
    ob_start();
    try {
        $said = withini('display_errors', '1', fn() => [
            message(fn() => Runner::matchval($want, str_repeat('x ', 1000))),
            message(fn() => ($R['runset'])($R['spec']['g'], $fib)),
        ]);
    } finally {
        $printed = ob_get_clean();
    }
    same('omni: ' . REFUSED . $want, $said[0], 'matchval');
    same(
        'omni: fib[0]: ' . REFUSED . $want . "\n" . '  entry:    {"in":5,"match":{"out":"/^(\\\\bx ){1000}$/"},"out":"__NULL__"}',
        $said[1],
        'the entry'
    );
    same('', $printed, 'what was printed');
});

testcase('pattern: a match that PCRE gives up on is an error, and not a no', function () {
    foreach ([['100', 10, false], ['1000000', 10, true], ['1000000', 19, false]] as [$limit, $turns, $answers]) {
        $want = '/^(.*;){' . $turns . '}$/';
        $match = fn() => Runner::matchval($want, str_repeat('ab;', $turns));
        $what = "$want with a limit of $limit";
        if ($answers) {
            same(true, withini('pcre.backtrack_limit', $limit, $match), $what);
        } else {
            same('omni: ' . REFUSED . $want, withini('pcre.backtrack_limit', $limit, fn() => message($match)), $what);
        }
    }
});

testcase('jsonstr: the keys of a map are written in the order of their code units', function () {
    $made = [];
    foreach (['b', 'a', "\u{FFEE}", PAIR, '10', '9', "\u{E9}", "e\u{301}", 'Z'] as $key) {
        $made[$key] = 1;
    }
    same(
        '{"10":1,"9":1,"Z":1,"a":1,"b":1,"' . "e\u{301}" . '":1,"' . "\u{E9}" . '":1,"' . PAIR . '":1,"' . "\u{FFEE}" . '":1}',
        Util::jsonstr($made),
        'the keys'
    );
});

echo "\n$pass passed, $fail failed\n";
exit(0 === $fail ? 0 : 1);
