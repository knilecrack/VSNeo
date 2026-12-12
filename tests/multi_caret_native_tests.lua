-- Multi-caret inserts against plain nvim: the same keys and the same typed
-- text in two children, one bare, one with the companion and this file in
-- Visual Studio's role - the caret request carried out (padding, c's
-- deletion) and the text typed at every caret as vsneo.apply_spans. Both
-- buffers must end up equal.
--
-- Blockwise I / A / c run on every nvim; the commands entered with nvim's
-- own cursors (:h multicursor) only where it has them (0.13).

local companion = vim.fn.fnamemodify('VSNeo_Extension/Lua/vsneo.lua', ':p')

local function child()
  local chan = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '-n', '-u', 'NONE', '-i', 'NONE' }, { rpc = true })
  assert(chan > 0, 'could not start child nvim')
  local c = { chan = chan }
  function c.req(method, ...) return vim.rpcrequest(chan, method, ...) end
  function c.lua(code, ...) return c.req('nvim_exec_lua', code, { ... }) end
  function c.keys(k) c.req('nvim_input', k); c.lua('vim.wait(15)') end
  function c.lines() return c.req('nvim_buf_get_lines', 0, 0, -1, false) end
  function c.scene(lines, row, col, setup)
    c.keys('<Esc><Esc><C-l>')
    c.req('nvim_buf_set_lines', 0, 0, -1, false, lines)
    c.req('nvim_win_set_cursor', 0, { row, col })
    c.lua("vim.fn.setreg('/', 'bar'); _G.sent, _G.msgs = {}, {}")
    if setup then c.lua(setup) end
  end
  return c
end

local native, vsneo = child(), child()
vsneo.lua([[
  _G.sent, _G.msgs = {}, {}
  vim.rpcnotify = function(_, method, ...) table.insert(_G.sent, { method, ... }) end
  local echo = vim.api.nvim_echo
  vim.api.nvim_echo = function(chunks, ...) table.insert(_G.msgs, chunks[1][1]); return echo(chunks, ...) end
  assert(loadfile(...))(0)
  vim.o.clipboard = ''   -- c's register must not reach the real clipboard
]], companion)
vsneo.req('nvim_buf_set_name', 0, vim.fn.getcwd() .. '/multi_caret_native.txt')

local function stop() vim.fn.jobstop(native.chan); vim.fn.jobstop(vsneo.chan) end
local function fail(msg) stop(); error('FAILED: ' .. msg, 2) end
local function show(lines) return table.concat(lines, '|') end

