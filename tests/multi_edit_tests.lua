-- Multi-edit: vsneo.multi_edit() arms the matches of @/ as extmarks; the
-- next insert-change (cgn/ciw + VS-typed text + Esc) is replayed at every
-- other stored match when it is captured. Same <F14> harness trick as
-- dot_repeat_tests: API text insertion stands in for typing in VS.

-- feedkeys from a script runs keys without the input loop, so no CmdAtom
-- fires here: these cases test the key log. dot_capture_tests drives a
-- child over nvim_input, as production does, and covers CmdAtom on 0.13.
vim.g.vsneo_cmdatom = false
local t = dofile('tests/helper.lua')
local h = t.setup({ lines = { 'placeholder' } })

local function tc(s) return vim.api.nvim_replace_termcodes(s, true, false, true) end

local typed = nil
local jump_far = false  -- simulate a caret push/click racing the capture
local rewrite = false   -- simulate the mirror rewriting the line mid-insert
vim.keymap.set('i', '<F14>', function()
  local cur = vim.api.nvim_win_get_cursor(0)
  local parts = vim.split(typed, '\n', { plain = true })
  vim.api.nvim_buf_set_text(0, cur[1] - 1, cur[2], cur[1] - 1, cur[2], parts)
  if rewrite then
    local whole = vim.api.nvim_buf_get_lines(0, cur[1] - 1, cur[1], false)
    vim.api.nvim_buf_set_lines(0, cur[1] - 1, cur[1], false, whole)
  end
  if jump_far then
    vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(0), 0 })
    return ''
  end
  local row = cur[1] + #parts - 1
  local col = (#parts == 1) and cur[2] + #parts[#parts] or #parts[#parts]
  vim.api.nvim_win_set_cursor(0, { row, col })
  return ''
end)

local function change(keys, text)
  typed = text
  vim.fn.feedkeys(tc(keys .. '<F14>'), 'x')
  vim.wait(50)  -- capture schedule and the armed replay both run here
end

local function scene(new_lines)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, new_lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.wait(20)
end
local function all() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '|') end

-- the headline case: arm, change the first match, Esc replays the rest
scene({ 'alpha target omega', 'beta  target gamma', 'delta target sigma' })
vim.cmd('silent /target')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
change('cgn', 'HIT')
t.eq(all(), 'alpha HIT omega|beta  HIT gamma|delta HIT sigma',
  'one cgn replays to every match')

-- a replacement that itself matches the pattern must terminate
scene({ 'target a', 'target b' })
vim.cmd('silent /target')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
change('cgn', 'targeted')
t.eq(all(), 'targeted a|targeted b', 'self-matching replacement cannot loop')

