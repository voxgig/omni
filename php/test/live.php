<?php

/**
 * RUN: php test/live.php
 *
 * Live-object safety: a runner driven with live values rather than pure
 * JSON meets cyclic values and error-shaped maps, which no JSON spec can
 * carry, so these are pinned here rather than in the shared corpus. A PHP
 * array is a value, so the cycle runs through references. jsonstr has no
 * cycle guard here: an array has no identity to track (DOCS, per-port
 * variance).
 */

declare(strict_types=1);

namespace Voxgig\Omni\Test;

use Voxgig\Omni\OmniError;
use Voxgig\Omni\Runner;

require_once __DIR__ . '/../src/Runner.php';

function cyclic(): array
{
    $client = ['name' => 'client'];
    $ctx = ['client' => &$client, 'opname' => 'load'];
    $client['rootctx'] = &$ctx;
    return $ctx;
}

$passed = 0;
$failed = 0;

function check(string $name, callable $fn): void
{
    global $passed, $failed;
    try {
        $fn();
        $passed++;
        echo "ok   $name\n";
    } catch (\Throwable $err) {
        $failed++;
        echo "FAIL $name: " . $err->getMessage() . "\n";
    }
}

function same($want, $got): void
{
    if ($want !== $got) {
        throw new \RuntimeException('expected ' . var_export($want, true) . ', got ' . var_export($got, true));
    }
}

check('match reads a cyclic base', function () {
    Runner::match([], 0, [], ['opname' => 'load'], cyclic());
});

check('match still fails a mismatch on a cyclic base', function () {
    try {
        Runner::match([], 0, [], ['opname' => 'save'], cyclic());
    } catch (OmniError $err) {
        return;
    }
    throw new \RuntimeException('a mismatch passed');
});

check('errify keeps an error-shaped map', function () {
    $out = Runner::errify(['name' => 'HttpError', 'message' => 'not found', 'status' => 404]);
    same('HttpError', $out['name']);
    same('not found', $out['message']);
    same(404, $out['status']);
    same('not found', Runner::errmessage(['message' => 'not found']));
});

check('errify is unchanged for a throwable and a bare value', function () {
    $err = Runner::errify(new \TypeError('bad input'));
    same('TypeError', $err['name']);
    same('bad input', $err['message']);
    $str = Runner::errify('plain string');
    same('Error', $str['name']);
    same('plain string', $str['message']);
});

echo "live: $passed passed, $failed failed\n";
exit(0 === $failed ? 0 : 1);
