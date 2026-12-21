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

-- run from the command line, as a ':lua ...<CR>' mapping does
scene({ 'foo', 'foo' }, 'foo')
vim.keymap.set('n', '<F9>', ':lua vsneo.multi_caret()<CR>')
vim.api.nvim_feedkeys(vim.keycode('<F9>'), 'x', false)
t.eq(sent(), '0:0,0,3,0,1,0,3,0', ':lua vsneo.multi_caret() from a mapping')
vim.keymap.del('n', '<F9>')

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
-- feedkeys' x queues an <Esc> behind the keys, which the mapping's
-- typeahead peek would take for a macro: typed keys peek empty, as nvim_input
-- delivers them in production. The queued-keys case below peeks for real.
local real_getchar = vim.fn.getchar
local peek_empty = true
vim.fn.getchar = function(...)
  if peek_empty and select('#', ...) == 1 and ... == 1 then return 0 end
  return real_getchar(...)
end

local function block(lines, keys)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  t.clear(h)
  -- Entering insert is seen by InsertEnter: 'x' then ends it when the keys
  -- run out. 'x!' kept nvim in insert, and the -l script quietly stopped
  -- there, the suite passing on whatever had run before.
  -- The multi_caret() calls above left a startinsert pending, which the
  -- block's keys would otherwise be typed into.
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<Esc>', true, false, true), 'nx', false)
  local mode = 'n'
  local id = vim.api.nvim_create_autocmd('InsertEnter', { once = true, callback = function() mode = 'i' end })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'mx', false)
  pcall(vim.api.nvim_del_autocmd, id)
  return sent(), mode
end

local short = { 'abcdef', 'ab', 'abcdefgh' }
-- columns 3-4 (c, d) on lines 1-3; line 2 ends right at the block's edge
local r, mode = block(short, '0ll<C-v>jjlI')
t.eq(r, '0:0,2,2,0,1,2,2,0,2,2,2,0', 'I: the block start, a line ending at its edge included')
t.eq(mode, 'i', 'I: insert mode for the session')
t.eq(block(short, '0ll<C-v>jjlA'), '0:0,4,4,0,1,2,2,2,2,4,4,0', 'A: after the block, short lines padded')
t.eq(block(short, '0ll<C-v>jjlc'), '0:0,2,4,-1,1,2,2,-1,2,2,4,-1', 'c: the block deleted, a line ending at its edge included')
-- a line ending further left is skipped by both, as in Vim
t.eq(block({ 'abcdef', 'a', 'abcdefgh' }, '0ll<C-v>jjlI'), '0:0,2,2,0,2,2,2,0', 'I: shorter lines skipped')
t.eq(block({ 'abcdef', 'a', 'abcdefgh' }, '0ll<C-v>jjlc'), '0:0,2,4,-1,2,2,4,-1', 'c: shorter lines skipped')
t.eq(block(short, '0ll<C-v>jj$A'), '0:0,6,6,0,1,2,2,0,2,8,8,0', 'A after $: every line end')
t.eq(block(short, '0ll<C-v>jj$c'), '0:0,2,6,-1,1,2,2,-1,2,2,8,-1', 'c after $: to every line end')

-- the block drawn leftwards and upwards is the same block
t.eq(block(short, 'jj0lll<C-v>kkhI'), '0:0,2,2,0,1,2,2,0,2,2,2,0', 'I: a block drawn from its bottom right')

-- columns are display columns: a 2-byte character, a tab
t.eq(block({ 'héllo', 'abcde' }, '0l<C-v>jc'), '0:0,1,3,-1,1,1,2,-1', 'c: multibyte cells in bytes')
vim.bo.tabstop = 8
t.eq(block({ '\tx', '12345678y' }, '0l<C-v>jI'), '0:0,1,1,0,1,8,8,0', 'I: display columns past a tab (x is byte 1, column 9)')

-- a corner on an empty line: no character there, not a crash
t.eq(block({ '', 'ab' }, '<C-v>jI'), '0:0,0,0,0,1,0,0,0', 'I: a block from an empty line')

-- c writes the deleted block where Vim's block delete would
-- 'clipboard' off: the companion's unnamedplus would write the real clipboard
vim.o.clipboard = ''
vim.fn.setreg('1', 'older')
block({ 'abcd', 'a', 'abcd' }, '0l<C-v>jjlc')
t.eq(vim.fn.getreg('"'), 'bc\n\nbc', 'c: the deleted block in the unnamed register')
t.eq(vim.fn.getregtype('"'), '\0222', 'c: blockwise')
t.eq(vim.fn.getreg('2'), 'older', 'c: the numbered registers shift')
vim.fn.setreg('1', 'older')
block({ 'abcd' }, '0l<C-v>lc')
t.eq(vim.fn.getreg('-') .. '|' .. vim.fn.getreg('"') .. '|' .. vim.fn.getreg('1'), 'bc|bc|older',
  'c on one line: a small delete, "- not "1')
block({ 'abcd', 'abcd' }, '0l<C-v>jl"ac')
t.eq(vim.fn.getreg('a'), 'bc\nbc', 'c: a named register asked for')

-- charwise and linewise visual keep Vim's own I / A / c
local before = vim.api.nvim_buf_get_lines(0, 0, -1, false)
t.eq(block({ 'abcdef' }, '0vlc'), nil, 'charwise c stays native')
t.eq(vim.api.nvim_buf_get_lines(0, 0, -1, false)[1], 'cdef', 'charwise c deleted natively')

-- a block ending on an empty line, and A from one
t.eq(block({ 'abc', 'abc', '' }, '0<C-v>jjI'), '0:0,0,0,0,1,0,0,0,2,0,0,0', 'I: a block ending on an empty line')
t.eq(block({ '', 'abc', 'abc' }, '0<C-v>jjA'), '0:0,0,0,1,1,1,1,0,2,1,1,0', 'A: a block starting on an empty line')

-- the block delete leaves "0 alone, as a delete does
vim.fn.setreg('0', 'kept', 'v')
block({ 'abcd', 'abcd' }, '0l<C-v>jlc')
t.eq(vim.fn.getreg('0'), 'kept', 'c: "0 untouched')

-- keys queued behind I (a macro, :normal) get nvim's native block insert:
-- no caret could be placed before nvim finished the insert on its own
peek_empty = false
t.eq(block({ 'abc', 'abc' }, '0<C-v>jIX<Esc>'), nil, 'queued keys: no carets asked for')
t.eq(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '|'), 'Xabc|Xabc', 'queued keys: native block insert')

print('multi_caret_tests: ok')
