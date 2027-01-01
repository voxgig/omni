-- The pattern subset: a gate that says whether a source is inside it, and a
-- step engine that finds a source in a text. Both read UTF-16 units, as a
-- RegExp with no flag does. DOCS.md gives the grammar.

local M = {}

local MAXCOUNT = 1000
local MAXDEPTH = 50
local OPEN = math.huge

-- A set of units is a flat list of ranges: lo, hi, lo, hi.
local DIGIT = { 0x30, 0x39 }
local WORD = { 0x30, 0x39, 0x41, 0x5a, 0x5f, 0x5f, 0x61, 0x7a }
local SPACE = { 0x09, 0x0d, 0x20, 0x20, 0xa0, 0xa0, 0x1680, 0x1680, 0x2000, 0x200a,
  0x2028, 0x2029, 0x202f, 0x202f, 0x205f, 0x205f, 0x3000, 0x3000, 0xfeff, 0xfeff }
local LINEEND = { 0x0a, 0x0a, 0x0d, 0x0d, 0x2028, 0x2029 }

local function unitof(ch)
  return ch:byte()
end

local function unitset(chars)
  local set = {}
  for index = 1, #chars do
    set[chars:byte(index)] = true
  end
  return set
end

local SETS = { [unitof('d')] = DIGIT, [unitof('w')] = WORD, [unitof('s')] = SPACE }
local SETNAMES = unitset('dDwWsS')
local CONTROL = {
  [unitof('t')] = 0x09, [unitof('n')] = 0x0a, [unitof('v')] = 0x0b,
  [unitof('f')] = 0x0c, [unitof('r')] = 0x0d,
}
-- What a backslash may stand before to mean the character itself.
local SYNTAX = unitset('^$\\.*+?()[]{}|/')

