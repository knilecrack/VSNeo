-- The user's config is one thing or the other: init.lua / init.vim in the
-- config directory, else the ~/.vsneorc pair. Each case needs its own nvim
-- with its own HOME and config directory, started as the extension starts
-- it (-u NORC, g:vsneo set by --cmd), so this drives children over RPC.

local companion = vim.fn.fnamemodify('VSNeo_Extension/Lua/vsneo.lua', ':p')
local root = vim.fs.normalize(vim.fn.tempname())
local children = {}

-- NvimLaunch.HideConfigDirectory, verbatim.
local HIDE_CONFIG = "lua local c = vim.fs.normalize(vim.fn.stdpath('config')):lower() "
  .. "vim.opt.rtp = vim.tbl_filter(function(d) local n = vim.fs.normalize(d):lower() "
  .. "return n ~= c and n ~= c .. '/after' end, vim.opt.rtp:get())"

local function write(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  vim.fn.writefile(lines, path)
end

--- Starts a child on a fresh home; files maps a path under it to its lines.
local function start(name, files)
  local home = root .. '/' .. name
  vim.fn.mkdir(home, 'p')
  for path, lines in pairs(files) do write(home .. '/' .. path, lines) end
  local chan = vim.fn.jobstart(
    { vim.v.progpath, '--embed', '--headless', '-u', 'NORC', '-i', 'NONE', '--cmd', 'let g:vsneo=1',
      '--cmd', HIDE_CONFIG },
    { rpc = true, env = { HOME = home, USERPROFILE = home, XDG_CONFIG_HOME = home .. '/cfg',
      XDG_DATA_HOME = home .. '/data', NVIM_APPNAME = 'vsneo' } })
  assert(chan > 0, 'could not start child nvim')
  children[#children + 1] = chan
  local function lua(code, ...) return vim.rpcrequest(chan, 'nvim_exec_lua', code, { ... }) end
  lua([[
    _G.sent = {}
    vim.rpcnotify = function(_, method, ...) _G.sent[#_G.sent + 1] = { method, ... } end
    assert(loadfile(...))(0)
  ]], companion)
  return lua
end

local function finish()
  for _, chan in ipairs(children) do vim.fn.jobstop(chan) end
  vim.fn.delete(root, 'rf')
end

local function expect(cond, msg)
  if not cond then finish() error('FAILED: ' .. msg, 2) end
end

local LAST_IMAPS = [[
  local last
  for _, n in ipairs(_G.sent) do if n[1] == 'vsneo_imaps' then last = n[2] end end
  return last or {}
]]
local function claimed(lua, lhs) return vim.tbl_contains(lua(LAST_IMAPS), lhs) end

------------------------------------------------------------------
-- init.lua present: it is the config, the rc pair is not read
------------------------------------------------------------------
local lua = start('init', {
  ['cfg/vsneo/lua/mine.lua'] = { 'return { value = 42 }' },
  -- runs after init.lua, as in Neovim: it sees the leader, and its mapping
  -- is not replaced by a companion default
  ['cfg/vsneo/plugin/mine.lua'] = {
    'vim.g.plugin_runs = (vim.g.plugin_runs or 0) + 1',
    'vim.g.plugin_saw_leader = vim.g.mapleader',
    "vim.keymap.set('n', 'K', '<Nop>', { desc = 'plugin K' })",
  },
  ['cfg/vsneo/ftdetect/zzz.vim'] = { 'au BufNewFile,BufRead *.zzz setfiletype zzzft' },
  ['cfg/vsneo/after/plugin/late.vim'] = { 'let g:after_plugin = get(g:, "plugin_runs", 0)' },
  -- a plugin outside the config: what it maps is not the user asking
  ['plug/lua/fakeplug.lua'] = {
    'return { setup = function()',
    "  vim.keymap.set('i', '<Tab>', '<C-n>')",
    "  vim.keymap.set('i', '<C-Space>', '<C-n>')",
    'end }',
  },
  ['cfg/vsneo/init.lua'] = {
    "vim.g.mapleader = ' '",
    "vim.opt.runtimepath:append(vim.env.HOME .. '/plug')",
    "require('fakeplug').setup()",
    -- lazy.nvim's packpath reset, and its install view: a float it enters
    'vim.o.packpath = vim.env.VIMRUNTIME',
    'vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true,',
    "  { relative = 'editor', row = 1, col = 1, width = 10, height = 3 })",
    'vim.o.showtabline = 2',
    "vim.o.winbar = 'bar'",
    'vim.g.init_saw_vsneo = vim.g.vsneo',
    "vim.g.init_saw_api = type(vsneo) == 'table' and type(vsneo.cmd) == 'function'",
    "vim.g.init_required = require('mine').value",
    'vim.o.wrap = true',
    "vim.o.inccommand = 'split'",
    'vim.g.snacks_scroll = true',
    'vim.g.minianimate_disable = false',
    "vim.keymap.set('n', 'gd', '<Nop>', { desc = 'mine' })",
    "vim.keymap.set('i', '<CR>', '<CR>x')",
    "vim.keymap.set('i', '<Left>', '<Esc>')",
    -- what lazy.nvim's setup does to the runtimepath
    "vim.opt.runtimepath = { vim.fn.stdpath('config'), vim.env.VIMRUNTIME }",
  },
  ['.vsneorc.lua'] = { 'vim.g.legacy_ran = 1' },
})

expect(lua('return vim.g.init_saw_vsneo') == 1, 'init.lua did not see vim.g.vsneo')
expect(lua('return vim.g.plugin_runs') == 1, 'plugin/ did not run exactly once')
expect(lua('return vim.g.plugin_saw_leader') == ' ', 'plugin/ ran before init.lua set the leader')
expect(lua('return vim.g.after_plugin') == 1, 'after/plugin/ did not run after plugin/')
expect(lua("return vim.fn.maparg('K', 'n', false, true).desc") == 'plugin K',
  "plugin/'s K lost to the companion default")
expect(lua("return vim.o.packpath:find('vsneo-data', 1, true) ~= nil"),
  "the packpath the config reset was not put back")
expect(lua("return vim.api.nvim_win_get_config(0).relative") == '', 'the current window is a float the config opened')
expect(lua('return #vim.api.nvim_list_wins()') == 1, 'a float the config opened was left open')
expect(lua('return vim.o.showtabline') == 0, "the config's showtabline survived the forced options")
expect(lua('return vim.wo.winbar') == '', "the config's winbar survived the forced options")
lua("vim.o.showtabline = 2; vim.wo.winbar = 'later'")
expect(lua('return vim.o.showtabline') == 0 and lua('return vim.wo.winbar') == '',
  'a live showtabline/winbar was not forced off')
-- set inside an autocmd, where OptionSet does not fire: bufferline on VeryLazy
lua([[vim.api.nvim_create_autocmd('User', { pattern = 'VeryLazy', once = true, callback = function()
  vim.o.showtabline = 2; vim.wo.winbar = 'lazy' end })
  vim.api.nvim_exec_autocmds('User', { pattern = 'VeryLazy' })]])
expect(lua('return vim.o.showtabline') == 0 and lua('return vim.wo.winbar') == '',
  'a showtabline/winbar set on VeryLazy (inside an autocmd) was not forced off')
expect(lua([[local b = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_call(b, function() vim.cmd('doautocmd filetypedetect BufNewFile x.zzz') end)
  return vim.bo[b].filetype]]) == 'zzzft', "the config's ftdetect/ was not loaded")
expect(lua('return vim.g.init_saw_api') == true, 'vsneo.cmd did not exist when init.lua ran')
expect(lua('return vim.g.init_required') == 42, "the config directory's lua/ is not requirable")
expect(lua('return vim.g.legacy_ran') == vim.NIL, '~/.vsneorc.lua was read beside init.lua')
expect(lua("return vim.fn.maparg('gd', 'n', false, true).desc") == 'mine',
  "init.lua's gd lost to the companion default")
expect(lua('return vim.o.wrap') == false, "init.lua's wrap survived the forced options")
expect(lua('return vim.o.inccommand') == '', "init.lua's inccommand survived the forced options")
expect(lua('return vim.g.snacks_scroll') == false and lua('return vim.g.minianimate_disable') == true,
  "init.lua's scroll animation globals survived the forced options")
-- a toggle mapping flipping a global later, with no event to catch it
lua('vim.g.minianimate_disable = false; vim.g.snacks_scroll = true; vim.wait(50)')
expect(lua('return vim.g.snacks_scroll') == false and lua('return vim.g.minianimate_disable') == true,
  'a live toggle of the scroll animation globals was not put back')
-- snacks loaded with its scroll on (a custom filter never reads the global):
-- switched off at the source once lazy.nvim has run its setup
lua([[package.loaded['snacks.scroll'] = { enabled = true, disable = function()
    package.loaded['snacks.scroll'].enabled = false end }
  vim.api.nvim_exec_autocmds('User', { pattern = 'VeryLazy' })
  vim.wait(50)]])
expect(lua("return package.loaded['snacks.scroll'].enabled") == false,
  "snacks' scroll module was not disabled after VeryLazy")
expect(lua('return vim.env.MYVIMRC'):find('init.lua', 1, true) ~= nil, '$MYVIMRC is not the init file')
expect(lua("return vim.fn.execute('messages')"):find('are not read while', 1, true) ~= nil,
  'no notice that the rc pair is ignored')

-- a config that resets the runtimepath (lazy.nvim) must not take away what
-- nvim's startup had already loaded: matchit's % calls an autoload function
lua([[
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'if (a) { b }' })
  vim.api.nvim_win_set_cursor(0, { 1, 3 })
  vim.api.nvim_feedkeys('%', 'mx', false)
]])
expect(lua('return vim.api.nvim_win_get_cursor(0)[2]') == 5,
  '% stopped working after the config reset the runtimepath')
expect(lua("return vim.o.runtimepath:find('matchit', 1, true) ~= nil"),
  "matchit's directory was not put back on the runtimepath")
expect(lua("return vim.o.runtimepath:find(vim.fn.stdpath('config'), 1, true) == 1"),
  'restored directories went ahead of what the config put first')

-- typing keys: the config's own global mapping is claimed...
expect(claimed(lua, '<CR>'), "init.lua's global imap <CR> was not claimed")
expect(claimed(lua, '<Left>'), "init.lua's imap <Left> was not claimed")
expect(not claimed(lua, '<Tab>'), "a plugin's global imap <Tab>, set up from init.lua, was claimed")
expect(not claimed(lua, '<C-Space>'), "a plugin's global imap <C-Space> (completion) was claimed")

-- ...a plugin's are not: lazily, buffer-local (autopairs' <BS>) or global
-- (cmp's <Tab>), with the pushes a lazy load triggers
lua([[
  vim.keymap.set('i', '<BS>', '<BS>', { buffer = true })
  vim.keymap.set('i', '<Tab>', function() end)
  vim.keymap.set('i', '<Del>', '<Del>')
  vim.keymap.set('i', '<F5>', '<Esc>')
  vim.cmd('doautocmd BufEnter')
]])
expect(not claimed(lua, '<BS>'), 'a later buffer-local imap <BS> was claimed')
expect(not claimed(lua, '<Tab>'), 'a later global imap <Tab> was claimed')
expect(not claimed(lua, '<Del>'), 'a later global imap <Del> was claimed')
expect(claimed(lua, '<F5>'), 'a later imap on a non-typing key must still be claimed')
expect(claimed(lua, '<CR>'), "the config's <CR> claim was lost on a later push")

-- an explicit refresh is the user asking
lua('vsneo.keymaps_refresh()')
expect(claimed(lua, '<Del>'), 'keymaps_refresh() did not take the new global imap <Del>')
expect(not claimed(lua, '<BS>'), 'keymaps_refresh() claimed a buffer-local typing key')

------------------------------------------------------------------
-- no init file: the rc pair, as before
------------------------------------------------------------------
lua = start('legacy', {
  ['.vsneorc'] = { 'let g:legacy_vim = 1' },
  ['.vsneorc.lua'] = { 'vim.g.legacy_lua = vim.g.legacy_vim + 1' },
})
expect(lua('return vim.g.legacy_lua') == 2, 'the ~/.vsneorc pair was not sourced in order')

-- re-sourcing the rc takes a new typing-key mapping, vimscript or Lua
lua([[
  vim.fn.writefile({ 'inoremap <CR> <CR><Esc>' }, vim.fn.expand('~/.vsneorc'))
  vim.fn.writefile({ "vim.keymap.set('i', '<Tab>', '<Tab>')" }, vim.fn.expand('~/.vsneorc.lua'))
  vim.cmd('source ~/.vsneorc')
  vim.cmd('source ~/.vsneorc.lua')
  vim.cmd('doautocmd BufEnter')
]])
expect(claimed(lua, '<CR>'), "a re-sourced ~/.vsneorc's imap <CR> was not claimed")
expect(claimed(lua, '<Tab>'), "a re-sourced ~/.vsneorc.lua's imap <Tab> was not claimed")
expect(lua('return vim.env.MYVIMRC') == vim.NIL, '$MYVIMRC set without an init file')

------------------------------------------------------------------
-- init.vim counts too, and a throwing config does not stop the companion
------------------------------------------------------------------
lua = start('vimscript', {
  ['cfg/vsneo/init.vim'] = { 'let g:init_vim = 1', 'set wrap', 'call NoSuchFunction()' },
})
expect(lua('return vim.g.init_vim') == 1, 'init.vim was not sourced')
expect(lua('return vim.o.wrap') == false, 'forced options skipped after a failing config')
expect(lua("return type(vsneo.keymaps_refresh)") == 'function', 'the companion stopped at the failing config')

finish()
print('user_config_tests: ALL OK')
