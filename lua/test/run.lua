-- RUN: lua5.4 test/run.lua
-- RUN-SOME: lua5.4 test/run.lua basic
--
-- The Fibonacci conformance suite: every omni port runs this same set of
-- groups, from the same spec/fib.json, against the same fib library.
--
-- No third-party test framework: a failing omni check raises an OmniError
-- table, which busted or luaunit reports as a failure. This harness keeps
-- `make test` dependency-free.

package.path = 'src/?.lua;test/?.lua;' .. package.path

local runner = require('runner')
local u = require('util')
local fib = require('fib')

local ONLY = arg[1]
local PASSCOUNT = 0
local FAILCOUNT = 0
local NOTRUNCOUNT = 0

-- tools/comma_locale.sh runs the suite a second time, in the locale it sets.
local DECIMALPOINT = os.getenv('OMNI_DECIMAL_POINT')
if nil ~= DECIMALPOINT then
  os.setlocale('')
end

-- Find the shared spec directory by walking up from the working directory.
local function specfile(name)
  local dir = '.'

  for _ = 1, 8 do
    local cand = dir .. '/spec/' .. name
    local handle = io.open(cand, 'r')
    if nil ~= handle then
      handle:close()
      return cand
    end
    dir = dir .. '/..'
  end

  error('omni: spec not found: ' .. name, 0)
end

local function FIB(n) return fib.fib(n) end
local function FIBSEQ(n) return fib.fibseq(n) end
local function FIBRANGE(a, b) return fib.fibrange(a, b) end
local function FIBINFO(n) return fib.fibinfo(n) end

-- The provider hosts the system under test. `shift` offsets the Fibonacci
-- index, so that a client-specific subject is observably different.
-- `contextify` marks the map, so the context group can prove the hook ran.
local function fibprovider(shift)
  local subjects = {
    fib = function(n)
      if u.isnum(n) then
        return fib.fib(n + shift)
      end
      return fib.fib(n)
    end,
    fibseq = FIBSEQ,
    fibrange = FIBRANGE,
    fibinfo = FIBINFO,
  }

  return {
    subject = function(name) return subjects[name] end,
    client = function(options)
      local shiftval = u.get(options, 'shift')
      return fibprovider(u.isnum(shiftval) and shiftval or 0)
    end,
    contextify = function(val)
      rawset(val, 'mark', 'CTX')
      return val
    end,
  }
end

-- Derive fib's error code from its message.
local function fiberrcode(message)
  if nil ~= string.find(message, 'negative index', 1, true) then
    return 'fib_negative'
  end
  if nil ~= string.find(message, 'non-integer', 1, true) then
    return 'fib_noninteger'
  end
  if nil ~= string.find(message, 'not a number', 1, true) then
    return 'fib_notanumber'
  end
  return 'fib_unknown'
end

-- The same provider, plus the `errify` hook: fib's errors gain a CODE.
--
-- A SECOND runner rather than a hook on `fibprovider`, so that the `error`
-- group keeps exercising the DEFAULT errify.
local function fibcodedprovider()
  local provider = fibprovider(0)
  provider.errify = function(err)
    local message = runner.errmessage(err)
    return u.map({ name = 'Error', message = message, code = fiberrcode(message) })
  end
  return provider
end

-- The context-group subject: reports what the runner delivered - the
-- contextify mark and the attached client - as plain data, so the spec can
-- pin both with an ordinary `out` comparison in every port.
-- A subject that returns the literal string "__UNDEF__" as ordinary data,
-- to prove the absent sentinel no longer accepts its own literal.
local function FIBUNDEF(_n)
  return u.map({ a = '__UNDEF__' })
end

local function FIBCTX(ctx)
  return u.map({
    n = u.get(ctx, 'n'),
    val = fib.fib(u.get(ctx, 'n')),
    mark = u.get(ctx, 'mark'),
    hasclient = not u.isabsent(u.get(ctx, 'client')),
  })
end

-- What a body returns when it cannot run here: the test is counted apart.
local NOTRUN = {}

