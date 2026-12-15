-- RUN: lua5.4 test/live.lua
--
-- Live-object safety: a runner driven with live values rather than pure
-- JSON meets cyclic values and error-shaped tables, which no JSON spec can
-- carry, so these are pinned here rather than in the shared corpus.

package.path = 'src/?.lua;test/?.lua;' .. package.path

local runner = require('runner')
local u = require('util')

local PASSCOUNT = 0
local FAILCOUNT = 0

local function testcase(name, body)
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

local function same(want, got)
  if want ~= got then
    error('expected ' .. tostring(want) .. ', got ' .. tostring(got), 0)
  end
end

-- A parent that reaches a child, and a child that reaches the parent again.
local function cyclic()
  local client = u.map({ name = 'client' })
  local ctx = u.map({ client = client, opname = 'load' })
  rawset(client, 'rootctx', ctx)
  return ctx
end

testcase('match reads a cyclic base', function()
  runner.match('live', 0, u.map({}), u.map({ opname = 'load' }), cyclic())
end)

testcase('match still fails a mismatch on a cyclic base', function()
  local ok, err = pcall(runner.match, 'live', 0, u.map({}), u.map({ opname = 'save' }), cyclic())
  if ok or not runner.isomnierror(err) then
    error('a mismatch passed', 0)
  end
end)

testcase('jsonstr renders a cycle', function()
  local out = u.jsonstr(cyclic())
  same(true, nil ~= out:find('[Circular]', 1, true))
  same(true, nil ~= out:find('"opname":"load"', 1, true))
end)

testcase('jsonstr renders a shared value in full', function()
  local shared = u.map({ a = 1 })
  same('{"x":{"a":1},"y":{"a":1}}', u.jsonstr(u.map({ x = shared, y = shared })))
  same('[{"a":1},{"a":1}]', u.jsonstr(u.list({ shared, shared })))
end)

testcase('errify keeps an error-shaped table', function()
  local out = runner.errify({ name = 'HttpError', message = 'not found', status = 404 })
  same('HttpError', u.get(out, 'name'))
  same('not found', u.get(out, 'message'))
  same(404, u.get(out, 'status'))
end)

testcase('errify is unchanged for a bare value', function()
  local out = runner.errify('plain string')
  same('Error', u.get(out, 'name'))
  same('plain string', u.get(out, 'message'))
end)

testcase('a table a subject raises keeps its message and fields', function()
  local spec = u.map({
    OMNI = u.map({ version = 1 }),
    live = u.map({ g = u.map({ set = u.list({
      u.map({ ['in'] = 1, err = 'not found',
        match = u.map({ err = u.map({ name = 'HttpError', status = 404 }) }) }),
    }) }) }),
  })
  local R = runner.makeRunner(spec, {})('live')
  R.runset(R.set('g'), function()
    error({ name = 'HttpError', message = 'not found', status = 404 }, 0)
  end)
end)

print(PASSCOUNT .. ' passed, ' .. FAILCOUNT .. ' failed')
os.exit(0 == FAILCOUNT and 0 or 1)
