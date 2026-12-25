-- Fold change detection on a push walks every agreed region only when a fold
-- can have changed anywhere: after a z command or the command line, and once
-- pushes have been quiet for 200 ms. Otherwise only the regions holding the
-- cursor are checked, since a motion or zo/zc changes nothing else.

local t = dofile('tests/helper.lua')
local h = t.setup({ name = 'C:/test/fold_check.lua' })
local path = vim.api.nvim_buf_get_name(0)

local function changed()
  return t.report(h, 'vsneo_folds_changed')
end

local function closed_in(report, s)
  local list = report[2]
  for i = 1, #list, 3 do
    if list[i] == s then return list[i + 2] end
  end
  return nil
end

vsneo.folds_set(path, { 10, 20, false, 30, 40, false, 60, 70, false })
t.eq(vim.fn.foldclosed(30), -1, 'setup: 30-40 open')

-- a fold away from the cursor, closed with no key: not walked on the push...
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.cmd('doautocmd CursorMoved')
t.clear(h)
vim.cmd('30foldclose')
vim.cmd('doautocmd CursorMoved')
t.eq(changed(), nil, 'a fold away from the cursor is not walked on every push')

-- ...but by the idle walk, once pushes have been quiet
vim.wait(1000, function() return changed() ~= nil end)
local r = changed()
t.expect(r ~= nil, 'the idle walk reports the closed fold')
t.eq(closed_in(r, 30), true, '30-40 reported closed')

-- the fold holding the cursor is checked on every push
vim.api.nvim_win_set_cursor(0, { 15, 0 })
vim.cmd('doautocmd CursorMoved')
t.clear(h)
vim.cmd('10foldclose')
vim.cmd('doautocmd CursorMoved')
r = changed()
t.expect(r ~= nil, 'the cursor\'s fold is reported on the push')
t.eq(closed_in(r, 10), true, '10-20 reported closed')

-- a z command anywhere walks everything at once
vim.api.nvim_win_set_cursor(0, { 50, 0 })
vim.cmd('doautocmd CursorMoved')
t.clear(h)
vim.cmd('normal! zR')
vim.cmd('doautocmd CursorMoved')
r = changed()
t.expect(r ~= nil, 'zR is reported on the push')
t.eq(closed_in(r, 10), false, '10-20 reported open')
t.eq(closed_in(r, 30), false, '30-40 reported open')

print('fold_check_cost_tests: ALL OK')
