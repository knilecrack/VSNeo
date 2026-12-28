-- vim.g.vsneo_viewport_owner = 'vs': Visual Studio alone moves the view.
-- Pushes carry no topline (w0 == -1) unless the key just processed was a
-- scroll command (<C-d>, zz, ...); vsneo_scrolloff carries the flag as its
-- third value; note_viewport's stale-topline guard stands down.
-- On an nvim with the 'followcursor' option (a proposed patch) the companion
-- sets 'nofollowcursor' instead and reports every topline change Visual
-- Studio did not make; that half runs only there.

local t = dofile('tests/helper.lua')
local h = t.setup({ name = 'C:/test/viewport_owner.lua' })

local function keys(k)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(k, true, false, true), 'nx', false)
end

local function pushed_w0()
  vim.cmd('doautocmd CursorMoved')
  local state = t.report(h, 'vsneo_state')
  t.expect(state ~= nil, 'no vsneo_state')
  return state[5]
end

-- default (flag unset): a plain motion reports the topline as before
t.clear(h)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
keys('j')
t.eq(pushed_w0(), vim.fn.line('w0') - 1, 'default: a motion reports the topline')

vim.g.vsneo_viewport_owner = 'vs'

-- the flag reaches the extension through vsneo_scrolloff on :source
t.clear(h)
vim.cmd('doautocmd SourcePost')
local so = t.report(h, 'vsneo_scrolloff')
t.expect(so ~= nil, 'no vsneo_scrolloff after SourcePost')
t.eq(so[4], 1, 'vsneo_scrolloff third value should flag Visual Studio as owner')

local native = pcall(vim.api.nvim_get_option_info2, 'followcursor', {})
if native then
  -- the owner flag turns the option off in the window, the next push
  pushed_w0()
  t.eq(vim.wo.followcursor, false, 'native: owner vs sets nofollowcursor')

  -- motions leave nvim's window alone and report nothing
  t.clear(h)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.fn.winrestview({ topline = 1 })
  pushed_w0()
  keys('G')
  t.eq(vim.fn.line('w0'), 1, 'native: G leaves the window where it was')
  t.eq(pushed_w0(), -1, 'native: G reports no topline')

  -- a scroll command reports its topline once
  keys('gg')
  t.clear(h)
  keys('<C-d>')
  t.expect(vim.fn.line('w0') > 1, '<C-d> should scroll')
  t.eq(pushed_w0(), vim.fn.line('w0') - 1, 'native: <C-d> reports the topline')
  t.eq(pushed_w0(), -1, 'native: the same topline is not reported twice')

  -- note_viewport puts the window and the cursor exactly, the caret off
  -- screen included, and the topline is not echoed back
  local r = vsneo.note_viewport(45, 10, 90, 0, false, 0, 0, 0)
  t.eq(r, true, 'native: note_viewport accepts an off-screen caret')
  t.eq(vim.fn.line('w0'), 45, 'native: note_viewport places the window')
  t.eq(vim.fn.line('.'), 90, 'native: the cursor stays on the caret')
  t.eq(pushed_w0(), -1, 'native: Visual Studio\'s own topline is not echoed')

  -- the flag is latched where it is sent: both halves switch together
  vim.g.vsneo_viewport_owner = nil
  pushed_w0()
  t.eq(vim.wo.followcursor, false, 'native: the flag alone changes nothing until it is sent')
  vim.cmd('doautocmd SourcePost')
  pushed_w0()
  t.eq(vim.wo.followcursor, true, 'native: clearing the flag restores followcursor')
  vim.g.vsneo_viewport_owner = 'vs'
  vim.cmd('doautocmd SourcePost')
