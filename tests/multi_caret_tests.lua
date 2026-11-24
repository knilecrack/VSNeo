-- Multi-caret: vsneo.multi_caret() sends every match of @/ to the extension
-- as vsneo_multi_carets [primary, flat {row, start byte, end byte}] - 0-based,
-- end exclusive. Placing the carets and typing at them is Visual Studio's;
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
t.eq(sent(), '0:0,0,3,0,8,11,1,2,5', 'every match, end exclusive')

-- \zs keeps its context: only the bar after foo, and only that part
scene({ 'bar foobar', 'foobar' }, 'foo\\zsbar')
vsneo.multi_caret()
t.eq(sent(), '0:0,7,10,1,3,6', '\\zs matches carry only the part after it')

-- byte columns, and the primary is the match under or after the cursor
scene({ 'héé x', 'a héé héé' }, 'hé\\+', { 2, 3 })
vsneo.multi_caret()
t.eq(sent(), '1:0,0,5,1,2,7,1,8,13', 'multibyte widths in bytes; primary under the cursor')

scene({ 'foo', 'foo' }, 'foo', { 2, 0 })
vsneo.multi_caret('end')
t.eq(sent(), '1:0,3,3,1,3,3', "'end' sends empty carets after each match")
vsneo.multi_caret('start')
t.eq(sent(), '1:0,0,0,1,0,0', "'start' sends empty carets before each match")

-- zero-width patterns are carets, not selections
scene({ 'ab', 'cd' }, '$')
vsneo.multi_caret()
t.eq(sent(), '0:0,2,2,1,2,2', 'a zero-width match is an empty caret')

-- smartcase as / applies it
vim.o.ignorecase, vim.o.smartcase = true, true
scene({ 'Foo foo' }, 'Foo')
vsneo.multi_caret()
t.eq(sent(), '0:0,0,3', 'smartcase: an uppercase pattern matches case')
scene({ 'Foo foo' }, 'foo')
vsneo.multi_caret()
t.eq(sent(), '0:0,0,3,0,4,7', 'ignorecase: a lowercase pattern matches both')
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

print('multi_caret_tests: ok')