local function complement(ranges)
  local out = {}
  local from = 0
  for index = 1, #ranges, 2 do
    local lo, hi = ranges[index], ranges[index + 1]
    if from < lo then
      out[#out + 1] = from
      out[#out + 1] = lo - 1
    end
    from = hi + 1
  end
  if from <= 0xffff then
    out[#out + 1] = from
    out[#out + 1] = 0xffff
  end
  return out
end

local function inranges(ranges, unit)
  for index = 1, #ranges, 2 do
    if ranges[index] <= unit and unit <= ranges[index + 1] then
      return true
    end
  end
  return false
end

local function isword(unit)
  return nil ~= unit and inranges(WORD, unit)
end

local function ishigh(unit)
  return nil ~= unit and 0xd800 <= unit and unit <= 0xdbff
end

--- The UTF-16 units of a text held as bytes, and how many there are.
-- An ill-formed run is one U+FFFD, and the byte that ended it is read again.
function M.units(text)
  local out = {}
  local count = 0
  local at = 1
  local size = #text

  while at <= size do
    local lead = text:byte(at)
    at = at + 1

    local more, low, high, point = 0, 0x80, 0xbf, lead
    if 0xc2 <= lead and lead <= 0xdf then
      more, point = 1, lead & 0x1f
    elseif 0xe0 <= lead and lead <= 0xef then
      more, point = 2, lead & 0x0f
      if 0xe0 == lead then
        low = 0xa0
      elseif 0xed == lead then
        high = 0x9f
      end
    elseif 0xf0 <= lead and lead <= 0xf4 then
      more, point = 3, lead & 0x07
      if 0xf0 == lead then
        low = 0x90
      elseif 0xf4 == lead then
        high = 0x8f
      end
    elseif 0x80 <= lead then
      point = 0xfffd
    end

    for _ = 1, more do
      local next = text:byte(at)
      if nil == next or next < low or high < next then
        point = 0xfffd
        break
      end
      point = (point << 6) | (next & 0x3f)
      low, high = 0x80, 0xbf
      at = at + 1
    end

    if point < 0x10000 then
      count = count + 1
      out[count] = point
    else
      out[count + 1] = 0xd800 + ((point - 0x10000) >> 10)
      out[count + 2] = 0xdc00 + ((point - 0x10000) & 0x3ff)
      count = count + 2
    end
  end

  return out, count
end

-- The value of `count` hex digits at `at`, or -1.
local function hexval(src, at, count)
  local val = 0
  for step = 0, count - 1 do
    local unit = src[at + step]
    local digit = -1
    if nil == unit then
      return -1
    elseif 0x30 <= unit and unit <= 0x39 then
      digit = unit - 0x30
    elseif 0x41 <= unit and unit <= 0x46 then
      digit = unit - 0x37
    elseif 0x61 <= unit and unit <= 0x66 then
      digit = unit - 0x57
    end
    if digit < 0 then
      return -1
    end
    val = val * 16 + digit
  end
  return val
end

local REFUSAL = {}

-- `at` counts from 1 here, and from 0 in the sentence.
local function refuse(what, at)
  error(setmetatable({ what = what, at = at - 1 }, REFUSAL), 0)
end

-- Counts multiply through nesting, and the product has a ceiling of its own.
local function weigh(node, room)
  local kind = node.kind

  if 'repeat' == kind then
    local most = OPEN == node.max and node.min or node.max
    if most > room then
      refuse('counts that multiply past ' .. MAXCOUNT, 1)
    end
    weigh(node.inner, 0 < most and room // most or room)
  elseif 'group' == kind then
    weigh(node.inner, room)
  elseif 'seq' == kind then
    for _, kid in ipairs(node.nodes) do
      weigh(kid, room)
    end
  elseif 'alt' == kind then
    for _, kid in ipairs(node.branches) do
      weigh(kid, room)
    end
  end
end

-- The tree of a source given as units, or a refusal raised.
local function read(src, size)
  local pos = 1
  local depth = 0
  local parsealt

  local function is(ch, offset)
    return src[pos + (offset or 0)] == ch:byte()
  end

  -- The character at `at` as a sentence names it: both halves of one past the BMP.
  local function named(at)
    local unit = src[at]
    if ishigh(unit) then
      return utf8.char(0x10000 + ((unit - 0xd800) << 10) + (src[at + 1] - 0xdc00))
    end
    return utf8.char(unit)
  end

  -- One escaped character: its unit, or -1 when the escape names a set or an assertion.
  local function escapedchar(inclass)
    local at = pos - 1
    if pos > size then
      refuse('a backslash at the end', at)
    end

    local unit = src[pos]
    if nil ~= CONTROL[unit] then
      pos = pos + 1
      return CONTROL[unit]
    end
    if is('x') then
      local val = hexval(src, pos + 1, 2)
      if val < 0 then
        refuse('\\x without two hex digits', at)
      end
      pos = pos + 3
      return val
    end
    if is('u') then
      local val = hexval(src, pos + 1, 4)
      if val < 0 then
        refuse('\\u without four hex digits', at)
      end
      if 0xd800 <= val and val <= 0xdfff then
        refuse('half of a character past the BMP', at)
      end
      pos = pos + 5
      return val
    end
    if SYNTAX[unit] or (inclass and is('-')) then
      pos = pos + 1
      return unit
    end
    if SETNAMES[unit] then
      return -1
    end
    if not inclass and (is('b') or is('B')) then
      return -1
    end
    if inclass and is('b') then
      pos = pos + 1
      return 0x08
    end
    refuse('the escape \\' .. named(pos), at)
  end

  -- The ranges a set escape names; `name` is the unit of its letter.
  local function setranges(name)
    local lower = name | 0x20
    if name == lower then
      return SETS[lower]
    end
    return complement(SETS[lower])
  end

  local function parseclass()
    local open = pos
    pos = pos + 1
    local negated = false
    if is('^') then
      negated = true
      pos = pos + 1
    end
    local ranges = {}
    if is(']') then
      refuse('a class with no member, or with ] as its first', open)
    end

    -- One member: a unit, or nothing and the ranges of a set.
    local function member()
      local at = pos
      local unit = src[pos]
      if nil == unit then
        refuse('a class that does not end', open)
      end
      if is('[') then
        refuse('a [ in a class (write \\[)', at)
      end
      if ishigh(unit) then
        refuse('a character past the BMP in a class', at)
      end
      if is('\\') then
        pos = pos + 1
        local escaped = escapedchar(true)
        if 0 <= escaped then
          return escaped
        end
        pos = pos + 1
        return nil, setranges(src[pos - 1])
      end
      pos = pos + 1
      return unit
    end

    local first = true
    while not is(']') do
      if pos > size then
        refuse('a class that does not end', open)
      end
      if is('-') then
        -- A hyphen stands for itself only as the first member or the last.
        if not first and not is(']', 1) then
          refuse('a hyphen in a class that is neither first, last nor between two characters', pos)
        end
        pos = pos + 1
        ranges[#ranges + 1] = 0x2d
        ranges[#ranges + 1] = 0x2d
        first = false
      else
        first = false
        local at = pos
        local from, set = member()
        if is('-') and not is(']', 1) then
          if nil == from then
            refuse('a range from a class escape', at)
          end
          pos = pos + 1
          if pos > size then
            refuse('a class that does not end', open)
          end
          if is('-') then
            refuse('a range to an unescaped hyphen', pos)
          end
          local toat = pos
          local to = member()
          if nil == to then
            refuse('a range to a class escape', toat)
          end
          if to < from then
            refuse('a range out of order', at)
          end
          ranges[#ranges + 1] = from
          ranges[#ranges + 1] = to
          -- The next character starts a new member, so a hyphen there would be a third end.
          if is('-') and not is(']', 1) then
            refuse('a hyphen after a range', pos)
          end
        elseif nil ~= from then
          ranges[#ranges + 1] = from
          ranges[#ranges + 1] = from
        else
          for index = 1, #set do
            ranges[#ranges + 1] = set[index]
          end
        end
      end
    end
    pos = pos + 1
    return { kind = 'class', ranges = ranges, negated = negated }
  end

  -- pos is at '{'. A count is {m}, {m,} or {m,n}, digits only.
  local function parsecount()
    local at = pos
    local scan = pos + 1

    -- No more than four digits are read, so the value fits any number.
    local function number()
      local start = scan
      local val = 0
      while nil ~= src[scan] and 0x30 <= src[scan] and src[scan] <= 0x39 do
        if 4 <= scan - start then
          refuse('a count past ' .. MAXCOUNT, at)
        end
        val = val * 10 + (src[scan] - 0x30)
        scan = scan + 1
      end
      if start == scan then
        return -1
      end
      return val
    end

    local min = number()
    if min < 0 then
      refuse('a { that opens no count (write \\{)', at)
    end
    local max = min
    if 0x2c == src[scan] then
      scan = scan + 1
      if 0x7d == src[scan] then
        max = OPEN
      else
        max = number()
        if max < 0 then
          refuse('a { that opens no count (write \\{)', at)
        end
      end
    end
    if 0x7d ~= src[scan] then
      refuse('a { that opens no count (write \\{)', at)
    end
    if max < min then
      refuse('a count out of order', at)
    end
    if min > MAXCOUNT or (OPEN ~= max and max > MAXCOUNT) then
      refuse('a count past ' .. MAXCOUNT, at)
    end
    pos = scan + 1
    return min, max
  end

  local function parseatom()
    local at = pos
    if is('(') then
      pos = pos + 1
      if is('?') then
        if not is(':', 1) then
          refuse('a group that opens with (? and is not (?:', at)
        end
        pos = pos + 2
      end
      depth = depth + 1
      if depth > MAXDEPTH then
        refuse('groups nested past ' .. MAXDEPTH, at)
      end
      local inner = parsealt()
      depth = depth - 1
      if not is(')') then
        refuse('a group that does not close', at)
      end
      pos = pos + 1
      return { kind = 'group', inner = inner }
    end
    if is('[') then
      return parseclass()
    end
    if is('.') then
      pos = pos + 1
      return { kind = 'class', ranges = LINEEND, negated = true }
    end
    if is('^') then
      pos = pos + 1
      return { kind = 'start' }
    end
    if is('$') then
      pos = pos + 1
      return { kind = 'end' }
    end
    if is('\\') then
      pos = pos + 1
      local unit = escapedchar(false)
      if 0 <= unit then
        return { kind = 'char', unit = unit }
      end
      local name = src[pos]
      pos = pos + 1
      if unitof('b') == name or unitof('B') == name then
        return { kind = 'boundary', negated = unitof('B') == name }
      end
      return { kind = 'class', ranges = SETS[name | 0x20], negated = name ~= (name | 0x20) }
    end
    if is('*') or is('+') or is('?') then
      refuse('a quantifier with nothing to repeat', at)
    end
    if is('{') then
      refuse('a { with nothing to repeat (write \\{)', at)
    end
    if is('}') or is(']') then
      refuse('a ' .. named(at) .. ' that closes nothing (write it with a backslash)', at)
    end
    pos = pos + 1
    if ishigh(src[at]) then
      -- Its two units, in order. A quantifier here would repeat the second alone.
      pos = pos + 1
      if is('*') or is('+') or is('?') or is('{') then
        refuse('a quantifier on a character past the BMP (group it)', pos)
      end
      return { kind = 'seq', nodes = {
        { kind = 'char', unit = src[at] }, { kind = 'char', unit = src[at + 1] },
      } }
    end
    return { kind = 'char', unit = src[at] }
  end

  local function parseterm()
    local atom = parseatom()
    local at = pos
    local min, max
    if is('*') then
      pos = pos + 1
      min, max = 0, OPEN
    elseif is('+') then
      pos = pos + 1
      min, max = 1, OPEN
    elseif is('?') then
      pos = pos + 1
      min, max = 0, 1
    elseif is('{') then
      min, max = parsecount()
    end
    if nil == min then
      return atom
    end
    if 'start' == atom.kind or 'end' == atom.kind or 'boundary' == atom.kind then
      refuse('a quantifier on an assertion', at)
    end
    if is('?') then
      refuse('a lazy quantifier (the greedy one matches the same texts)', pos)
    end
    if is('*') or is('+') or is('{') then
      refuse('a quantifier on a quantifier', pos)
    end
    return { kind = 'repeat', inner = atom, min = min, max = max }
  end

  local function parseseq()
    local nodes = {}
    while pos <= size and not is('|') and not is(')') do
      nodes[#nodes + 1] = parseterm()
    end
    return { kind = 'seq', nodes = nodes }
  end

  parsealt = function()
    local branches = { parseseq() }
    while is('|') do
      pos = pos + 1
      branches[#branches + 1] = parseseq()
    end
    if 1 == #branches then
      return branches[1]
    end
    return { kind = 'alt', branches = branches }
  end

  if 0 == size then
    refuse('an empty pattern', 1)
  end
  local root = parsealt()
  if pos <= size then
    refuse('a ) that closes nothing', pos)
  end
  weigh(root, MAXCOUNT)

  return root
end

-- The tree of a source, or nothing and the sentence that says why not.
local function parse(source)
  local ok, got = pcall(read, M.units(source))
  if ok then
    return got
  end
  if REFUSAL ~= getmetatable(got) then
    error(got, 0)
  end
  return nil, 'pattern outside the subset: ' .. got.what .. ' at ' .. got.at
    .. ': /' .. source .. '/'
end

-- The tree as a flat list of steps. A count is written out turn by turn.
local function steps(root)
  local prog = {}

  local function emit(step)
    prog[#prog + 1] = step
    return #prog
  end

  local function build(node)
    local kind = node.kind

    if 'char' == kind then
      emit({ op = 'char', unit = node.unit })
    elseif 'class' == kind then
      emit({ op = 'class', ranges = node.ranges, negated = node.negated })
    elseif 'start' == kind or 'end' == kind then
      emit({ op = kind })
    elseif 'boundary' == kind then
      emit({ op = 'boundary', negated = node.negated })
    elseif 'group' == kind then
      build(node.inner)
    elseif 'seq' == kind then
      for _, kid in ipairs(node.nodes) do
        build(kid)
      end
    elseif 'alt' == kind then
      local jumps = {}
      for index, branch in ipairs(node.branches) do
        if index == #node.branches then
          build(branch)
        else
          local split = emit({ op = 'split', x = #prog + 2 })
          build(branch)
          jumps[#jumps + 1] = emit({ op = 'jump' })
          prog[split].y = #prog + 1
        end
      end
      for _, jump in ipairs(jumps) do
        prog[jump].x = #prog + 1
      end
    elseif 'repeat' == kind then
      for _ = 1, node.min do
        build(node.inner)
      end
      if OPEN == node.max then
        local split = emit({ op = 'split', x = #prog + 2 })
        build(node.inner)
        emit({ op = 'jump', x = split })
        prog[split].y = #prog + 1
        return
      end
      local splits = {}
      for _ = node.min + 1, node.max do
        splits[#splits + 1] = emit({ op = 'split', x = #prog + 2 })
        build(node.inner)
      end
      for _, split in ipairs(splits) do
        prog[split].y = #prog + 1
      end
    end
  end

  build(root)
  emit({ op = 'match' })
  return prog
end

--- Nothing when the source is in the subset, otherwise one sentence that says why not.
function M.check(source)
  local _, sentence = parse(source)
  return sentence
end

--- The steps of a source, or nothing and the gate's sentence.
function M.compile(source)
  local root, sentence = parse(source)
  if nil == root then
    return nil, sentence
  end
  return steps(root)
end

--- Is the compiled pattern found anywhere in the text?
-- The text is read once, left to right, holding the set of steps that are live.
function M.run(prog, text)
  local subject, size = M.units(text)
  local mark = {}
  for pc = 1, #prog do
    mark[pc] = 0
  end
  local live, next = {}, {}
  local stack = {}
  local found = false

  -- Add a step at a position, following the steps that take no character.
  local function add(list, count, first, pos)
    local top = 1
    stack[1] = first

    while 0 < top do
      local pc = stack[top]
      top = top - 1

      if mark[pc] ~= pos then
        mark[pc] = pos
        local step = prog[pc]
        local op = step.op

        if 'jump' == op then
          top = top + 1
          stack[top] = step.x
        elseif 'split' == op then
          stack[top + 1] = step.y
          stack[top + 2] = step.x
          top = top + 2
        elseif 'start' == op then
          if 1 == pos then
            top = top + 1
            stack[top] = pc + 1
          end
        elseif 'end' == op then
          if size + 1 == pos then
            top = top + 1
            stack[top] = pc + 1
          end
        elseif 'boundary' == op then
          if (isword(subject[pos - 1]) ~= isword(subject[pos])) ~= step.negated then
            top = top + 1
            stack[top] = pc + 1
          end
        elseif 'match' == op then
          found = true
        else
          count = count + 1
          list[count] = pc
        end
      end
    end

    return count
  end

  local nlive = 0
  for pos = 1, size + 1 do
    -- A new thread at every position: the pattern may be found anywhere.
    nlive = add(live, nlive, 1, pos)
    if found then
      return true
    end
    if pos > size then
      break
    end

    local unit = subject[pos]
    local nnext = 0
    -- The steps added for pos + 1 are marked with pos + 1, so one mark serves both lists.
    for index = 1, nlive do
      local pc = live[index]
      local step = prog[pc]
      local takes
      if 'char' == step.op then
        takes = unit == step.unit
      else
        takes = inranges(step.ranges, unit) ~= step.negated
      end
      if takes then
        nnext = add(next, nnext, pc + 1, pos + 1)
      end
    end
    if found then
      return true
    end
    live, next = next, live
    nlive = nnext
  end

  return false
end

--- Is the pattern found anywhere in the text? No for a source outside the subset.
function M.find(pattern, text)
  local prog = M.compile(pattern)
  if nil == prog then
    return false
  end
  return M.run(prog, text)
end

return M
