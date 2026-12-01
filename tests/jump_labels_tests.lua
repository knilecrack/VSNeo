-- Jump labels past the 26 lowercase keys (uppercase, then ;x two-key
-- labels), and vim.g.vsneo_jump_char_window: f/F/t/T over the whole visible
-- window. Driven over RPC like jump_macro_tests: the label prompt reads
-- typed keys.

local companion = vim.fn.fnamemodify('VSNeo_Extension/Lua/vsneo.lua', ':p')
local chan = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '-u', 'NONE', '-i', 'NONE' },
  { rpc = true })
assert(chan > 0, 'could not start child nvim')

local function req(method, ...) return vim.rpcrequest(chan, method, ...) end
local function lua(code, ...) return req('nvim_exec_lua', code, { ... }) end
-- The last non-empty label set and the last backdrop the companion pushed,
-- kept for assertions.
lua([[
  _G.pushed = {}
  vim.rpcnotify = function(_, method, items)
    if method == 'vsneo_overlay_labels' and #items > 0 then _G.pushed = items end
    if method == 'vsneo_overlay_backdrop' then _G.backdrop = items end
  end
  vim.g.vsneo_s_jump = true   -- s is Vim's own unless the rc asks
  assert(loadfile(...))(0)
]], companion)

local function fail(msg) vim.fn.jobstop(chan); error('FAILED: ' .. msg, 2) end
local function eq(actual, expected, msg)
  if not vim.deep_equal(actual, expected) then
    fail(msg .. ' (expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual) .. ')')
  end
end
local function keys(k) req('nvim_input', k); lua('vim.wait(40)') end
local function cursor() return req('nvim_win_get_cursor', 0) end
local function label_at(n)
  return lua('local l = {} for _, i in ipairs(_G.pushed) do if i[4] ~= "" then l[#l + 1] = i[4] end end return l[...]', n)
end

-- 80 x on one line: f labels the 79 after the cursor, 78 of them reachable.
req('nvim_buf_set_lines', 0, 0, -1, false, { string.rep('x', 80), 'tail' })
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('fx')
eq(label_at(1), 'a', 'nearest match takes the first lowercase label')
eq(label_at(27), 'A', 'uppercase follows the 26 lowercase labels')
eq(label_at(53), ';a', 'two-key labels follow the 52 single keys')
eq(label_at(79), vim.NIL, '78 labels in all')
keys('A')
eq(cursor(), { 1, 27 }, 'an uppercase label lands on match 27')

req('nvim_win_set_cursor', 0, { 1, 0 })
keys('fx')
keys(';')
keys('s')
eq(cursor(), { 1, 54 }, ';s lands on match 54')

req('nvim_win_set_cursor', 0, { 1, 0 })
keys('fx')
keys(';')
keys('1')
eq(cursor(), { 1, 0 }, 'the prefix and a non-label cancel')

-- s: a label that would extend the pattern is skipped in either case.
req('nvim_buf_set_lines', 0, 0, -1, false, { 'pa pa pa' })
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('sp')
eq(label_at(1), 's', 's skips the label a: pa is a match')
keys('<Esc>')

-- Window mode, flash.nvim's char mode: the motion's direction only, the
-- first match taken at once, labels on the rest, case by ignorecase.
lua('vim.g.vsneo_jump_char_window = true; vim.o.ignorecase = true')
local text = { 'one Pat', 'start here', 'two pat Pat pat', 'end' }
req('nvim_buf_set_lines', 0, 0, -1, false, text)
req('nvim_win_set_cursor', 0, { 2, 0 })
keys('fp')
eq(label_at(1), 's', 'the second match takes the first label; a is kept free')
eq(label_at(2), 'g', 'd is kept free too, and f repeats')
eq(label_at(3), vim.NIL, 'nothing above the cursor, and no label on the first match')
eq(lua('return _G.backdrop'), { 1, 0, 3, -1 }, 'the backdrop runs from the cursor to the window end')
keys('g')
eq(cursor(), { 3, 12 }, 'a label lands on its match')
keys(',')
eq(cursor(), { 3, 4 }, ', walks back as a native F: the typed case only, past the P')

-- clever-f: the motion's own key repeats, until another key is typed
req('nvim_win_set_cursor', 0, { 2, 0 })
keys('fp')
keys('f')
eq(cursor(), { 3, 8 }, 'f again goes to the next match')
keys('f')
eq(cursor(), { 3, 12 }, 'and the one after')
keys('F')
eq(cursor(), { 3, 8 }, 'F comes back one')
keys('F')
keys('F')
eq(cursor(), { 1, 4 }, 'F walks on past where the jump started')
keys('0')
keys('fo')
eq(cursor(), { 3, 2 }, 'after another key, f reads a character again: the o of two')

req('nvim_win_set_cursor', 0, { 2, 0 })
keys('tp')
keys('t')
eq(cursor(), { 3, 7 }, 't again stops one before the next match')
keys('T')
eq(cursor(), { 3, 5 }, 'T stops one after the previous match')
keys('<Esc>')

req('nvim_win_set_cursor', 0, { 2, 0 })
keys('Fp')
eq(cursor(), { 1, 4 }, 'F goes up, and a single match needs no label')
keys('f')
eq(cursor(), { 1, 4 }, 'f after F carries on upward: nothing there')
keys('F')
eq(cursor(), { 3, 4 }, 'F after F turns around')
keys('<Esc>')

req('nvim_win_set_cursor', 0, { 2, 0 })
keys('fp')
keys('j')
eq(cursor(), { 4, 2 }, 'a key that is no label runs from the first match')

req('nvim_win_set_cursor', 0, { 2, 0 })
keys('tp')
keys('<Esc>')
eq(cursor(), { 3, 3 }, 't stops one before the first match; Escape stays there')

