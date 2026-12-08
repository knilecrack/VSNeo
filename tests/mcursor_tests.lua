-- nvim's own multiple cursors (:h multicursor) bridged to Visual Studio:
-- the cursors (extmarks in nvim.multicursor) are pushed as vsneo_mcursors,
-- and an insert entered with cursors becomes a multi-caret session there.
-- Runs on any nvim: the namespace is created here, the way the nightly's
-- Q would fill it. nvim's cascade itself is not exercised.

local t = dofile('tests/helper.lua')
local h = t.setup({ lines = { 'placeholder' } })
vim.api.nvim_buf_set_name(0, vim.fn.getcwd() .. '/mcursor.txt')
local ns = vim.api.nvim_create_namespace('nvim.multicursor')

local function scene(lines, cursor, marks)
  vim.api.nvim_buf_clear_namespace(0, ns, 0, -1)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, cursor)
  for _, m in ipairs(marks) do vim.api.nvim_buf_set_extmark(0, ns, m[1], m[2], {}) end
  t.clear(h)
end

-- Real insert mode ends a -l script's input; the mode is stubbed instead,
-- and leaving it is the InsertLeave autocmd.
local get_mode = vim.api.nvim_get_mode
local function enter() vim.api.nvim_get_mode = function() return { mode = 'i', blocking = false } end end
local function leave()
  vim.api.nvim_get_mode = get_mode
  vim.api.nvim_exec_autocmds('InsertLeave', {})
  vim.wait(20)   -- the restore runs scheduled
end

-- the push: path and {row, byte col}
scene({ 'foo', 'héé foo' }, { 1, 0 }, { { 1, 5 } })
vsneo.send_mcursors()
local n = t.report(h, 'vsneo_mcursors')
t.eq(n and table.concat(n[3], ','), '1,5', 'cursors pushed as row, byte col')
t.clear(h)
vsneo.send_mcursors()
t.eq(t.report(h, 'vsneo_mcursors'), nil, 'an unchanged set is not resent')

-- insert with cursors: carets at every cursor, nvim's set aside
scene({ 'ab', 'ab', 'ab' }, { 2, 1 }, { { 0, 1 }, { 2, 1 } })
enter()
vsneo.mc_begin_insert()
n = t.report(h, 'vsneo_multi_carets')
t.eq(n and (n[2] .. ':' .. table.concat(n[3], ',')), '1:0,1,1,0,1,1,1,0,2,1,1,0', 'a caret per cursor, primary in the middle')
t.eq(#vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}), 0, 'nvim cursors cleared for the session')

-- Visual Studio's typing lands at every caret; <Esc> brings the cursors
-- back after it, one column left
for _, row in ipairs({ 2, 1, 0 }) do vim.api.nvim_buf_set_text(0, row, 1, row, 1, { 'XY' }) end
leave()
local back = {}
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do back[#back + 1] = m[2] .. ':' .. m[3] end
t.eq(table.concat(back, ','), '0:2,2:2', 'cursors restored on the last typed character')

-- i_CTRL-O also fires InsertLeave, but the cursor does not move left: the
-- cursors come back where the typing left them
scene({ 'ab', 'ab', 'ab' }, { 2, 1 }, { { 0, 1 }, { 2, 1 } })
enter()
vsneo.mc_begin_insert()
for _, row in ipairs({ 2, 1, 0 }) do vim.api.nvim_buf_set_text(0, row, 1, row, 1, { 'XY' }) end
vim.api.nvim_get_mode = get_mode
vim.api.nvim_exec_autocmds('InsertLeave', {})
vsneo.mc_note_excursion()   -- the i:niI ModeChanged right behind it
vim.wait(20)
back = {}
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do back[#back + 1] = m[2] .. ':' .. m[3] end
t.eq(table.concat(back, ','), '0:3,2:3', 'i_CTRL-O: cursors restored unshifted')
-- and the next real <Esc> shifts again: the flag was consumed
scene({ 'ab', 'ab' }, { 1, 1 }, { { 1, 1 } })
enter()
vsneo.mc_begin_insert()
for _, row in ipairs({ 1, 0 }) do vim.api.nvim_buf_set_text(0, row, 1, row, 1, { 'XY' }) end
leave()
back = {}
for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do back[#back + 1] = m[2] .. ':' .. m[3] end
t.eq(table.concat(back, ','), '1:2', 'the next <Esc> shifts again')

-- a cursor on the primary's own spot collapses into it; none left: no session
scene({ 'ab' }, { 1, 1 }, { { 0, 1 } })
enter()
vsneo.mc_begin_insert()
t.eq(t.report(h, 'vsneo_multi_carets'), nil, 'only the primary: plain insert')
t.eq(#vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}), 0, 'still set aside: nvim would mirror onto it')
leave()

-- no cursors: plain insert
scene({ 'ab' }, { 1, 0 }, {})
enter()
vsneo.mc_begin_insert()
t.eq(t.report(h, 'vsneo_multi_carets'), nil, 'no cursors: plain insert')
leave()

print('mcursor_tests: ok')
