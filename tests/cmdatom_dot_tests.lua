-- '.' on nvim 0.13, where the change keys come from CmdAtom instead of the
-- companion's key log. Driven like production: a child nvim over
-- nvim_input (CmdAtom fires for it; not for a script's feedkeys), typing
-- as vsneo.apply_spans. Skips on an nvim without CmdAtom.

local companion = vim.fn.fnamemodify('VSNeo_Extension/Lua/vsneo.lua', ':p')
local chan = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '-u', 'NONE', '-i', 'NONE' },
  { rpc = true })
assert(chan > 0, 'could not start child nvim')

local function req(method, ...) return vim.rpcrequest(chan, method, ...) end
local function lua(code, ...) return req('nvim_exec_lua', code, { ... }) end

if lua("return vim.fn.exists('##CmdAtom')") ~= 1 then
  vim.fn.jobstop(chan)
  print('cmdatom_dot_tests: skipped (no CmdAtom in this nvim)')
  return
end

lua([[
  vim.rpcnotify = function() end
  assert(loadfile(...))(0)
]], companion)

local function fail(msg) vim.fn.jobstop(chan); error('FAILED: ' .. msg, 2) end
local function eq(actual, expected, msg)
  if actual ~= expected then
    fail(msg .. ' (expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual) .. ')')
  end
end

local function settle() lua('vim.wait(40)') end
local function keys(k) req('nvim_input', k); settle() end
local function all() return table.concat(req('nvim_buf_get_lines', 0, 0, -1, false), '|') end
local function scene(lines, row, col)
  req('nvim_input', '<Esc>')
  req('nvim_buf_set_lines', 0, 0, -1, false, lines)
  req('nvim_win_set_cursor', 0, { row or 1, col or 0 })
  settle()
end
-- Visual Studio's typing at nvim's cursor, the caret pushed behind each edit.
local function vs_type(text)
  local b = req('nvim_get_current_buf')
  for i = 1, #text do
    local cur = req('nvim_win_get_cursor', 0)
    lua('return vsneo.apply_spans(...)', b, { { cur[1] - 1, cur[2], cur[1] - 1, cur[2], { text:sub(i, i) } } })
    lua('vsneo.set_cursor(...)', cur[1], cur[2] + 1)
  end
end

-- the register prefix is split off: '.' does not re-yank into "a
scene({ 'foo bar', 'foo bar' })
keys('"acw'); vs_type('XY'); keys('<Esc>')
keys('j0.')
eq(all(), 'XY bar|XY bar', '"acw repeats without its register')

-- motions typed before the change are not part of it
scene({ 'a b c d', 'a b c d' })
keys('wwcw'); vs_type('Z'); keys('<Esc>')
keys('j0w.')
eq(all(), 'a b Z d|a Z c d', 'only cw repeats, not the ww before it')

-- counts merge (2c3w is 6cw in Vim) and repeat with the change
scene({ 'a b c d e f g h', 'a b c d e f g h' })
keys('2cw'); vs_type('X'); keys('<Esc>')
keys('j0.')
eq(all(), 'X c d e f g h|X c d e f g h', '2cw repeats with its count')

-- cgn arrives as an "operator" atom, not "insert"
scene({ 'foo x foo y foo' })
lua("vim.fn.setreg('/', 'foo')")
keys('cgn'); vs_type('BAR'); keys('<Esc>')
keys('.')
eq(all(), 'BAR x BAR y foo', 'cgn repeats on the next match')

-- shorthands resolve to their change: A
scene({ 'abc', 'abc' })
keys('A'); vs_type('!!'); keys('<Esc>')
keys('j.')
eq(all(), 'abc!!|abc!!', 'A repeats')

-- the atom is deferred: <Esc> and '.' in one burst must still repeat
scene({ 'foo bar', 'foo bar' })
keys('cw'); vs_type('Q')
req('nvim_input', '<Esc>j0.'); settle()
eq(all(), 'Q bar|Q bar', "'.' right behind <Esc> in one input burst")