local function notrun(why)
  return setmetatable({ why = why }, NOTRUN)
end

local function testcase(name, body)
  if nil ~= ONLY and name ~= ONLY then
    return
  end

  local ok, err = pcall(body)

  if ok and NOTRUN == getmetatable(err) then
    NOTRUNCOUNT = NOTRUNCOUNT + 1
    print('skip - ' .. name .. ': not run: ' .. err.why)
  elseif ok then
    PASSCOUNT = PASSCOUNT + 1
    print('ok   - ' .. name)
  else
    FAILCOUNT = FAILCOUNT + 1
    print('FAIL - ' .. name)
    print(runner.errmessage(err))
  end
end

-- The runner must fail when the subject is wrong - otherwise a green suite
-- means nothing.
local function badspec()
  return u.map({
    fib = u.map({
      wrongout = u.map({ set = u.list({
        u.map({ ['in'] = 5, out = 5 }),
        u.map({ ['in'] = 6, out = 999 }),
      }) }),
      wrongerr = u.map({ set = u.list({
        u.map({ ['in'] = 1, err = 'never happens' }),
      }) }),
      wrongmatch = u.map({ set = u.list({
        u.map({ ['in'] = 6, match = u.map({ out = 999 }) }),
      }) }),
      missing = u.map({ set = u.list({
        u.map({ ['in'] = 6, match = u.map({ out = u.map({ nope = '__EXISTS__' }) }) }),
      }) }),
      -- A concrete match leaf against a missing key must fail, not
      -- substring-match the text "undefined".
      matchabsent = u.map({ set = u.list({
        u.map({ ['in'] = 6, match = u.map({ out = u.map({ nope = 'fine' }) }) }),
      }) }),
      -- __UNDEF__ (absent) must not be satisfied by a present null.
      undefonnull = u.map({ set = u.list({
        u.map({ ['in'] = 0, match = u.map({ out = u.map({ prev = '__UNDEF__' }) }) }),
      }) }),
      -- __NULL__ (present null) must not be satisfied by an absent key.
      nullonabsent = u.map({ set = u.list({
        u.map({ ['in'] = 6, match = u.map({ out = u.map({ nope = '__NULL__' }) }) }),
      }) }),
      -- A literal "__UNDEF__" in the data must not satisfy the absent
      -- sentinel: the sentinel is tested before the identity check.
      wrongundef = u.map({ set = u.list({
        u.map({ ['in'] = 6, match = u.map({ out = u.map({ a = '__UNDEF__' }) }) }),
      }) }),
      -- An empty-string want is not a wildcard substring match.
      emptystr = u.map({ set = u.list({
        u.map({ ['in'] = 6, match = u.map({ out = u.map({ label = '' }) }) }),
      }) }),
    }),
  })
end

local function expectfail(setname, subject)
  local bad = runner.makeRunner(badspec())('fib')
  local ok, err = pcall(function() bad.runset(bad.set(setname), subject) end)

  if ok then
    error('omni: expected a failure for set: ' .. setname, 0)
  end

  if not runner.isomnierror(err) then
    error(err, 0)
  end
end

-- Run `fn` and assert it raises an OmniError whose message contains
-- `wantsubstr` - used by the version/strict-validation negative tests,
-- which (unlike `expectfail`) pin the failure reason, not just the fact of
-- failure.
local function expectmsg(fn, wantsubstr)
  local ok, err = pcall(fn)

  if ok then
    error('omni: expected a failure', 0)
  end

  if not runner.isomnierror(err) then
    error(err, 0)
  end

  local msg = runner.errmessage(err)
  if nil == msg:find(wantsubstr, 1, true) then
    error('omni: message missing [' .. wantsubstr .. ']: ' .. msg, 0)
  end
end