req('nvim_win_set_cursor', 0, { 2, 0 })
keys('Fp')
eq(cursor(), { 1, 4 }, 'F goes up, and a single match needs no label')
keys("''")
eq(cursor()[1], 2, "'' comes back to the origin")

-- t and T rest beside the match on its own line: a match at that edge of
-- its line is no target. It used to be landed on itself.
req('nvim_buf_set_lines', 0, 0, -1, false, { 'start', 'pat x', 'ap' })
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('tp')
eq(cursor(), { 3, 0 }, 't passes over a match that starts its line')
keys('<Esc>')
req('nvim_buf_set_lines', 0, 0, -1, false, { 'ap', 'a pa', 'end' })
req('nvim_win_set_cursor', 0, { 3, 0 })
keys('Tp')
eq(cursor(), { 2, 3 }, 'T lands one after the match')
keys('t')
eq(cursor(), { 2, 3 }, 'and its repeat (t carries on upward) passes over a match that ends its line')
keys('<Esc>')
req('nvim_buf_set_lines', 0, 0, -1, false, { 'a p', 'pq', 'x p' })
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('tp')
eq(cursor(), { 1, 1 }, 't lands one before the match')
keys('t')
eq(cursor(), { 3, 1 }, 'and its repeat passes over a match that starts its line')
keys('<Esc>')

-- Review cases for the repeat. A ; that finds nothing must not leave the
-- state open to the next cursor move from elsewhere (a mouse click arrives
-- as a cursor set): f then asks for a character again.
req('nvim_buf_set_lines', 0, 0, -1, false, { 'one', 'two pat', 'six xix' })
req('nvim_win_set_cursor', 0, { 2, 0 })
keys('fp')
eq(cursor(), { 2, 4 }, 'the only p')
keys(';')
eq(cursor(), { 2, 4 }, '; has nowhere to go')
req('nvim_win_set_cursor', 0, { 3, 0 })
lua('vim.wait(40)')
keys('fx')
eq(cursor(), { 3, 2 }, 'after a move from elsewhere, f reads its character')
eq(req('nvim_buf_get_lines', 0, 1, 2, false)[1], 'two pat', 'and nothing ran as a command')
keys('<Esc>')

-- ; at the label prompt is the walk, and the repeat lives on after it
req('nvim_buf_set_lines', 0, 0, -1, false, text)
req('nvim_win_set_cursor', 0, { 2, 0 })
keys('fp')
keys(';')
eq(cursor(), { 3, 8 }, '; at the labels goes to the next match')
keys('f')
eq(cursor(), { 3, 12 }, 'and f still repeats')
keys('<Esc>')

-- a search that finds nothing still records its character, as Vim's f does
req('nvim_win_set_cursor', 0, { 2, 0 })
keys('fq')
eq(lua('return vim.fn.getcharsearch().char'), 'q', 'a failed f records its character')

-- matches on lines hidden in a closed fold are no targets
req('nvim_buf_set_lines', 0, 0, -1, false, { 'start', 'a p', 'b p', 'c p', 'd p' })
lua('vim.cmd("2,4fold")')
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('fp')
eq(label_at(1), 's', 'the fold line and the line after it: one label')
eq(label_at(2), vim.NIL, 'nothing inside the fold')
eq(cursor()[1], 2, 'the first landing is the line the fold shows')
keys('<Esc>')
lua('vim.cmd("normal! zE")')

-- a landing that fails (the buffer shrank under the prompt) closes the overlay
lua([[
  _G.active = nil
  local notify = vim.rpcnotify
  vim.rpcnotify = function(c, method, arg)
    if method == 'vsneo_overlay_active' then _G.active = arg end
    return notify(c, method, arg)
  end
]])
lua('vim.g.vsneo_s_jump = "words"')
req('nvim_buf_set_lines', 0, 0, -1, false, { 'alpha', 'beta' })
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('s')
req('nvim_buf_set_lines', 0, 1, 2, false, {})
keys('a')
eq(lua('return _G.active'), 0, 'the overlay closes although the landing failed')
eq(req('nvim_get_mode').mode, 'n', 'and nvim is back in normal mode')
lua('vim.g.vsneo_s_jump = true')

-- Word mode (EasyMotion-style): s labels every word start at once.
lua('vim.g.vsneo_s_jump = "words"')
req('nvim_buf_set_lines', 0, 0, -1, false, { 'alpha beta', 'gamma (delta)' })
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('s')
eq(label_at(3), 'd', 'three word starts, the one under the cursor left out')
eq(label_at(4), vim.NIL, 'no more')
keys('d')
eq(cursor(), { 2, 7 }, 'a single key lands on its word')

-- 29 targets: 25 single keys, and m becomes the prefix of the rest
req('nvim_buf_set_lines', 0, 0, -1, false, { string.rep('w ', 30) })
req('nvim_win_set_cursor', 0, { 1, 0 })
keys('s')
eq(label_at(25), 'n', 'the last single key')
eq(label_at(26), 'ma', 'then two-key labels')
keys('m')
eq(label_at(2), 's', 'after the prefix, its words show their second key')
eq(label_at(5), vim.NIL, 'and only those four stay labeled')
keys('s')
eq(cursor(), { 1, 54 }, 'ms lands on the 27th word')

req('nvim_win_set_cursor', 0, { 1, 0 })
keys('s')
keys('<Esc>')
eq(cursor(), { 1, 0 }, 'Escape cancels')
keys('s')
keys('m')
keys('1')
eq(cursor(), { 1, 0 }, 'a prefix and a key that is no label cancel')

vim.fn.jobstop(chan)
print('jump_labels_tests: ALL OK')
