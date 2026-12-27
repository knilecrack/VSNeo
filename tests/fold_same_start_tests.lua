-- Two regions that start on the same line: a one-line fold (zf on a single
-- line) and a larger one made over it (v4jzf). Collapsing the larger one in
-- Visual Studio closed only the one-line fold in nvim, which nvim never
-- shows closed ('foldminlines'), so nvim's j walked into lines Visual Studio
-- had hidden and the caret was pushed back: the cursor could not leave the
-- fold (seen live: "fold_closed 1-5: after foldclosed -1").

local t = dofile('tests/helper.lua')
local h = t.setup({ name = 'C:/test/samestart.lua' })

local lines = {}
for i = 1, 40 do lines[i] = 'line ' .. i end
vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
local path = 'C:/test/samestart.lua'

local function feed(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), 'x', false)
  vim.api.nvim_exec_autocmds('CursorMoved', {})
end

vsneo.folds_set(path, { 1, 1, false, 1, 5, false })
vsneo.fold_closed(path, 1, 5)
t.eq(vim.fn.foldclosed(3), 1, 'the five-line fold is closed')
t.eq(vim.fn.foldclosedend(1), 5, 'and it is the five-line one')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
feed('j')
t.eq(vim.fn.line('.'), 6, 'j leaves the fold')
feed('k')
t.eq(vim.fn.line('.'), 1, 'k comes back onto it')

-- Opening it again opens the five-line fold, not just the one-liner.
vsneo.fold_opened(path, 1)
t.eq(vim.fn.foldclosed(3), -1, 'opened again')

-- The same with an enclosing region above: only the asked-for fold closes.
vsneo.folds_set(path, { 10, 30, false, 12, 12, false, 12, 16, false })
vsneo.fold_closed(path, 12, 16)
t.eq(vim.fn.foldclosed(14), 12, 'the inner fold is closed')
t.eq(vim.fn.foldclosedend(12), 16, 'up to its own end')
t.eq(vim.fn.foldclosed(20), -1, 'the enclosing region stays open')

print('fold_same_start_tests: ALL OK')