local function checkmessage()
  local spec = u.map({
    fib = u.map({
      g = u.map({ set = u.list({
        u.map({ ['in'] = 1, out = 1 }),
        u.map({ id = 'x#2', ['in'] = 2, out = 42 }),
      }) }),
    }),
  })

  local bad = runner.makeRunner(spec)('fib')
  local ok, err = pcall(function() bad.runset(bad.set('g'), FIB) end)

  if ok then
    error('omni: expected a failure', 0)
  end

  local msg = runner.errmessage(err)
  for _, want in ipairs({ 'fib[1] (x#2)', 'expected: 42', 'actual:   1' }) do
    if nil == msg:find(want, 1, true) then
      error('omni: message missing [' .. want .. ']: ' .. msg, 0)
    end
  end
end

-- deepequal is structural, not IEEE: NaN equals NaN, as canonical. Nothing in
-- spec/fib.json can reach this rule - JSON has no NaN literal - so it is
-- pinned here, in the port's own suite.
--
-- The two NaNs come from two DIFFERENT expressions on purpose. Lua numbers
-- have no identity (rawequal on numbers is `==`, and that is false for every
-- NaN), so no identity fast-path can be what makes the comparison pass here;
-- but reusing a single NaN constant is what let this hole hide in the ports
-- that DO have identity, and the two-expression form is the contract.
--
-- Containers are built with u.list/u.map: a bare Lua table carries no omni
-- metatable, so islist/ismap would be false and the container branch would
-- never be reached at all.
local function checkdeepequal(label, got, want)
  if want ~= got then
    error('omni: deepequal ' .. label .. ': expected ' .. tostring(want) ..
      ', got ' .. tostring(got), 0)
  end
end

local function checknan()
  local n1 = 0.0 / 0.0
  local n2 = math.huge - math.huge

  if n1 == n1 or n2 == n2 then
    error('omni: expected two NaN values', 0)
  end

  checkdeepequal('nan, nan', u.deepequal(n1, n2), true)
  checkdeepequal('[nan], [nan]', u.deepequal(u.list({ n1 }), u.list({ n2 })), true)
  checkdeepequal('{x=nan}, {x=nan}',
    u.deepequal(u.map({ x = n1 }), u.map({ x = n2 })), true)

  -- Regressions: the NaN branch must not disturb ordinary numbers.
  checkdeepequal('1, 1.0', u.deepequal(1, 1.0), true)
  checkdeepequal('nan, 1.0', u.deepequal(n1, 1.0), false)
  checkdeepequal('true, 1', u.deepequal(true, 1), false)
  checkdeepequal('1, 2', u.deepequal(1, 2), false)
end

local R = runner.makeRunner(specfile('fib.json'), fibprovider(0))('fib')
local RC = runner.makeRunner(specfile('fib.json'), fibcodedprovider())('fib')

testcase('basic', function() R.runset(R.set('basic'), FIB) end)
testcase('seq', function() R.runset(R.set('seq'), FIBSEQ) end)
testcase('range', function() R.runset(R.set('range'), FIBRANGE) end)
testcase('info', function() R.runset(R.set('info'), FIBINFO) end)
testcase('nulls', function() R.runsetflags(R.set('nulls'), { null = false }, FIBINFO) end)
testcase('error', function() R.runset(R.set('error'), FIB) end)
testcase('errcode', function() RC.runset(RC.set('errcode'), FIB) end)
testcase('match', function() R.runset(R.set('match'), FIB) end)
testcase('matchinfo', function() R.runset(R.set('matchinfo'), FIBINFO) end)
testcase('client', function() R.runset(R.set('client'), FIB) end)
testcase('context', function() R.runset(R.set('context'), FIBCTX) end)

testcase('detects wrong result', function() expectfail('wrongout', FIB) end)
testcase('detects missing error', function() expectfail('wrongerr', FIB) end)
testcase('detects failed match', function() expectfail('wrongmatch', FIB) end)
testcase('detects absent key', function() expectfail('missing', FIBINFO) end)
testcase('a concrete match leaf does not match a missing key',
  function() expectfail('matchabsent', FIBINFO) end)
testcase('__UNDEF__ does not match a present null',
  function() expectfail('undefonnull', FIBINFO) end)
