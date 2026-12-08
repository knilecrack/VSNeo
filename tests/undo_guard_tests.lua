-- nvim's own undo must never run: its tree reaches back to the mirror's
-- empty start, and one u walked a whole file away (CLAUDE.md, undo
-- ownership). u and <C-r> are Visual Studio's on the key path, but a u can
-- still reach nvim - forwarded inside a mapping prefix (<leader>u...) that
-- then never completes, when Vim runs the held keys one by one. The
-- companion maps u and <C-r> to Visual Studio's undo and redo, so such a u
-- asks Visual Studio and leaves nvim's buffer alone.
--
-- Driven like production: a child nvim over nvim_input, the buffer primed
-- the way the mirror primes it (vsneo.set_all_lines).

local companion = vim.fn.fnamemodify('VSNeo_Extension/Lua/vsneo.lua', ':p')
local chan = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '-u', 'NONE', '-i', 'NONE' },
  { rpc = true })
assert(chan > 0, 'could not start child nvim')

local function req(method, ...) return vim.rpcrequest(chan, method, ...) end
local function lua(code, ...) return req('nvim_exec_lua', code, { ... }) end

lua([[
  _G.sent = {}
  vim.rpcnotify = function(_, method, ...) table.insert(_G.sent, { method, ... }) end
  assert(loadfile(...))(0)
]], companion)

local function fail(msg) vim.fn.jobstop(chan); error('FAILED: ' .. msg, 2) end
local function eq(actual, expected, msg)
  if actual ~= expected then
    fail(msg .. ' (expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual) .. ')')
  end
end
local function settle() lua('vim.wait(60)') end
local function keys(k) req('nvim_input', k); settle() end
local function all() return table.concat(req('nvim_buf_get_lines', 0, 0, -1, false), '|') end
local function asked(command)
  return lua([[local c = ...
    for _, n in ipairs(_G.sent) do
      for i = 2, #n do if n[i] == c then return true end end
    end
    return false]], command)
end

-- primed like a mirror: an empty buffer, then the document's text in one write
lua('vsneo.set_all_lines(0, ...)', { 'one', 'two', 'three' })
lua('vim.g.mapleader = " "')
lua([[vim.keymap.set('n', '<leader>uX', function() vim.g.ux_ran = true end)]])
eq(all(), 'one|two|three', 'primed')

-- a u that reaches nvim is Visual Studio's undo, not nvim's
lua('_G.sent = {}')
keys('u')
eq(all(), 'one|two|three', "a u in nvim kept the mirror's text")
eq(asked('Edit.Undo'), true, 'a u in nvim asked Visual Studio to undo')

lua('_G.sent = {}')
keys('<C-r>')
eq(all(), 'one|two|three', 'a <C-r> in nvim kept the text')
eq(asked('Edit.Redo'), true, 'a <C-r> in nvim asked Visual Studio to redo')

-- the failure that wiped a file: <leader>u forwarded, the sequence never completes
lua('_G.sent = {}')
keys('<Space>u')
keys('<Esc>')      -- abandoned: Vim runs the held keys one by one, u among them
eq(all(), 'one|two|three', 'an abandoned <leader>u kept the text')
eq(lua('return vim.g.ux_ran'), vim.NIL, 'nothing ran the <leader>uX mapping')

-- and the mapping itself still runs when completed
keys('<Space>uX')
eq(lua('return vim.g.ux_ran'), true, '<leader>uX ran')
eq(all(), 'one|two|three', 'and changed nothing')

-- keys nvim was waiting for: the u that now reaches it is theirs
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('ru')
eq(all(), 'une|two|three', 'ru replaced the character with u')
lua('vsneo.set_all_lines(0, ...)', { 'one', 'two', 'three' })
lua('_G.sent = {}')
keys('3u')
eq(all(), 'one|two|three', '3u kept the text')
eq(asked('Edit.Undo'), true, '3u asked Visual Studio to undo')

vim.fn.jobstop(chan)
print('undo_guard_tests: ALL OK')
