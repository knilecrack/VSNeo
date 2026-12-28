-- The [n/N] chip's buffer-wide count (vsneo_search_count) is a full-buffer
-- searchcount walk, the costliest part of a search scan. It runs only when
-- the chip can show and its answer can have changed: not with the chip off,
-- not again for the same buffer state, pattern and anchor, and a skipped
-- count is settled when it can show again.

local lines = {}
for i = 1, 3000 do lines[i] = 'x foo ' .. i end

local t = dofile('tests/helper.lua')
local h = t.setup({ name = 'C:/test/search_cost.lua', lines = lines })

vim.o.hlsearch = true
vim.fn.setreg('/', 'foo')
vim.v.hlsearch = 1

local walks = 0
local real = vim.fn.searchcount
vim.fn.searchcount = function(...)
  walks = walks + 1
  return real(...)
end

local function scan(event)
  t.clear(h)
  vim.api.nvim_exec_autocmds(event, {})
  vim.wait(400, function() return t.report(h, 'vsneo_search_matches') ~= nil end)
  t.expect(t.report(h, 'vsneo_search_matches') ~= nil, event .. ' should rescan')
end

vim.api.nvim_win_set_cursor(0, { 1, 0 })
scan('TextChanged')
t.eq(walks, 1, 'first scan counts')
local c = t.report(h, 'vsneo_search_count')
t.expect(c ~= nil, 'count sent with the first scan')
t.eq(c[2], 0, 'no matches before line 1')
t.eq(c[3], 3000, 'total over the whole buffer')

-- same buffer state, pattern and anchor: the cached count is re-sent
scan('TextChanged')
t.eq(walks, 1, 'an unchanged buffer should not walk again')
c = t.report(h, 'vsneo_search_count')
t.expect(c ~= nil and c[3] == 3000, 'the cached count is still sent')

-- an edit moves the changedtick: counted again
vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'foo foo' })
scan('TextChanged')
t.eq(walks, 2, 'an edit should recount')
t.eq(t.report(h, 'vsneo_search_count')[3], 3002, 'the new total')

-- chip off: matches still go, the count is not walked and is owed
vim.g.vsneo_search_count = false
vim.api.nvim_buf_set_lines(0, 0, 1, false, {})
scan('TextChanged')
t.eq(walks, 2, 'no walk with the chip off')
t.eq(t.report(h, 'vsneo_search_count'), nil, 'no count with the chip off')

-- switched back on with :source: the owed count is settled
vim.g.vsneo_search_count = true
scan('SourcePost')
t.eq(walks, 3, 'the owed count is walked once the chip is back')
t.eq(t.report(h, 'vsneo_search_count')[3], 3000, 'and sent with the matches')

vim.fn.searchcount = real
print('search_count_cost_tests: ALL OK')