testcase('__NULL__ does not match an absent key',
  function() expectfail('nullonabsent', FIBINFO) end)
testcase('an empty-string match leaf is not a wildcard',
  function() expectfail('emptystr', FIBINFO) end)
testcase('__UNDEF__ does not match a literal "__UNDEF__" in the data',
  function() expectfail('wrongundef', FIBUNDEF) end)

testcase('rejects an unsupported spec version', function()
  expectmsg(function()
    runner.makeRunner(u.map({
      OMNI = u.map({ version = 99 }),
      fib = u.map({ g = u.map({ set = u.list({}) }) }),
    }))
  end, 'unsupported spec version')
end)

testcase('rejects an unknown required capability', function()
  expectmsg(function()
    runner.makeRunner(u.map({
      OMNI = u.map({ version = 1, requires = u.list({ 'nosuchfeature' }) }),
      fib = u.map({ g = u.map({ set = u.list({}) }) }),
    }))
  end, 'unsupported capability')
end)

testcase('rejects a malformed version block', function()
  expectmsg(function()
    runner.makeRunner(u.map({
      OMNI = u.map({ version = 'one' }),
      fib = u.map({ g = u.map({ set = u.list({}) }) }),
    }))
  end, 'malformed OMNI')
end)

testcase('strict: an unknown entry field fails instead of passing vacuously', function()
  local bad = runner.makeRunner(u.map({
    OMNI = u.map({ version = 1 }),
    fib = u.map({ g = u.map({ set = u.list({
      u.map({ ['in'] = 6, matches = u.map({ out = 999 }) }),
    }) }) }),
  }))('fib')
  expectmsg(function() bad.runset(bad.set('g'), FIBINFO) end, 'unknown entry field: matches')
end)

testcase('strict: more than one of in, args, ctx fails', function()
  local bad = runner.makeRunner(u.map({
    OMNI = u.map({ version = 1 }),
    fib = u.map({ g = u.map({ set = u.list({
      u.map({ ['in'] = 5, args = u.list({ 5 }), out = 5 }),
    }) }) }),
  }))('fib')
  expectmsg(function() bad.runset(bad.set('g'), FIB) end, 'more than one of in, args, ctx')
end)

testcase('strict: err together with out fails', function()
  local bad = runner.makeRunner(u.map({
    OMNI = u.map({ version = 1 }),
    fib = u.map({ g = u.map({ set = u.list({
      u.map({ ['in'] = -1, err = true, out = 5 }),
    }) }) }),
  }))('fib')
  expectmsg(function() bad.runset(bad.set('g'), FIB) end, 'both err and out')
end)

testcase('strict: a null id fails even under null-normalisation', function()
  local bad = runner.makeRunner(u.map({
    OMNI = u.map({ version = 1 }),
    fib = u.map({ g = u.map({ set = u.list({
      u.map({ ['in'] = 1, out = 1, id = u.NULL }),
    }) }) }),
  }))('fib')
  expectmsg(function() bad.runset(bad.set('g'), FIB) end, 'entry id is not a string')
end)

testcase('strict: an empty set fails unless marked empty', function()
  local bad = runner.makeRunner(u.map({
    OMNI = u.map({ version = 1 }),
    fib = u.map({
      g = u.map({ set = u.list({}) }),
      h = u.map({ set = u.list({}), empty = true }),
    }),
  }))('fib')
  expectmsg(function() bad.runset(bad.set('g'), FIB) end, 'empty test set')
  bad.runset(bad.set('h'), FIB)
end)

testcase('a legacy spec (no OMNI block) stays lenient', function()
  local bad = runner.makeRunner(u.map({
    fib = u.map({ g = u.map({ set = u.list({
      u.map({ ['in'] = 6, matches = u.map({ out = 999 }), out = 8 }),
    }) }) }),
  }))('fib')
  bad.runset(bad.set('g'), FIB)
end)

testcase('reports entry index and id', checkmessage)

testcase('deepequal: NaN equals NaN, plain and nested', checknan)

