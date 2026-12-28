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

-- The larger region reaches nvim through fold_closed alone (zf on one
-- line, then v4jzf over it): nvim holds only the one-line fold, so the
-- region is created, and recorded beside the one-liner, not over it.
vsneo.folds_set(path, { 30, 40, false })
vsneo.fold_closed(path, 1, 1)
vsneo.fold_closed(path, 1, 5)
t.eq(vim.fn.foldclosed(3), 1, 'created: the five-line fold is closed')
t.eq(vim.fn.foldclosedend(1), 5, 'created: up to line 5')
vim.api.nvim_win_set_cursor(0, { 1, 0 })
feed('j')
t.eq(vim.fn.line('.'), 6, 'created: j leaves the fold')

-- Expanding in Visual Studio opens it whatever order the entries are in,
-- and with no cursor move in between; collapsing again closes it again.
vsneo.folds_set(path, { 1, 1, false, 1, 5, false })
vsneo.fold_closed(path, 1, 5)
vsneo.fold_opened(path, 1)
t.eq(vim.fn.foldclosed(1), -1, 'opened with no push in between')
vsneo.fold_closed(path, 1, 5)
t.eq(vim.fn.foldclosedend(1), 5, 'closed a second time')
vim.api.nvim_win_set_cursor(0, { 20, 0 })
feed('j')
vsneo.fold_opened(path, 1)
t.eq(vim.fn.foldclosed(1), -1, 'opened after a push')
vsneo.fold_closed(path, 1, 5)
t.eq(vim.fn.foldclosedend(1), 5, 'closed after open, push, open')

-- Three on one line: each close reaches its own end.
vsneo.folds_set(path, { 1, 1, false, 1, 3, false, 1, 5, false })
vsneo.fold_closed(path, 1, 3)
t.eq(vim.fn.foldclosedend(1), 3, 'three: the middle one closes')
feed('j')
vsneo.fold_opened(path, 1)
t.eq(vim.fn.foldclosed(1), -1, 'three: and opens')
vsneo.fold_closed(path, 1, 5)
t.eq(vim.fn.foldclosedend(1), 5, 'three: the outer one closes')
vsneo.fold_opened(path, 1)

-- The full rebuild (every document switch, 400 ms after an edit) closes
-- the larger one too, in either order.
vsneo.folds_set(path, { 1, 1, false, 1, 5, true })
t.eq(vim.fn.foldclosedend(1), 5, 'rebuild: the larger fold is closed')
vsneo.folds_set(path, { 1, 5, true, 1, 1, false })
t.eq(vim.fn.foldclosedend(1), 5, 'rebuild: in the other order too')

-- A shorter fold already closed on the same line does not stand in for it.
vsneo.folds_set(path, { 1, 2, false, 1, 5, false })
vsneo.fold_closed(path, 1, 2)
t.eq(vim.fn.foldclosedend(1), 2, 'shorter: closed first')
vsneo.fold_closed(path, 1, 5)
t.eq(vim.fn.foldclosedend(1), 5, 'shorter: the larger one closes over it')
vsneo.fold_opened(path, 1)
t.eq(vim.fn.foldclosedend(1), 2, 'shorter: expanding the larger one leaves the shorter closed')

print('fold_same_start_tests: ALL OK')