-- A letter routed through nvim (typed behind a pending remote edit) is in
-- the atom's keys; '.' must not type it a second time on top of the text.
scene({ 'foo bar', 'foo bar' })
keys('cw'); keys('f'); vs_type('oo'); keys('<Esc>')
keys('j0.')
eq(all(), 'foo bar|foo bar', 'a routed letter is not replayed twice')

-- A session with no atom of its own (:normal) does not take the next one's.
scene({ 'one', 'foo bar', 'foo bar' })
keys(':normal Aend<CR>')
keys('j0cw'); vs_type('XY'); keys('<Esc>')
keys('j0.')
eq(all(), 'oneend|XY bar|XY bar', 'a :normal insert does not shift the pairing')

-- A macro is one composite atom; each session in it gets its own keys.
scene({ 'foo', 'foo' })
keys('qaciwZZ<Esc>A;<Esc>q')
keys('j0@a')
keys('k0.')
eq(all(), 'ZZ;;|ZZ;', "'.' after a macro repeats its last session (A;)")

-- i_CTRL-O splits the session as Vim's redo does (checked against native
-- nvim): typed after it, '.' is i plus that text; nothing typed after it,
-- '.' is still the change before it.
local function ctrl_o_case(after_text, expected, msg, cmd)
  scene({ 'foo bar', 'foo bar', 'foo bar' })
  keys('cw'); vs_type('XY'); keys('<C-o>' .. (cmd or 'zz'))
  if after_text ~= '' then vs_type(after_text) end
  keys('<Esc>'); keys('j0.')
  eq(all(), expected, msg)
end
ctrl_o_case('Z', 'XYZ bar|Zfoo bar|foo bar', "i_CTRL-O: '.' repeats what was typed after it, as i")
ctrl_o_case('', 'XY bar|XY bar|foo bar', "i_CTRL-O with nothing typed after: '.' repeats the change before it")
ctrl_o_case('Z', 'XY barZ|foo barZ|foo bar', "<C-o>A: '.' repeats A", 'A')
ctrl_o_case('Z', 'XY bar|Z|foo bar|Z|foo bar', "<C-o>o: '.' repeats o", 'o')

-- a refused session still takes its own atom: A with an insert too large
-- to capture, then cw in the same burst, both atoms deferred to its end -
-- '.' is cw, not A with cw's text
scene({ 'foo bar', 'foo bar' })
keys('A')
local b = req('nvim_get_current_buf')
lua('return vsneo.apply_spans(...)', b, { { 0, 7, 0, 7, vim.split(string.rep('x\n', 60), '\n', { plain = true }) } })
req('nvim_input', '<Esc>ggcwQ<Esc>'); settle()
keys('G0.')
eq(req('nvim_buf_get_lines', 0, -2, -1, false)[1], 'Q bar', 'a refused session keeps its atom from the next change')

-- '.' inside the macro that made the change: its atom comes only when the
-- macro ends, so the key log logged during it stands in
scene({ 'foo 1', 'foo 2', 'foo 3', 'foo 4' })
lua("vim.fn.setreg('/', 'foo')")
keys('qq'); keys('cgn'); vs_type('bar'); keys('<Esc>'); keys('n.'); keys('q')
eq(all(), 'bar 1|bar 2|foo 3|foo 4', 'recording: cgn then . changed two')
req('nvim_win_set_cursor', 0, { 2, 4 })
keys('@q')
-- the '.' waits up to 50 ms for an atom that comes only at the macro's end
vim.wait(1000, function() return all() == 'bar 1|bar 2|bar 3|bar 4' end, 20)
eq(all(), 'bar 1|bar 2|bar 3|bar 4', "@q: the '.' inside the macro repeats too")

vim.fn.jobstop(chan)
print('cmdatom_dot_tests: ALL OK')