else
  -- a motion, even one that scrolls nvim's window, reports no topline
  t.clear(h)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  keys('G')
  t.expect(vim.fn.line('w0') > 1, 'G should have scrolled nvim\'s window')
  t.eq(pushed_w0(), -1, 'owner vs: G reports no topline')

  t.clear(h)
  keys('gg')
  keys('j')
  t.eq(pushed_w0(), -1, 'owner vs: j reports no topline')

  -- scroll commands do report it
  for _, k in ipairs({ '<C-d>', '<C-e>', 'zz', 'zt', 'zb', 'z<CR>', '5<C-e>' }) do
    t.clear(h)
    vim.api.nvim_win_set_cursor(0, { 40, 0 })
    keys(k)
    t.eq(pushed_w0(), vim.fn.line('w0') - 1, 'owner vs: ' .. k .. ' reports the topline')
  end

  -- ... and only until the next key
  t.clear(h)
  keys('<C-d>')
  keys('j')
  t.eq(pushed_w0(), -1, 'owner vs: the key after a scroll command reports none')

  -- z followed by a non-scroll key is not a scroll command, nor is zz typed
  -- as the argument of f
  t.clear(h)
  keys('zR')
  t.eq(pushed_w0(), -1, 'owner vs: zR reports no topline')
  vim.api.nvim_buf_set_lines(0, 0, 1, false, { 'a z b' })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  keys('fz')
  t.eq(pushed_w0(), -1, 'owner vs: fz reports no topline')

  -- ... and a z typed as an argument starts no z command: the - after mz is
  -- a motion, not z-
  vim.api.nvim_win_set_cursor(0, { 60, 0 })
  for _, k in ipairs({ 'mz', "'z", '"z', 'fz' }) do
    keys(k)
    keys(k == '"z' and 'yl' or '<Esc>')
    t.clear(h)
    keys('-')
    t.eq(pushed_w0(), -1, 'owner vs: - after ' .. k .. ' reports no topline')
  end
  -- a count does not hide the command
  vim.api.nvim_win_set_cursor(0, { 70, 0 })
  t.clear(h)
  keys('3zt')
  t.eq(pushed_w0(), vim.fn.line('w0') - 1, 'owner vs: 3zt reports the topline')

  -- the topline Visual Studio sets itself is not echoed back, even with the
  -- last key a scroll command (a wheel notch after <C-d>)
  keys('<C-d>')
  pushed_w0()
  local line, top = vim.fn.line('.'), vim.fn.line('w0')
  t.eq(vsneo.note_viewport(top + 2, vim.api.nvim_win_get_height(0), line + 4, 0, true, line, 0, top), true,
    'owner vs: note_viewport after a scroll command should be accepted')
  t.clear(h)
  t.eq(pushed_w0(), -1, 'owner vs: Visual Studio\'s own topline is not echoed after a scroll command')

  -- the flag is latched where it is sent: unset live, nothing changes until
  -- the extension is told
  vim.g.vsneo_viewport_owner = nil
  keys('gg')
  t.clear(h)
  keys('G')
  t.eq(pushed_w0(), -1, 'owner vs: the flag unset live still reports no topline')
  vim.g.vsneo_viewport_owner = 'vs'

  -- visual mode: <C-d> extends the selection and reports the scroll
  t.clear(h)
  vim.api.nvim_win_set_cursor(0, { 10, 0 })
  keys('v<C-d>')
  t.eq(pushed_w0(), vim.fn.line('w0') - 1, 'owner vs: visual <C-d> reports the topline')
  keys('<Esc>')

  -- note_viewport: a known_top nvim's window has since left (j past its
  -- edge, never reported) does not refuse Visual Studio's topline
  keys('gg')
  vim.api.nvim_win_set_cursor(0, { 50, 0 })
  local w0 = vim.fn.line('w0')
  local r = vsneo.note_viewport(45, 10, 50, 0, true, 50, 0, w0 + 7)
  t.eq(r, true, 'owner vs: note_viewport should accept a stale known_top')
  t.eq(vim.fn.line('w0'), 45, 'owner vs: note_viewport should place the window')

  -- a caret Visual Studio placed on its bottom row stays there: the view's
  -- first line is cut off after an edge step, so by nvim's row count the
  -- caret sits in the 'scrolloff' rows. Moved up for it, the held j that
  -- follows only brought it back - a key with no step
  vim.wo.scrolloff = 1
  vim.api.nvim_win_set_cursor(0, { 54, 0 })
  r = vsneo.note_viewport(45, 10, 54, 0, true, 54, 0, 0, 46, 55)
  t.eq(r, true, 'owner vs: note_viewport with the caret on the bottom row should be accepted')
  t.eq(vim.fn.line('.'), 54, 'owner vs: a caret padded by the rows really shown is not moved')

  -- ... but one the wheel left inside the padding rows moves out of them,
  -- as after <C-e>: left there, nvim moved its own window instead, unseen
  vim.wo.scrolloff = 5
  vim.api.nvim_win_set_cursor(0, { 60, 0 })
  r = vsneo.note_viewport(60, 20, 60, 0, true, 60, 0, 0, 60, 79)
  t.eq(r, true, 'owner vs: note_viewport after a wheel scroll should be accepted')
  t.eq(vim.fn.line('.'), 65, 'owner vs: a caret on the top row moves out of scrolloff')
  t.eq(vim.fn.line('w0'), 60, 'owner vs: and the window is the one Visual Studio shows')

  -- a huge scrolloff is capped at half the rows shown (36 here), not at
  -- half of nvim's taller window (40)
  vim.wo.scrolloff = 999
  vim.api.nvim_win_set_cursor(0, { 39, 0 })
  vsneo.note_viewport(21, 40, 39, 0, true, 39, 0, 0, 21, 56)
  t.eq(vim.fn.line('.'), 39, 'owner vs: scrolloff=999 leaves a caret centred in the rows shown')
  vim.wo.scrolloff = 0

  -- a scroll command that moved nothing refuses a topline once, not forever
  vim.api.nvim_win_set_cursor(0, { 60, 0 })
  keys('zt')
  pushed_w0()
  keys('zt')
  local at = vim.fn.line('w0')
  vsneo.note_viewport(at - 3, 20, 60, 0, true, 60, 0, at + 9)
  t.eq(vsneo.note_viewport(at - 3, 20, 60, 0, true, 60, 0, at + 9), true,
    'owner vs: a refused topline is accepted the second time')

  -- the key after a text object or a g command is a command again
  vim.api.nvim_buf_set_lines(0, 59, 60, false, { [=['q' "w" <b>t</b> [x]]=] })
  for seq, col in pairs({ ['yi"'] = 5, yit = 11, ['yi['] = 18, ["yi'"] = 1, gm = 0 }) do
    vim.api.nvim_win_set_cursor(0, { 60, col })
    keys('zb')
    pushed_w0()
    keys(seq)
    t.clear(h)
    keys('zt')
    t.eq(pushed_w0(), vim.fn.line('w0') - 1, 'owner vs: zt after ' .. seq .. ' reports the topline')
  end

end

vim.g.vsneo_viewport_owner = nil
t.clear(h)
vim.cmd('doautocmd SourcePost')
so = t.report(h, 'vsneo_scrolloff')
t.eq(so ~= nil and so[4], 0, 'vsneo_scrolloff third value should clear with the flag')

print('viewport_owner_tests: ALL OK')
