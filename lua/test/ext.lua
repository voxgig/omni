-- RUN: lua5.4 test/ext.lua
-- RUN-SOME: lua5.4 test/ext.lua ctxargs
--
-- The capability suite: spec/ext.json requires ctxargs, fn and wait, and
-- every port that carries them runs it, beside the runner flag `all`.

package.path = 'src/?.lua;test/?.lua;' .. package.path

local runner = require('runner')
local u = require('util')
local fib = require('fib')

local ONLY = arg[1]
local PASSCOUNT = 0
local FAILCOUNT = 0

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

-- The pattern pins reach matchval and checkpattern through these subjects,
-- which count their calls so that the suite can tell a skipped entry.
local PATTERNCALLS = 0

local function MATCHVAL(want, base)
  PATTERNCALLS = PATTERNCALLS + 1
  return runner.matchval(want, base)
end

local function CHECKPATTERN(source)
  PATTERNCALLS = PATTERNCALLS + 1
  return runner.checkpattern(source) or ''
end

-- Lua has one kind of table, so a map or a list is any table here.
local function patternentries(val)
  if 'table' ~= type(val) then
    return 0
  end
  local fn = rawget(val, 'fn')
  local count = ('matchval' == fn or 'checkpattern' == fn) and 1 or 0
  for _, kid in pairs(val) do
    count = count + patternentries(kid)
  end
  return count
end

local function fibprovider()
  local subjects = {
    fib = FIB,
    fibseq = function(n) return fib.fibseq(n) end,
    fibrange = function(a, b) return fib.fibrange(a, b) end,
    fibinfo = function(n) return fib.fibinfo(n) end,
    matchval = MATCHVAL,
    checkpattern = CHECKPATTERN,
  }

  return {
    subject = function(name) return subjects[name] end,
    contextify = function(val)
      rawset(val, 'mark', 'CTX')
      return val
    end,
  }
end

-- The ctxargs subject: the context comes first, and must arrive
-- contextified with its client attached.
local function FIBSHIFTED(ctx, start, stop)
  if 'CTX' ~= u.get(ctx, 'mark') or u.isnone(u.get(ctx, 'client')) then
    error('fib: context not delivered', 0)
  end
  local shift = u.get(ctx, 'shift')
  return fib.fibrange(start + shift, stop + shift)
end

local function makerunner(spec)
  return runner.makeRunner(spec, fibprovider())('fib')
end

local function v1(requires, set)
  return u.map({
    OMNI = u.map({ version = 1, requires = u.list(requires) }),
    fib = u.map({ g = u.map({ set = u.list(set) }) }),
  })
end

local function testcase(name, body)
  if nil ~= ONLY and name ~= ONLY then
    return
  end

  local ok, err = pcall(body)

  if ok then
    PASSCOUNT = PASSCOUNT + 1
    print('ok   - ' .. name)
  else
    FAILCOUNT = FAILCOUNT + 1
    print('FAIL - ' .. name)
    print(runner.errmessage(err))
  end
end

-- `pattern` is a Lua pattern, in which `.` also matches a newline.
local function refuses(fn, pattern)
  local ok, err = pcall(fn)

  if ok then
    error('omni: expected a failure', 0)
  end

  if not runner.isomnierror(err) then
    error(err, 0)
  end

  local msg = runner.errmessage(err)
  if nil == msg:find(pattern) then
    error('omni: message does not match [' .. pattern .. ']: ' .. msg, 0)
  end
end

local R = makerunner(specfile('ext.json'))

testcase('capabilities', function()
  for _, cap in ipairs({ 'ctxargs', 'fn', 'wait' }) do
    local found = false
    for _, have in ipairs(runner.CAPABILITIES) do
      found = found or have == cap
    end
    if not found then
      error('omni: capability missing: ' .. cap, 0)
    end
  end
end)

