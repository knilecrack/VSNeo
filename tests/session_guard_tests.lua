-- nvim 0.13's ZR / :restart / :detach / :connect would end the session Visual
-- Studio is using; the command-line window is a window Visual Studio cannot
-- show; and a put flashes like a yank (TextPutPost, 0.13 only).
--
-- Driven like production: a child nvim over RPC, keys through nvim_input.

local companion = vim.fn.fnamemodify('VSNeo_Extension/Lua/vsneo.lua', ':p')
local chan = vim.fn.jobstart({ vim.v.progpath, '--embed', '--headless', '-u', 'NONE', '-i', 'NONE' },
  { rpc = true })
assert(chan > 0, 'could not start child nvim')

local function req(method, ...) return vim.rpcrequest(chan, method, ...) end
local function lua(code, ...) return req('nvim_exec_lua', code, { ... }) end
local function fail(msg) vim.fn.jobstop(chan); error('FAILED: ' .. msg, 2) end

lua([[
  _G.yanks = {}
  vim.rpcnotify = function(_, method, payload)
    if method == 'vsneo_yank' then table.insert(_G.yanks, payload) end
  end
  assert(loadfile(...))(0)
]], companion)

local pid = req('nvim_eval', 'getpid()')
local function keys(k)
  req('nvim_input', k)
  return lua('vim.wait(30); return { vim.fn.mode(), vim.fn.winnr("$"), vim.fn.getcmdline() }')
end

-- the session survives every door out of it
for _, k in ipairs({ ':restart<CR>', ':restart!<CR>', ':detach<CR>', ':connect<CR>', 'ZR', '9ZR',
  -- the abbreviated spellings: :rest on an unmodified buffer ended the session
  ':rest<CR>', ':resta<CR>', ':restar<CR>', ':det<CR>', ':deta<CR>', ':detac<CR>',
  ':conn<CR>', ':conne<CR>', ':connec<CR>', ':w | rest<CR>' }) do
  local ok, state = pcall(keys, k)
  if not ok then fail(k .. ' ended the session: ' .. tostring(state)) end
  if req('nvim_eval', 'getpid()') ~= pid then fail(k .. ' restarted nvim') end
  if state[1] ~= 'n' then fail(k .. ' left mode ' .. state[1]) end
end

-- q: q/ q? land on the command line, with no second window
for _, k in ipairs({ 'q:', 'q/', 'q?' }) do
  local state = keys(k)
  if state[2] ~= 1 then fail(k .. ' left ' .. state[2] .. ' windows') end
  if state[1] ~= 'c' then fail(k .. ' left mode ' .. state[1] .. ', expected the command line') end
  if keys('<Esc>')[1] ~= 'n' then fail('<Esc> after ' .. k .. ' did not return to normal') end
end

-- <C-f> on the command line keeps the line
local state = keys(':abc<C-f>')
if state[1] ~= 'c' or state[2] ~= 1 or state[3] ~= 'abc' then
  fail(':abc<C-f> gave mode ' .. state[1] .. ', ' .. state[2] .. ' windows, line "' .. state[3] .. '"')
end
keys('<Esc>')

-- nor does another 'cedit' key open the window: the option is forced empty
if req('nvim_get_option_value', 'cedit', {}) ~= '' then fail("'cedit' is not empty") end

-- the neighbours of the refused spellings are still their own commands
keys(':res 10<CR>')
if req('nvim_eval', 'getpid()') ~= pid or keys('')[1] ~= 'n' then fail(':res (resize) was caught') end

-- a macro still records and stops at once
keys('qaxq')
if req('nvim_eval', 'reg_recording()') ~= '' then fail('qaxq is still recording') end
if req('nvim_eval', '@a') ~= 'x' then fail('qaxq recorded "' .. req('nvim_eval', '@a') .. '"') end

-- p flashes what it put
if req('nvim_eval', 'exists("##TextPutPost")') == 1 then
  req('nvim_buf_set_lines', 0, 0, -1, false, { 'foo bar' })
  keys('0yiw$')
  lua('_G.yanks = {}')
  keys('p')
  local got = lua('return _G.yanks')
  if #got ~= 1 then fail('p sent ' .. #got .. ' flashes') end
  local seg = got[1][1]
  if seg[1] ~= 0 or seg[2] ~= 7 or seg[3] ~= 10 then
    fail('p flashed ' .. vim.inspect(got[1]) .. ', expected { 0, 7, 10 }')
  end

  -- an empty register puts nothing and flashes nothing
  req('nvim_call_function', 'setreg', { 'a', '' })
  lua('_G.yanks = {}')
  keys('"ap')
  if #lua('return _G.yanks') ~= 0 then fail('an empty put flashed') end

  -- a block put flashes the block, not the lines between its corners
  req('nvim_buf_set_lines', 0, 0, -1, false, { 'abcd', 'efgh', 'ijkl' })
  keys('gg0l<C-v>jjly')
  lua('_G.yanks = {}')
  keys('gg0p')
  got = lua('return _G.yanks')
  local want = { { 0, 1, 3 }, { 1, 1, 3 }, { 2, 1, 3 } }
  if #got ~= 1 or not vim.deep_equal(got[1], want) then
    fail('a block put flashed ' .. vim.inspect(got) .. ', expected ' .. vim.inspect(want))
  end
end

-- a block yank flashes the block on every nvim, short lines left out
req('nvim_buf_set_lines', 0, 0, -1, false, { 'abcdef', 'x', 'ghéjkl' })
lua('_G.yanks = {}')
keys('gg03l<C-v>jjhy')
do
  local got = lua('return _G.yanks')
  -- columns 3-4 (0-based 2..4); é is two bytes, so line 3 is bytes 2..5
  local want = { { 0, 2, 4 }, { 2, 2, 5 } }
  if #got ~= 1 or not vim.deep_equal(got[1], want) then
    fail('a block yank flashed ' .. vim.inspect(got) .. ', expected ' .. vim.inspect(want))
  end
end

vim.fn.jobstop(chan)
print('session_guard_tests: ALL OK')