-- non-gn change keys replay at the stored positions too
scene({ 'foo = 1', 'x = foo', 'y = foo + foo' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'bar = 1|x = bar|y = bar + bar', 'ciw replays at every stored match')

-- a non-span change inserts outside the armed match. Its own line is already
-- edited and must be skipped rather than replayed at a collapsed extmark.
scene({ 'xx foo yy', 'aa foo bb' })
vim.cmd('silent /foo')
vsneo.multi_edit()
change('0c$', 'REPLACED')
t.eq(all(), 'xx REPLACED|REPLACED', 'c-dollar must not replay into the original edit')

-- A span-targeted insertion can still have a wider operator. Other matches
-- destroyed by that operator must not survive as stale replay positions.
scene({ 'xx foo yy', 'foo and foo' })
vim.cmd('silent /foo')
vsneo.multi_edit()
change('0c$', 'REPLACED')
t.eq(all(), 'xx REPLACED|REPLACED', 'c-dollar skips every match its own line destroyed')

-- The origin-line fallback must not suppress other matches on that line when
-- the insertion did belong to one armed span.
scene({ 'foo and foo', 'foo here' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'bar and bar|bar here', 'span-targeted edits still replay to same-line matches')

-- one-shot: the arming is consumed, a later change does not replay
scene({ 'foo = 1', 'x = foo', 'zap here' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'bar = 1|x = bar|zap here', 'armed replay happened once')
vim.api.nvim_win_set_cursor(0, { 3, 0 })
change('ciw', 'ZAP')
t.eq(all(), 'bar = 1|x = bar|ZAP here', 'no replay without a fresh arming')

-- a caret that jumps during insert (mouse click, racing caret push) used to
-- make the captured "typed text" a whole buffer span. The text is followed
-- through the buffer's changes now, not measured by the cursor: the jump
-- changes nothing
jump_far = true
scene({ 'foo 1', 'foo 2', 'foo 3', 'foo 4', 'foo 5', 'foo 6', 'foo 7', 'foo 8' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'bar 1|bar 2|bar 3|bar 4|bar 5|bar 6|bar 7|bar 8',
  'a caret jump mid-insert does not disturb the captured text')
jump_far = false

-- the line rewritten around the insert (a mirror resend) leaves no way to
-- tell what was typed: reject, never replay
rewrite = true
scene({ 'foo 1', 'foo 2', 'foo 3' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'bar 1|foo 2|foo 3', 'untrusted capture rejected: only the manual change stands')
rewrite = false

-- a match at buffer position (1,0) is armed too (the arming search must
-- accept the match under the cursor on its first pass)
scene({ 'foo a', 'foo b' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'bar a|bar b', 'match at (1,0) replays when the manual change is elsewhere')

-- a match at buffer position (1,0) is armed too (the arming search must
-- accept the match under the cursor on its first pass)
scene({ 'foo a', 'foo b' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 2, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'bar a|bar b', 'match at (1,0) replays when the manual change is elsewhere')

-- matches spanning lines are refused at arm time: their replay deletes
-- across the boundary and the fan-out eats the file line by line
scene({ 'x o', 'b y', 'foo one', 'foo two' })
vim.fn.setreg('/', '\\v(o\\nb|foo)')
vim.api.nvim_win_set_cursor(0, { 3, 0 })
vsneo.multi_edit()
change('ciw', 'bar')
t.eq(all(), 'x o|b y|bar one|bar two', 'multi-line match skipped, single-line matches replayed')

-- a target whose match needs the text before it (\zs, lookbehind) is still
-- alive: the check scans the whole line, not from the stored column
scene({ 'foobar a', 'foobar b', 'foobar c' })
vim.fn.setreg('/', [[foo\zsbar]])
vim.api.nvim_win_set_cursor(0, { 1, 3 })
vsneo.multi_edit()
change('ciw', 'X')
t.eq(all(), 'X a|X b|X c', '\\zs targets are replayed, not judged dead')

-- smartcase as searchpos applies it: with ignorecase+smartcase, /Foo armed
-- only Foo, and a target since turned into foo is dead
vim.o.ignorecase = true
vim.o.smartcase = true
scene({ 'Foo a', 'Foo b', 'Foo c' })
vim.fn.setreg('/', 'Foo')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
vim.api.nvim_buf_set_text(0, 1, 0, 1, 1, { 'f' })   -- line 2 now 'foo b'
change('ciw', 'Bar')
t.eq(all(), 'Bar a|foo b|Bar c', 'a target no longer matching under smartcase is skipped')
vim.o.ignorecase = false
vim.o.smartcase = false

-- an invalid @/ (/\( fails with E54 but still sets it) must not throw or
-- strand the cursor on line 1 with the view never restored
vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'a', 'b', 'c', 'd', 'e', 'f' })
vim.api.nvim_win_set_cursor(0, { 5, 0 })
vim.fn.setreg('/', [[\(]])
local ok_inv, err_inv = pcall(vsneo.multi_edit)
t.expect(ok_inv, 'multi_edit threw on an invalid pattern: ' .. tostring(err_inv))
t.eq(vim.api.nvim_win_get_cursor(0)[1], 5, 'invalid pattern moved the cursor')

-- a change split by i_CTRL-O is two changes: the arming is cancelled, not
-- fanned out with the wrong one, nor left for the next unrelated change
scene({ 'foo a', 'foo b', 'foo c' })
vim.cmd('silent /foo')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vsneo.multi_edit()
typed = 'bar'
vim.fn.feedkeys(tc('cgn<F14><C-o>zz<Esc>'), 'x')
vim.wait(50)
t.eq(all(), 'bar a|foo b|foo c', 'i_CTRL-O: no fan-out')
vim.api.nvim_win_set_cursor(0, { 3, 4 })
change('ciw', 'qux')
t.eq(all(), 'bar a|foo b|foo qux', 'i_CTRL-O: the arming does not outlive the change')

print('multi_edit_tests: OK')