testcase('parse: an escaped surrogate pair is the literal character', function()
  local spec = runner.loadspec('test/unicode.json')
  local literal = spec.literal
  if '\u{1F600}' ~= literal then
    error('omni: the literal must be the 4-byte UTF-8 of U+1F600', 0)
  end
  if not u.deepequal(spec.escaped, literal) or not u.deepequal(spec.upper, literal) then
    error('omni: an escaped pair must deep-equal the literal', 0)
  end
  if 'A\u{E9}\u{20AC}' ~= u.parse('"\\u0041\\u00e9\\u20ac"') then
    error('omni: a BMP escape must still encode as itself', 0)
  end
  if 'a\0b' ~= u.parse('"a\\u0000b"') then
    error('omni: a \\u0000 escape must be kept', 0)
  end
end)

testcase('parse: a lone surrogate escape is refused', function()
  for _, text in ipairs({ '"\\ud800"', '"\\ude00"', '"\\ude00\\ud83d"', '"\\ud83dx"',
    '"\\ud83d\\u0041"', '"\\ud83d\\ud83d"' }) do
    local ok, err = pcall(u.parse, text)
    if ok or nil == tostring(err):find('lone surrogate', 1, true) then
      error('omni: expected a lone surrogate error for ' .. text .. ', got ' .. tostring(err), 0)
    end
  end
end)

-- tools/comma_locale.sh names the decimal point of the locale it set, so a
-- locale that did not load is a failure here.
if nil ~= DECIMALPOINT then
  testcase('locale: the decimal point is the one this run asks for', function()
    local have = string.format('%.1f', 0.5):sub(2, -2)
    if DECIMALPOINT ~= have then
      error('omni: the locale\'s is ' .. have, 0)
    end
  end)
end

-- %w and %s, string.lower, and `<` on two strings follow the locale the
-- program adopted. A byte that is no UTF-8 is read as U+FFFD, in a text and
-- in a pattern, so it is a letter in no locale.
local function checklocale()
  for _, entry in ipairs({
    { '/^[a-z]+$/', 'fib', true }, { '/^[a-z]$/', 'B', false }, { '/^[A-Z]$/', 'b', false },
    { '/^[Z-a]$/', '_', true }, { '/^\\w$/', '\xe9', false }, { '/^\\W$/', '\xe9', true },
    { '/^[\\w]$/', '\xdd', false }, { '/^\\s$/', '\xa0', false }, { '/^[a-\xff]$/', '\xe9', true },
    { '/^\\ufffd$/', '\xe9', true }, { '/^\xe9$/', '\xdd', true }, { '/^[a-\xff]$/', '\u{100}', true },
    { '/a\\b/', 'a\xe9', true }, { '/\\Bb/', '\xe9b', false },
    { 'INDEX', 'fib: negative index: -3', true },
  }) do
    if entry[3] ~= runner.matchval(entry[1], entry[2]) then
      error('omni: ' .. entry[1] .. ' on ' .. u.quote(entry[2]) .. ' in ' .. os.setlocale(), 0)
    end
  end

  local posix = '/^[[:alpha:]]$/'
  local ok, err = pcall(runner.matchval, posix, '\xe9')
  if ok or not runner.isomnierror(err) or 'omni: pattern outside the subset: '
    .. 'a [ in a class (write \\[) at 2: ' .. posix ~= runner.errmessage(err) then
    error('omni: ' .. posix .. ' is not refused by name in ' .. os.setlocale(), 0)
  end

  local keys = u.jsonstr(u.parse('{"a":1,"B":2,"_":3,"Z":4,"b":5}'))
  if '{"B":2,"Z":4,"_":3,"a":1,"b":5}' ~= keys then
    error('omni: keys in the order ' .. keys .. ' in ' .. os.setlocale(), 0)
  end

  local W = runner.makeRunner(u.map({
    OMNI = u.map({ version = 1, requires = u.list({ 'wait' }) }),
    fib = u.map({ g = u.map({ set = u.list({ u.map({ id = 'x', ['in'] = 6, out = 8 }) }) }) }),
  }))('fib')
  expectmsg(function()
    W.runsetflags(W.set('g'), { wait = { a = { cause = 'c' }, B = { cause = 'c' } } }, FIB)
  end, 'wait names no entry: B')
