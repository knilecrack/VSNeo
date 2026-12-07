-- Multi-caret: vsneo.multi_caret() sends every match of @/ to the extension
-- as vsneo_multi_carets [primary, flat {row, start byte, end byte, pad}] -
-- 0-based, end exclusive. Placing the carets and typing at them is Visual Studio's;
-- this suite covers what nvim owes: the matches, their widths, the primary.

local t = dofile('tests/helper.lua')
local h = t.setup({ lines = { 'placeholder' } })

local function scene(lines, pat, cursor)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.fn.setreg('/', pat)
  vim.api.nvim_win_set_cursor(0, cursor or { 1, 0 })
  t.clear(h)
end

local function sent()
  local n = t.report(h, 'vsneo_multi_carets')
  if n == nil then return nil end
  return n[2] .. ':' .. table.concat(n[3], ',')
end

scene({ 'foo bar foo', 'x foo' }, 'foo')
vsneo.multi_caret()
t.eq(sent(), '0:0,0,3,0,0,8,11,0,1,2,5,0', 'every match, end exclusive')

-- \zs keeps its context: only the bar after foo, and only that part
scene({ 'bar foobar', 'foobar' }, 'foo\\zsbar')
vsneo.multi_caret()
t.eq(sent(), '0:0,7,10,0,1,3,6,0', '\\zs matches carry only the part after it')

-- byte columns, and the primary is the match under or after the cursor
scene({ 'héé x', 'a héé héé' }, 'hé\\+', { 2, 3 })
vsneo.multi_caret()
t.eq(sent(), '1:0,0,5,0,1,2,7,0,1,8,13,0', 'multibyte widths in bytes; primary under the cursor')

scene({ 'foo', 'foo' }, 'foo', { 2, 0 })
vsneo.multi_caret('end')
t.eq(sent(), '1:0,3,3,0,1,3,3,0', "'end' sends empty carets after each match")
vsneo.multi_caret('start')
t.eq(sent(), '1:0,0,0,0,1,0,0,0', "'start' sends empty carets before each match")

-- zero-width patterns are carets, not selections
scene({ 'ab', 'cd' }, '$')
vsneo.multi_caret()
t.eq(sent(), '0:0,2,2,0,1,2,2,0', 'a zero-width match is an empty caret')

-- smartcase as / applies it
vim.o.ignorecase, vim.o.smartcase = true, true
scene({ 'Foo foo' }, 'Foo')
vsneo.multi_caret()
t.eq(sent(), '0:0,0,3,0', 'smartcase: an uppercase pattern matches case')
scene({ 'Foo foo' }, 'foo')
vsneo.multi_caret()
t.eq(sent(), '0:0,0,3,0,0,4,7,0', 'ignorecase: a lowercase pattern matches both')
vim.o.ignorecase, vim.o.smartcase = false, false

-- nothing to place: no notification, no insert
scene({ 'abc' }, 'zzz')
vsneo.multi_caret()
t.eq(sent(), nil, 'no matches sends nothing')
scene({ 'abc' }, '')
vsneo.multi_caret()
t.eq(sent(), nil, 'no pattern sends nothing')
scene({ 'abc' }, '\\(')
vsneo.multi_caret()
t.eq(sent(), nil, 'an invalid pattern sends nothing')

-- Blockwise visual I / A / c: a caret per line of the block, Vim's rules
-- for short lines, pad > 0 for A's padding, pad -1 for c's deletion.
local function block(lines, keys)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  t.clear(h)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'mx!', false)
  local mode = vim.api.nvim_get_mode().mode
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'x', false)
  return sent(), mode
end

local short = { 'abcdef', 'ab', 'abcdefgh' }
-- columns 3-4 (c, d) on lines 1-3; line 2 ends before the block
local r, mode = block(short, '0ll<C-v>jjlI')
t.eq(r, '0:0,2,2,0,2,2,2,0', 'I: the block start, short lines skipped')
t.eq(mode, 'i', 'I: insert mode for the session')
t.eq(block(short, '0ll<C-v>jjlA'), '0:0,4,4,0,1,2,2,2,2,4,4,0', 'A: after the block, short lines padded')
t.eq(block(short, '0ll<C-v>jjlc'), '0:0,2,4,-1,2,2,4,-1', 'c: the block deleted, short lines skipped')
t.eq(block(short, '0ll<C-v>jj$A'), '0:0,6,6,0,1,2,2,0,2,8,8,0', 'A after $: every line end')
t.eq(block(short, '0ll<C-v>jj$c'), '0:0,2,6,-1,2,2,8,-1', 'c after $: to every line end')

-- the block drawn leftwards and upwards is the same block
t.eq(block(short, 'jj0lll<C-v>kkhI'), '0:0,2,2,0,2,2,2,0', 'I: a block drawn from its bottom right')

-- columns are display columns: a 2-byte character, a tab
t.eq(block({ 'héllo', 'abcde' }, '0l<C-v>jc'), '0:0,1,3,-1,1,1,2,-1', 'c: multibyte cells in bytes')
vim.bo.tabstop = 8
t.eq(block({ '\tx', '12345678y' }, '0l<C-v>jI'), '0:0,1,1,0,1,8,8,0', 'I: display columns past a tab (x is byte 1, column 9)')

-- charwise and linewise visual keep Vim's own I / A / c
local before = vim.api.nvim_buf_get_lines(0, 0, -1, false)
t.eq(block({ 'abcdef' }, '0vlc'), nil, 'charwise c stays native')
t.eq(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1], 'cdef', 'charwise c deleted natively')

-- a block reaching an empty line: no character to measure there
t.eq(block({ 'abc', 'abc', '' }, '0<C-v>jjI'), '0:0,0,0,0,1,0,0,0', 'I: a block ending on an empty line')
t.eq(block({ '', 'abc', 'abc' }, '0<C-v>jjA'), '0:0,0,0,1,1,1,1,0,2,1,1,0', 'A: a block starting on an empty line')

-- block c yanks what it deletes, as native c does: into "1, unnamed too
vim.fn.setreg('0', 'kept', 'v')
block({ 'abcd', 'abcd' }, '0l<C-v>jlc')
t.eq(table.concat(vim.fn.getreg('1', 1, true), '|'), 'bc|bc', 'block c yanks into "1')
t.eq(table.concat(vim.fn.getreg('"', 1, true), '|'), 'bc|bc', 'and the unnamed register points at it')
t.eq(vim.fn.getreg('0'), 'kept', '"0 is left alone, as a delete leaves it')
block({ 'abcd', 'abcd' }, '0l<C-v>jl"ac')
t.eq(table.concat(vim.fn.getreg('a', 1, true), '|'), 'bc|bc', '"ac yanks into a')

print('multi_caret_tests: ok')