testcase('ctxargs', function() R.runset(R.set('ctxargs'), FIBSHIFTED) end)
testcase('fn', function() R.runset(R.set('fn'), FIB) end)
testcase('wait', function() R.runset(R.set('wait'), FIB) end)

testcase('pattern', function()
  local P = runner.makeRunner(specfile('ext.json'), fibprovider())('pattern')
  local names = {}
  for name in pairs(P.spec) do
    names[#names + 1] = name
  end
  table.sort(names)

  PATTERNCALLS = 0
  for _, name in ipairs(names) do
    P.runset(P.set(name))
  end

  local entries = patternentries(runner.loadspec(specfile('ext.json')))
  if 0 == entries or PATTERNCALLS ~= entries then
    error('omni: ' .. PATTERNCALLS .. ' of ' .. entries .. ' pattern entries ran', 0)
  end
end)

testcase('a waiting entry that passes fails the set', function()
  local W = makerunner(v1({ 'wait' }, {
    u.map({ ['in'] = 5, out = 5, wait = u.map({ cause = 'gone#1' }) }),
  }))
  refuses(function() W.runset(W.set('g'), FIB) end, '%[0%]: stale wait: gone#1')
end)

testcase('the wait flag holds an entry by id', function()
  local W = makerunner(v1({}, {
    u.map({ id = 'a', ['in'] = 6, out = 9 }),
    u.map({ ['in'] = 7, out = 13 }),
  }))
  W.runsetflags(W.set('g'), { wait = { a = { cause = 'flag#1' } } }, FIB)
end)

testcase('the wait flag fails when its entry passes', function()
  local W = makerunner(v1({}, { u.map({ id = 'a', ['in'] = 6, out = 8 }) }))
  refuses(function()
    W.runsetflags(W.set('g'), { wait = { a = { cause = 'flag#1' } } }, FIB)
  end, 'stale wait: flag#1')
end)

testcase('the wait flag must name an entry', function()
  local W = makerunner(v1({}, { u.map({ id = 'a', ['in'] = 6, out = 8 }) }))
  refuses(function()
    W.runsetflags(W.set('g'), { wait = { zz = { cause = 'c' } } }, FIB)
  end, 'wait names no entry: zz')
end)

testcase('a wait needs a cause', function()
  local W = makerunner(v1({ 'wait' }, { u.map({ ['in'] = 6, out = 9, wait = u.map({}) }) }))
  refuses(function() W.runset(W.set('g'), FIB) end, 'entry wait has no cause')
end)

testcase('wait and fn are unknown fields unless required', function()
  local W = makerunner(v1({}, {
    u.map({ ['in'] = 6, out = 9, wait = u.map({ cause = 'c' }) }),
  }))
  refuses(function() W.runset(W.set('g'), FIB) end, 'unknown entry field: wait')
  local F = makerunner(v1({}, { u.map({ fn = 'fib', ['in'] = 6, out = 8 }) }))
  refuses(function() F.runset(F.set('g'), FIB) end, 'unknown entry field: fn')
end)

testcase('an unknown fn is a spec error', function()
  local F = makerunner(v1({ 'fn' }, { u.map({ fn = 'nope', ['in'] = 6, out = 8 }) }))
  refuses(function() F.runset(F.set('g'), FIB) end, 'unknown fn: nope')
end)

testcase('ctx with args needs ctxargs, and never takes in', function()
  local N = makerunner(v1({}, {
    u.map({ ctx = u.map({ shift = 0 }), args = u.list({ 0, 1 }), out = u.list({ 0, 1 }) }),
  }))
  refuses(function() N.runset(N.set('g'), FIBSHIFTED) end, 'more than one of in, args, ctx')
  local I = makerunner(v1({ 'ctxargs' }, {
    u.map({ ['in'] = 1, ctx = u.map({ shift = 0 }), out = u.list({ 0 }) }),
  }))
  refuses(function() I.runset(I.set('g'), FIBSHIFTED) end, 'entry has in beside args or ctx')
end)

testcase('a legacy spec ignores fn and wait', function()
  local L = makerunner(u.map({
    fib = u.map({ g = u.map({ set = u.list({
      u.map({ ['in'] = 6, out = 8, fn = 'nope', wait = u.map({ cause = 'c' }) }),
    }) }) }),
  }))
  L.runset(L.set('g'), FIB)
end)

testcase("a raising hook is the entry's error, not the set's", function()
  local provider = {
    subject = function() return FIB end,
    contextify = function() error('contextify boom', 0) end,
  }
  local function run(spec) return runner.makeRunner(spec, provider)('fib') end
  local E = run(v1({}, { u.map({ ctx = u.map({ n = 6 }), err = 'contextify boom' }) }))
  E.runset(E.set('g'), FIB)
  local U = run(v1({}, { u.map({ ctx = u.map({ n = 6 }), out = 8 }) }))
  refuses(function() U.runset(U.set('g'), FIB) end,
    '%[0%]: unexpected error\n%s+actual:%s+contextify boom')
  local W = run(v1({ 'wait' }, {
    u.map({ ctx = u.map({ n = 6 }), out = 8, wait = u.map({ cause = 'hook#1' }) }),
  }))
  W.runset(W.set('g'), FIB)
  local F = runner.makeRunner(v1({ 'fn' }, { u.map({ fn = 'boom', ['in'] = 6, err = 'subject boom' }) }), {
    subject = function(name)
      if 'boom' == name then
        error('subject boom', 0)
      end
      return FIB
    end,
  })('fib')
  F.runset(F.set('g'), FIB)
end)

testcase("a waiting entry holds a hook's error raised before the subject starts", function()
  local provider = {
    subject = function(name)
      if 'boom' == name then
        error('subject boom', 0)
      end
      if 'fib' == name then
        return FIB
      end
      return nil
    end,
  }
  local function run(spec) return runner.makeRunner(spec, provider)('fib') end
  local H = run(v1({ 'fn', 'wait' }, {
    u.map({ fn = 'boom', ['in'] = 6, out = 8, wait = u.map({ cause = 'hook#2' }) }),
  }))
  H.runset(H.set('g'), FIB)
  local S = run(v1({ 'fn', 'wait' }, {
    u.map({ fn = 'boom', ['in'] = 6, err = 'subject boom', wait = u.map({ cause = 'hook#3' }) }),
  }))
  refuses(function() S.runset(S.set('g'), FIB) end, '%[0%]: stale wait: hook#3')
end)

testcase('fn needs no default subject, but an entry without fn does', function()
  local provider = {
    subject = function(name)
      if 'fibx' == name then
        return FIB
      end
      return nil
    end,
  }
  local R = runner.makeRunner(v1({ 'fn' }, { u.map({ fn = 'fibx', ['in'] = 6, out = 8 }) }), provider)('fib')
  R.runset(R.set('g'))
  local N = runner.makeRunner(v1({ 'fn' }, {
    u.map({ fn = 'fibx', ['in'] = 6, out = 8 }),
    u.map({ ['in'] = 6, out = 8 }),
  }), provider)('fib')
  refuses(function() N.runset(N.set('g')) end, '^omni: no test subject for: fib$')
  local L = runner.makeRunner(v1({}, { u.map({ ['in'] = 6, out = 8 }) }), provider)('fib')
  refuses(function() L.runset(L.set('g')) end, '^omni: no test subject for: fib$')
end)

testcase('a wait is found by an id the entry owns, never an inherited one', function()
  local R = makerunner(v1({}, {
    u.map({ id = 'constructor', ['in'] = 6, out = 8 }),
    u.map({ id = 'toString', ['in'] = 7, out = 13 }),
  }))
  R.runset(R.set('g'), FIB)
  R.runsetflags(R.set('g'), { wait = {} }, FIB)
end)

testcase('all reports every failure at once', function()
  local A = makerunner(v1({}, {
    u.map({ ['in'] = 5, out = 6 }),
    u.map({ ['in'] = 6, out = 8 }),
    u.map({ ['in'] = 7, out = 14 }),
  }))
  refuses(function() A.runsetflags(A.set('g'), { all = true }, FIB) end,
    '^omni: fib: 2 of 3 entries failed\n.*fib%[0%]: result mismatch.*fib%[2%]: result mismatch')
  refuses(function() A.runset(A.set('g'), FIB) end, '^omni: fib%[0%]: result mismatch')
end)

local OUTSIDE = 'pattern outside the subset: '
local LAZY = OUTSIDE .. 'a lazy quantifier (the greedy one matches the same texts) at '
local NOCOUNT = OUTSIDE .. 'a { that opens no count (write \\{) at '

local function same(want, got)
  if want ~= got then
    error('omni: expected ' .. tostring(want) .. ', got ' .. tostring(got), 0)
  end
end

-- Run `fn` and give back the message of the OmniError it raises.
local function omnimessage(fn)
  local ok, err = pcall(fn)
  if ok then
    error('omni: expected a failure', 0)
  end
  if not runner.isomnierror(err) then
    error(err, 0)
  end
  return runner.errmessage(err)
end

testcase("a want outside the subset fails its entry, with the gate's sentence", function()
  local G = makerunner(v1({}, {
    u.map({ ['in'] = -3, err = '/index+?/' }),
    u.map({ ['in'] = 5, out = 5, match = u.map({ out = '/5{,2}/' }) }),
    u.map({ ['in'] = 6, out = 8 }),
  }))
  local lazy = 'omni: fib[0]: ' .. LAZY .. '6: /index+?/\n'
    .. '  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}'
  local count = 'omni: fib[1]: ' .. NOCOUNT .. '1: /5{,2}/\n'
    .. '  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}'
  same('omni: fib: 2 of 3 entries failed\n' .. lazy .. '\n' .. count,
    omnimessage(function() G.runsetflags(G.set('g'), { all = true }, FIB) end))
  same(lazy, omnimessage(function() G.runset(G.set('g'), FIB) end))
end)

testcase('matchval raises on a pattern outside the subset', function()
  same('omni: ' .. LAZY .. '2: /a+?/', omnimessage(function() runner.matchval('/a+?/', 'aa') end))
  same('omni: ' .. NOCOUNT .. '1: /a{,3}/',
    omnimessage(function() runner.matchval('/a{,3}/', 'a{,3}') end))
end)

testcase('equality and the form of a want come before the gate', function()
  same(true, runner.matchval('/a+?/', '/a+?/'))
  same(true, runner.matchval('a+?', 'xA+?x'))
  same(true, runner.matchval('/a\n+?/', 'x/A\n+?/x'))
  same(true, runner.matchval('/a\r+?/', 'x/A\r+?/x'))
  same(true, runner.matchval('/a\u{2028}+?/', 'x/A\u{2028}+?/x'))
  same(true, runner.matchval('/a\u{2029}+?/', 'x/A\u{2029}+?/x'))
  same(true, runner.matchval('//', 'a//b'))
end)

testcase('a want that is a mark stands for null, and is no text', function()
  for _, want in ipairs({ '__NULL__', '__UNDEF__', u.NULL, u.ABSENT }) do
    for _, base in ipairs({ u.NULL, u.ABSENT, '__NULL__' }) do
      same(true, runner.matchval(want, base))
    end
    for _, base in ipairs({ '', 'null', 'a __null__ b', 'a __undef__ b', 0, false }) do
      same(false, runner.matchval(want, base))
    end
  end
  same(false, runner.matchval(u.NULL, '__UNDEF__'))
end)

testcase('checkpattern answers with nothing or one sentence', function()
  same(nil, runner.checkpattern('a+'))
  same(LAZY .. '2: /a+?/', runner.checkpattern('a+?'))
  same(OUTSIDE .. 'an empty pattern at 0: //', runner.checkpattern(''))
end)

testcase('regex.find answers no for a source outside the subset', function()
  local regex = require('regex')
  same(true, regex.find('a+', 'caab'))
  same(false, regex.find('a+', 'cb'))
  same(false, regex.find('a+?', 'caab'))
  same(false, regex.find('', ''))
end)

testcase('the gate holds at the edges of a count, a depth and a length', function()
  local past = OUTSIDE .. 'a count past 1000 at 1: '
  local heavy = OUTSIDE .. 'counts that multiply past 1000 at 0: '
  local deep = string.rep('(', 50) .. 'a' .. string.rep(')', 50)
  local deeper = '(' .. deep .. ')'
  local long = string.rep('a', 70000)

  local function taken(source)
    return { source, nil }
  end
  local function refused(source, lead)
    return { source, lead .. '/' .. source .. '/' }
  end

  for _, row in ipairs({
    taken('a{0999}'), taken('a{1000}'), taken('a{0,1000}'), taken('a{1000,}'),
    refused('a{1001}', past), refused('a{01000}', past), refused('a{1000,1001}', past),
    refused('a{4294967297}', past), refused('a{9223372036854775807}', past),
    refused('a{9223372036854775808}', past), refused('a{18446744073709551617}', past),
    refused('a{99999999999999999999}', past),
    refused('a{2,1}', OUTSIDE .. 'a count out of order at 1: '),
    taken('((a{10}){10}){10}'), taken('(a{0}){1000}'), taken('(a{1000}){0}'),
    taken('(a?){1000}'), taken('(a{1000})*'),
    refused('((a{10}){10}){11}', heavy), refused('(a{2}){501}', heavy),
    taken(deep), taken(string.rep('(?:', 50) .. 'a' .. string.rep(')', 50)),
    refused(deeper, OUTSIDE .. 'groups nested past 50 at 50: '),
    refused(long .. '+?', LAZY .. '70001: '), taken(long .. 'b'),
    taken('\\xff'), taken('\\uffff'), taken('\\u0000'), taken('[\\x00-\\uffff]'),
    taken('\\ud7ff\\ue000'),
  }) do
    local said = runner.checkpattern(row[1])
    if row[2] ~= said then
      error('omni: ' .. row[1]:sub(1, 40) .. ' gave ' .. tostring(said):sub(1, 120), 0)
    end
  end

  local thousand = string.rep('a', 1000)
  same(true, runner.matchval('/^a{1000}$/', thousand))
  same(false, runner.matchval('/^a{1000}$/', thousand:sub(2)))
  same(false, runner.matchval('/^a{1000}$/', thousand .. 'a'))
  same(true, runner.matchval('/^((a{10}){10}){10}$/', thousand))
end)

-- A matcher that tries again from each failure, or calls itself once a
-- unit, does not end on this text. One pass takes a few seconds.
local LONGBOUND = 60

testcase('a text of a million units is matched in one pass', function()
  local text = 'a' .. string.rep('x', 1000000) .. 'b'
  local start = os.clock()

  for _, row in ipairs({
    { '/^a.*b$/', true }, { '/(a|x)*b/', true }, { '/^[^b]*b$/', true }, { '/^(ax*)+b$/', true },
    { '/^a(x|y)*b$/', true }, { '/\\d/', false }, { '/^a[\\s\\S]*b$/', true },
    { '/^a.*c$/', false },
  }) do
    if row[2] ~= runner.matchval(row[1], text) then
      error('omni: ' .. row[1] .. ' on the long text', 0)
    end
  end

  local took = os.clock() - start
  if LONGBOUND < took then
    error(string.format('omni: %.1f s of processor time, past the %d allowed', took, LONGBOUND), 0)
  end
end)

print('\n' .. PASSCOUNT .. ' passed, ' .. FAILCOUNT .. ' failed')

os.exit(0 == FAILCOUNT and 0 or 1)