end

testcase('locale: a pattern, the text fold and the order of keys do not follow it', checklocale)

-- tools/comma_locale.sh names a locale of one byte a character where it has one.
testcase('locale: nor a locale of one byte a character', function()
  local byte = os.getenv('OMNI_BYTE_LOCALE')
  if nil == byte or '' == byte then
    return notrun('OMNI_BYTE_LOCALE names no such locale')
  end

  local was = os.setlocale()
  if nil == os.setlocale(byte) then
    error('omni: no locale ' .. byte, 0)
  end
  local ok, err = pcall(checklocale)
  if nil == os.setlocale(was) then
    error('omni: the run\'s locale was not put back: ' .. was, 0)
  end
  if not ok then
    error(err, 0)
  end
end)

-- The bytes of a text, and the UTF-16 units they are read as. A run that is
-- no UTF-8 is one U+FFFD, and the byte that ended it is read again.
local UTF8UNITS = {
  { { 0x41 }, { 0x0041 } },
  { { 0x7F }, { 0x007F } },
  { { 0xC2, 0x80 }, { 0x0080 } },
  { { 0xC3, 0xA9 }, { 0x00E9 } },
  { { 0xDF, 0xBF }, { 0x07FF } },
  { { 0xE0, 0xA0, 0x80 }, { 0x0800 } },
  { { 0xE4, 0xB8, 0xAD }, { 0x4E2D } },
  { { 0xED, 0x9F, 0xBF }, { 0xD7FF } },
  { { 0xEE, 0x80, 0x80 }, { 0xE000 } },
  { { 0xEF, 0xBF, 0xBD }, { 0xFFFD } },
  { { 0xEF, 0xBF, 0xBF }, { 0xFFFF } },
  { { 0xF0, 0x90, 0x80, 0x80 }, { 0xD800, 0xDC00 } },
  { { 0xF0, 0x9F, 0x98, 0x80 }, { 0xD83D, 0xDE00 } },
  { { 0xF4, 0x8F, 0xBF, 0xBF }, { 0xDBFF, 0xDFFF } },
  { { 0xEF, 0xBB, 0xBF, 0x41 }, { 0xFEFF, 0x0041 } },
  { { 0x80 }, { 0xFFFD } },
  { { 0xBF }, { 0xFFFD } },
  { { 0xC3 }, { 0xFFFD } },
  { { 0xC3, 0x41 }, { 0xFFFD, 0x0041 } },
  { { 0xE2, 0x82 }, { 0xFFFD } },
  { { 0xE2, 0x82, 0x41 }, { 0xFFFD, 0x0041 } },
  { { 0xF0, 0x9F, 0x98 }, { 0xFFFD } },
  { { 0xF0, 0x9F, 0x41 }, { 0xFFFD, 0x0041 } },
  { { 0xC0, 0x80 }, { 0xFFFD, 0xFFFD } },
  { { 0xC1, 0xBF }, { 0xFFFD, 0xFFFD } },
  { { 0xE0, 0x80, 0x80 }, { 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xE0, 0x9F, 0xBF }, { 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xF0, 0x80, 0x80, 0x80 }, { 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xF0, 0x8F, 0xBF, 0xBF }, { 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xED, 0xA0, 0x80 }, { 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xED, 0xBF, 0xBF }, { 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xED, 0xA0, 0xBD, 0xED, 0xB8, 0x80 },
    { 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xF4, 0x90, 0x80, 0x80 }, { 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xF5, 0x80, 0x80, 0x80 }, { 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xF8, 0x88, 0x80, 0x80, 0x80 }, { 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD, 0xFFFD } },
  { { 0xFE }, { 0xFFFD } },
  { { 0xFF }, { 0xFFFD } },
  { { 0x41, 0xFF, 0x42 }, { 0x0041, 0xFFFD, 0x0042 } },
  { { 0x61, 0xF1, 0x80, 0x80, 0xE1, 0x80, 0xC2, 0x62, 0x80, 0x63, 0x80, 0xBF, 0x64 },
    { 0x0061, 0xFFFD, 0xFFFD, 0xFFFD, 0x0062, 0xFFFD, 0x0063, 0xFFFD, 0xFFFD, 0x0064 } },
}

