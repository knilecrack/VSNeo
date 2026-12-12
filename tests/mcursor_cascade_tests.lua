-- nvim's own multiple cursors with the companion loaded, driven like
-- production: a child nvim over RPC, Visual Studio typing as
-- vsneo.apply_spans. Needs an nvim with :h multicursor (0.13 nightly);
-- on an older one the suite skips.
--
-- What the bridge relies on: a change command's cascade (cw) has run by
-- the time the scheduled *:i check reads the cursors; with nvim's cursors
-- set aside, Visual Studio's typing at every caret is not mirrored a second
-- time; <Esc> brings them back.

local companion = vim.fn.fnamemodify('VSNeo_Extension/Lua/vsneo.lua', ':p')
local chan = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '-u', 'NONE', '-i', 'NONE' },
  { rpc = true })
assert(chan > 0, 'could not start child nvim')

local function req(method, ...) return vim.rpcrequest(chan, method, ...) end
local function lua(code, ...) return req('nvim_exec_lua', code, { ... }) end

if not lua("return vim.api.nvim_get_namespaces()['nvim.multicursor'] ~= nil") then
  vim.fn.jobstop(chan)
  print('mcursor_cascade_tests: skipped (no :h multicursor in this nvim)')
  return
end

lua([[
  _G.sent = {}
  vim.rpcnotify = function(_, method, ...) table.insert(_G.sent, { method, ... }) end
  assert(loadfile(...))(0)
  _G.ns = vim.api.nvim_get_namespaces()['nvim.multicursor']
]], companion)

local function fail(msg) vim.fn.jobstop(chan); error('FAILED: ' .. msg, 2) end
local function eq(actual, expected, msg)
  if actual ~= expected then
    fail(msg .. ' (expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual) .. ')')
  end
end

local function settle() lua('vim.wait(60)') end
local function keys(k) req('nvim_input', k); settle() end
local function all() return table.concat(req('nvim_buf_get_lines', 0, 0, -1, false), '|') end
local function cursors()
  return table.concat(lua([[return vim.tbl_map(function(m) return m[2] .. ':' .. m[3] end,
    vim.api.nvim_buf_get_extmarks(0, _G.ns, 0, -1, {}))]]), ',')
end
local function last(method)
  return lua([[local m = ...
    for i = #_G.sent, 1, -1 do if _G.sent[i][1] == m then return _G.sent[i] end end]], method)
end
local function scene(lines)
  keys('<Esc><C-l>')
  req('nvim_buf_set_lines', 0, 0, -1, false, lines)
  req('nvim_win_set_cursor', 0, { 1, 0 })
  lua('_G.sent = {}')
  settle()
end
-- Visual Studio's typing at every caret: one multi-span write per character.
local function vs_type(text, carets)
  local b = req('nvim_get_current_buf')
  for i = 1, #text do
    local spans = {}
    for k = #carets, 1, -1 do   -- bottom up, as one edit's spans
      local c = carets[k]
      spans[#spans + 1] = { c[1], c[2] + i - 1, c[1], c[2] + i - 1, { text:sub(i, i) } }
    end
    lua('return vsneo.apply_spans(...)', b, spans)
  end
end

req('nvim_buf_set_name', 0, vim.fn.getcwd() .. '/mcursor_cascade.txt')

-- normal mode cascades natively; the cursors are pushed for drawing
scene({ 'foo bar', 'foo bar', 'foo bar' })
keys('QjQj')
local n = last('vsneo_mcursors')
eq(n and table.concat(n[3], ','), '0,0,1,0', 'cursors pushed as row, byte col')
keys('dw')
eq(all(), 'bar|bar|bar', 'dw cascades at every cursor')

-- cw: the cascade's deletions are in before the carets are requested
scene({ 'foo bar', 'foo bar', 'foo bar' })
keys('QjQj')
keys('cw')
eq(all(), ' bar| bar| bar', 'cw deleted at every cursor')
n = last('vsneo_multi_carets')
eq(n and (n[2] .. ':' .. table.concat(n[3], ',')), '2:0,0,0,0,1,0,0,0,2,0,0,0',
  'a caret per cursor, primary last, at the post-deletion positions')
eq(cursors(), '', "nvim's cursors set aside for the session")

-- Visual Studio's typing lands at all three; nvim must not mirror it again
vs_type('XY', { { 0, 0 }, { 1, 0 }, { 2, 0 } })
lua('vsneo.set_cursor(...)', 3, 2)   -- the primary caret's push, behind the typing
eq(all(), 'XY bar|XY bar|XY bar', 'typed once per caret, not mirrored')
keys('<Esc>')
eq(cursors(), '0:1,1:1', "<Esc> puts nvim's cursors back on the last typed character")
eq(all(), 'XY bar|XY bar|XY bar', 'nothing replayed at <Esc>')

-- the restored cursors still cascade
keys('x')
eq(all(), 'X bar|X bar|X bar', 'restored cursors cascade x')

-- a session of the companion's own (vsneo.multi_caret) leaves nvim's cursors alone
scene({ 'foo', 'foo' })
lua("vim.fn.setreg('/', 'foo')")
keys('Q')
lua('vsneo.multi_caret()')
settle()
eq(last('vsneo_multi_carets')[2], 0, "multi_caret's own carets, not nvim's")
eq(cursors(), '', "nvim's cursors set aside for multi_caret's session too")
keys('<Esc>')
eq(cursors(), '0:0', 'and back at <Esc>')

-- a multibyte last character: the cursors come back on its first byte
scene({ 'x', 'x', 'x' })
keys('QjQj')
keys('i')
vs_type('caf\195\169', { { 0, 0 }, { 1, 0 }, { 2, 0 } })
lua('vsneo.set_cursor(...)', 3, 5)
keys('<Esc>')
eq(cursors(), '0:3,1:3', 'restored on the start of the multibyte character')

-- the session is refused by '.', and the next ordinary change is not
scene({ 'foo bar', 'foo bar', 'foo bar', 'one two', 'one two' })
keys('QjQj')
keys('cw'); vs_type('XY', { { 0, 0 }, { 1, 0 }, { 2, 0 } }); lua('vsneo.set_cursor(...)', 3, 2); keys('<Esc>')
keys('<C-l>')
req('nvim_win_set_cursor', 0, { 4, 0 })
keys('ciw'); lua([[local r, c = unpack(vim.api.nvim_win_get_cursor(0))
  vsneo.apply_spans(0, { { r - 1, c, r - 1, c, { 'uno' } } }); vsneo.set_cursor(r, c + 3)]]); keys('<Esc>')
req('nvim_win_set_cursor', 0, { 5, 0 })
keys('.')
eq(all(), 'XY bar|XY bar|XY bar|uno two|uno two', 'ciw after a cursor session repeats with its text')

-- zq{motion} leaves operator-pending without a ModeChanged back to normal;
-- the state push must not keep reporting 'no' after it.
scene({ 'foo x', 'foo y' })
lua("vim.fn.setreg('/', 'foo')")
keys('zqn')
local state = last('vsneo_state')
eq(state and state[2], 'n', 'mode reported as normal once zqn completes')
eq(cursors(), '0:0,1:0', 'zqn placed a cursor on each match')

vim.fn.jobstop(chan)
print('mcursor_cascade_tests: ok')