-- Visual Studio: the request's edits, then the text at every caret, one
-- batch of spans per character; with no request, at nvim's cursor.
local function vs_type(text)
  local request = vsneo.lua([[
    for i = #_G.sent, 1, -1 do if _G.sent[i][1] == 'vsneo_multi_carets' then return _G.sent[i] end end]])
  local carets, primary = {}, 1
  if request ~= nil and request ~= vim.NIL then
    primary = request[2] + 1
    for i = 1, #request[3], 4 do
      local f = request[3]
      carets[#carets + 1] = { row = f[i], from = f[i + 1], to = f[i + 2], pad = f[i + 3] }
    end
  else
    local cur = vsneo.req('nvim_win_get_cursor', 0)
    carets[1] = { row = cur[1] - 1, from = cur[2], to = cur[2], pad = 0 }
  end
  local function edit(make)
    local spans = {}
    for i = #carets, 1, -1 do spans[#spans + 1] = make(carets[i]) end
    if #spans > 0 then vsneo.lua('vsneo.apply_spans(0, ...)', spans) end
    -- Where the carets stand after it: each moves by what its line got before it.
    local row, shift = nil, 0
    for _, c in ipairs(carets) do
      if c.row ~= row then row, shift = c.row, 0 end
      shift = shift + c.delta
      c.from = c.from + shift
      c.to = c.from
    end
  end
  edit(function(c)
    local pad = c.pad > 0 and (' '):rep(c.pad) or ''
    local to = c.pad < 0 and c.to or c.from
    c.delta = #pad - (to - c.from)
    local span = { c.row, c.from, c.row, to, { pad } }
    if c.pad < 0 then c.from = to end
    return span
  end)
  for i = 1, #text do
    edit(function(c)
      c.delta = 1
      return { c.row, c.from, c.row, c.from, { text:sub(i, i) } }
    end)
  end
  vsneo.lua('vsneo.set_cursor(...)', carets[primary].row + 1, carets[primary].from)
  vsneo.lua('vim.wait(5)')
end

local function same(name, lines, at, before, keys, setup)
  for _, c in ipairs({ native, vsneo }) do
    c.scene(lines, at[1], at[2], setup)
    for _, k in ipairs(before) do c.keys(k) end
    c.keys(keys)
  end
  native.keys('XY'); native.keys('<Esc>')
  vs_type('XY'); vsneo.keys('<Esc>')
  local want, got = show(native.lines()), show(vsneo.lines())
  if want ~= got then fail(name .. '\n  nvim:  ' .. want .. '\n  VSNeo: ' .. got) end
end

-- Blockwise visual, the block's edges inside and at the ends of tabs
for _, key in ipairs({ 'I', 'A', 'c' }) do
  for _, block in ipairs({ 'jj', 'jjl', 'jjll', 'jj$' }) do
    for _, col in ipairs({ 0, 2, 4 }) do
      same(('block %s%s from column %d across tabs'):format(block, key, col),
        { '    xyz tail', '\tyyy\tz', '    xyz tail' }, { 1, col }, { '<C-v>', block }, key)
    end
  end
end
same('block c with both edges in one tab', { 'abcdefghij', '\tx' }, { 1, 2 }, { '<C-v>', 'jlll' }, 'c')
same('block c across a narrow tab', { 'abcdefghij', 'ab\tx' }, { 1, 1 }, { '<C-v>', 'jl' }, 'c', 'vim.bo.tabstop = 4')
for _, c in ipairs({ native, vsneo }) do c.lua('vim.bo.tabstop = 8') end

-- One u for the split and the insert: the extension counts an edit into the
-- insert that follows only when no mode change comes between them.
vsneo.scene({ '    xyz', '\tyyy', '    xyz' }, 1, 2)
vsneo.lua([[
  vim.api.nvim_buf_attach(0, false, { on_lines = function()
    if _G.order_done then return true end
    table.insert(_G.sent, { 'edit' })
  end })]])
vsneo.keys('<C-v>'); vsneo.keys('jj'); vsneo.lua('_G.sent = {}'); vsneo.keys('c')
local order = vsneo.lua([[
  _G.order_done = true
  local out = {}
  for _, s in ipairs(_G.sent) do
    local what = s[1] == 'vsneo_state' and s[2] or s[1] == 'edit' and 'edit' or s[1] == 'vsneo_multi_carets' and 'carets'
    if what and what ~= out[#out] then out[#out + 1] = what end
  end
  return table.concat(out, ' ')]])
if order ~= 'n edit carets i' then fail('tab split out of order for undo: ' .. order) end
vsneo.keys('<Esc>')

local function msgs() return table.concat(vsneo.lua('return _G.msgs'), '|') end
local function cursors()
  return table.concat(vsneo.lua([[return vim.tbl_map(function(m) return m[2] .. ':' .. m[3] end,
    vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_get_namespaces()['nvim.multicursor'], 0, -1, {}))]]), ',')
end

if not native.lua("return vim.api.nvim_get_namespaces()['nvim.multicursor'] ~= nil") then
  stop()
  print('multi_caret_native_tests: ok (nvim cursors skipped, no :h multicursor)')
  return
end

-- Every way into insert, with nvim's cursors on three lines
local three = { '  foo bar x', 'mid', 'foo bar x', 'mid', 'foo bar x', 'end' }
local Q = { 'Q2jQ2j' }
for _, key in ipairs({ 'i', 'a', 'I', 'A', 's', 'cw', 'cb', 'ciw', 'ct ', 'cgn', 'C', 'cl', 'vec',
  'o', 'O', 'cc', 'S', '"zcc', 'Vc' }) do
  for _, col in ipairs({ 0, 4 }) do
    for _, ai in ipairs({ 'true', 'false' }) do
      same(('%s at column %d, autoindent %s'):format(key, col, ai), three, { 1, col }, Q, key,
        'vim.bo.autoindent = ' .. ai)
    end
  end
end
same('cj', { 'a', 'b', 'c', 'd', 'e', 'f', 'g' }, { 1, 0 }, Q, 'cj')
same('o under a comment, its leader kept', { '// a', '// b', 'end' }, { 1, 0 }, { 'Qj' }, 'o',
  "vim.bo.comments = '://'; vim.bo.formatoptions = 'o'")
same('o on a blank line', { '', 'x', '', 'x', '', 'x' }, { 1, 0 }, Q, 'o')
same('i on a blank line', { '', 'x', '', 'x', '', 'x' }, { 1, 0 }, Q, 'i')
-- the key typed for the held-back command must not wrap a long line
same('o with textwidth', { '// aaaa bbbb', '// aaaa bbbb', 'end' }, { 1, 0 }, { 'Qj' }, 'o',
  "vim.bo.comments = '://'; vim.bo.formatoptions = 'ot'; vim.bo.textwidth = 5")
if vsneo.lua('return vim.bo.textwidth') ~= 5 then fail('textwidth not put back') end
for _, c in ipairs({ native, vsneo }) do c.lua("vim.bo.textwidth = 0; vim.bo.formatoptions = 'tcqj'") end

-- more cursors than a batch used to hold (64): they come back one per line
local many = {}
for i = 1, 70 do many[i] = 'foo bar' end
same('cw at 70 cursors', many, { 1, 0 }, { ('Qj'):rep(69) }, 'cw')
if #vim.split(cursors(), ',') ~= 69 then fail('70 cursors: ' .. #vim.split(cursors(), ',') .. ' came back') end

-- linewise changes that leave several cursors on one line
local para = { '  l1 a', '  l2 b', '  l3 c', '  l4 d', '', '  l6 e', '  l7 f' }
for _, case in ipairs({ { 'Qj', 'cj' }, { 'Qj', 'Vjc' }, { 'QjQj', 'ck' }, { 'Qj', 'c}' }, { 'Q2jQ2j', 'cip' },
  { 'Qj', 'cip' }, { 'QjQj', 'cip' }, { 'Qj', 'cG' }, { 'QjQj', 'cj' }, { 'QG', 'cgg' } }) do
  same(case[1] .. ' ' .. case[2], para, { 1, 2 }, { case[1] }, case[2], 'vim.bo.autoindent = true')
end
-- left again with nothing typed: no indent stays behind
for _, key in ipairs({ 'cc', 'S', 'o', 'O', 'cj' }) do
  for _, child_ in ipairs({ native, vsneo }) do
    child_.scene({ '  a b', '  a b', '  c d', 'end' }, 1, 2, 'vim.bo.autoindent = true')
    child_.keys('Qj'); child_.keys(key); child_.keys('<Esc>')
  end
  if show(native.lines()) ~= show(vsneo.lines()) then
    fail(key .. '<Esc>: nvim ' .. show(native.lines()) .. ', VSNeo ' .. show(vsneo.lines()))
  end
end

-- A burst that leaves insert at once, or types on: the nudge's character never stays.
for _, burst in ipairs({ 'o<Esc>', 'cc<Esc>', 'cip<Esc>', 'cj<Esc>', 'o<Esc>o<Esc>', 'cc<Esc>j' }) do
  vsneo.scene(para, 1, 2, 'vim.bo.autoindent = true')
  vsneo.keys('Qj'); vsneo.keys(burst); vsneo.keys('<Esc>')
  if show(vsneo.lines()):find('X') then fail(burst .. ' left the nudge behind: ' .. show(vsneo.lines())) end
end

-- two inserts in one burst: the second nudge must not take the first one's
-- zeroed 'textwidth' for the user's
vsneo.scene({ 'one', 'two', 'end' }, 1, 0, 'vim.bo.textwidth = 72')
vsneo.keys('Qj'); vsneo.keys('oab<Esc>o'); vsneo.keys('<Esc>')
if vsneo.lua('return vim.bo.textwidth') ~= 72 then fail('textwidth lost in a burst') end
vsneo.lua('vim.bo.textwidth = 0')

-- back from a counted i_CTRL-O motion: the count is the motion's, the carets stay
vsneo.scene({ 'foo bar', 'foo bar', 'foo bar' }, 1, 0)
vsneo.keys('QjQj'); vsneo.keys('i'); vs_type('X')
vsneo.lua('_G.sent, _G.msgs = {}, {}')
vsneo.keys('<C-o>2l'); vs_type('Y'); vsneo.keys('<Esc>')
if show(vsneo.lines()) ~= 'XfoY bar|XfoY bar|XfoY bar' and msgs() ~= '' then
  fail('<C-o>2l: ' .. show(vsneo.lines()) .. ' ' .. msgs())
end
if #vsneo.lines()[1] ~= 9 or #vsneo.lines()[2] ~= 9 or #vsneo.lines()[3] ~= 9 then
  fail('<C-o>2l: not typed at every caret: ' .. show(vsneo.lines()))
end

-- a block at every cursor
same('two blocks on one line, the later one splitting a tab before the first',
  { 'abcdefghijklmnop', '\tABCDEFGHIJ' }, { 1, 2 }, { 'Q8l', '<C-v>', 'jl' }, 'I')
same('the same with c', { 'abcdefghijklmnop', '\tABCDEFGHIJ' }, { 1, 2 }, { 'Q8l', '<C-v>', 'jl' }, 'c')
for _, key in ipairs({ 'I', 'A', 'c' }) do
  same('block ' .. key .. ' at every cursor', three, { 1, 4 }, { 'Q2jQ2j', '<C-v>', 'l' }, key)
  same('two-line block ' .. key .. ' at every cursor', three, { 1, 1 }, { 'Q2jQ2j', '<C-v>', 'jl' }, key)
end

-- A count reaches the other cursors only at <Esc>: the insert stays at the
-- main one, with a word about it, and the cursors come back.
for _, key in ipairs({ '3s', '2cw', 'c2l', '2cc', '3A', '2o' }) do
  vsneo.scene({ 'foo bar x', 'foo bar x', 'foo bar x', 'end' }, 1, 4)
  vsneo.keys('QjQj'); vsneo.keys(key)
  vs_type('XY')
  vsneo.keys('<Esc>')
  local lines = vsneo.lines()
  if lines[1] ~= 'foo bar x' or lines[2] ~= 'foo bar x' then fail(key .. ' touched the other lines: ' .. show(lines)) end
  if not msgs():find('a count edits at the main cursor only', 1, true) then fail(key .. ' said nothing') end
  if #vim.split(cursors(), ',') ~= 2 then fail(key .. ': the cursors did not come back: ' .. cursors()) end
end

-- '.' after an insert with cursors is refused: it used to delete the next
-- target and insert nothing.
for _, key in ipairs({ 'i', 'A', 'cw', 'o', 'cc' }) do
  vsneo.scene({ 'foo bar', 'foo bar', 'one two', 'one two' }, 1, 0)
  vsneo.keys('Qj'); vsneo.keys(key); vs_type('XY'); vsneo.keys('<Esc><C-l>')
  local before = show(vsneo.lines())
  vsneo.req('nvim_win_set_cursor', 0, { #vsneo.lines(), 0 })
  vsneo.lua('_G.msgs = {}')
  vsneo.keys('.')
  if show(vsneo.lines()) ~= before then fail('. after ' .. key .. ' changed the text: ' .. show(vsneo.lines())) end
  if not msgs():find('a multi-caret insert', 1, true) then fail('. after ' .. key .. ' said nothing: ' .. msgs()) end
end

-- A macro recorded over one keeps the text, and none of the companion's keys.
for key, want in pairs({
  cw = 'cw\18\15="XY"\r\27',
  o = 'o\18\15="XY"\r\27',
}) do
  vsneo.scene({ 'foo bar', 'foo bar', 'one two' }, 1, 0)
  vsneo.keys('Qj'); vsneo.keys('qa'); vsneo.keys(key); vs_type('XY'); vsneo.keys('<Esc>'); vsneo.keys('q')
  local reg = vsneo.lua("return vim.fn.getreg('a')")
  if reg ~= want then fail('macro with ' .. key .. ': ' .. vim.inspect(reg)) end
end

stop()
print('multi_caret_native_tests: ok')