-- What another rule of reading would find, and wants that are texts, which
-- are searched for by their bytes.
local UTF8WANTS = {
  { { 0xC3 }, '/^\\u00c3$/', false },
  { { 0xC3 }, '/^$/', false },
  { { 0xC3 }, '/^\\ufffd\\ufffd$/', false },
  { { 0xE2, 0x82 }, '/^\\ufffd\\ufffd$/', false },
  { { 0xF0, 0x9F, 0x98 }, '/^\\ufffd\\ufffd\\ufffd$/', false },
  { { 0xED, 0xA0, 0x80 }, '/^\\ufffd$/', false },
  { { 0xED, 0xA0, 0x80 }, '/^.$/', false },
  { { 0xF0, 0x9F, 0x98, 0x80 }, '/^.$/', false },
  { { 0xEF, 0xBB, 0xBF, 0x41 }, '/^A$/', false },
  { { 0x41, 0xFF, 0x42 }, '/^AB$/', false },
  { { 0x41, 0xFF, 0x42 }, 'b', true },
  { { 0xC3 }, 'a', false },
  { { 0xF0, 0x9F, 0x98 }, 'x', false },
  { { 0xC3, 0x41 }, 'a', true },
  { { 0x41, 0xFF, 0x42 }, '\xffb', true },
  { { 0xE2, 0x82 }, '\u{FFFD}', false },
  { { 0xFF }, '\xfe', false },
}

local function bytestext(bytes)
  return string.char(table.unpack(bytes))
end

local function hexlist(numbers)
  local out = {}
  for index, number in ipairs(numbers) do
    out[index] = string.format('%02X', number)
  end
  return table.concat(out, ' ')
end

-- The pattern that finds these units and no others: each by its number, and
-- a character past the BMP as itself, since the gate takes no half.
local function unitswant(units)
  local out = { '/^' }
  local at = 1
  while at <= #units do
    local unit = units[at]
    if 0xD800 <= unit and unit <= 0xDBFF then
      out[#out + 1] = utf8.char(0x10000 + (unit - 0xD800) * 0x400 + (units[at + 1] - 0xDC00))
      at = at + 2
    else
      out[#out + 1] = string.format('\\u%04x', unit)
      at = at + 1
    end
  end
  out[#out + 1] = '$/'
  return table.concat(out)
end

testcase('a text that is no UTF-8 is read as units, one U+FFFD a run', function()
  for _, row in ipairs(UTF8UNITS) do
    if true ~= runner.matchval(unitswant(row[2]), bytestext(row[1])) then
      error('omni: ' .. hexlist(row[1]) .. ' is not read as ' .. hexlist(row[2]), 0)
    end
  end

  for _, row in ipairs(UTF8WANTS) do
    if row[3] ~= runner.matchval(row[2], bytestext(row[1])) then
      error('omni: ' .. row[2] .. ' on ' .. hexlist(row[1]), 0)
    end
  end
end)

testcase('jsonstr: the keys of a map built in code go by UTF-16 unit', function()
  local map = u.map({})
  for value, key in ipairs({
    'b', 'a', '\u{FFEE}', '\u{1F600}', '10', '9', '\u{E9}', 'e\u{301}', 'Z',
  }) do
    rawset(map, key, value)
  end

  local want = '{"10":5,"9":6,"Z":9,"a":2,"b":1,"e\u{301}":8,"\u{E9}":7,"\u{1F600}":4,"\u{FFEE}":3}'
  local got = u.jsonstr(map)
  if want ~= got then
    error('omni: keys in the order ' .. got, 0)
  end
end)

testcase('numstr: a number\'s text is JavaScript\'s, in any locale', function()
  for _, entry in ipairs({
    { 0.1, '0.1' },
    { 1.5, '1.5' },
    { -2.25, '-2.25' },
    { 0.1 + 0.2, '0.30000000000000004' },
    { 123456.789, '123456.789' },
    { 12345678.9, '12345678.9' },
    { 0.05, '0.05' },
    { 0.000001, '0.000001' },
    { 1e-7, '1e-7' },
    { 1.5e-10, '1.5e-10' },
    { 1e21, '1e+21' },
    { 1e23, '1e+23' },
    { 1e30, '1e+30' },
    { 123456789012345680000.0, '123456789012345680000' },
    { 9007199254740993.0, '9007199254740992' },
    { 9007199254740993, '9007199254740992' },
    { math.maxinteger, '9223372036854776000' },
    { math.mininteger, '-9223372036854776000' },
    { 5e-324, '5e-324' },
    { 1.7976931348623157e308, '1.7976931348623157e+308' },
    { 7.120236347223045e-307, '7.120236347223045e-307' },
    { 5.0, '5' },
    { -0.0, '0' },
    { math.huge, 'null' },
    { -math.huge, 'null' },
    { 0 / 0, 'null' },
  }) do
    local got = u.numstr(entry[1])
    if entry[2] ~= got then
      error('omni: expected ' .. entry[2] .. ' but got ' .. got, 0)
    end
  end

  if '[0.1,1.5,1e-7]' ~= u.jsonstr(u.parse('[0.1, 1.5, 1e-7]')) then
    error('omni: [0.1, 1.5, 1e-7] was written as ' .. u.jsonstr(u.parse('[0.1, 1.5, 1e-7]')), 0)
  end
end)

-- JSON spells a number one way: an optional '-', a whole part with no
-- leading zero, an optional fraction, an optional exponent. tonumber reads
-- more than that, so the texts it would take are named here.
testcase('parse: a number is spelled as JSON spells it', function()
  local taken = ''
  for _, text in ipairs({ '+1', '01', '-01', '1.', '.5', '-.5', '+.5', '1.e5', '00', '-00',
    '0.', '1e', '1e+', '-', '+', '.', '--1', '0x10', '1_0', '1-2', '1.2.3', '1e1.5', '1.5.',
    'Infinity', '-Infinity', 'NaN', '\u{663}' }) do
    if pcall(u.parse, '[' .. text .. ']') then
      taken = taken .. ' ' .. text
    end
  end
  if '' ~= taken then
    error('omni: read as a number:' .. taken, 0)
  end

  for _, entry in ipairs({
    { '0', '0' },
    { '-0', '0' },
    { '10', '10' },
    { '1.5', '1.5' },
    { '-2.25', '-2.25' },
    { '0.5', '0.5' },
    { '1e5', '100000' },
    { '1E+5', '100000' },
    { '1e05', '100000' },
    { '-1.25e-3', '-0.00125' },
    { '0e0', '0' },
    { '0.0e-0', '0' },
    { '1.0', '1' },
    { '123456.789', '123456.789' },
    { '1.' .. string.rep('0', 70), '1' },
    { '0.' .. string.rep('0', 69) .. '1', '1e-70' },
    { '1e999', 'null' },
  }) do
    local ok, got = pcall(function()
      return u.jsonstr(u.parse('[' .. entry[1] .. ']'))
    end)
    if not ok or '[' .. entry[2] .. ']' ~= got then
      error('omni: [' .. entry[1] .. '] was read as ' .. tostring(got), 0)
    end
  end
end)

print('\n' .. PASSCOUNT .. ' passed, ' .. FAILCOUNT .. ' failed'
  .. (0 < NOTRUNCOUNT and ', ' .. NOTRUNCOUNT .. ' not run' or ''))

os.exit(0 == FAILCOUNT and 0 or 1)
