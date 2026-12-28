-- VSNeo's companion, running inside the embedded nvim.
--
-- Loaded from disk rather than embedded in the C# assembly. It used to be a
-- verbatim string literal, where every double quote had to be doubled - and a
-- comment mentioning E325 silently terminated the string and broke the build.
-- As a real file it gets syntax highlighting, needs no escaping, and can be
-- read on its own.
--
-- It still ships inside the VSIX beside the DLL, so it cannot drift out of step
-- with the rpcnotify contract the extension expects. This is not the user's
-- config; that is separate, opt-in (~/.vsneorc), and sourced at the bottom of
-- this file.
--
-- Receives the RPC channel id as its only argument.

local chan = ...

vim.cmd('filetype plugin indent on')

-- Visual Studio draws every character; nvim's highlighting is never seen.
-- It is not free, though: nvim still has a grid (ui_attach), redraws it on
-- every change, and computes syntax for the visible lines each time - regex
-- syntax for C# (cs.vim), Treesitter for Lua, Markdown and help - then ships
-- the resulting highlight attributes over the pipe to be skipped. Syntax is
-- off by default here for that reason. The cost is small: a few indent
-- scripts (Python's, HTML's) and matchit's % skip comments and strings only
-- when syntax is on. A ~/.vsneorc that sets g:vsneo_syntax = 1 and says
-- 'syntax on' gets it back - the rc is sourced after this line.
--
-- Treesitter needs its own switch: ftplugins start it (lua, markdown, help),
-- and starting it re-sets g:syntax_on as a side effect, so that variable
-- cannot tell "the user wants syntax" apart. Stopping it can restore legacy
-- syntax for the buffer, which is cleared again right after.
vim.cmd('syntax off')
local function syntax_stays_off(buf)
  -- 1 or true: every other switch accepts both, and vim.g.vsneo_syntax =
  -- true from a Lua rc used to do nothing.
  local s = vim.g.vsneo_syntax
  if s == 1 or s == true or not vim.api.nvim_buf_is_valid(buf) then return end
  if vim.treesitter.highlighter.active[buf] then
    pcall(vim.treesitter.stop, buf)
  end
  vim.bo[buf].syntax = ''
end
vim.api.nvim_create_autocmd('FileType', {
  callback = function(args)
    syntax_stays_off(args.buf)
    -- Again once every FileType handler has run: this one is registered
    -- before the user's config, so a config's own 'FileType * lua
    -- vim.treesitter.start()' (nvim-treesitter's main branch, LazyVim) ran
    -- after the stop above and left highlighting on for every buffer.
    vim.schedule(function() syntax_stays_off(args.buf) end)
  end,
})

-- Visual Studio decides what wraps. If nvim wrapped as well its screen
-- lines would stop matching VS's, and H, M, L and the <C-d> family are
-- all defined in screen lines - they would drift by however many lines
-- nvim thought had wrapped.
vim.o.wrap = false

-- Vertical padding is synchronized with Visual Studio's real layout. Horizontal
-- padding remains disabled: VS owns horizontal scrolling and no corresponding
-- column-offset bridge exists.
vim.o.sidescrolloff = 0

-- Visual Studio keeps its first visible line when the view changes height
-- (a resize of the window; the old showcmd margin did it on every zz), and so
-- must nvim: the default 'cursor' re-scrolls the window on every resize.
vim.o.splitkeep = 'topline'

-- Nothing draws a status line either, and every row it occupies is a row
-- the text window does not have. Measured: with ext_cmdline on, a grid of
-- 30 gives a 29-line window by default and a 30-line window with this
-- off. Zero chrome means the viewport synchroniser can pass Visual
-- Studio's visible line count straight through, and <C-d> then scrolls by
-- what you can actually see.
vim.o.laststatus = 0

-- Visual Studio's outlining regions are mirrored here as manual folds (see
-- the fold section further down): manual means nvim never invents folds of
-- its own, and level 99 means the closed state is exactly what the sync says
-- it is rather than derived from a level. Any other foldmethod would
-- recompute folds nvim-side and the two editors would fight over them.
vim.wo.foldmethod = 'manual'
vim.wo.foldlevel = 99

-- Yank and put go through the system clipboard, so Vim's registers and Visual
-- Studio's Ctrl+C / Ctrl+V are the same thing. Without this, y in visual mode
-- fills a register nothing in Visual Studio can reach, and pasting into another
-- application quietly gets whatever was there before.
--
-- Safe to set unconditionally here: has('clipboard_working') is 1 on this
-- platform. Were there no provider, every yank would raise an error message
-- instead - and nothing renders those.
if vim.fn.has('clipboard_working') == 1 then
  vim.o.clipboard = 'unnamedplus'
end

-- nvim's own insert mappings (<C-W>, <C-U>, <Tab>, <S-Tab> ship with nvim),
-- captured before the user rc is sourced: vsneo_imaps pushes only what the
-- user added or redefined, so a key is claimed from Visual Studio's insert
-- mode only for people who actually mapped it. Plugins from pack/*/start
-- are already loaded by now and count as defaults here; a :packadd from the
-- rc lands after and counts as the user's.
-- The callback rides along: nvim 0.11+ ships Lua-callback defaults (<Tab>,
-- <S-Tab>, <C-S>) with no rhs, so rhs alone read a user's own callback
-- mapping on those keys as the default. nvim_get_keymap returns the same
-- function each call, so identity tells them apart.
local default_imaps = {}
for _, m in ipairs(vim.api.nvim_get_keymap('i')) do
  default_imaps[m.lhs] = { rhs = m.rhs or '', callback = m.callback }
end

-- 'inccommand' previews :s/ by really editing the buffer and reverting it.
-- Those previews arrive as buffer events carrying a null changedtick, and
-- nothing here renders them - so at best they are RPC on every keystroke of a
-- substitution, and at worst one missed guard writes a preview into the real
-- file, where it stays: nvim's revert is not a buffer change and produces no
-- event to undo it with. BufferMirror drops null-tick events regardless; this
-- stops them being sent at all.
vim.o.inccommand = ''

-- Scroll animation plugins move nvim's own window: on <C-d> snacks.nvim's
-- scroll (on in LazyVim) puts the window back where it was and steps it
-- down on a timer. Visual Studio follows nvim's topline, so it showed the
-- steps - and here the animation stalled after the first, leaving nvim's
-- window one line on per <C-d> while its cursor went half a page: <C-d>
-- looked like it did not scroll. Visual Studio animates scrolls itself
-- (SmoothScroller). LazyVim's VS Code extra turns snacks' scroll off for
-- the same reason. Set here so nothing animates before the rc runs;
-- 070-visual.lua forces them after it, after plugins load, and against a
-- later toggle (no_scroll_animation).
vim.g.snacks_scroll = false
vim.g.minianimate_disable = true

-- No swap files, and this one is not an optimisation. Naming a buffer
-- after a real path makes nvim treat it as a real file, so it looks for a
-- swap file, and on finding one it raises the modal E325 ATTENTION
-- prompt. Nothing renders that prompt, so nvim simply stops: mode()
-- reports 'r?', a confirm query, and every keystroke is swallowed
-- answering a question nobody can see. Visual Studio owns the file and
-- its recovery story; a second one here can only deadlock us.
vim.o.swapfile = false
vim.o.backup = false
vim.o.writebackup = false

-- Belt and braces: A suppresses the swap-file ATTENTION message even if
-- something contrives to create one.
vim.opt.shortmess:append('A')
vim.api.nvim_create_autocmd('BufWriteCmd', {
  pattern = '*',
  callback = function(ev)
    vim.bo[ev.buf].modified = false
  end,
})

local group = vim.api.nvim_create_augroup('VSNeo', { clear = true })

-- Set around a cursor move Visual Studio must not echo back to its caret:
-- note_viewport clamps nvim's cursor into the window while the real caret is
-- scrolled off it, and that bookkeeping is not a motion. Consumed by the next
-- push, whichever autocmd makes it - CursorMoved may fire inside the API call
-- or on a later event-loop turn, depending on the embed.
local synthetic_cursor = false

-- Set by vsneo.set_cursor around a caret push from Visual Studio. Setting the
-- cursor scrolls nvim's window to reveal it when the target sits outside the
-- window, and that scroll is transitional - the topline Visual Studio is
-- actually showing arrives through note_viewport a moment later. While set,
-- push() reports -1 as the topline: "no scroll information in this push".
local scroll_silent = false

-- Set when set_cursor did scroll nvim's window: over RPC the CursorMoved and
-- WinScrolled pushes of that move fire after the call has returned, outside
-- scroll_silent, and reported the transitional topline anyway - a click in a
-- view scrolled away from nvim's window, or a debugger step to a line outside
-- it, moved the view to wherever nvim had centred (issue 159). Pushes report
-- no topline until Visual Studio places the window (note_viewport,
-- set_topline, visual_select) or the user types a key, whose scroll is real.
local quiet_top = false

-- vim.g.vsneo_viewport_owner = 'vs' (experimental, issue 159): Visual Studio
-- alone moves the view. nvim's window follows it one way (note_viewport) and
-- its topline is reported only after a command whose whole point is to
-- scroll - <C-d>/<C-u>/<C-f>/<C-b>/<C-e>/<C-y>, zz/zt/zb and friends, the
-- page keys - flagged per key by viewport.cmd below. A motion that leaves the
-- window (j at the edge, G, n) reports no topline: Visual Studio reveals the
-- caret itself, with the 'scrolloff' padding, and centres a far jump.
-- owner: the flag as last sent to the extension (send_scrolloff: startup,
-- :source, BufWinEnter). Latched, never read live: both halves must change
-- mode together, or one reports toplines the other applies unguarded.
-- cmd: true from a scroll command's last key until the next key; pushes in
-- between report a topline Visual Studio has not set or heard (vs_top) even
-- when it owns the viewport. Only a changed one: cmd outlives its command,
-- and the push after Visual Studio's own note_viewport echoed that topline
-- back, which cut a wheel glide short.
-- native: this nvim has the window option 'followcursor' (proposed upstream,
-- see docs/experiments.md). With it, 'nofollowcursor' while Visual Studio
-- owns the viewport means nvim's window never scrolls by itself: only scroll
-- commands move it, so every topline change is reported and viewport.cmd's
-- key list is not needed; note_viewport places the window and the cursor
-- exactly, the cursor off screen included.
local viewport = { cmd = false, owner = false }
viewport.native = pcall(vim.api.nvim_get_option_info2, 'followcursor', {})
function viewport.vs_owns()
  return viewport.owner
end
-- Keeps the current window's 'followcursor' in step with the owner flag.
-- Called on every state push: reading a window option is cheap, and the
-- flag can change at any :source.
function viewport.sync_option()
  if not viewport.native then return end
  local want = not viewport.vs_owns()
  if vim.wo.followcursor ~= want then vim.wo.followcursor = want end
end
-- Whether this push reports nvim's topline (see push): with 'nofollowcursor'
-- any change Visual Studio did not make itself (vs_top) is a scroll command.
function viewport.native_owned()
  return viewport.native and viewport.vs_owns()
end

-- The first visible line (1-based) Visual Studio last put nvim's window at
-- (set_cursor, set_topline, note_viewport). note_viewport's topline guard
-- accepts it beside the one Visual Studio last heard reported: the report of
-- this one may still be on the wire, and set_cursor's is never sent.
local vs_top = nil

-- Called after every write the mirror makes for Visual Studio, with the
-- buffer and its changedtick before and after. Assigned in the dot-repeat
-- section, which has to tell those writes from changes nvim made itself.
local mirror_wrote = nil

-- Called when a change happens that the dot-repeat capture never sees as
-- one: a Visual Studio operator (vsneo.operator) runs as g@, which moves no
-- changedtick, and its edit comes back as a mirror write - so the insert
-- change before it stayed current, and . replayed that instead of gc.
-- Assigned in the dot-repeat section; forgetting the change hands . back to
-- native redo, which holds the g@.
local dot_forget = nil

-- Fold mirroring. Visual Studio's outlining regions are recreated here as
-- manual folds, and the closed state is kept identical on both sides. This is
-- the last agreed state as a flat {start, end, closed} triple list (1-based
-- lines, closed a boolean) - the echo guard: a push that changes nothing is
-- dropped, whichever side it originated from.
local agreed_folds = {}

-- Set when a whole-buffer replacement may have left manual folds behind that
-- agreed_folds no longer describes (nvim keeps them when the line count is
-- unchanged). The next folds_set rebuilds even if its list is empty and so
-- compares equal to the reset one; apply_folds clears it.
local folds_dirty = false

-- changedtick at the last agreed-state sync. Line edits shift every fold
-- (both sides track them), but this list's boundaries stay where they were,
-- so comparing after an edit reports phantom opens and deletes - an edit
-- above a collapsed region expanded it. Detection stays silent until Visual
-- Studio's debounced resync refreshes the boundaries (and this tick).
local agreed_tick = -1

local function folds_equal(list)
  if #list ~= #agreed_folds then return false end
  for i = 1, #list do
    if list[i] ~= agreed_folds[i] then return false end
  end
  return true
end

local function expected_foldlevel(line, list)
  local level = 0
  for i = 1, #list, 3 do
    if list[i] <= line and list[i + 1] >= line then level = level + 1 end
  end
  return level
end

-- Whether nvim still has the agreed fold boundaries. An agreed list can
-- outlive the folds themselves: a whole-buffer replacement (a re-prime, a
-- reload) drops nvim's manual folds with the lines, and an identical push
-- afterwards used to be skipped as "nothing changed" - Visual Studio with
-- outlining, nvim with no folds, until the regions happened to change.
local function folds_exist(list)
  for i = 1, #list, 3 do
    local s, e = list[i], list[i + 1]
    for _, line in ipairs({ s - 1, s, e, e + 1 }) do
      if line >= 1 and line <= vim.api.nvim_buf_line_count(0)
          and vim.fn.foldlevel(line) ~= expected_foldlevel(line, list) then
        return false
      end
    end
  end
  return true
end

-- Whether the region starting at s is closed, as far as nvim can say.
-- foldclosed(s) names the OUTERMOST closed fold containing s: -1 when none,
-- s when this region is the closed one, an earlier line when an ancestor
-- is closed and this region is merely hidden inside it - and then its own
-- state is unobservable, so the caller's last known state stands. Reading
-- "~= -1" as closed was what reported every region inside a collapsed
-- namespace as collapsed, and Visual Studio obliged - and expanding the
-- namespace again showed every block in it collapsed.
-- The fold's last line for a region ending at e. Visual Studio's regions
-- start and end mid-line, so a block ending in '}' and the next one starting
-- on that same line ('} else {', '} catch {', '}).Then(() => {') both claim
-- it. nvim's folds are whole lines and cannot overlap that way: the two
-- folds tangled, closing one closed both, and j/k could not get past. The
-- earlier region stops a line short instead - which is also what Visual
-- Studio shows, since a collapsed 'if { ... }' leaves '} else {' visible.
-- starts maps a start line to the largest end of the regions starting there.
local function fit_end(s, e, starts)
  local later = starts[e]
  if later ~= nil and later > e and e - 1 >= s then return e - 1 end
  return e
end

local function starts_of(list)
  local starts = {}
  for i = 1, #list, 3 do
    local s, e = list[i], list[i + 1]
    if starts[s] == nil or e > starts[s] then starts[s] = e end
  end
  return starts
end

-- The line a fitted region gave up: region start -> its original last line.
-- In Visual Studio that line is part of the collapsed line while the region
-- is collapsed - the collapse runs into its middle and the rest is drawn
-- after the '...'. nvim shows it as a line of its own, so a j from the
-- header landed there, Visual Studio found the caret inside collapsed text
-- and snapped it back to the header: j could never pass. While the region
-- is closed, the cursor is not allowed to rest on that line (see push).
local shared_line = {}

-- In place: every region's end fitted against the starts of the others.
local function fit_ends(list)
  local starts = starts_of(list)
  shared_line = {}
  for i = 1, #list, 3 do
    local fitted = fit_end(list[i], list[i + 1], starts)
    if fitted ~= list[i + 1] then shared_line[list[i]] = list[i + 1] end
    list[i + 1] = fitted
  end
  return list
end

-- The closed region whose shared line `line` is, or nil.
local function closed_region_sharing(line)
  for s, raw_end in pairs(shared_line) do
    if raw_end == line and vim.fn.foldclosed(s) == s then return s end
  end
  return nil
end

-- Called with the cursor's previous line before a state push. Moving down
-- onto a collapsed region's shared line goes on to the line after it;
-- moving up onto it goes to the region's header, where Visual Studio's
-- caret sits. Visual Studio never sees the shared line as a cursor line.
local pushed_line = 0
local function step_off_shared_line()
  local cur = vim.api.nvim_win_get_cursor(0)
  local line = cur[1]
  local s = closed_region_sharing(line)
  if s == nil then pushed_line = line return end
  local target
  if line > pushed_line and line < vim.api.nvim_buf_line_count(0) then
    target = line + 1
  else
    target = s
  end
  pcall(vim.api.nvim_win_set_cursor, 0, { target, cur[2] })
  pushed_line = target
end

-- Whether the region [s, e] is closed in nvim. Hidden inside a closed fold
-- it keeps the state it was known to have - an ancestor starting above s,
-- or a larger fold starting on the same line. A shorter closed fold on that
-- line (e given) does not make this one closed.
local function region_state(s, known, e)
  local fc = vim.fn.foldclosed(s)
  if fc == -1 then return false end
  if fc ~= s then return known end
  if e == nil then return true end
  local ce = vim.fn.foldclosedend(s)
  if ce > e then return known end
  return ce == e
end

-- Closes the region [s, e] and nothing around it; true when nvim had no
-- such fold and it was created. A level at a time until the closed fold
-- reaches e: 'foldclose!' closes every fold containing s, the enclosing
-- class and namespace included, and one 'foldclose' closes the innermost
-- fold at s, which can be a shorter one starting on the same line - a
-- one-line fold never even shows closed ('foldminlines'), so j walked into
-- lines Visual Studio had hidden.
local function close_region(s, e)
  local fc = vim.fn.foldclosed(s)
  -- Hidden under an ancestor that is closed already: nothing to do.
  if fc ~= -1 and fc ~= s then return false end
  if e - s < vim.wo.foldminlines then
    -- Never shows closed, whatever is done to it.
    if fc == -1 then pcall(vim.cmd, s .. 'foldclose') end
    return false
  end
  for _ = 1, vim.fn.foldlevel(s) do
    fc = vim.fn.foldclosed(s)
    if fc ~= -1 and (fc ~= s or vim.fn.foldclosedend(s) >= e) then break end
    pcall(vim.cmd, s .. 'foldclose')
  end
  fc = vim.fn.foldclosed(s)
  if fc == s and vim.fn.foldclosedend(s) >= e then return false end
  -- nvim has no fold from s reaching e (Roslyn materialises a new method's
  -- region after the resync; a user fold arrives through here alone). The
  -- levels ran out into the enclosing fold, which starts above s: reopen
  -- it. Then create the region; ':fold' makes it closed.
  if fc ~= -1 and fc ~= s then vim.cmd(s .. 'foldopen') end
  vim.cmd(s .. ',' .. e .. 'fold')
  return true
end

-- Fold RPCs are sent around buffer switches; applying another document's
-- folds would corrupt this window's set until the next full sync. Compared
-- case-insensitively and slash-agnostically, matching the extension's own
-- path normalization.
local function normalize_path(p)
  return tostring(p):gsub('/', '\\'):lower()
end

local function for_current_buffer(path)
  if path == nil or path == '' then return false end
  return normalize_path(vim.api.nvim_buf_get_name(0)) == normalize_path(path)
end

-- nvim has no fold-changed event, so every push compares the actual state of
-- the agreed folds against the agreed copy: opened, closed, and deleted (zd)
-- all show up here with no per-command interception. The folds that still
-- EXIST are reported as {start, end, closed} triples; Visual Studio
-- reconciles its outlining from the list (a missing user fold means zd -
-- remove the region; a missing language fold means expand only). Its
-- answering fold pushes compare equal against the updated agreed copy and
-- no-op.
-- Diagnostics into %TEMP%\vsneo.log ("nvim: ..."): for the fold state that
-- changes only live, never headless. The last keys nvim received ride
-- along, since a key is the usual reason a fold opened or closed.
local diag_keys = {}
vim.on_key(function(_, typed)
  local k = typed ~= nil and typed ~= '' and typed or nil
  if not k then return end
  diag_keys[#diag_keys + 1] = vim.fn.keytrans(k)
  if #diag_keys > 12 then table.remove(diag_keys, 1) end
end)

local function diag(msg)
  pcall(vim.rpcnotify, chan, 'vsneo_log', msg .. '  [mode ' .. vim.api.nvim_get_mode().mode
    .. ', cursor ' .. vim.fn.line('.') .. ', keys ' .. table.concat(diag_keys, '') .. ']')
end


local function detect_fold_changes()
  if #agreed_folds == 0 then return end
  if vim.b.changedtick ~= agreed_tick then return end
  local actual = {}
  local kept = {}
  local changed = false
  for i = 1, #agreed_folds, 3 do
    local s, e, closed = agreed_folds[i], agreed_folds[i + 1], agreed_folds[i + 2]
    local exists = vim.fn.foldlevel(s) > 0
    -- A region hidden inside a closed ancestor keeps its agreed state: the
    -- user cannot have changed what they cannot see, and reporting it
    -- closed collapsed every block inside a collapsed namespace.
    local is_closed = exists and region_state(s, closed, e)
    if exists then
      actual[#actual + 1] = s
      actual[#actual + 1] = e
      actual[#actual + 1] = is_closed
      kept[#kept + 1] = s
      kept[#kept + 1] = e
      kept[#kept + 1] = is_closed
    end
    if not exists or is_closed ~= closed then
      changed = true
      diag(('fold %d-%d %s (agreed %s, foldclosed %d, foldlevel %d)'):format(
        s, e, not exists and 'vanished' or (is_closed and 'closed' or 'opened'),
        tostring(closed), vim.fn.foldclosed(s), vim.fn.foldlevel(s)))
    end
  end
  if changed then
    agreed_folds = kept
    agreed_tick = vim.b.changedtick
    vim.rpcnotify(chan, 'vsneo_folds_changed', actual)
  end
end

------------------------------------------------------------------
-- Region text objects and motions over Visual Studio's outlining regions
--
-- The regions mirrored in as folds are the language service's: methods,
-- classes, namespaces, blocks, #regions. That makes them a free, exact,
-- language-agnostic structure to move over - what nvim-treesitter-
-- textobjects gives Neovim users, without a grammar. The innermost region
-- containing the cursor is "a region"; a count asks for an outer one
-- (2ar: the region around that). ir is the region without its first and
-- last line (a method without its signature and closing brace). ]r / [r go
-- to the next / previous region start, ]R / [R to a region end. Linewise,
-- like the regions themselves.
------------------------------------------------------------------

-- Empty while the buffer has moved on from the last agreed boundaries - the
-- gate detect_fold_changes uses. An edit shifts every region below it, but
-- the agreed list keeps the old lines until Visual Studio resends it (400 ms
-- after editing pauses), and dar right after an o or dd took the lines where
-- the method used to be. ponytail: refuses for that window rather than
-- tracking the shift; extmarks on the agreed boundaries would close it.
local function regions_sorted()
  local out = {}
  if vim.b.changedtick ~= agreed_tick then
    if #agreed_folds > 0 then
      vim.api.nvim_echo({ { 'VSNeo: regions are being re-read after the edit - try again in a moment',
        'WarningMsg' } }, false, {})
    end
    return out
  end
  -- Visual Studio's own end, not the fitted one: a region ending on the next
  -- one's header line (`} else {`) is a line shorter as a fold, and ir left
  -- its last body line behind.
  for i = 1, #agreed_folds, 3 do
    local s = agreed_folds[i]
    out[#out + 1] = { s = s, e = shared_line[s] or agreed_folds[i + 1] }
  end
  table.sort(out, function(a, b)
    if a.s ~= b.s then return a.s < b.s end
    return a.e > b.e
  end)
  return out
end

-- The depth-th region containing line, innermost first.
local function region_around(line, depth)
  local containing = {}
  for _, r in ipairs(regions_sorted()) do
    if r.s <= line and line <= r.e then containing[#containing + 1] = r end
  end
  table.sort(containing, function(a, b) return (a.e - a.s) < (b.e - b.s) end)
  return containing[depth]
end

local function select_region(inner)
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local r = region_around(line, vim.v.count1)
  if not r then return end
  local s, e = r.s, r.e
  if inner then
    if e - s < 2 then return end   -- nothing between the header and the end
    s, e = s + 1, e - 1
  end
  -- The text-object technique: in charwise or blockwise visual, V switches
  -- the kind to linewise; in operator-pending it starts a linewise visual
  -- the operator then applies to. Then the anchor is moved with o, never
  -- an Escape - leaving and re-entering visual from inside a mapping does
  -- not survive feedkeys.
  if vim.api.nvim_get_mode().mode ~= 'V' then vim.cmd('normal! V') end
  vim.api.nvim_win_set_cursor(0, { s, 0 })
  vim.cmd('normal! o')
  vim.api.nvim_win_set_cursor(0, { e, 0 })
end

local function region_motion(forward, to_end)
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local count = vim.v.count1
  local targets = {}
  for _, r in ipairs(regions_sorted()) do
    targets[#targets + 1] = to_end and r.e or r.s
  end
  table.sort(targets)
  local picked, seen = nil, 0
  if forward then
    for _, l in ipairs(targets) do
      if l > line then
        seen = seen + 1
        if seen == count then picked = l break end
      end
    end
  else
    for i = #targets, 1, -1 do
      local l = targets[i]
      if l < line then
        seen = seen + 1
        if seen == count then picked = l break end
      end
    end
  end
  if not picked then return end
  -- Linewise under an operator (d]r takes whole lines, as ]] does in
  -- practice), and a jumplist entry so '' comes back.
  if vim.api.nvim_get_mode().mode == 'no' then vim.cmd('normal! V') end
  vim.cmd("normal! m'")
  vim.api.nvim_win_set_cursor(0, { picked, 0 })
  vim.cmd('normal! ^')
end

vim.keymap.set({ 'x', 'o' }, 'ar', function() select_region(false) end,
  { desc = 'a region (VS outlining)' })
vim.keymap.set({ 'x', 'o' }, 'ir', function() select_region(true) end,
  { desc = 'inner region (VS outlining)' })
vim.keymap.set({ 'n', 'x', 'o' }, ']r', function() region_motion(true, false) end,
  { desc = 'next region start' })
vim.keymap.set({ 'n', 'x', 'o' }, '[r', function() region_motion(false, false) end,
  { desc = 'previous region start' })
vim.keymap.set({ 'n', 'x', 'o' }, ']R', function() region_motion(true, true) end,
  { desc = 'next region end' })
vim.keymap.set({ 'n', 'x', 'o' }, '[R', function() region_motion(false, true) end,
  { desc = 'previous region end' })

-- A full fold rebuild is 'normal! zE' plus :fold commands - normal-mode
-- commands. Visual Studio's resync is debounced (FoldSynchronizer, 400 ms),
-- so it routinely arrives while nvim is still in insert mode: Enter inside
-- an outlining region shifts the region's end line, and the resync follows
-- the edit. Running :normal! over RPC while nvim is in insert flaps the
-- mode i -> n -> i, and ModeChanged fires on the way out but NOT on the way
-- back, so the last state push says "n" while nvim is actually back in
-- insert. The extension's mode cache then sticks at Normal until the next
-- keystroke - wrong badge, block caret (VS overtype), and an open nvim->VS
-- caret gate that snaps the caret onto nvim's lagging cursor. The rebuild
-- defers to the return to normal mode instead.
local pending_folds = nil   -- { buf = <bufnr>, list = { s, e, closed, ... }, tick = <changedtick> }

-- tick: the changedtick the list's boundaries were true at - now, unless the
-- list waited out an insert session (pending_folds). Stamped with the tick at
-- apply time, a deferred list read as current after edits typed since, and
-- dar right after <Esc> took lines those edits had shifted.
local function apply_folds(list, tick)
  folds_dirty = false
  local view = vim.fn.winsaveview()
  vim.cmd('normal! zE')
  -- Created open: ':fold' makes a closed fold, and a region created while
  -- its parent is closed does not nest under it. Every region is opened
  -- right after creation (ancestors included - nothing is closed yet).
  -- A list deferred through pending_folds can outlive lines deleted during
  -- insert: clamp to the buffer, and pcall each region so one bad range
  -- (E16) cannot leave every fold gone after the zE above.
  local last = vim.api.nvim_buf_line_count(0)
  for i = 1, #list, 3 do
    if list[i + 1] > last then list[i + 1] = last end
    local s, e = list[i], list[i + 1]
    if s <= last and e >= s then
      pcall(vim.cmd, s .. ',' .. e .. 'fold')
      pcall(vim.cmd, s .. 'foldopen!')
    end
  end
  -- Then the closed ones closed innermost first: a region is the deepest
  -- open fold containing its own first line as long as its descendants are
  -- already closed or do not start there, so one level of 'foldclose' at
  -- that line closes exactly it - never an ancestor.
  local closed = {}
  for i = 1, #list, 3 do
    if list[i + 2] and list[i + 1] >= list[i] and list[i] <= last then closed[#closed + 1] = i end
  end
  table.sort(closed, function(a, b) return (list[a + 1] - list[a]) < (list[b + 1] - list[b]) end)
  for _, i in ipairs(closed) do
    pcall(close_region, list[i], list[i + 1])
  end
  vim.fn.winrestview(view)
  -- nvim cannot close everything Visual Studio can (a one-line fold never
  -- closes: 'foldminlines'), so the agreed copy records the state nvim
  -- actually reached, not the requested one - otherwise every push would
  -- detect the unreachable closed state as a change and ping VS forever. A
  -- region hidden inside a closed ancestor keeps the requested state.
  for i = 1, #list, 3 do
    list[i + 2] = region_state(list[i], list[i + 2], list[i + 1])
  end
  agreed_folds = list
  agreed_tick = tick or vim.b.changedtick
end

-- The deferred rebuild: on any transition back to normal mode, apply the
-- stashed list. A pending list whose buffer is no longer showing is dropped -
-- Visual Studio pushes a fresh full folds_set for whatever document it shows.
vim.api.nvim_create_autocmd('ModeChanged', {
  group = group,
  pattern = '*:*',
  callback = function()
    if pending_folds == nil then return end
    if vim.api.nvim_get_mode().mode:sub(1, 1) ~= 'n' then return end
    local pending = pending_folds
    pending_folds = nil
    if vim.api.nvim_get_current_buf() ~= pending.buf then return end
    apply_folds(pending.list, pending.tick)
  end,
})

-- True from the n:no transition until the operator-pending mode is left.
-- An autocmd that runs while an operator waits for its motion reads the mode
-- as plain 'n' - nvim_get_mode() and mode(1) both - so a push from CursorMoved
-- (the viewport sync moves the cursor, and the old showcmd margin appearing
-- after `c` resized the view just such a moment later) told the extension that
-- normal mode was back while nvim still held the operator. A click then took
-- the plain-click path, moved the operator's end, and `k` ran it over a range
-- nobody typed: the line disappeared. Created before the push autocmds, so
-- the flag is current when a ModeChanged push reads it.
local op_pending = false
vim.api.nvim_create_autocmd('ModeChanged', {
  group = group,
  pattern = '*:*',
  callback = function()
    op_pending = vim.v.event.new_mode:sub(1, 2) == 'no'
  end,
})

local function push()
  detect_fold_changes()
  if vim.api.nvim_get_mode().mode:sub(1, 1) == 'n' then step_off_shared_line() end
  local ok, pos = pcall(vim.api.nvim_win_get_cursor, 0)
  if not ok then return end

  local syn = synthetic_cursor
  synthetic_cursor = false

  local m = vim.api.nvim_get_mode().mode
  if m == 'n' and op_pending then m = 'no' end
  local kind = m:sub(1, 1)

  -- The other end of a visual selection. Vim keeps it in the 'v' mark,
  -- and it is the half Visual Studio cannot infer: the cursor alone says
  -- where the selection ends but nothing about where it began, so without
  -- this the mode changes and nothing appears selected.
  local aline, acol = -1, -1
  if kind == 'v' or kind == 'V' or kind == '\22'
     or kind == 's' or kind == 'S' or kind == '\19' then
    local v = vim.fn.getpos('v')
    aline, acol = v[2] - 1, v[3] - 1   -- 1-based line, 1-based byte column
  end

  -- In blockwise visual, $ reaches the end of EVERY line, which no rectangle
  -- can describe. Vim records that state as curswant == v:maxcol, so the
  -- extension can draw the ragged block instead of the corner-to-corner box.
  local to_eol = kind == '\22' and vim.fn.getcurpos()[5] == vim.v.maxcol

  -- row is 1-based from nvim and 0-based everywhere in the extension;
  -- col is already a 0-based byte offset, which is what ColumnMapper wants.
  -- line('w0') is the first visible line: zz, zt, zb and <C-e> move only
  -- this and never the cursor, so without it they are invisible.
  viewport.sync_option()
  local w0 = -1
  if scroll_silent or quiet_top then
    w0 = -1
  elseif viewport.vs_owns() then
    -- A topline Visual Studio has not set or heard yet, once. With
    -- 'nofollowcursor' nvim's window moves only for a scroll command; without
    -- it, only the pushes after a scroll command's key count (viewport.cmd).
    if viewport.native or viewport.cmd then
      local top = vim.fn.line('w0')
      if top ~= vs_top then
        vs_top = top
        w0 = top - 1
      end
    end
  else
    w0 = vim.fn.line('w0') - 1
  end
  vim.rpcnotify(chan, 'vsneo_state',
    m, pos[1] - 1, pos[2], w0, aline, acol, to_eol, syn)
end

-- Buffer identity rides ahead of the state push below: same-event autocmds
-- fire in creation order, so this one is created first, and msgpack-rpc
-- keeps the notification order on the wire. The extension needs it because
-- nvim can move its own window without Visual Studio asking - a file-mark
-- jump ('0-'9, 'A-'Z), :b, gf - and every cursor and
-- scroll report after that moment describes a buffer that is not on screen.
-- The extension's answer is to snap the window back (TextViewCreationListener);
-- Visual Studio owns which document is shown.
vim.api.nvim_create_autocmd('BufEnter', {
  group = group,
  callback = function()
    vim.rpcnotify(chan, 'vsneo_buf_enter', vim.api.nvim_buf_get_name(0))
    -- The agreed fold state belongs to the buffer that was just left;
    -- compared against the new one it produces phantom fold reports and
    -- swallows legitimate closes. Manual folds are window-local and do not
    -- survive the switch either, so nothing is lost: Visual Studio pushes a
    -- full folds_set for every document it shows. Resetting here - ahead of
    -- the push autocmd below, which runs detect_fold_changes - keeps the
    -- stale list from ever participating.
    agreed_folds = {}
    agreed_tick = -1
    pending_folds = nil
  end,
})

-- The buffer current at install time never fired the autocmd; report it so
-- the hub's idea of the shown buffer is never a stale null.
vim.rpcnotify(chan, 'vsneo_buf_enter', vim.api.nvim_buf_get_name(0))

vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'BufEnter', 'WinScrolled' }, {
  group = group,
  callback = push,
})

-- ModeChanged matches against 'old:new', so it needs its own pattern.
vim.api.nvim_create_autocmd('ModeChanged', {
  group = group,
  pattern = '*:*',
  callback = push,
})

-- nvim 0.13: zq{motion} (multicursor placement) fires ModeChanged into
-- operator-pending (n:no) and none back out when it completes, so
-- op_pending - and the mode every push reports - stayed 'no' until the next
-- real mode change: clicks sent <Esc>, the caret echo stood down, the badge
-- was wrong. CmdAtom runs once an action has completed, when nvim_get_mode
-- is the truth: a stale flag is cleared there and the state pushed once.
if vim.fn.exists('##CmdAtom') == 1 then
  vim.api.nvim_create_autocmd('CmdAtom', {
    group = group,
    callback = function()
      if op_pending and vim.api.nvim_get_mode().mode:sub(1, 2) ~= 'no' then
        op_pending = false
        push()
      end
    end,
  })
end

-- Every <Esc> ends with a push, whether or not it changed anything. The
-- extension's mode cache only moves when a push arrives, and a push only
-- comes from a mode change or a cursor move - so a cache that ever read
-- Insert while nvim sat in normal could not be repaired by Escape: nvim had
-- nothing to leave, fired no ModeChanged, and every key after it kept
-- passing through as typed text ('.' inserting a dot, Escape "doing
-- nothing"). Scheduled, so it reports the state after the key was
-- processed; the extension drops a push that changes nothing, so the
-- normal case costs one notification per Escape.
-- In a block, with esc_key: the main chunk is at Lua's 200-local limit.
do
  local esc_key = vim.api.nvim_replace_termcodes('<Esc>', true, false, true)

  -- The keys that scroll the window as their purpose (see viewport.vs_owns).
  -- on_key sees them after mapping, so a config's `<C-d>zz` counts too.
  local scroll_keys = {}
  for _, k in ipairs({ '<C-d>', '<C-u>', '<C-f>', '<C-b>', '<C-e>', '<C-y>',
                       '<PageUp>', '<PageDown>', '<S-Up>', '<S-Down>' }) do
    scroll_keys[vim.api.nvim_replace_termcodes(k, true, false, true)] = true
  end
  -- After z: zz zt zb, z<CR> z. z-, z+ z^.
  local z_scroll = { z = true, t = true, b = true, ['\r'] = true,
                     ['.'] = true, ['-'] = true, ['+'] = true, ['^'] = true }
  local after_z = false
  -- Keys whose next key is an argument, not a command: fz, mz, 'z, "z, @z,
  -- ]z, <C-w>z must not arm after_z, or the t, b, -, + or ^ typed next was
  -- taken for a scroll command.
  local takes_arg = {}
  for _, k in ipairs({ 'f', 'F', 't', 'T', 'r', 'm', "'", '`', '"', '@', '[', ']', '<C-w>' }) do
    takes_arg[vim.api.nvim_replace_termcodes(k, true, false, true)] = true
  end
  local argument = false
  -- ... unless the key is itself the second key of a command: after g only
  -- ' ` and r take one (gt, gf, gm, g] do not), and after i or a in visual
  -- or operator-pending mode it names a text object (di", yi', vi[, dit).
  -- Armed there, the z of the zz typed next was swallowed as an argument and
  -- the second z read as the start of a z command.
  local after_g, object = false, false
  local g_arg = { ["'"] = true, ['`'] = true, r = true }

  -- Classifies one key, as on_key sees it, before nvim acts on it.
  local function note_scroll_key(key)
    local mode = vim.api.nvim_get_mode().mode
    local k = mode:sub(1, 1)
    if k ~= 'n' and k ~= 'v' and k ~= 'V' and k ~= '\22' then
      viewport.cmd, after_z, argument, after_g, object = false, false, false, false, false
      return
    end
    if argument then
      viewport.cmd, after_z, argument, after_g, object = false, false, false, false, false
      return
    end
    viewport.cmd = scroll_keys[key] == true or (after_z and z_scroll[key] == true)
    -- q takes a register only when it starts a recording.
    local arms = takes_arg[key] == true or (key == 'q' and vim.fn.reg_recording() == '')
    if object then
      arms = false
    elseif after_g then
      arms = g_arg[key] == true
    end
    argument = not after_z and arms
    local second = after_z or after_g or object
    after_z = not second and key == 'z'
    after_g = not second and key == 'g'
    object = not second and (key == 'i' or key == 'a') and (k ~= 'n' or mode:sub(1, 2) == 'no')
  end

  -- Cancelling a search puts nvim's cursor and window back where they were.
  -- No scroll key does that, so the restore is reported once: without it
  -- Visual Studio re-placed the old line itself, centred or at an edge.
  vim.api.nvim_create_autocmd('CmdlineLeave', {
    group = group,
    pattern = { '/', '?' },
    callback = function()
      if vim.v.event.abort and viewport.vs_owns() then
        vs_top = nil
        viewport.cmd = true
      end
    end,
  })

  vim.on_key(function(key, typed)
    if typed ~= nil and typed ~= '' then quiet_top = false end   -- see quiet_top
    note_scroll_key(key)
    if key == esc_key then vim.schedule(push) end
  end, vim.api.nvim_create_namespace('vsneo_esc_push'))
end

push()

------------------------------------------------------------------
-- Running Visual Studio commands from Vim mappings.
--
-- This is the point of keeping VS as the editor. Roslyn already knows
-- where a symbol is defined across projects and assemblies; Vim's own
-- gd is a same-file text search that would be strictly worse here. So
-- the familiar keys are wired to the real thing.
--
-- vsneo.cmd runs any command by the name shown in
-- Tools > Options > Keyboard, so anything Visual Studio can do is
-- reachable from a mapping:
--
--   vim.keymap.set('n', '<leader>b', function()
--     vsneo.cmd('Build.BuildSolution')
--   end)
------------------------------------------------------------------
-- The jump mark ('') for a command that moves the caret Visual Studio-side.
-- :normal! over RPC flaps insert mode (i -> n -> i, with ModeChanged firing only
-- on the way out), so a mapping that calls this from insert would leave the
-- extension's mode cache at Normal. Skipped outside normal mode, as
-- SeekyCommands.RecordJump does.
local function record_jump()
  if vim.api.nvim_get_mode().mode == 'n' then vim.cmd("normal! m'") end
end

-- The line n screen rows below (n > 0) or above (n < 0) line l, a closed fold
-- counting as one row - the way the window, and Visual Studio's collapsed
-- regions that the folds mirror, count them. Stops at the buffer's ends.
local function rows_from(l, n)
  local last = vim.fn.line('$')
  local step = n > 0 and 1 or -1
  for _ = 1, math.abs(n) do
    local edge = step > 0 and vim.fn.foldclosedend(l) or vim.fn.foldclosed(l)
    if edge ~= -1 then l = edge end
    if (step > 0 and l >= last) or (step < 0 and l <= 1) then break end
    l = l + step
  end
  local start = vim.fn.foldclosed(l)
  return start ~= -1 and start or l
end

-- The Visual Studio operator armed by the key just typed (fresh while its
-- motion is owed), and the one that last ran. A dot replay runs g@ without
-- the mapping, so it takes `ran`: an armed operator abandoned with <Esc>
-- (gcj, then gs<Esc>, then .) used to make . run the abandoned command.
local vs_op = { armed = nil, ran = nil, fresh = false }

-- Leaving operator-pending ends the arming, run or abandoned. Scheduled: the
-- operatorfunc of a completed operator runs within the same key, first.
vim.api.nvim_create_autocmd('ModeChanged', {
  group = group,
  pattern = 'no*:*',
  callback = function() vim.schedule(function() vs_op.fresh = false end) end,
})

_G.vsneo = {
  channel = chan,

  -- A Visual Studio command as a Vim operator: gcap, gcc, =i{, ==. The
  -- returned function is an expr mapping's rhs; it arms the operatorfunc
  -- and returns g@, so nvim reads the motion or text object (count, dot
  -- repeat and visual mode included) and calls _operator with the range's
  -- '[ and '] marks. Nothing is selected on nvim's side: the range goes to
  -- the extension as line/byte positions, which selects it in the active
  -- view, runs the command and collapses the selection - the command's
  -- edits then come back through the mirror like any Visual Studio edit.
  --   vim.keymap.set({ 'n', 'x' }, 'gc', vsneo.operator('Edit.CommentSelection'), { expr = true })
  operator = function(command)
    return function()
      vs_op.armed, vs_op.fresh = command, true
      vim.o.operatorfunc = 'v:lua.vsneo._operator'
      return 'g@'
    end
  end,

  _operator = function(kind)
    local command = vs_op.fresh and vs_op.armed or vs_op.ran
    vs_op.fresh, vs_op.ran = false, command
    if not command then return end
    local s = vim.api.nvim_buf_get_mark(0, '[')
    local e = vim.api.nvim_buf_get_mark(0, ']')
    -- 1-based rows, 0-based byte columns, ']' inclusive; kind is
    -- 'line', 'char' or 'block' (block is treated as char: Visual Studio's
    -- commands take a stream selection).
    if dot_forget then dot_forget() end
    vim.rpcnotify(chan, 'vsneo_range_action', command, kind, s[1], s[2], e[1], e[2])
  end,

  cmd = function(name, args)
    vim.rpcnotify(chan, 'vsneo_action', name, args or '')
  end,

  -- A command that changes the selection - Edit.ExpandSelection and
  -- ContractSelection are the language service's semantic selection - run
  -- so that the selection it leaves becomes nvim's visual selection (the
  -- same hand-over a mouse drag gets). An emptied selection leaves visual.
  cmd_select = function(name)
    vim.rpcnotify(chan, 'vsneo_select_action', name)
  end,

  -- Same, but records the jump first. Visual Studio moves the caret
  -- itself, and nvim would see only a cursor move rather than a jump,
  -- leaving '' with nowhere to go back to.
  goto_cmd = function(name, args)
    record_jump()
    vim.rpcnotify(chan, 'vsneo_action', name, args or '')
  end,

  -- Opens the Seeky picker (files/grep/lines/symbols/outline/git/dirs, or
  -- resume to reopen the last one as it was left), embedded
  -- in the extension itself - no second extension to install, no IPC. (The
  -- standalone SeekyVS is an out-of-proc extension whose commands never
  -- surface in DTE.Commands, which is why this is a notification and not
  -- vsneo.cmd.) Records the jump first, as goto_cmd does: a pick lands far
  -- away, and '' should come back from it. A cancelled picker leaves one
  -- entry pointing at this line - harmless. Returns true so mappings written
  -- for the pipe era keep working.
  seeky = function(mode, query)
    record_jump()
    vim.rpcnotify(chan, 'vsneo_seeky', mode, query or '')
    return true
  end,

  -- Rows for the Seeky pickers only nvim can fill, fetched once per picker
  -- show (SeekyPickerController.NvimRowsAsync). Each row is { name, text,
  -- path?, line?, col?, preview? }: name is what the picker matches and what
  -- Enter acts on (the mark, the register, the keys, the history entry),
  -- text the detail beside it. Most recent first where there is an order.
  seeky_source = function(mode)
    local out = {}
    if mode == 'marks' then
      -- a-z of this buffer, then A-Z: the marks a ' or ` jump can reach.
      local cur = vim.api.nvim_get_current_buf()
      local function add(m)
        local buf = m.pos[1] ~= 0 and m.pos[1] or cur
        local path = m.file and vim.fn.fnamemodify(m.file, ':p')
          or vim.api.nvim_buf_get_name(buf)
        local text = ''
        if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) then
          text = vim.api.nvim_buf_get_lines(buf, m.pos[2] - 1, m.pos[2], false)[1] or ''
        end
        out[#out + 1] = { name = m.mark:sub(2), path = path, line = m.pos[2],
          col = m.pos[3], text = vim.trim(text) }
      end
      for _, m in ipairs(vim.fn.getmarklist(cur)) do
        if m.mark:match("^'[a-z]$") then add(m) end
      end
      for _, m in ipairs(vim.fn.getmarklist()) do
        if m.mark:match("^'[A-Z]$") then add(m) end
      end
    elseif mode == 'registers' then
      for _, r in ipairs(_G.vsneo.registers()) do
        local ok, full = pcall(vim.fn.getreg, r[1])
        out[#out + 1] = { name = r[1], text = r[2],
          preview = ok and type(full) == 'string' and vim.fn.strcharpart(full, 0, 4000) or r[2] }
      end
    elseif mode == 'keymaps' then
      -- Normal mode, the buffer's own first: Enter types the keys, and only a
      -- normal-mode mapping can be typed from where the picker returns to.
      local seen = {}
      local function add(map)
        local keys = vim.fn.keytrans(vim.api.nvim_replace_termcodes(map.lhs, true, true, true))
        if seen[keys] or keys:find('<Plug>', 1, true) or keys:find('<SNR>', 1, true) then return end
        seen[keys] = true
        local what = map.desc or map.rhs
        if not what or what == '' then what = map.callback and '<Lua function>' or '' end
        out[#out + 1] = { name = keys, text = what }
      end
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do add(map) end
      for _, map in ipairs(vim.api.nvim_get_keymap('n')) do add(map) end
    elseif mode == 'command_history' or mode == 'search_history' then
      local kind = mode == 'command_history' and ':' or '/'
      local seen = {}
      for i = vim.fn.histnr(kind), 1, -1 do
        local entry = vim.fn.histget(kind, i)
        if entry ~= '' and not seen[entry] then
          seen[entry] = true
          out[#out + 1] = { name = entry, text = '' }
        end
      end
    elseif mode == 'quickfix' then
      -- The current list, in its own order. name is the entry's number, which
      -- is what Enter hands to :cc; entries with no place to go are left out
      -- but keep their numbers.
      for i, e in ipairs(vim.fn.getqflist()) do
        if e.valid == 1 and e.bufnr > 0 then
          out[#out + 1] = { name = tostring(i), line = e.lnum, col = e.col,
            path = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(e.bufnr), ':p'),
            text = vim.trim(e.text or '') }
        end
      end
    end
    return out
  end,

  -- Byte column where i_CTRL-W would stop, computed without touching the
  -- cursor. Visual Studio performs the deletion itself (see
  -- VsNeoKeyProcessor.DeleteWordBackward): nvim's insert-mode cursor cannot
  -- be pushed onto the caret reliably enough to delete from - a push to
  -- one-past-the-end is clamped when the next key is processed - so nvim's
  -- only job here is the word semantics, 'iskeyword' included. row is
  -- 1-based, col a 0-based byte offset; the result is a 0-based byte column.
  word_back_boundary = function(row, col)
    local line = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ''
    -- The caret can sit past nvim's copy of the line (the mirror is a
    -- keystroke behind): charidx returns -1 there, the boundary came out 0,
    -- and Visual Studio deleted back to the start of the line.
    if col > #line then col = #line end
    local before = vim.fn.strcharpart(line, 0, vim.fn.charidx(line, col))
    local n = vim.fn.strchars(before)
    local function ch(i) return vim.fn.strcharpart(before, i - 1, 1) end
    local function iskw(c) return vim.fn.match(c, [[\k]]) == 0 end
    -- Whitespace in front of the caret goes with the word before it, same
    -- as the real i_CTRL-W.
    while n > 0 and ch(n):match('%s') do n = n - 1 end
    if n > 0 then
      local kw = iskw(ch(n))
      while n > 0 and not ch(n):match('%s') and iskw(ch(n)) == kw do
        n = n - 1
      end
    end
    return vim.fn.byteidx(line, n)
  end,

  -- A mouse drag selected text in Visual Studio, where nvim never saw the
  -- keys. Rebuild that selection here as a charwise visual one, so the next
  -- operator applies to what is on screen. Rows are 1-based, columns 0-based
  -- byte offsets; both ends are INCLUSIVE, Vim-style (the caller has already
  -- pulled Visual Studio's exclusive end one character in). Any visual mode
  -- already active is left first: 'v' from visual would exit instead of
  -- re-anchoring. Verified against nvim 0.12: 'normal! v' enters charwise
  -- visual synchronously, and win_set_cursor from there extends it.
  visual_select = function(arow, acol, crow, ccol, topline)
    local m = vim.api.nvim_get_mode().mode
    -- Visual, replace and operator-pending all leave through <Esc>; a mouse
    -- selection made in any of them re-anchors from normal mode.
    if m:match('^[vV\22R]') or m:sub(1, 2) == 'no' then
      local esc = vim.api.nvim_replace_termcodes('<Esc>', true, false, true)
      vim.api.nvim_feedkeys(esc, 'nx', false)
    end
    vim.api.nvim_win_set_cursor(0, { arow, acol })
    vim.cmd('normal! v')
    vim.api.nvim_win_set_cursor(0, { crow, ccol })
    -- topline (1-based, optional) is Visual Studio's first visible line. The
    -- selection was made in that view, and nvim's window can be elsewhere:
    -- note_viewport defers in visual mode, or its update is still waiting.
    -- The cursor moves above then scrolled nvim's window just to reveal the
    -- cursor, and the push reported a topline the view never had - a mouse
    -- selection after a wheel scroll pulled the view back (issue 159).
    -- note_viewport will not fix it from here (visual: deferred), so the
    -- window goes where Visual Studio's is before anything is reported.
    if topline ~= nil and topline > 0 then
      vim.fn.winrestview({ topline = math.min(topline, vim.fn.line('$')) })
      vs_top = vim.fn.line('w0')
      quiet_top = false
    end
    push()
  end,

  -- Visual Studio moved its caret (gd, Ctrl+-, a mouse click, insert-mode
  -- typing that scrolled the view) and nvim's cursor must follow. Row is
  -- 1-based, col a 0-based byte offset - nvim_win_set_cursor's convention.
  --
  -- Not the raw API: nvim_win_set_cursor scrolls the window to reveal the
  -- cursor when the pushed caret sits outside it, and the WinScrolled report
  -- of that transitional scroll used to reach Visual Studio before
  -- note_viewport's winrestview with the real topline. The view yanked to
  -- nvim's minimal scroll on every VS-initiated jump, and the correction was
  -- then swallowed by the echo ring because its value matched what
  -- note_viewport had just sent - leaving the caret off the part of the file
  -- on screen. The topline is note_viewport's to send; pushes fired from
  -- inside this call report none. The CursorMoved echo itself must keep
  -- flowing: CursorSynchronizer's buffer-switch settle window ends early on it.
  set_cursor = function(row, col)
    local before = vim.fn.line('w0')
    scroll_silent = true
    local ok, err = pcall(vim.api.nvim_win_set_cursor, 0, { row, col })
    scroll_silent = false
    if not ok then error(err, 0) end
    -- The pushes this move causes fire after the call returns (over RPC),
    -- so the flag above does not cover them: see quiet_top.
    if vim.fn.line('w0') ~= before then quiet_top = true end
    -- Visual Studio's own move; the note_viewport behind it must not read
    -- the scroll as nvim's.
    vs_top = vim.fn.line('w0')
  end,

  -- Visual Studio's real viewport, 1-based lines. Sent on every scroll,
  -- including the ones an nvim window cannot represent: an nvim window always
  -- contains its own cursor, so a topline that would hide the cursor is
  -- refused - and H/M/L then aimed at wherever you scrolled FROM.
  --
  -- By default such a scroll moves nothing here (see 'away' below). With
  -- vim.g.vsneo_wheel_moves_cursor it is Vim's own rule: the cursor never
  -- leaves the window. When the
  -- caret is scrolled off screen the cursor is clamped to the window edge
  -- nearest the caret (and rejoined with the caret the moment it is visible
  -- again). The push carrying that clamp is flagged synthetic, so Visual
  -- Studio's caret stays where the user left it - but H, M, L, zz, <C-d> and
  -- the next real motion all compute against what is actually on screen.
  --
  -- Whether the caret is on screen is decided by Visual Studio
  -- (caret_visible), not by topline + height arithmetic: a collapsed
  -- outlining region compresses the view, so the last visible buffer line is
  -- NOT topline + height - 1, and arithmetic clamped cursors that were
  -- plainly visible - the next motion then snapped back to the window edge.
  --
  -- Skipped in visual/select mode, where the cursor is one end of the
  -- selection and clamping it would reshape the selection, and on the
  -- command line, where an 'incsearch' match IS the cursor.
  -- Visual Studio scrolled its view on its own (an amplified edge jump while
  -- j or k is held) and nvim's window must follow, now: its stale topline
  -- would otherwise keep scrolling a line per key and drag the view back.
  -- 1-based. Only the topline - the cursor stays where the keys put it, and a
  -- topline that would leave the cursor off screen is refused (keys already
  -- moved it on; the next capture resyncs).
  -- Called by the extension right before nvim_ui_try_resize, on the same
  -- ordered stream. Visual Studio keeps its first visible line when the view
  -- changes height, and so does nvim ('splitkeep' topline) - except when the
  -- cursor would end up in the resized window's bottom 'scrolloff' rows or
  -- below it. 'topline' then moves the cursor up a line and records a jump,
  -- which Visual Studio copied: the old showcmd margin appearing on d pulled the
  -- caret up, and dd or . deleted the wrong line. For that one resize nvim
  -- keeps the cursor and scrolls instead, as Vim does, and Visual Studio
  -- follows the scroll. 'cursor' for every resize is no answer: it re-scrolls
  -- the window whenever the height changes, cursor mid-window included.
  before_resize = function(height)
    local so = math.min(vim.wo.scrolloff, math.floor((height - 1) / 2))
    vim.o.splitkeep = vim.fn.winline() > height - so and 'cursor' or 'topline'
  end,

  set_topline = function(topline)
    local before = vim.fn.winsaveview().topline
    vim.fn.winrestview({ topline = topline })
    -- nvim moves a topline that would hide the cursor on its own; seeing any
    -- other first line than the one asked for (or its closed fold's start)
    -- means that happened, and the old window is the better answer.
    local want = vim.fn.foldclosed(topline)
    if want == -1 then want = topline end
    if vim.fn.line('w0') ~= want then
      vim.fn.winrestview({ topline = before })
    end
    vs_top = vim.fn.line('w0')
    quiet_top = false
  end,

  --
  -- known_line/known_col (1-based line, 0-based byte column, optional) are
  -- nvim's cursor as Visual Studio last heard it when it captured this view,
  -- known_top (1-based, optional) its first visible line.
  -- If the cursor is anywhere else now, keys ran after the capture - most
  -- often because this request waited out a pending key sequence (nvim does
  -- not service RPC between the two keys of gg) - and applying it would drag
  -- the cursor and window back to where they were before those keys. Returns
  -- false when dropped for that reason, so the extension re-sends from fresh
  -- state; 'deferred' when the mode forbids moving the window (below), so it
  -- re-sends once the mode ends; 'away' when the caret is off screen and the
  -- window stays with it (the default, below); true otherwise.
  -- first_full/last_full (1-based, optional, 0 when unknown): the first and
  -- last lines wholly on screen. Visual Studio's rows are not nvim's - the
  -- first line is cut off after an edge step, CodeLens rows take room - and
  -- while it owns the viewport the 'scrolloff' clamp below measures against
  -- these, not against topline + height.
  note_viewport = function(topline, height, caretline, caretcol, caret_visible, known_line, known_col, known_top,
                           first_full, last_full)
    if known_line ~= nil and known_line > 0 then
      local now = vim.api.nvim_win_get_cursor(0)
      if now[1] ~= known_line or now[2] ~= known_col then
        return false
      end
    end

    local mode = vim.api.nvim_get_mode().mode
    local k = mode:sub(1, 1)
    if mode:sub(1, 2) == 'no' or k == 'R'
       or k == 'v' or k == 'V' or k == '\22'
       or k == 's' or k == 'S' or k == '\19' or k == 'c' then
      -- Not 'true': the extension would count the topline as sent, and a
      -- wheel scroll in R left nvim's window behind for good - H/M/L and the
      -- next scroll report worked from the old one.
      return 'deferred'
    end

    -- The view scrolled away from the caret (the wheel, the scroll bar). By
    -- default nothing moves here: nvim's cursor stays on the caret and its
    -- window around it, so the next key acts from the caret and Visual
    -- Studio's view comes back to it (issue 159: clamped into the view, the
    -- cursor left the caret unseen, and j landed at the edge of whatever
    -- was on screen). vim.g.vsneo_wheel_moves_cursor = true is Vim's rule
    -- instead, below: the cursor is clamped into the window, so H/M/L and
    -- the next motion work on what is on screen. 'away' is not 'deferred':
    -- the extension re-sends on its own once the caret is visible again.
    -- With 'nofollowcursor' (viewport.native) nvim's cursor can stay on the
    -- caret wherever the window is: both are placed exactly, below.
    if not caret_visible and not viewport.native_owned() then
      local v = vim.g.vsneo_wheel_moves_cursor
      if not (v == true or v == 1) then return 'away' end
    end

    -- The same for the window: zz, zt, zb, <C-e> and <C-y> scroll without
    -- moving the cursor, so the check above cannot see them. A request
    -- queued behind the first z (any resize flushes; the old showcmd margin
    -- did it on every z) ran right after zz, in the same event-loop turn as its
    -- WinScrolled - restoring the old topline before Visual Studio heard
    -- of the new one, or after, with the old one dropped there as an echo.
    -- zz did nothing. So the window must still be where Visual Studio last
    -- heard (known_top) or last put it (vs_top). Dropped once: the line then
    -- counts as known, so a scroll no push reports cannot refuse forever.
    local w0 = vim.fn.line('w0')
    -- Not when Visual Studio owns the viewport: nvim's own window moves
    -- (j past its edge) are never reported then, so known_top is stale by
    -- design and Visual Studio's topline is the one that counts.
    -- It still guards a scroll command there: with 'nofollowcursor' only one
    -- moves nvim's window, and without it while viewport.cmd is set. vs_top
    -- is left alone then - the command's push has yet to report this line,
    -- and reports only a line that differs from vs_top.
    if known_top ~= nil and known_top > 0 and w0 ~= known_top and w0 ~= vs_top then
      if not viewport.vs_owns() then
        vs_top = w0
        return false
      elseif (viewport.native or viewport.cmd) and viewport.refused ~= w0 then
        -- Once per line, as above: a scroll command that moved nothing (zz
        -- on a centred cursor) sends no push to report this line, and
        -- refused every time, the extension re-sent every 40 ms until the
        -- next key while nvim's window stayed behind.
        viewport.refused = w0
        return false
      end
    end
    viewport.refused = nil

    local last = vim.fn.line('$')
    if topline > last then topline = last end
    if caretline > last then caretline = last end

    -- Vim's rule for a scroll the user makes (<C-e>, the wheel): the window
    -- wins and the cursor moves, staying 'scrolloff' rows clear of the edges.
    -- Left where it was, nvim's own padding correction moved the window
    -- instead (winrestview below runs it) and reported a topline Visual Studio
    -- never sent, which scrolled it back: a wheel tick near the caret undone,
    -- or the two windows silently a line apart. Normal mode only: in insert
    -- the caret is Visual Studio's, and Visual Studio has no padding.
    local so = 0
    if k == 'n' then so = math.min(vim.wo.scrolloff, math.floor((height - 1) / 2)) end

    local row = caretline
    if (not caret_visible or so > 0) and not viewport.native_owned() then
      -- The window's extent in rows: a closed fold is one row, so
      -- 'topline + height - 1' put the bottom edge short of the truth whenever
      -- a fold was on screen, and the clamp dropped nvim's cursor on a line in
      -- the middle of the view.
      local botline = rows_from(topline, height - 1)
      local lo = topline > 1 and rows_from(topline, so) or 1
      -- No bottom padding once the window reaches the buffer's end - read off
      -- the fold's end, since rows_from answers a closed fold by its start
      -- (a class fold running to the last line counted as more to scroll).
      local bot_end = vim.fn.foldclosedend(botline)
      if bot_end == -1 then bot_end = botline end
      local hi = bot_end < last and rows_from(botline, -so) or last
      -- Visual Studio owns the viewport and the caret is on screen: the
      -- rows that count are the ones it really shows. By nvim's count a
      -- caret Visual Studio had just placed on its last padded row sat
      -- inside 'scrolloff'; moved up for it, the held j behind it only
      -- brought it back - a key with no step.
      if viewport.vs_owns() and caret_visible and (last_full or 0) > 0 and (first_full or 0) > 0 then
        if first_full > last then first_full = last end
        if last_full > last then last_full = last end
        -- 'scrolloff' is capped at half the rows really shown, as Visual
        -- Studio capped it when it placed the caret; capped at half of
        -- nvim's taller window, scrolloff=999 pulled the cursor back a line
        -- or two after every j.
        local shown, l = 0, first_full
        while l < last_full and shown < height do
          local below = rows_from(l, 1)
          if below <= l then break end
          l = below
          shown = shown + 1
        end
        so = math.min(so, math.floor(shown / 2))
        lo = first_full > 1 and rows_from(first_full, so) or 1
        local full_end = vim.fn.foldclosedend(last_full)
        if full_end == -1 then full_end = last_full end
        hi = full_end < last and rows_from(last_full, -so) or last
      end
      if lo > hi then lo = hi end
      if row < lo then row = lo end
      if row > hi then row = hi end
      -- Inside a closed fold, the fold's first line: that is the row shown.
      local fold_start = vim.fn.foldclosed(row)
      if fold_start ~= -1 then row = fold_start end
    end

    local cur = vim.api.nvim_win_get_cursor(0)
    local text = vim.api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ''
    local maxcol = #text - 1
    if maxcol < 0 then maxcol = 0 end
    -- Rejoining the caret takes its exact column; a clamp keeps the current
    -- one, line length permitting.
    local col = row == caretline and caretcol or cur[2]
    if col > maxcol then col = maxcol end

    if row ~= cur[1] or col ~= cur[2] then
      -- Synthetic - Visual Studio's caret stays put - when the caret is off
      -- screen, or already where nvim's cursor is going (rejoining it). A
      -- padding move of a caret on screen is a real move, as <C-e>'s is in
      -- Vim: flagged synthetic, the caret stayed drawn on a line nvim had
      -- left, and dd deleted nvim's line, not the one under the caret.
      synthetic_cursor = not caret_visible or row == caretline
      -- No topline in these pushes: the window is not placed until
      -- winrestview below. A cursor moved further than a window makes nvim
      -- centre on it first, and that centred topline, reported, pulled
      -- Visual Studio's view back half a screen after a long wheel scroll
      -- (issue 159) - the real one, reported after, was dropped as an echo.
      scroll_silent = true
      local moved, err = pcall(vim.api.nvim_win_set_cursor, 0, { row, col })
      -- CursorMoved fired inside the call has already consumed the latch;
      -- deferred, it has not - push now and the late push dedupes against it.
      if moved and synthetic_cursor then push() end
      scroll_silent = false
      if not moved then error(err, 0) end
    end

    vim.fn.winrestview({ topline = topline })
    vs_top = vim.fn.line('w0')
    quiet_top = false
    return true
  end,

  -- Fold mirroring, Visual Studio -> nvim. The first argument of each is the
  -- document the state belongs to (see for_current_buffer). folds_set is the
  -- full rebuild, sent when a document is shown and as the drift healer; the
  -- other two are the incremental per-region changes raised by VS's
  -- outlining events. All three update the agreed copy, so a state push
  -- carrying the same change right back compares equal and is dropped.
  folds_set = function(path, list)
    if not for_current_buffer(path) then return end
    fit_ends(list)   -- deterministic, so an identical push still compares equal
    if not folds_dirty and folds_equal(list) and folds_exist(list) then
      -- No rebuild needed, but the resync still proves the boundaries
      -- current (an edit below every fold shifts nothing): re-arm detection.
      agreed_tick = vim.b.changedtick
      -- And it is the latest word: a different list deferred earlier in this
      -- insert session is obsolete, and Escape would apply it.
      if pending_folds and pending_folds.buf == vim.api.nvim_get_current_buf() then pending_folds = nil end
      return
    end
    -- 'normal! zE' is a normal-mode command; on the command line ('incsearch'
    -- included) it would misfire. Skipping leaves the previous folds in
    -- place - stale for the duration of one search, healed by the next push.
    local kind = vim.api.nvim_get_mode().mode:sub(1, 1)
    if kind == 'c' then return end
    -- In every other non-normal mode the rebuild defers to the return to
    -- normal mode (see pending_folds above): an insert-mode 'normal! zE'
    -- would flap the mode and corrupt the extension's mode cache.
    if kind ~= 'n' then
      pending_folds = { buf = vim.api.nvim_get_current_buf(), list = list, tick = vim.b.changedtick }
      return
    end
    apply_folds(list)
  end,

  fold_closed = function(path, s, e)
    if not for_current_buffer(path) then
      diag(('fold_closed %d-%d ignored: %s is not the current buffer %s'):format(s, e, tostring(path), vim.api.nvim_buf_get_name(0)))
      return
    end
    diag(('fold_closed %d-%d: before foldlevel %d foldclosed %d'):format(s, e, vim.fn.foldlevel(s), vim.fn.foldclosed(s)))
    vim.schedule(function()
      diag(('fold_closed %d-%d: after foldclosed %d, %d agreed regions'):format(s, e, vim.fn.foldclosed(s), #agreed_folds / 3))
    end)
    local raw_e = e
    e = fit_end(s, e, starts_of(agreed_folds))
    if e ~= raw_e then shared_line[s] = raw_e end
    -- Two regions can start on one line (a one-line fold and a larger one
    -- made over it): the entry with this end is the one meant. Without one,
    -- an entry with another end is this region with a stale boundary - or
    -- another region altogether, when the fold had to be created.
    local at, stale = nil, nil
    for i = 1, #agreed_folds, 3 do
      if agreed_folds[i] == s then
        if agreed_folds[i + 1] == e then at = i break end
        stale = stale or i
      end
    end
    if at ~= nil and agreed_folds[at + 2] then return end   -- our own change coming back
    local created = close_region(s, e)
    if at == nil and not created then at = stale end
    -- As in folds_set: record the state nvim actually reached; hidden under
    -- a closed ancestor, the requested state stands.
    local is_closed = region_state(s, true, e)
    if at ~= nil then
      agreed_folds[at + 1] = e
      agreed_folds[at + 2] = is_closed
    else
      agreed_folds[#agreed_folds + 1] = s
      agreed_folds[#agreed_folds + 1] = e
      agreed_folds[#agreed_folds + 1] = is_closed
    end
    -- agreed_tick is left alone: after an edit the other agreed boundaries
    -- are still pre-edit, and re-arming detection here reported them as
    -- vanished (VS then expanded them). Only folds_set re-arms.
  end,

  fold_opened = function(path, s)
    if not for_current_buffer(path) then return end
    -- Visual Studio names only the start line, and regions can share one:
    -- our own change coming back only when none of them is closed here.
    local any_closed = false
    for i = 1, #agreed_folds, 3 do
      if agreed_folds[i] == s and agreed_folds[i + 2] then any_closed = true end
    end
    if not any_closed and vim.fn.foldclosed(s) ~= s then return end
    -- One level, only when this region is the closed one: 'foldopen!' opened
    -- its closed ancestors as well. Visual Studio expands a region only
    -- while its ancestors are expanded, so the fold at s is the only closed
    -- one containing s, and one level of 'foldopen' opens exactly it - the
    -- outermost of the folds starting here, which is the one Visual Studio
    -- showed collapsed. A shorter one inside it stays as it was.
    if vim.fn.foldlevel(s) > 0 and vim.fn.foldclosed(s) == s then
      vim.cmd(s .. 'foldopen')
    end
    for i = 1, #agreed_folds, 3 do
      if agreed_folds[i] == s then
        agreed_folds[i + 2] = region_state(s, false, agreed_folds[i + 1])
      end
    end
    -- agreed_tick untouched, as in fold_closed: only folds_set re-arms.
  end,

  -- BufferMirror adoption: nvim may already hold a buffer for a file Visual
  -- Studio is about to show (:b, gf, a plugin loaded it). Naming a fresh
  -- buffer the same path fails with E95, so the extension asks here first and
  -- adopts the existing one. Returns the buffer number, or 0.
  find_buffer = function(path)
    local wanted = normalize_path(path)
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if normalize_path(vim.api.nvim_buf_get_name(b)) == wanted then return b end
    end
    return 0
  end,

  -- BufferMirror's prime, before nvim_buf_attach. A buffer can be unloaded
  -- here: a quickfix list (Seeky's Ctrl+Q export) creates one per file
  -- without reading it, and :bd/:bunload unload a mirrored one. Attach
  -- refuses an unloaded buffer, and the mirror then never heard nvim's edits
  -- - dw, cw and every operator did nothing until the document was reopened.
  -- pcall: an erroring BufRead/FileType autocmd still leaves it loaded.
  -- Visual Studio owns the file, so a read-only file on disk must not make
  -- the prime raise W10 (a one-second stall), and a buffer the quickfix list
  -- created unlisted belongs in :ls like any other document.
  ready_buffer = function(buf)
    if not vim.api.nvim_buf_is_loaded(buf) then pcall(vim.fn.bufload, buf) end
    vim.bo[buf].readonly = false
    vim.bo[buf].buflisted = true
  end,

  -- Digest of the whole buffer for BufferMirror's settle check, as
  -- [sha256, lineCount]. The '\n' join mirrors how the C# side joins its
  -- lines, so equal hashes mean equal line arrays - and the settled case
  -- (nearly every pass) stays a tiny round trip instead of shipping every
  -- line of the file back over the pipe on each editing pause.
  -- The mirror's drift check (BufferMirror.Verify): { sha256 of the lines
  -- joined with '\n', line count, changedtick }. known_tick is the tick of
  -- the last state both sides agreed on; while the buffer is still at it,
  -- nothing changed, and the answer is { '', line count, tick } without
  -- reading the lines at all.
  buffer_hash = function(buf, known_tick)
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    if known_tick and known_tick >= 0 and tick == known_tick then
      return { '', vim.api.nvim_buf_line_count(buf), tick }
    end
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return { vim.fn.sha256(table.concat(lines, '\n')), #lines, tick }
  end,

  -- BufferMirror's write path. The echo guard needs the changedtick each
  -- write leaves behind, and fetching it separately was a second round trip
  -- per typed character: set_text, wait, get_changedtick, wait. Here the
  -- spans land and the tick comes back in one call. Spans are applied in the
  -- order given (the extension sends them last-first, so earlier offsets
  -- stay valid) and each is guarded on its own: one span addressing text
  -- nvim no longer has must not cost the others, and the tick still has to
  -- come back so the ones that did land are recognized as ours.
  -- Returns [changedtick, failedCount, firstError].
  -- modified is Visual Studio's dirty flag after the edit (see set_all_lines).
  apply_spans = function(buf, spans, modified)
    local before = vim.api.nvim_buf_get_changedtick(buf)
    local failed, first_err = 0, ''
    for _, s in ipairs(spans) do
      local ok, err = pcall(vim.api.nvim_buf_set_text, buf, s[1], s[2], s[3], s[4], s[5])
      if not ok then
        failed = failed + 1
        if first_err == '' then first_err = tostring(err) end
      end
    end
    if modified ~= nil then vsneo.set_modified(buf, modified) end
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    if mirror_wrote then mirror_wrote(buf, before, tick) end
    return { tick, failed, first_err }
  end,

  -- Whole-buffer replace (prime, drift repair, format-document), with the
  -- tick in the same reply for the same reason as apply_spans. Unlike a
  -- span, a failure here is not partial, so it raises. modified is Visual
  -- Studio's dirty flag: the write itself sets 'modified', and a prime of a
  -- saved file must not read [+].
  set_all_lines = function(buf, lines, modified)
    local before = vim.api.nvim_buf_get_changedtick(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    if modified ~= nil then vsneo.set_modified(buf, modified) end
    -- Replacing every line takes nvim's manual folds with it. Forget the
    -- agreed regions so the full push the extension sends after a prime
    -- rebuilds them instead of comparing equal and skipping.
    if buf == 0 or buf == vim.api.nvim_get_current_buf() then
      agreed_folds = {}
      agreed_tick = -1
      folds_dirty = true
    end
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    if mirror_wrote then mirror_wrote(buf, before, tick) end
    return tick
  end,

  -- Visual Studio's dirty flag changed (save, edit, auto-save, reload).
  -- It owns the file, so nvim's 'modified' - %m, plugins - follows it.
  -- Setting the option from here fires no BufModifiedSet, so it is fired
  -- by hand when the flag really moves: %m and plugins refresh on it.
  -- 0.13 removed the event; there the option set fires OptionSet itself.
  set_modified = function(buf, modified)
    if buf == 0 then buf = vim.api.nvim_get_current_buf() end
    if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].modified == modified then return end
    vim.bo[buf].modified = modified
    if vim.fn.exists('##BufModifiedSet') == 1 then
      vim.api.nvim_exec_autocmds('BufModifiedSet', { buffer = buf, modeline = false })
    end
  end,

  -- Register contents for the peek popup (PeekPopup.cs), as
  -- [name, preview] pairs. nvim owns the registers, so one round trip
  -- collects them all rather than a getreg per register. Previews are
  -- flattened to a single line and capped; the popup is a reminder, not
  -- a full register editor.
  registers = function()
    -- No rows, no popup (VsNeoKeyProcessor.FetchPeek): the off switch.
    local peek = vim.g.vsneo_register_peek
    if peek == false or peek == 0 then return {} end
    local names = { '"', '-', '.', ':', '/', '%', '+', '*' }
    for c = string.byte('0'), string.byte('9') do names[#names + 1] = string.char(c) end
    for c = string.byte('a'), string.byte('z') do names[#names + 1] = string.char(c) end

    local out = {}
    for _, name in ipairs(names) do
      local ok, value = pcall(vim.fn.getreg, name)
      if ok and type(value) == 'string' and value ~= '' then
        local preview = value:gsub('%s+$', ''):gsub('\n', '↵')
        -- Characters, not bytes: a byte cut splits a multibyte character
        -- (the ↵ above is three bytes) and sends an invalid string.
        if vim.fn.strchars(preview) > 80 then preview = vim.fn.strcharpart(preview, 0, 77) .. '...' end
        out[#out + 1] = { name, preview }
      end
    end
    return out
  end,

  -- Mark list for the peek popup, as [name, preview] pairs like registers().
  -- Buffer marks (a-z) first, then file marks (A-Z) and numbered ones; the
  -- specials ('' ^ . [ ]) are navigation plumbing, not something you peek at.
  -- Previews are the marked line trimmed to 60 chars; a mark into a buffer
  -- that is not loaded falls back to file:line rather than reading from disk.
  marks = function()
    local function preview(buf, lnum, file)
      local ok, lines = pcall(vim.api.nvim_buf_get_lines, buf, lnum - 1, lnum, false)
      if ok and lines and lines[1] then
        return vim.fn.strcharpart((lines[1]:gsub('^%s+', '')), 0, 60)
      end
      if file and file ~= '' then
        return vim.fn.fnamemodify(file, ':t') .. ':' .. lnum
      end
      return ''
    end

    local out = {}
    local function add(list, pattern)
      for _, m in ipairs(list) do
        local name = m.mark:sub(2) -- "'a" -> "a"
        local pos = m.pos          -- [bufnum, lnum, col, off]
        if pos[2] > 0 and name:match(pattern) then
          out[#out + 1] = { name, preview(pos[1], pos[2], m.file) }
        end
      end
    end
    add(vim.fn.getmarklist(vim.api.nvim_get_current_buf()), '^%l$')  -- a-z, current buffer
    add(vim.fn.getmarklist(), '^[%u%d]$')                            -- A-Z and 0-9, global
    return out
  end,
}

local function nav(lhs, command)
  vim.keymap.set('n', lhs, function() _G.vsneo.goto_cmd(command) end,
    { silent = true, desc = 'VSNeo: ' .. command })
end

local function act(lhs, command)
  vim.keymap.set('n', lhs, function() _G.vsneo.cmd(command) end,
    { silent = true, desc = 'VSNeo: ' .. command })
end

nav('gd', 'Edit.GoToDefinition')
nav('gD', 'Edit.GoToDeclaration')
nav('gi', 'Edit.GoToImplementation')
nav('gr', 'Edit.FindAllReferences')
nav('[d', 'View.PreviousError')
nav(']d', 'View.NextError')

act('K', 'Edit.QuickInfo')
-- The <leader> defaults (rn, ca, f) are defined after the rc is sourced,
-- below: <leader> expands when a mapping is created, so defined here they
-- were always backslash, whatever mapleader the rc set.

-- Navigation history is Visual Studio's too. Its stack records F12, Find All
-- References, error-list jumps and Ctrl+- - none of which nvim's jumplist
-- ever sees - and walking it needs no cross-file follow machinery: Visual
-- Studio moves the caret (or the tab) and the usual sync pushes nvim along.
-- nvim's jumplist is still written by motions and goto_cmd's m', so '' and
-- g;/g, keep working natively. <C-i> and <Tab> are one key to nvim, so plain
-- Tab in normal mode walks forward too - Vim's own default does the same.
act('<C-o>', 'View.NavigateBackward')
act('<C-i>', 'View.NavigateForward')

-- Folding is Visual Studio outlining, mirrored into nvim as manual folds
-- (see the top of this file and vsneo.folds_set): region boundaries come from
-- Visual Studio and the closed state syncs both ways, so za, zo, zc, zd, zR,
-- zM and the zj/zk/[z/]z motions are all native here - every change is caught
-- by the detection in push() and applied to VS's outlining.
--
-- zf is the one mapping: it must NOT create an nvim-only fold (those are
-- transient - the next full sync recreates only VS-known regions), so the
-- range goes to Visual Studio, where UserFoldTagger turns it into a real
-- outlining region; the RegionsCollapsed event round-trips back and creates
-- the manual fold here. zd stays native and the detection sorts out the
-- semantics: a user fold's region is removed, a language fold only expands.
-- The :fold ex-command remains native and nvim-only (transient).
local function fold_create(s, e)
  vim.rpcnotify(chan, 'vsneo_fold_create', vim.api.nvim_buf_get_name(0), s, e)
end

vim.keymap.set('x', 'zf', function()
  local s = vim.fn.getpos('v')[2]
  local e = vim.fn.getpos('.')[2]
  if s > e then s, e = e, s end
  local esc = vim.api.nvim_replace_termcodes('<Esc>', true, false, true)
  vim.api.nvim_feedkeys(esc, 'nx', false)
  fold_create(s, e)
end, { silent = true, desc = 'VSNeo: create fold' })

-- zf{motion}: g@ drives the motion and calls back through 'operatorfunc',
-- which is where the '[ and '] marks hold the covered range. zf folds whole
-- lines, so only the lines matter, whatever the motion's columns were.
function _G.vsneo_zf_op()
  fold_create(vim.fn.getpos("'[")[2], vim.fn.getpos("']")[2])
end
vim.keymap.set('n', 'zf', function()
  vim.go.operatorfunc = 'v:lua.vsneo_zf_op'
  return 'g@'
end, { expr = true, silent = true, desc = 'VSNeo: create fold' })

------------------------------------------------------------------
-- Window management
--
-- Visual Studio is the window manager here, not nvim. nvim is headless
-- and has exactly one window, so Vim's :split, :vsplit and the Ctrl-w
-- family would otherwise operate on a window nobody can see. We map
-- them to the VS commands that produce the same layout.
--
-- Ctrl-W h/j/k/l (and the arrow variants) are directional for real: the
-- extension enumerates the on-screen document frames, compares their screen
-- rectangles, and focuses the group adjacent to the active one. Ctrl-W w stays
-- a cycle - sometimes "just the other one" is all that is wanted.
------------------------------------------------------------------

-- :split and :vsplit would otherwise try to split nvim's own window.
vim.cmd([[cnoreabbrev <expr> sp    getcmdtype() == ':' ? 'lua vsneo.cmd("Window.Split")'                : 'sp']])
vim.cmd([[cnoreabbrev <expr> split getcmdtype() == ':' ? 'lua vsneo.cmd("Window.Split")'                : 'split']])
vim.cmd([[cnoreabbrev <expr> vsp   getcmdtype() == ':' ? 'lua vsneo.cmd("Window.NewVerticalTabGroup")' : 'vsp']])
vim.cmd([[cnoreabbrev <expr> vsplit getcmdtype() == ':' ? 'lua vsneo.cmd("Window.NewVerticalTabGroup")' : 'vsplit']])

-- The quit family must never reach nvim itself: this headless instance has one
-- window, so :q exits the process and the whole session dies with it - nothing
-- restarts it, and the log just shows the pipe closing. Visual Studio owns
-- windows and lifetime; route there instead.
-- Each abbreviation names a user command, never ':lua ...': :lua swallows the
-- rest of the line, so :q!, :w foo or :w | e x were Lua syntax errors (E5107)
-- and nothing ran. As commands, the bang, arguments and | parse as Ex syntax.
-- The guard expands only a word that is the whole command so far, alone or
-- after a | (:w | q), so :%s/q/x/ is left alone (and :s/a\|q/, whose bar is
-- escaped). A ranged :'<,'>w never expands - an abbreviation needs a space or
-- line start before it - and reaches the BufWriteCmd above, a harmless no-op.
local function vs_abbrev(lhs, command)
  vim.keymap.set('ca', lhs, function()
    if vim.fn.getcmdtype() ~= ':' then return lhs end
    local before = vim.fn.getcmdline():sub(1, vim.fn.getcmdpos() - 1)
    if before:match('^%s*' .. lhs .. '$') or before:match('^[^|]*[^|\\]|%s*' .. lhs .. '$') then
      return command
    end
    return lhs
  end, { expr = true, desc = 'VSNeo: :' .. lhs .. ' -> :' .. command })
end
-- Visual Studio has no close-without-saving command: the bang is accepted so
-- :q! and :wq! run, and Visual Studio's own save prompt decides.
vim.api.nvim_create_user_command('Quit', function() _G.vsneo.cmd('Window.CloseDocumentWindow') end,
  { bang = true, bar = true, nargs = '*', range = true, desc = 'VSNeo: close the document' })
vim.api.nvim_create_user_command('Qall', function() _G.vsneo.cmd('File.Exit') end,
  { bang = true, bar = true, nargs = '*', range = true, desc = 'VSNeo: exit Visual Studio' })
-- :wq and :x save first, as in Vim; Visual Studio's prompt then has nothing to ask.
vim.api.nvim_create_user_command('Xit', function()
  _G.vsneo.cmd('File.SaveSelectedItems')
  _G.vsneo.cmd('Window.CloseDocumentWindow')
end, { bang = true, bar = true, nargs = '*', range = true, desc = 'VSNeo: save and close the document' })
for _, lhs in ipairs({ 'q', 'quit' }) do vs_abbrev(lhs, 'Quit') end
for _, lhs in ipairs({ 'wq', 'x', 'xit' }) do vs_abbrev(lhs, 'Xit') end
for _, lhs in ipairs({ 'qa', 'qall' }) do vs_abbrev(lhs, 'Qall') end
vim.keymap.set('n', 'ZZ', function() _G.vsneo.cmd('Window.CloseDocumentWindow') end,
  { silent = true, desc = 'VSNeo: close document' })
vim.keymap.set('n', 'ZQ', function() _G.vsneo.cmd('Window.CloseDocumentWindow') end,
  { silent = true, desc = 'VSNeo: close document' })

-- nvim 0.13: ZR and :restart stop this nvim with :qall and expect the UI to
-- start the next one; :detach and :connect take the UI off it. Each ends the
-- session Visual Studio is using, like :q. Tools > VSNeo: Restart Neovim is
-- the restart there is.
local function not_here(what)
  vim.api.nvim_echo({ { 'VSNeo: ' .. what .. ' is not available: Visual Studio owns this Neovim session',
    'WarningMsg' } }, true, {})
end
vim.api.nvim_create_user_command('VSNeoNotHere', function(opts) not_here(':' .. opts.fargs[1]) end,
  { bang = true, bar = true, nargs = '+', desc = 'VSNeo: a command that would end the Neovim session' })
-- Every spelling nvim accepts, from the shortest: :rest on a saved buffer
-- ended the session while :restart was refused. One shorter is another
-- command (:res is :resize, :de :delete, :con :continue).
for name, shortest in pairs({ restart = 4, detach = 3, connect = 4 }) do
  for n = shortest, #name do vs_abbrev(name:sub(1, n), 'VSNeoNotHere ' .. name) end
end
vim.keymap.set('n', 'ZR', function() not_here('ZR') end, { silent = true, desc = 'VSNeo: no restart from here' })

-- The command-line window (q: q/ q? and <C-f> on the command line) is an nvim
-- window on a buffer Visual Studio cannot show. <C-c> closes it and leaves
-- the command line open, so q: is : with history on <Up>. Not a mapping on
-- q:, which would hold a macro's closing q for 'timeoutlen'. From the command
-- line the window opens beside a command line that is still live (0.13), and
-- <C-c> cancels that instead: <C-f> is mapped to nothing there, and 'cedit'
-- is forced empty (070-visual.lua) so no other key opens it either.
vim.keymap.set('c', '<C-f>', '<Nop>', { desc = 'VSNeo: no command-line window' })
vim.api.nvim_create_autocmd('CmdwinEnter', {
  group = group,
  callback = function()
    vim.api.nvim_feedkeys(vim.keycode('<C-c>'), 'n', false)
  end,
})

-- :w reaches the BufWriteCmd above, which clears 'modified' and writes NOTHING:
-- Visual Studio owns the file, so saving has to go through it.
-- :w foo has no Visual Studio equivalent (Save As is a dialog): it saves the
-- document under its own name and says the name was ignored.
vim.api.nvim_create_user_command('Write', function(opts)
  _G.vsneo.cmd('File.SaveSelectedItems')
  if opts.args ~= '' then
    vim.api.nvim_echo({ { 'VSNeo: saved the document itself; "' .. opts.args
      .. '" ignored (no write-to-name in Visual Studio)', 'WarningMsg' } }, true, {})
  end
end, { bang = true, bar = true, nargs = '*', range = true, complete = 'file', desc = 'VSNeo: save the document' })
vs_abbrev('w', 'Write')
vs_abbrev('write', 'Write')

-- nvim's undo tree must never run: its root is the mirror's initial empty
-- buffer, and the mirror applies every step it walks into Visual Studio (how
-- a stray u once emptied whole files). u and <C-r> are intercepted
-- Visual Studio-side; :undo, :redo, :earlier and :later come here and take
-- one Visual Studio step. A count or time cannot be honored and says so.
local function vs_undo(command)
  return function(opts)
    _G.vsneo.cmd(command)
    if opts.args ~= '' then
      vim.api.nvim_echo({ { 'VSNeo: one ' .. command .. ' step; "' .. opts.args
        .. '" ignored (Visual Studio owns undo)', 'WarningMsg' } }, true, {})
    end
  end
end
vim.api.nvim_create_user_command('Undo', vs_undo('Edit.Undo'),
  { bang = true, bar = true, nargs = '*', desc = 'VSNeo: Visual Studio undo' })
vim.api.nvim_create_user_command('Redo', vs_undo('Edit.Redo'),
  { bang = true, bar = true, nargs = '*', desc = 'VSNeo: Visual Studio redo' })
for _, lhs in ipairs({ 'u', 'un', 'undo', 'earlier' }) do vs_abbrev(lhs, 'Undo') end
for _, lhs in ipairs({ 'red', 'redo', 'later' }) do vs_abbrev(lhs, 'Redo') end

local function win(lhs, command)
  vim.keymap.set('n', lhs, function() _G.vsneo.cmd(command) end,
    { silent = true, desc = 'VSNeo: ' .. command })
end

win('<C-w>s', 'Window.Split')
win('<C-w>v', 'Window.NewVerticalTabGroup')
-- Focus movement goes through a notification rather than vsneo.cmd: no VS
-- command can answer "which group is to my left", only the extension's frame
-- geometry can. See SplitNavigator.cs.
local function focus(lhs, dir)
  vim.keymap.set('n', lhs, function() vim.rpcnotify(chan, 'vsneo_focus', dir) end,
    { silent = true, desc = 'VSNeo: focus ' .. dir .. ' split' })
end

focus('<C-w>h', 'left')
focus('<C-w>j', 'down')
focus('<C-w>k', 'up')
focus('<C-w>l', 'right')
focus('<C-w><Left>', 'left')
focus('<C-w><Down>', 'down')
focus('<C-w><Up>', 'up')
focus('<C-w><Right>', 'right')
win('<C-w>w', 'Window.NextSplitPane')
win('<C-w>q', 'Window.CloseDocumentWindow')
win('<C-w>c', 'Window.CloseDocumentWindow')

-- Alternate file / MRU walk. First press toggles to the previously used
-- document; pressing again within two seconds walks further back through the
-- most-recently-used documents (Ctrl+Tab semantics without the popup). The
-- history lives in Visual Studio: nvim's own <C-^> would only switch its
-- hidden buffer, and the editor would not follow.
local function mru() vim.rpcnotify(chan, 'vsneo_mru') end
vim.keymap.set('n', '<C-6>', mru, { silent = true, desc = 'VSNeo: previous document (MRU walk)' })
vim.keymap.set('n', '<C-^>', mru, { silent = true, desc = 'VSNeo: previous document (MRU walk)' })

-- Labeled jump to any open tab: Visual Studio rewrites the tab captions with
-- letters and reads the pick back through the overlay conversation below.
vim.keymap.set('n', 'gb', function() vim.rpcnotify(chan, 'vsneo_tabs') end,
  { silent = true, desc = 'VSNeo: jump to a tab by label' })

-- Vim's insert-mode Ctrl-w deletes the word before the cursor. The key
-- processor claims the chord and deletes Visual Studio-side, asking
-- vsneo.word_back_boundary where i_CTRL-W would stop; nvim's own cursor
-- cannot be pushed to one-past-the-end reliably enough to delete from.
-- Visual Studio's own Ctrl+W is unbound by KeyBindingCleaner so the prefix
-- also works in normal mode.

------------------------------------------------------------------
-- Overlay interactions and jump labels
--
-- nvim is the brain but owns no pixels: the editor surface belongs to
-- Visual Studio. An overlay interaction is a conversation - Lua says when
-- it starts (the command filter then routes Escape/Enter/Backspace to
-- nvim, exactly as in CmdLine mode) and pushes labels to draw, and Visual
-- Studio renders them. flash.nvim itself cannot be that driver: its
-- labels are extmark virtual text on nvim's grid, and nvim 0.12 reports
-- no extmarks to external UIs. vsneo.jump is the same habit rebuilt on
-- this channel.
------------------------------------------------------------------

local function overlay_active(on)
  vim.rpcnotify(chan, 'vsneo_overlay_active', on and 1 or 0)
end

local function overlay_labels(items)
  vim.rpcnotify(chan, 'vsneo_overlay_labels', items)
end

--- flash.nvim's backdrop: the text a jump searches is dimmed behind its
--- labels. 0-based lines, byte columns, the end exclusive; an end column
--- of -1 runs to the end of that line. Call after overlay_active(1); closing
--- the overlay clears it. vim.g.vsneo_jump_backdrop = false turns it off.
local function overlay_backdrop(line1, col1, line2, col2)
  local v = vim.g.vsneo_jump_backdrop
  if v == false or v == 0 then return end
  vim.rpcnotify(chan, 'vsneo_overlay_backdrop', { line1, col1, line2, col2 })
end

--- Reads the label key of a labeled tab jump, driven from C# (TabJumper).
--- Sends back the picked label, or an empty string when Escape cancels.
function _G.vsneo._tab_jump_read()
  overlay_active(1)
  local ok, ch = pcall(vim.fn.getcharstr)
  overlay_active(false)
  vim.rpcnotify(chan, 'vsneo_tab_pick', (ok and ch ~= '\27') and ch or '')
end

local JUMP_LABELS = 'asdfghjklqwertyuiopzxcvbnm'
-- Past the 52 single keys (lower, then upper), labels are two keys: this
-- prefix and a lowercase letter. 78 in all.
local JUMP_LABEL_PREFIX = ';'

--- Labels the matches (nearest first, so the nearest get the single keys)
--- and appends their boxes to items. taken holds the lowercased characters
--- that must not be labels - the ones that would extend the pattern - and
--- exclude the single keys, in their own case, to keep free.
local function assign_jump_labels(matches, items, taken, exclude)
  taken = taken or {}
  local labels = {}
  local function add(prefix, letters)
    for i = 1, #letters do
      local l = letters:sub(i, i)
      local free = prefix ~= '' or not (exclude and exclude:find(l, 1, true))
      if free and not taken[l:lower()] then labels[#labels + 1] = prefix .. l end
    end
  end
  add('', JUMP_LABELS)
  add('', JUMP_LABELS:upper())
  if not taken[JUMP_LABEL_PREFIX] then add(JUMP_LABEL_PREFIX, JUMP_LABELS) end
  for i, match in ipairs(matches) do
    match.label = labels[i]
    if match.label then
      items[#items + 1] = { match.line, match.col, match.col + 1, match.label }
    end
  end
end

--- The match a typed key picks, reading the second key of a two-key label.
--- Second value: true when keys were consumed without naming a label (the
--- prefix, then anything that is not one) - a cancel, not a pattern key.
local function pick_jump_label(matches, ch)
  local consumed = false
  if ch == JUMP_LABEL_PREFIX then
    local two_key = false
    for _, match in ipairs(matches) do
      if match.label and #match.label == 2 then two_key = true break end
    end
    if not two_key then return nil, false end
    local ok, second = pcall(vim.fn.getcharstr)
    if not ok then return nil, true end
    ch = JUMP_LABEL_PREFIX .. second
    consumed = true
  end
  for _, match in ipairs(matches) do
    if match.label == ch then return match, false end
  end
  return nil, consumed
end

--- A line inside a closed fold, other than the one line the fold shows:
--- Visual Studio draws nothing there, so it is no target for a label.
local function line_hidden(lnum)
  local closed = vim.fn.foldclosed(lnum)
  return closed ~= -1 and closed ~= lnum
end

--- Nearest first: by line distance from the cursor, then by column.
local function sort_nearest(matches, cursor)
  table.sort(matches, function(a, b)
    local da = math.abs(a.line - (cursor[1] - 1)) * 10000 + math.abs(a.col - cursor[2])
    local db = math.abs(b.line - (cursor[1] - 1)) * 10000 + math.abs(b.col - cursor[2])
    return da < db
  end)
end

--- EasyMotion / PeasyMotion-style jump: every word start in the visible
--- window is labeled at once, nothing to type first. The nearest words get
--- one key; when the 26 run out, the last keys of the alphabet become
--- prefixes of two-key labels (up to 676 targets). After a prefix only its
--- words stay labeled, by their second key. Any key that is no label
--- cancels. No backdrop: the labels cover the screen as it is.
function _G.vsneo.jump_words()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local matches = {}
  for lnum = vim.fn.line('w0'), vim.fn.line('w$') do
    if not line_hidden(lnum) then
      local text = vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ''
      local from = 1
      while true do
        -- Bytes past ASCII count as word characters: a multibyte letter
        -- must not split its word.
        local s = text:find('%f[%w_\128-\255]', from)
        if not s then break end
        if lnum ~= cursor[1] or s - 1 ~= cursor[2] then
          matches[#matches + 1] = { line = lnum - 1, col = s - 1 }
        end
        from = s + 1
      end
    end
  end
  if #matches == 0 then return end
  sort_nearest(matches, cursor)

  -- The fewest prefixes that cover every target: each one trades a single
  -- key for 26 two-key labels.
  local keys = #JUMP_LABELS
  local prefixes = 0
  while (keys - prefixes) + prefixes * keys < #matches and prefixes < keys do
    prefixes = prefixes + 1
  end
  local labels = {}
  for i = 1, keys - prefixes do labels[#labels + 1] = JUMP_LABELS:sub(i, i) end
  for p = keys - prefixes + 1, keys do
    for i = 1, keys do labels[#labels + 1] = JUMP_LABELS:sub(p, p) .. JUMP_LABELS:sub(i, i) end
  end
  for i, match in ipairs(matches) do match.label = labels[i] end

  overlay_active(1)
  local typed, target = '', nil
  while not target do
    local items, live = {}, {}
    for _, match in ipairs(matches) do
      if match.label and match.label:sub(1, #typed) == typed then
        live[#live + 1] = match
        items[#items + 1] = { match.line, match.col, match.col + 1, match.label:sub(#typed + 1) }
      end
    end
    if #live == 0 then break end
    overlay_labels(items)

    local ok, ch = pcall(vim.fn.getcharstr)
    if not ok or #ch ~= 1 then break end   -- a special key cancels; Escape matches no label
    typed = typed .. ch
    for _, match in ipairs(live) do
      if match.label == typed then target = match break end
    end
  end
  overlay_labels({})
  overlay_active(false)
  -- After the overlay is closed, and guarded: the buffer can have changed
  -- under the prompt, and an error here used to leave the overlay open -
  -- labels painted, Escape and Enter still routed to nvim.
  if target then
    pcall(function()
      vim.cmd("normal! m'")   -- jumplist, so '' walks back
      vim.api.nvim_win_set_cursor(0, { target.line + 1, target.col })
    end)
  end
end

--- flash-style jump: s, type to narrow the visible matches, press the shown
--- label to land on it. <CR> lands on the nearest match, <BS> edits the
--- pattern, <Esc> cancels. Matching is plain and case-insensitive, over the
--- visible window only.
function _G.vsneo.jump()
  overlay_active(1)
  overlay_backdrop(vim.fn.line('w0') - 1, 0, vim.fn.line('w$') - 1, -1)

  local function finish()
    overlay_labels({})
    overlay_active(false)   -- a boolean: 0 is truthy in Lua and would send 1
  end

  -- The overlay closes first, and the landing is guarded: see jump_words.
  local function land(match)
    finish()
    pcall(function()
      vim.cmd("normal! m'")   -- jumplist, so '' walks back
      vim.api.nvim_win_set_cursor(0, { match.line + 1, match.col })
    end)
  end

  local pattern = ''
  while true do
    local matches = {}
    if #pattern > 0 then
      local cursor = vim.api.nvim_win_get_cursor(0)
      local needle = pattern:lower()
      for lnum = vim.fn.line('w0'), vim.fn.line('w$') do
        local text = line_hidden(lnum) and ''
          or vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ''
        local from = 1
        while true do
          local start = text:lower():find(needle, from, true)
          if not start then break end
          matches[#matches + 1] = { line = lnum - 1, col = start - 1 }
          from = start + 1
        end
      end
      sort_nearest(matches, cursor)
    end

    -- flash's rule: a label must not be a character that would extend the
    -- pattern to a real match, or typing it to narrow jumps instead - with
    -- eighteen or more matches for the first letter, typing 'o' used to
    -- land on match #18.
    local taken = {}
    for _, match in ipairs(matches) do
      local text = vim.api.nvim_buf_get_lines(0, match.line, match.line + 1, false)[1] or ''
      local after = text:sub(match.col + #pattern + 1, match.col + #pattern + 1):lower()
      if after ~= '' then taken[after] = true end
    end

    -- [line, startByte, endByte, text]: empty text marks the whole match,
    -- text is the label box over its first character.
    local items = {}
    for _, match in ipairs(matches) do
      items[#items + 1] = { match.line, match.col, match.col + #pattern, '' }
    end
    assign_jump_labels(matches, items, taken)
    overlay_labels(items)

    -- A unique match is already the answer; flash does not wait either.
    if #matches == 1 then
      land(matches[1])
      return
    end

    local ok, ch = pcall(vim.fn.getcharstr)
    if not ok or ch == '\27' then finish() return end
    if ch == '\r' then
      if matches[1] then land(matches[1]) else finish() end
      return
    end
    if ch == '\128kb' then                  -- <BS>
      pattern = pattern:sub(1, -2)
      if pattern == '' then finish() return end
    elseif #ch == 1 then                    -- a printable ASCII byte
      local match, consumed = pick_jump_label(matches, ch)
      if match then land(match) return end
      if consumed then finish() return end
      pattern = pattern .. ch
    else
      finish()                              -- any other special key cancels
      return
    end
  end
end

-- Labels and macros do not mix (flash.nvim's rule): replaying, the label
-- prompt ate the macro's next key as a pick, so fxdw on a line with several
-- x landed elsewhere and w ran as a motion. Recording falls back too, so
-- the register holds the native keys (fx, not fx + label) that replay
-- reproduces. Fed with 'i' so the native key reads its target from the
-- register's own typeahead.
local function in_macro()
  return vim.fn.reg_executing() ~= '' or vim.fn.reg_recording() ~= ''
end
local function feed_native(key)
  vim.api.nvim_feedkeys((vim.v.count > 0 and tostring(vim.v.count) or '') .. key, 'ni', false)
end

--- vim.g.vsneo_jump_char_window: f/F/t/T label every match in the visible
--- window in the motion's direction, as flash.nvim's char mode with
--- jump_labels does: the cursor goes to the first match at once, the
--- further ones get labels, and any key that is not a label runs as
--- itself (flash's exclude list keeps hjkliardc free for that). Case
--- follows 'ignorecase' and 'smartcase'. The landing is a cursor set - no
--- native motion reaches another line - so the char search is recorded by
--- hand for ; and , to carry on. t and T stop one character short.
local CHAR_LABEL_EXCLUDE = 'hjkliardc'

-- flash's clever-f: after a window jump, the motion's own key repeats it -
-- lowercase onward, uppercase back - until any other key is typed (; and ,
-- aside, which are the same walk). on_key sees a key before its mapping
-- runs, and only typed keys count: the normal! commands the jump itself
-- runs must not end the state it is about to set.
-- A cursor that moves by anything else ends it too - a mouse click arrives
-- as a cursor set over RPC, no key at all. So the state holds the position
-- the walk left the cursor at, and a CursorMoved anywhere else ends it. A
-- typed ; or , moves natively: `moving` lets the next settle - its
-- CursorMoved, or the scheduled one when it found nothing and no
-- CursorMoved comes - record the new place instead. (A flag alone stayed
-- up after a ; that went nowhere, and the next click was taken for it.)
local char_repeat = nil   -- { key, ch, forward, till, pos, moving }
local function char_repeat_here(r)
  r.pos = vim.api.nvim_win_get_cursor(0)
  r.moving = false
end
local function char_repeat_settle(r)
  if char_repeat ~= r then return end
  local pos = vim.api.nvim_win_get_cursor(0)
  if r.moving then
    char_repeat_here(r)
  elseif pos[1] ~= r.pos[1] or pos[2] ~= r.pos[2] then
    char_repeat = nil
  end
end
vim.on_key(function(_, typed)
  local r = char_repeat
  if not r or not typed or typed == '' then return end
  if typed == ';' or typed == ',' then
    r.moving = true
    vim.schedule(function() char_repeat_settle(r) end)
  elseif typed ~= r.key:lower() and typed ~= r.key:upper() then
    char_repeat = nil
  end
end)
vim.api.nvim_create_autocmd('CursorMoved', {
  group = vim.api.nvim_create_augroup('vsneo_char_repeat', { clear = true }),
  callback = function()
    if char_repeat then char_repeat_settle(char_repeat) end
  end,
})

--- One repeat step, as the native motion would take it if it crossed lines
--- (and so past the window too). search() applies 'ignorecase'/'smartcase'.
--- Matches on lines hidden in a closed fold are passed over.
local function char_repeat_step(key)
  local r = char_repeat
  local forward = r.forward == (key == key:lower())
  local origin = vim.api.nvim_win_get_cursor(0)
  -- t and T rest one short of a match: step onto it first, or the search
  -- finds the same one again.
  if r.till then vim.cmd('normal! ' .. (forward and 'l' or 'h')) end
  local pattern = '\\V' .. (r.ch == '\\' and '\\\\' or r.ch)
  local flags = forward and 'W' or 'bW'
  -- t and T need a character to rest on beside the match, on its line: one
  -- at the line's edge on that side is no target (flash's rule too).
  local function no_target(lnum)
    if line_hidden(lnum) then return true end
    if not r.till then return false end
    local col = vim.api.nvim_win_get_cursor(0)[2]
    if forward then return col == 0 end
    return col + 1 >= #vim.api.nvim_get_current_line()
  end
  local found = vim.fn.search(pattern, flags)
  while found ~= 0 and no_target(found) do found = vim.fn.search(pattern, flags) end
  if found == 0 then
    vim.api.nvim_win_set_cursor(0, origin)
  elseif r.till then
    vim.cmd('normal! ' .. (forward and 'h' or 'l'))
  end
  char_repeat_here(r)
end

local function jump_char_window(key, ch)
  local cursor = vim.api.nvim_win_get_cursor(0)
  local forward = key == 'f' or key == 't'
  local till = key == 't' or key == 'T'
  -- Before the search, found or not, as Vim's own f records its character:
  -- a failed fq must not leave ; repeating the search before it.
  vim.fn.setcharsearch({
    char = ch, forward = forward and 1 or 0,
    ['until'] = (key == 't' or key == 'T') and 1 or 0,
  })
  local fold = vim.o.ignorecase and not (vim.o.smartcase and ch:find('%u'))
  local needle = fold and ch:lower() or ch
  -- In buffer order, cut at the cursor; reversed below for F and T, so
  -- matches[1] is always the one the native motion would reach first.
  local matches = {}
  local first = forward and cursor[1] or vim.fn.line('w0')
  local last = forward and vim.fn.line('w$') or cursor[1]
  for lnum = first, last do
    local text = line_hidden(lnum) and ''
      or vim.api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ''
    if fold then text = text:lower() end
    local from = 1
    while true do
      local s = text:find(needle, from, true)
      if not s then break end
      local ahead = lnum ~= cursor[1]
        or (forward and s - 1 > cursor[2]) or (not forward and s - 1 < cursor[2])
      -- t rests before its match and T after it, on the match's own line:
      -- one at that edge of the line has no such place and is no target
      -- (flash's rule too). It used to be landed on itself.
      local edge = till and ((forward and s == 1) or (not forward and s == #text))
      if ahead and not edge then matches[#matches + 1] = { line = lnum - 1, col = s - 1 } end
      from = s + 1
    end
  end
  if #matches == 0 then return end
  if not forward then
    for i = 1, math.floor(#matches / 2) do
      matches[i], matches[#matches + 1 - i] = matches[#matches + 1 - i], matches[i]
    end
  end

  local repeating = { key = key, ch = ch, forward = forward, till = till }
  -- Guarded: the label landing runs after a prompt, and the buffer can have
  -- changed under it.
  local function land(match)
    pcall(function()
      vim.api.nvim_win_set_cursor(0, { match.line + 1, match.col })
      if repeating.till then vim.cmd('normal! ' .. (forward and 'h' or 'l')) end
    end)
    char_repeat = repeating
    char_repeat_here(repeating)
  end

  vim.cmd("normal! m'")   -- once, at the origin: '' walks back to it
  land(matches[1])
  if #matches == 1 then return end
  -- State goes out on CursorMoved, which cannot fire inside a mapping:
  -- without this the caret stayed at the origin behind the labels.
  push()

  -- The first match is where the cursor now is: marked, not labeled. The
  -- motion's own letter repeats instead of labeling.
  local rest = vim.list_slice(matches, 2)
  local items = { { matches[1].line, matches[1].col, matches[1].col + 1, '' } }
  assign_jump_labels(rest, items, nil, CHAR_LABEL_EXCLUDE .. key:lower() .. key:upper())
  overlay_active(1)
  if forward then
    overlay_backdrop(cursor[1] - 1, cursor[2], vim.fn.line('w$') - 1, -1)
  else
    overlay_backdrop(vim.fn.line('w0') - 1, 0, cursor[1] - 1, cursor[2])
  end
  overlay_labels(items)
  local ok, pick = pcall(vim.fn.getcharstr)
  local match, consumed
  if ok and pick ~= '\27' then match, consumed = pick_jump_label(rest, pick) end
  overlay_labels({})
  overlay_active(false)

  if not ok or pick == '\27' or consumed then return end   -- stay on the first
  -- The label key, typed, ended the repeat: land sets it again.
  if match then land(match) return end
  -- ; and , are the walk itself. Fed back they would move natively with no
  -- typed key behind them, and the CursorMoved that follows ended the repeat.
  if pick == ';' or pick == ',' then
    if char_repeat == repeating then
      char_repeat_step(pick == ';' and key:lower() or key:upper())
    end
    return
  end
  vim.api.nvim_feedkeys(pick, 'm', false)
end

--- flash-style f/F/t/T: read the target char, and when the line holds
--- several matches in that direction, label them and let the label key
--- pick one. Zero or one match never shows labels, and the landing is
--- always the native motion (fed with a count), so ; and , keep working.
local function jump_char(key)
  if in_macro() then feed_native(key) return end
  if char_repeat and vim.v.count == 0 and key:lower() == char_repeat.key:lower() then
    char_repeat_step(key)
    return
  end
  -- Read before getcharstr: the count belongs to this motion. It used to be
  -- dropped by every feedkeys below, so 3fx behaved like fx.
  local count1 = vim.v.count1
  local ok, ch = pcall(vim.fn.getcharstr)
  -- Anything that is not one printable byte (Escape, arrows, multibyte)
  -- cannot be labeled: hand the whole thing back to the native motion.
  if not ok or #ch ~= 1 or ch:byte() < 32 then
    if ok then vim.api.nvim_feedkeys(tostring(count1) .. key .. ch, 'n', false) end
    return
  end
  -- A counted motion names its target already; labels would only get in
  -- the way of 3fx.
  if count1 > 1 then
    vim.api.nvim_feedkeys(tostring(count1) .. key .. ch, 'n', false)
    return
  end

  local window = vim.g.vsneo_jump_char_window
  if window and window ~= 0 then jump_char_window(key, ch) return end

  local forward = key == 'f' or key == 't'
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()

  -- Match byte columns in motion order (nearest first), each paired with
  -- the count the native motion needs to reach it.
  local matches = {}
  if forward then
    local from = cursor[2] + 2   -- 1-based start just past the cursor
    local count = 0
    while true do
      local s = line:find(ch, from, true)
      if not s then break end
      count = count + 1
      matches[#matches + 1] = { col = s - 1, count = count }
      from = s + 1
    end
  else
    local found = {}
    local from = 1
    while true do
      local s = line:find(ch, from, true)
      if not s or s - 1 >= cursor[2] then break end
      found[#found + 1] = s - 1
      from = s + 1
    end
    for i = #found, 1, -1 do
      matches[#matches + 1] = { col = found[i], count = #found - i + 1 }
    end
  end

  if #matches == 0 then return end
  if #matches == 1 then
    vim.api.nvim_feedkeys(key .. ch, 'n', false)
    return
  end

  overlay_active(1)
  if forward then
    overlay_backdrop(cursor[1] - 1, cursor[2], cursor[1] - 1, -1)
  else
    overlay_backdrop(cursor[1] - 1, 0, cursor[1] - 1, cursor[2])
  end
  local items = {}
  for _, match in ipairs(matches) do match.line = cursor[1] - 1 end
  assign_jump_labels(matches, items)
  overlay_labels(items)

  local ok2, pick = pcall(vim.fn.getcharstr)
  local picked, consumed
  if ok2 and pick ~= '\27' then picked, consumed = pick_jump_label(matches, pick) end
  overlay_labels({})
  overlay_active(false)

  if not ok2 or pick == '\27' or consumed then return end   -- cancel: no jump at all

  if picked then
    local count = picked.count > 1 and tostring(picked.count) or ''
    vim.api.nvim_feedkeys(count .. key .. ch, 'n', false)
    return
  end

  -- Not a label: behave as if the labels never appeared - native motion to
  -- the first match, then the key gets its normal meaning.
  vim.api.nvim_feedkeys(key .. ch, 'n', false)
  vim.api.nvim_feedkeys(pick, 'n', false)
end

for _, key in ipairs({ 'f', 'F', 't', 'T' }) do
  vim.keymap.set('n', key, function() jump_char(key) end,
    { silent = true, desc = 'VSNeo: ' .. key .. ' with jump labels' })
end

------------------------------------------------------------------
-- Search highlights (hlsearch)
--
-- nvim owns the pattern and the regex engine; Visual Studio owns the
-- pixels. We ask nvim for every match of getreg('/') and send the
-- positions over RPC so the extension can draw them. Keeping the regex
-- here means Vim's own syntax (\v, \c, \<, etc.) works unchanged.
------------------------------------------------------------------

local last_search_pattern = nil
-- { buf, first, last }: the 1-based line range the last scan covered.
local last_search_range = nil

-- Only the lines around the window are scanned. Visual Studio draws matches
-- for its visible lines only, and a whole-buffer scan - every line copied
-- out and run through the Vimscript bridge - after every typing pause was
-- O(file) work on the main loop that also has to process the next key. The
-- margin (a window height, at least 200 lines) absorbs a VS view that shows
-- more than nvim's window (collapsed regions, a viewport sync in flight);
-- scrolling past it rescans (WinScrolled, CursorMoved below).
local function search_scan_range()
  local w0, w1 = vim.fn.line('w0'), vim.fn.line('w$')
  local margin = math.max(w1 - w0 + 1, 200)
  return w0, w1, math.max(1, w0 - margin),
         math.min(vim.api.nvim_buf_line_count(0), w1 + margin)
end

-- vim.defer_fn schedules, it does not debounce: every trigger in a burst
-- (mirrored typing fires TextChanged per keystroke) used to stack its own
-- full O(buffer) rescan on nvim's single-threaded main loop - the same loop
-- that processes the incoming mirror edits and nvim_input. Stopping the
-- pending timer before rescheduling turns a burst into one scan per pause.
local search_timers = {}
local function schedule_search_scan(key, ms, fn)
  local t = search_timers[key]
  if t and not t:is_closing() then
    t:stop()
    t:close()
  end
  search_timers[key] = vim.defer_fn(fn, ms)
end

-- match() and matchstrpos() honour 'ignorecase' but never 'smartcase' - that
-- is a rule of the search commands, not of the regex engine - so with both
-- set, /Foo matched foo as well. Vim's test: an uppercase letter in the
-- pattern, not counting the ones after a backslash (\S, \W).
local function with_smartcase(pattern)
  if vim.o.ignorecase and vim.o.smartcase
     and not pattern:find('\\[cC]')
     and pattern:gsub('\\.', ''):find('%u') then
    return '\\C' .. pattern
  end
  return pattern
end

-- The [n/N] chip's numbers. The scan above covers the window plus a margin,
-- but the chip is about the whole buffer: it used to say [1/240] in a
-- 5000-line file and drift once scrolled. searchcount walks the buffer
-- natively (bounded by the timeout, so a huge file reports a floor rather
-- than stalling the main loop) and, anchored at the scan's first line, says
-- how many matches precede it; the extension adds the index within the
-- scanned list. Sent before the matches, so the count is in place when
-- their arrival triggers the redraw.
--
-- That walk is the costliest thing a scan does - about 38 ms on a
-- 20,000-line file with a common word - on the loop that also handles the
-- next key. So it runs only when its answer can be seen and has changed:
-- never while typing (the chip is hidden in insert and replace, and every
-- typing pause rescans), never with the chip off, and not again for the
-- same buffer state, pattern and anchor. A skipped count is owed
-- (search_count.stale) and settled when insert or replace ends.
-- cache: { buf, changedtick, pattern, first, before, total, incomplete, case }.
-- case is 'ignorecase' and 'smartcase': they change the count without
-- moving the changedtick.
-- One table, not three locals: the companion's main chunk is near Lua's
-- 200-local limit.
local search_count = { cache = nil, stale = false }

function search_count.wanted()
  local c = vim.g.vsneo_search_count
  if c == false or c == 0 then return false end
  local k = vim.api.nvim_get_mode().mode:sub(1, 1)
  return k ~= 'i' and k ~= 'R'
end

function search_count.send(buf, pattern, first)
  if not search_count.wanted() then
    search_count.stale = true
    return
  end
  search_count.stale = false
  local tick = vim.api.nvim_buf_get_changedtick(buf)
  local c = search_count.cache
  local case = (vim.o.ignorecase and 1 or 0) + (vim.o.smartcase and 2 or 0)
  if not (c and c[1] == buf and c[2] == tick and c[3] == pattern and c[4] == first
          and c[8] == case) then
    local before, total, incomplete = 0, -1, 0
    local okc, sc = pcall(vim.fn.searchcount, {
      recompute = 1, maxcount = 0, timeout = 50, pattern = pattern, pos = { first, 1, 0 },
    })
    if okc and type(sc) == 'table' and sc.total then
      before = (sc.current or 0) - (sc.exact_match or 0)
      total = sc.total
      incomplete = sc.incomplete or 0
    end
    c = { buf, tick, pattern, first, before, total, incomplete, case }
    search_count.cache = c
  end
  if c[6] < 0 then return end   -- searchcount failed: the extension keeps its own
  vim.rpcnotify(chan, 'vsneo_search_count', c[5], c[6], c[7])
end

local function send_search_matches(force, pattern_override)
  local pattern
  if pattern_override ~= nil then
    -- While the search cmdline is open, the partial pattern lives in
    -- getcmdline(); getreg('/') still holds the *previous* search until <CR>
    -- lands. The override is how incremental search gets live matches.
    pattern = pattern_override
  else
    -- Pattern and hlsearch state both live in nvim. Nothing to send means
    -- "clear the highlights", which is exactly what :nohlsearch should do.
    if vim.v.hlsearch == 0 then
      last_search_pattern = nil
      last_search_range = nil
      vim.rpcnotify(chan, 'vsneo_search_matches', {})
      return
    end

    pattern = vim.fn.getreg('/')
  end

  if pattern == '' then
    last_search_pattern = nil
    last_search_range = nil
    vim.rpcnotify(chan, 'vsneo_search_matches', {})
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local w0, w1, first, last = search_scan_range()

  -- Same pattern, no edit, window still inside the scanned range: nothing
  -- changed. This keeps CursorMoved and WinScrolled cheap.
  local covered = last_search_range ~= nil
    and last_search_range[1] == buf
    and w0 >= last_search_range[2] and w1 <= last_search_range[3]
  if not force and pattern == last_search_pattern and covered then
    return
  end
  last_search_pattern = pattern

  -- A pattern that does not compile (for example while it is still being
  -- typed) has no matches to show, and matchstrpos would throw on it.
  if not pcall(vim.regex, pattern) then
    return
  end

  last_search_range = { buf, first, last }
  local matches = {}

  -- Hard cap: a one-character pattern in a big file is one match per
  -- character, and the whole list travels in a single msgpack frame.
  local max_matches = 5000

  -- One native call for the whole range. The old loop crossed the Vimscript
  -- bridge once per match (matchstrpos), about 2.4x slower on a busy range.
  -- matchbufline matches against the whole line, so ^, \< and \zs keep
  -- their context.
  local scan_pattern = with_smartcase(pattern)
  local ok_m, found = pcall(vim.fn.matchbufline, buf, scan_pattern, first, last)
  if not ok_m then return end
  for _, m in ipairs(found) do
    -- 0-based line, 0-based byte columns: ColumnMapper on the C# side
    -- expects exactly this.
    matches[#matches + 1] = { m.lnum - 1, m.byteidx, m.byteidx + #m.text }
    if #m.text == 0 then
      -- matchbufline gives up on a line at its first empty match (foo\|^,
      -- x*, foo\zs), so the rest of that line is matched one at a time.
      -- matchstrpos with a count of 1 keeps anchors against the whole
      -- line; an empty match must advance or the loop never ends.
      local line = vim.api.nvim_buf_get_lines(buf, m.lnum - 1, m.lnum, false)[1] or ''
      local offset = m.byteidx + 1
      while offset <= #line and #matches < max_matches do
        local r = vim.fn.matchstrpos(line, scan_pattern, offset, 1)
        local s, e = r[2], r[3]
        if s < 0 then break end
        matches[#matches + 1] = { m.lnum - 1, s, e }
        offset = e == s and (e + 1) or e
      end
    end
    if #matches >= max_matches then break end
  end

  search_count.send(buf, pattern, first)
  vim.rpcnotify(chan, 'vsneo_search_matches', matches)
end

-- After a / or ? search is entered.
vim.api.nvim_create_autocmd('CmdlineLeave', {
  group = group,
  pattern = { '/', '?' },
  callback = function()
    schedule_search_scan('leave', 50, function() send_search_matches(true) end)
  end,
})

-- :nohlsearch changes v:hlsearch without a motion, edit or event of its own,
-- and it arrives every way there is: typed, from a <Cmd> mapping (kickstart's
-- <Esc>, nvim's default <C-L>), from :normal. A CmdlineLeave ':' hook saw only
-- the typed one, and it shared the 'leave' timer with the / and ? scan, so a
-- : command within 50 ms of a search replaced that forced scan with one that
-- returned early. So every key schedules a look at v:hlsearch once it has
-- been processed, and a change rescans - off, that is the empty list that
-- clears Visual Studio's highlights. The search register is watched the same
-- way: :let @/ = ... (a "* without moving" mapping) changes the pattern with
-- no motion either, and the ':' hook was its only rescan.
-- In a block: the main chunk is at Lua's 200-local limit.
do
  local hlsearch_seen, pattern_seen = vim.v.hlsearch, vim.fn.getreg('/')
  vim.on_key(function()
    schedule_search_scan('hlsearch', 0, function()
      local hl, pat = vim.v.hlsearch, vim.fn.getreg('/')
      if hl == hlsearch_seen and pat == pattern_seen then return end
      hlsearch_seen, pattern_seen = hl, pat
      send_search_matches(false)
    end)
  end, vim.api.nvim_create_namespace('vsneo_hlsearch'))
end

-- While the search is being typed. CmdlineChanged fires per keystroke, which
-- CursorMoved does not: incsearch jumps the text cursor but the autocmd stays
-- silent for the small per-character steps (measured - one event for the whole
-- typing session). push() is called explicitly so the current-match highlight
-- on the C# side follows those jumps.
vim.api.nvim_create_autocmd('CmdlineChanged', {
  group = group,
  pattern = { '/', '?' },
  callback = function()
    schedule_search_scan('cmdline', 30, function()
      local t = vim.fn.getcmdtype()
      if t ~= '/' and t ~= '?' then return end -- cmdline closed meanwhile
      send_search_matches(false, vim.fn.getcmdline())
      push()
    end)
  end,
})

-- After edits and buffer switches the matches may have moved.
vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'BufEnter' }, {
  group = group,
  callback = function()
    schedule_search_scan('edit', 100, function() send_search_matches(true) end)
  end,
})

-- * and # set the pattern without leaving a command line. CursorMoved is the
-- only signal they produce, and the pattern check inside keeps this cheap.
vim.api.nvim_create_autocmd('CursorMoved', {
  group = group,
  callback = function()
    schedule_search_scan('moved', 50, function() send_search_matches(false) end)
  end,
})

-- Scrolling beyond the scanned range needs the matches there; inside it the
-- range check in send_search_matches returns at once.
vim.api.nvim_create_autocmd('WinScrolled', {
  group = group,
  callback = function()
    schedule_search_scan('scrolled', 30, function() send_search_matches(false) end)
  end,
})

-- The count a typing session skipped (search_count.send) is settled once
-- the chip can show again: insert or replace left, or the chip switched on
-- by a :source. The rescan is forced, so the matches go along and the chip
-- redraws with them.
vim.api.nvim_create_autocmd('ModeChanged', {
  group = group,
  pattern = { 'i*:*', 'R*:*' },
  callback = function()
    if not search_count.stale then return end
    schedule_search_scan('count', 0, function()
      if search_count.stale and search_count.wanted() then send_search_matches(true) end
    end)
  end,
})
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = function()
    if search_count.stale then
      schedule_search_scan('count', 0, function()
        if search_count.stale and search_count.wanted() then send_search_matches(true) end
      end)
    end
  end,
})

------------------------------------------------------------------
-- Marks on the scrollbar (ScrollbarMarkTagger.cs)
--
-- Visual Studio draws a tick on its scrollbar for every mark in a document;
-- nvim owns the marks, so it reports them: vsneo_marks is [path, list] with
-- one [0-based line, name] per mark - a-z for the current buffer, and A-Z
-- that point into it. Setting a mark moves nothing and fires no event, so the
-- list is re-checked shortly after any key (and after edits, which shift
-- marks, and on buffer switches); it is sent only when it changed, so the
-- ordinary keystroke costs one short getmarklist().
------------------------------------------------------------------

local sent_marks = {}   -- path -> signature of the list last sent

local function send_marks()
  local buf = vim.api.nvim_get_current_buf()
  local path = vim.api.nvim_buf_get_name(buf)
  if path == '' then return end

  local list = {}
  for _, m in ipairs(vim.fn.getmarklist(buf)) do
    local name = m.mark:sub(2)
    if name:match('^%l$') then list[#list + 1] = { m.pos[2] - 1, name } end
  end
  for _, m in ipairs(vim.fn.getmarklist()) do
    local name = m.mark:sub(2)
    if name:match('^%u$') and m.pos[1] == buf then list[#list + 1] = { m.pos[2] - 1, name } end
  end
  table.sort(list, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)

  local parts = {}
  for i, e in ipairs(list) do parts[i] = e[1] .. ':' .. e[2] end
  local signature = table.concat(parts, ',')
  if sent_marks[path] == signature then return end
  sent_marks[path] = signature

  vim.rpcnotify(chan, 'vsneo_marks', path, list)
end

local marks_ns = vim.api.nvim_create_namespace('vsneo_marks')
vim.on_key(function()
  schedule_search_scan('marks', 40, send_marks)
end, marks_ns)

vim.api.nvim_create_autocmd({ 'BufEnter', 'TextChanged' }, {
  group = group,
  callback = function()
    schedule_search_scan('marks', 40, send_marks)
  end,
})

------------------------------------------------------------------
-- User configuration
--
-- The extension starts nvim with -u NORC and the companion sources the
-- user's config itself, further down: init.lua / init.vim in the config
-- directory, else ~/.vsneorc. Much of the audience is coming from VsVim, and
-- most of a .vsvimrc ports verbatim - including the :vsc lines, via the shim
-- below.
------------------------------------------------------------------

-- VsVim's ':vsc Some.Command' works here too: user commands must start with
-- an uppercase letter, so the real command is :Vsc and a cmdline abbreviation
-- preserves the lowercase spelling. The position guard stops it rewriting a
-- 'vsc' that appears later in the line, e.g. inside :s/vsc/x/.
local vs_command_names = {}
function _G.vsneo._set_vs_commands(names)
  vs_command_names = names
end

vim.api.nvim_create_user_command('Vsc', function(opts)
  _G.vsneo.cmd(opts.args)
end, {
  nargs = '+',
  desc = 'VSNeo: run a Visual Studio command',
  -- Any part of the name, ignoring case (joinl finds Edit.JoinLines), names
  -- that start with it first. The command name only: what follows it is the
  -- command's own argument. Anchored on Vsc, so :silent Vsc completes too.
  -- Read off the text before the cursor, not the lead: with the cursor in
  -- the name of :Vsc Edit.F file.cs, nvim passes "Edit.F file.cs" as lead.
  complete = function(_, cmdline, cursorpos)
    local word = cmdline:sub(1, cursorpos):match('[Vv]sc%s+(%S*)$')
    if not word then return {} end
    local needle = word:lower()
    local starts, contains = {}, {}
    for _, name in ipairs(vs_command_names) do
      local at = name:lower():find(needle, 1, true)
      if at == 1 then starts[#starts + 1] = name
      elseif at then contains[#contains + 1] = name end
    end
    return vim.list_extend(starts, contains)
  end,
})
vim.cmd([[cnoreabbrev <expr> vsc (getcmdtype() == ':' && getcmdpos() <= 4) ? 'Vsc' : 'vsc']])

vim.api.nvim_create_user_command('Vsclist', function(opts)
  _G.vsneo.seeky('vscommands', opts.args)
end, { nargs = '*', desc = 'VSNeo: find and run a Visual Studio command' })
vs_abbrev('vsclist', 'Vsclist')

vim.api.nvim_create_user_command('Sethandler', function(opts)
  vim.rpcnotify(chan, 'vsneo_sethandler', opts.args)
end, { nargs = '+', desc = 'VSNeo: choose Visual Studio or Neovim ownership for a key' })
vs_abbrev('sethandler', 'Sethandler')

vim.api.nvim_create_user_command('VSNeoToggle', function(opts)
  local state = vim.trim(opts.args):lower()
  if state ~= '' and state ~= 'on' and state ~= 'off' then
    vim.api.nvim_echo({ { 'VSNeoToggle: expected on, off or nothing', 'ErrorMsg' } }, true, {})
    return
  end
  vim.rpcnotify(chan, 'vsneo_toggle', state)
end, {
  nargs = '?',
  complete = function() return { 'on', 'off' } end,
  desc = 'VSNeo: enable or disable Vim input without restarting Neovim',
})

-- :VSNeoInfo - the extension's diagnostics report (also Tools > VSNeo >
-- Diagnostics, which works before Neovim starts). rpcrequest blocks nvim
-- until the answer arrives; user-invoked, never on a key path.
vim.api.nvim_create_user_command('VSNeoInfo', function()
  local ok, report = pcall(vim.rpcrequest, chan, 'vsneo_info')
  if not ok then
    report = 'VSNeoInfo failed: ' .. tostring(report)
  end
  vim.api.nvim_echo({ { tostring(report), 'None' } }, true, {})
end, { desc = 'VSNeo: show extension, Neovim and session diagnostics' })

-- :Seeky [mode] [query] - the embedded picker, Telescope's :Telescope. The
-- query is the rest of the line, verbatim. From visual mode (:'<,'>Seeky
-- grep) with no query, the selection's first line is the query: a grep
-- pattern is one line, and taking the first is closer to intent than
-- refusing. 'lines' searches the current file (unsaved edits included);
-- 'resume' reopens the last picker exactly as it was left.
local SEEKY_MODES = { 'files', 'grep', 'lines', 'symbols', 'outline', 'git', 'mixed', 'resume',
  'buffers', 'oldfiles', 'marks', 'registers', 'diagnostics', 'keymaps', 'command_history',
  'search_history', 'vscommands', 'quickfix', 'breakpoints' }
vim.api.nvim_create_user_command('Seeky', function(opts)
  local mode, query = opts.args:match('^(%S*)%s*(.*)$')
  if mode == '' then mode = 'files' end
  if query == '' and opts.range > 0 then
    -- With no visual selection ever made (:5Seeky grep), visualmode() is ''
    -- and getregion throws E475: take the range's first line instead.
    if vim.fn.visualmode() ~= '' then
      local region = vim.fn.getregion(vim.fn.getpos("'<"), vim.fn.getpos("'>"),
        { type = vim.fn.visualmode() })
      query = vim.trim(region[1] or '')
    else
      query = vim.trim(vim.fn.getline(opts.line1))
    end
  end
  _G.vsneo.seeky(mode, query)
end, {
  nargs = '*',
  range = true,
  desc = 'VSNeo: Seeky picker (files, grep, lines, symbols, outline, git, mixed, resume, buffers, '
    .. 'oldfiles, marks, registers, diagnostics, keymaps, command_history, search_history, quickfix, breakpoints)',
  complete = function(lead, line)
    -- Only the first argument is a mode; the rest is free text.
    if line:match('^%S*Seeky%s+%S+%s') then return {} end
    return vim.tbl_filter(function(m) return vim.startswith(m, lead) end, SEEKY_MODES)
  end,
})

-- Vim's quickfix-refinement command is not built into every nvim version VSNeo
-- supports. Push the filtered list so :colder still returns to the unfiltered export.
vim.api.nvim_create_user_command('Cfilter', function(opts)
  local ok, regex = pcall(vim.regex, opts.args)
  if not ok then
    vim.api.nvim_echo({ { 'Cfilter: ' .. tostring(regex), 'ErrorMsg' } }, true, {})
    return
  end

  local current = vim.fn.getqflist({ title = true, items = true })
  local items = {}
  for _, entry in ipairs(current.items) do
    local matches = regex:match_str(entry.text or '') ~= nil
    if opts.bang then matches = not matches end
    if matches then items[#items + 1] = entry end
  end
  vim.fn.setqflist({}, ' ', { nr = '$', title = current.title, items = items })
end, { nargs = '+', bang = true, desc = 'VSNeo: filter quickfix entries by text (! rejects matches)' })

-- netrw cannot work here: its directory buffers are foreign buffers Visual
-- Studio can never show, and the snap-back would eat them. The plugin still
-- loads - plugins come from startup, before this script runs - so its
-- commands are overridden outright (force). The file explorer is Visual
-- Studio's Solution Explorer; SyncWithActiveDocument makes it select the
-- file being edited, which is what "explore from here" means. The split
-- variants collapse to the same target - Visual Studio has the one explorer.
local function solution_explorer()
  _G.vsneo.cmd('SolutionExplorer.SyncWithActiveDocument')
  _G.vsneo.cmd('View.SolutionExplorer')
end
for _, name in ipairs({ 'Explore', 'Ex', 'Vexplore', 'Sexplore', 'Hexplore', 'Texplore' }) do
  vim.api.nvim_create_user_command(name, solution_explorer,
    { force = true, desc = 'VSNeo: Visual Studio Solution Explorer' })
end

-- :e must never reach nvim itself: it would load the file into a buffer nvim
-- owns - Visual Studio never opens it, the mirror ignores its edits ("some
-- other document"), and the state pushes keep reporting positions from a file
-- nobody is showing. Worse, a later mirror for the same path hits E95 naming
-- its own buffer. Files are Visual Studio's to open. File.OpenFile focuses an
-- already-open document, so this doubles as :b; a bare :e reopens the current
-- file, which is where Visual Studio's own changed-on-disk prompt lives. The
-- bang is accepted and ignored: conflict decisions about the file belong to
-- Visual Studio. Same uppercase-plus-abbreviation shim as :Vsc, verified
-- against real nvim: the guards keep :s/e/x/ untouched.
vim.api.nvim_create_user_command('Edit', function(opts)
  local path = opts.args ~= '' and opts.args or vim.api.nvim_buf_get_name(0)
  if path == '' then return end
  -- Absolute, so a relative path resolves against nvim's cwd once, here,
  -- rather than against whatever directory Visual Studio happens to favour.
  local abs = vim.fn.fnamemodify(path, ':p')
  -- A directory is an explorer request (:e .), not a file open.
  if vim.fn.isdirectory(abs) == 1 then
    solution_explorer()
    return
  end
  _G.vsneo.cmd('File.OpenFile', abs)
end, { nargs = '?', bang = true, complete = 'file', desc = 'VSNeo: open file in Visual Studio' })
vs_abbrev('e', 'Edit') -- also after a |, for :w | e foo
vs_abbrev('edit', 'Edit')

-- :b resolves against nvim's buffer list but the target is opened in Visual
-- Studio. A buffer nvim loaded itself (:b with a path it read from disk) is
-- exactly what the mirror's adoption exists for, so this is safe either way.
-- Numbers and name substrings, like the real :b; a miss or a non-file buffer
-- is an error message (which ext_messages renders), never a desync.
vim.api.nvim_create_user_command('Buffer', function(opts)
  local arg = opts.args
  local byNumber = tonumber(arg)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(b)
    local hit = byNumber ~= nil and b == byNumber
      or (byNumber == nil and name ~= '' and name:lower():find(arg:lower(), 1, true) ~= nil)
    if hit then
      if name == '' then
        vim.api.nvim_err_writeln('E86: buffer ' .. arg .. ' is not a file Visual Studio can open')
        return
      end
      _G.vsneo.cmd('File.OpenFile', vim.fn.fnamemodify(name, ':p'))
      return
    end
  end
  vim.api.nvim_err_writeln('E86: buffer does not exist: ' .. arg)
end, { nargs = 1, complete = 'buffer', desc = 'VSNeo: open buffer in Visual Studio' })
vim.cmd([[cnoreabbrev <expr> b      (getcmdtype() == ':' && getcmdpos() <= 2) ? 'Buffer' : 'b']])
vim.cmd([[cnoreabbrev <expr> buffer (getcmdtype() == ':' && getcmdpos() <= 7) ? 'Buffer' : 'buffer']])

-- :bn/:bp walk Visual Studio's tabs, not nvim's buffer list - Visual Studio
-- is the window manager (same rule as the :split family), and its tab order
-- is the order you are looking at. The orders differ; the gesture matches.
vim.api.nvim_create_user_command('Bnext', function() _G.vsneo.cmd('Window.NextTab') end,
  { desc = 'VSNeo: next Visual Studio tab' })
vim.api.nvim_create_user_command('Bprevious', function() _G.vsneo.cmd('Window.PreviousTab') end,
  { desc = 'VSNeo: previous Visual Studio tab' })
vim.cmd([[cnoreabbrev <expr> bn        (getcmdtype() == ':' && getcmdpos() <= 3) ? 'Bnext' : 'bn']])
vim.cmd([[cnoreabbrev <expr> bnext    (getcmdtype() == ':' && getcmdpos() <= 6) ? 'Bnext' : 'bnext']])
vim.cmd([[cnoreabbrev <expr> bp        (getcmdtype() == ':' && getcmdpos() <= 3) ? 'Bprevious' : 'bp']])
vim.cmd([[cnoreabbrev <expr> bprevious (getcmdtype() == ':' && getcmdpos() <= 10) ? 'Bprevious' : 'bprevious']])

-- gf is deliberately NOT mapped: many configs bind it themselves (the sample
-- rc sends it to Edit.GoToFile), and native gf already lands on a real file
-- through the extension's follow logic - nvim loads the file, Visual Studio
-- opens or activates it. No key is stolen from nvim for it.

-- nvim ships its own gc/gcc mappings (since 0.10), so "unmapped" cannot tell
-- the user's gc from nvim's. Snapshot the mappings before the rc: one that
-- reads the same afterwards is nvim's and may be replaced.
local maps_before_rc = {}
for _, lhs in ipairs({ 'gc', 'gcc', '=', '==' }) do
  for _, mode in ipairs({ 'n', 'x' }) do
    maps_before_rc[mode .. lhs] = vim.fn.maparg(lhs, mode, false, true)
  end
end
local function user_mapped(lhs, mode)
  local now = vim.fn.maparg(lhs, mode, false, true)
  return next(now) ~= nil and not vim.deep_equal(now, maps_before_rc[mode .. lhs])
end

-- The user's config: either a Neovim config directory or the ~/.vsneorc
-- pair, never both.
--
-- stdpath('config') is %LOCALAPPDATA%\vsneo unless the extension was pointed
-- elsewhere (NVIM_APPNAME / XDG_CONFIG_HOME, see NvimLaunch.cs). An init.lua
-- or init.vim there is the config, and it is sourced HERE rather than by
-- nvim's startup (-u NORC): after the defaults and vsneo.* above exist, so a
-- config can call them and its mappings win, and before the forced options
-- below. Plugin managers that set themselves up when called cope with the
-- late start (lazy.nvim, mini.deps, vim.pack: verified with lazy.nvim -
-- start plugins, VeryLazy, keys and InsertEnter all load); ones that lean on
-- nvim's startup-time plugin load (vim-plug, packer) do not.
--
-- pcall: a broken config must not abort the companion, or the re-assert
-- below - and with it the whole viewport contract - would silently not
-- happen. Nothing renders vim.notify here; the cmdline margin does render
-- ext_messages, and :messages keeps it for later.
local function source_config(file, label)
  local ok, err = pcall(vim.cmd, 'source ' .. vim.fn.fnameescape(file))
  if not ok then
    vim.notify('VSNeo: ' .. label .. ' failed: ' .. tostring(err), vim.log.levels.ERROR)
  end
end

local function norm(path) return vim.fs.normalize(path):lower() end

local rc = vim.fn.expand('~/.vsneorc')
local luarc = vim.fn.expand('~/.vsneorc.lua')
local config_dir = vim.fn.stdpath('config')
local user_init = nil
for _, name in ipairs({ 'init.lua', 'init.vim' }) do
  local file = vim.fs.joinpath(config_dir, name)
  if not user_init and vim.fn.filereadable(file) == 1 then user_init = file end
end

-- Whose file a path is: the config directory's or the rc pair's. The
-- trailing slash keeps vsneo-data (lazy.nvim's plugins) out of vsneo.
local config_root = norm(config_dir) .. '/'
local function is_user_file(path)
  path = norm(path)
  return path == norm(rc) or path == norm(luarc) or path:sub(1, #config_root) == config_root
end

-- Insert mappings on the typing keys - and on the keys completion plugins
-- (nvim-cmp, blink.cmp) map besides them - are claimed from Visual Studio
-- only when the user's own config made them (see collect_imaps). Claimed,
-- Enter and Tab stop reaching IntelliSense and smart indent for good, and a
-- plugin mapping them is not the user asking for that. nvim keeps no origin
-- for Lua mappings (their sid is -8, all of them), so it is recorded here
-- for every insert mapping of these keys: the first stack frame outside
-- $VIMRUNTIME names the file that asked. A config's own vim.keymap.set, its
-- lua/ modules and a lazy spec's config function count; a plugin's setup(),
-- and lazy's keys handler acting for a spec, do not.
local TYPING_KEYS = {}
for _, key in ipairs({ '<CR>', '<BS>', '<Tab>', '<S-Tab>', '<Del>',
  '<C-Space>', '<Up>', '<Down>', '<C-E>', '<C-Y>', '<C-F>', '<C-B>', '<C-K>' }) do
  TYPING_KEYS[key] = true
end
local typing_by_user = {} -- lhs -> { user, rhs, callback } of the last Lua mapping
local runtime_root = norm(vim.env.VIMRUNTIME or '') .. '/'
local set_keymap = vim.api.nvim_set_keymap
vim.api.nvim_set_keymap = function(mode, lhs, rhs, opts)
  if type(mode) == 'string' and mode:find('[i!]') and type(lhs) == 'string' then
    local key = vim.fn.keytrans(vim.keycode(lhs))
    if TYPING_KEYS[key] then
      local user = false
      for level = 2, 50 do
        local info = debug.getinfo(level, 'S')
        if not info then break end
        if info.source:sub(1, 1) == '@' then
          local file = norm(info.source:sub(2))
          if file:sub(1, #runtime_root) ~= runtime_root then
            user = is_user_file(file)
            break
          end
        end
      end
      local result = set_keymap(mode, lhs, rhs, opts)
      -- As nvim_get_keymap reports it (maparg() spells the rhs otherwise:
      -- <C-n> for its <C-N>), to tell it apart from a later :inoremap,
      -- which does not come through here.
      for _, made in ipairs(vim.api.nvim_get_keymap('i')) do
        if made.lhs == key then
          typing_by_user[key] = { user = user, rhs = made.rhs or '', callback = made.callback }
        end
      end
      return result
    end
  end
  return set_keymap(mode, lhs, rhs, opts)
end

-- A global insert mapping m (nvim_get_keymap) on a typing key, made by the
-- user's config? A Lua one was recorded above. Its sid cannot say: a plugin's
-- setup() called from init.lua carries init.lua's. A vimscript one
-- (:inoremap) carries its own script.
local function typing_map_is_users(m)
  local made = typing_by_user[m.lhs]
  if made and made.rhs == (m.rhs or '') and made.callback == m.callback then return made.user end
  if (m.sid or 0) > 0 then
    local script = vim.fn.getscriptinfo({ sid = m.sid })[1]
    return script ~= nil and is_user_file(script.name)
  end
  return false
end

-- What sourcing the config may take away is put back afterwards, after
-- everything the config added:
-- * nvim's startup is over by now, and what it loaded is on the runtimepath:
--   matchit (packadd'ed by $VIMRUNTIME/plugin), the ~/.vsneo packages, the
--   site directories. lazy.nvim resets the runtimepath when it is set up,
--   which in a terminal happens BEFORE that load and here happens after it:
--   the plugin files had run, their autoload half was gone, and % failed
--   with "Unknown function: matchit#Match_wrapper".
-- * lazy.nvim also resets 'packpath' to $VIMRUNTIME, and :packadd from
--   ~/.vsneo/pack then failed with E919.
-- * The current window: lazy.nvim's first-run install opens its view as a
--   float and enters it, and the mirror and the viewport sync would have run
--   against that window. Floats the config opened are closed - nothing
--   draws them here.
local function restore_after_config(before)
  for option, dirs in pairs(before.paths) do
    local now = {}
    for _, dir in ipairs(vim.opt[option]:get()) do now[norm(dir)] = true end
    for _, dir in ipairs(dirs) do
      if not now[norm(dir)] then vim.opt[option]:append(dir) end
    end
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if not before.wins[win] and vim.api.nvim_win_get_config(win).relative ~= '' then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  if vim.api.nvim_win_is_valid(before.win) then vim.api.nvim_set_current_win(before.win) end
end

-- nvim's startup kept the config directory off the runtimepath (--cmd in
-- NvimLaunch.cs), or its plugin/ files ran before init.lua - before its
-- mapleader, and before the companion's defaults, which then replaced their
-- mappings. Back on it now, where Neovim has it while init.lua runs: first,
-- and its after/ last.
do
  local on_rtp = {}
  for _, dir in ipairs(vim.opt.runtimepath:get()) do on_rtp[norm(dir)] = true end
  if not on_rtp[norm(config_dir)] then vim.opt.runtimepath:prepend(config_dir) end
  local config_after = vim.fs.joinpath(config_dir, 'after')
  if not on_rtp[norm(config_after)] then vim.opt.runtimepath:append(config_after) end
end

local before = {
  paths = { runtimepath = vim.opt.runtimepath:get(), packpath = vim.opt.packpath:get() },
  wins = {},
  win = vim.api.nvim_get_current_win(),
}
for _, win in ipairs(vim.api.nvim_list_wins()) do before.wins[win] = true end

if user_init then
  -- -u NORC leaves it unset, and configs open themselves through it.
  vim.env.MYVIMRC = user_init
  source_config(user_init, user_init)
  if vim.fn.filereadable(rc) == 1 or vim.fn.filereadable(luarc) == 1 then
    vim.notify('VSNeo: ~/.vsneorc and ~/.vsneorc.lua are not read while ' .. user_init
      .. ' exists; move what you need into it and delete them', vim.log.levels.WARN)
  end
else
  if vim.fn.filereadable(rc) == 1 then source_config(rc, '~/.vsneorc') end
  -- The Lua twin, sourced after the vimscript rc. vimscript mappings cannot
  -- carry a desc, and the which-key popup reads desc first - so this is where
  -- mappings meant to show up with real names live (see examples/vsneorc.lua).
  if vim.fn.filereadable(luarc) == 1 then
    local ok, err = pcall(dofile, luarc)
    if not ok then
      vim.notify('VSNeo: ~/.vsneorc.lua failed: ' .. tostring(err), vim.log.levels.ERROR)
    end
  end
end

-- The config directory's ftdetect/, plugin/ and after/ twins, in Neovim's
-- order: after the init file. Startup's filetype detection ran while the
-- directory was hidden and loads only once, so its ftdetect files go into
-- the filetypedetect group here. A plugin manager that loaded any of them
-- already (lazy.nvim sources the runtimepath's plugin files at setup) is not
-- repeated.
do
  local sourced = {}
  for _, script in ipairs(vim.fn.getscriptinfo()) do sourced[norm(script.name)] = true end
  vim.cmd('augroup filetypedetect')
  for _, sub in ipairs({ 'ftdetect', 'after/ftdetect' }) do
    for _, ext in ipairs({ 'vim', 'lua' }) do
      for _, file in ipairs(vim.fn.globpath(config_dir, sub .. '/*.' .. ext, false, true)) do
        if not sourced[norm(file)] then source_config(file, file) end
      end
    end
  end
  vim.cmd('augroup END')
  for _, sub in ipairs({ 'plugin', 'after/plugin' }) do
    for _, ext in ipairs({ 'vim', 'lua' }) do
      for _, file in ipairs(vim.fn.globpath(config_dir, sub .. '/**/*.' .. ext, false, true)) do
        if not sourced[norm(file)] then source_config(file, file) end
      end
    end
  end
end

-- The default config directory keeps the terminal Neovim's apart, and with
-- it nvim-data: Treesitter parsers installed there (nvim-treesitter's main
-- branch puts them in site/parser) served af/if/]m before the config
-- directory existed. That site directory stays readable, last on the
-- runtimepath; its plugin/ files are not loaded by this.
if vim.env.NVIM_APPNAME == 'vsneo' then
  local data_home = vim.env.XDG_DATA_HOME or vim.env.LOCALAPPDATA
  local site = data_home and vim.fs.joinpath(data_home, 'nvim-data', 'site')
  if site and vim.fn.isdirectory(site) == 1 then table.insert(before.paths.runtimepath, site) end
end
restore_after_config(before)

-- s is Vim's own command (cl), so the labeled jump takes the key only when
-- the config asks: vim.g.vsneo_s_jump = 'flash' (or true) for the flash-style
-- jump, 'words' for the word jump. Read after the config and its plugin files, once: a mapping of
-- the user's on s wins, and vsneo.jump() / vsneo.jump_words() bind to any
-- other key without it. The style is read on each press.
local s_jump = vim.g.vsneo_s_jump
if s_jump and s_jump ~= 0 and vim.fn.maparg('s', 'n') == '' then
  vim.keymap.set('n', 's', function()
    if in_macro() then feed_native('s') return end
    if vim.g.vsneo_s_jump == 'words' then _G.vsneo.jump_words() else _G.vsneo.jump() end
  end, { silent = true, desc = 'VSNeo: labeled jump' })
end

-- The <leader> defaults, after the rc so that its mapleader applies (both
-- sample rcs set it to Space, and got \rn instead). A user mapping on the
-- same keys wins: only an unmapped lhs gets the default.
for lhs, command in pairs({
  ['<leader>rn'] = 'Refactor.Rename',
  ['<leader>ca'] = 'View.QuickActionsForPosition',
  ['<leader>f'] = 'Edit.FormatDocument',
  -- nvim's undo tree must not run (see :Undo above); these walk Visual
  -- Studio's history instead. U has no line-undo equivalent: plain undo.
  ['g-'] = 'Edit.Undo',
  ['g+'] = 'Edit.Redo',
  ['U'] = 'Edit.Undo',
}) do
  if vim.fn.maparg(lhs, 'n') == '' then act(lhs, command) end
end

-- The Seeky pickers under <leader>s, Telescope-style. Stricter than the rule
-- above: a user mapping that overlaps the keys at all wins (mapcheck), since
-- a default <leader>sw beside a user's <leader>sw) would make the user's wait
-- out 'timeoutlen'. The Ctrl+Shift+Alt chords stay as well - they work from
-- insert mode, these are for normal mode.
for _, m in ipairs({
  { '<leader>sf', 'files', 'files' },
  { '<leader>sg', 'grep', 'live grep' },
  { '<leader>sw', 'grep', 'grep the word under the cursor', true },
  { '<leader>s/', 'lines', 'search the current file' },
  { '<leader>ss', 'symbols', 'workspace symbols' },
  { '<leader>so', 'outline', 'document outline' },
  { '<leader>sm', 'git', 'git modified files' },
  { '<leader>sr', 'resume', 'resume the last picker' },
  { '<leader>sb', 'buffers', 'open documents' },
  { '<leader>s.', 'oldfiles', 'recent files' },
  { "<leader>s'", 'marks', 'marks' },
  { '<leader>s"', 'registers', 'registers' },
  { '<leader>sd', 'diagnostics', 'diagnostics (Error List)' },
  { '<leader>sk', 'keymaps', 'keymaps' },
  { '<leader>s:', 'command_history', 'command history' },
  { '<leader>s?', 'search_history', 'search history' },
  { '<leader>sq', 'quickfix', 'the quickfix list' },
  { '<leader>sB', 'breakpoints', 'breakpoints' },
}) do
  local lhs, mode, what, word = m[1], m[2], m[3], m[4]
  if vim.fn.mapcheck(lhs, 'n') == '' then
    vim.keymap.set('n', lhs, function()
      _G.vsneo.seeky(mode, word and vim.fn.expand('<cword>') or '')
    end, { silent = true, desc = 'Seeky: ' .. what })
  end
end

-- Semantic selection in visual mode: + grows to the enclosing syntax node,
-- - shrinks back (nvim-treesitter's incremental selection, by the language
-- service). Visual-mode + and - are the line motions nobody uses there.
for lhs, command in pairs({
  ['+'] = 'Edit.ExpandSelection',
  ['-'] = 'Edit.ContractSelection',
}) do
  if vim.fn.maparg(lhs, 'x') == '' then
    vim.keymap.set('x', lhs, function() _G.vsneo.cmd_select(command) end,
      { desc = (lhs == '+' and 'Expand' or 'Contract') .. ' selection (VS)' })
  end
end

-- Visual Studio commands as operators (vsneo.operator), unless the rc
-- mapped the keys. gc is comment.nvim's key; = replaces nvim's own, whose
-- 'indentexpr' is not the language service's formatter and gets C# wrong.
for _, op in ipairs({
  { 'gc', 'Edit.CommentSelection', 'Comment (VS)' },
  { '=', 'Edit.FormatSelection', 'Format (VS)' },
}) do
  local lhs, command, desc = op[1], op[2], op[3]
  local line_lhs = lhs .. lhs:sub(-1)
  if not user_mapped(lhs, 'n') and not user_mapped(lhs, 'x') then
    vim.keymap.set({ 'n', 'x' }, lhs, _G.vsneo.operator(command), { expr = true, desc = desc })
  end
  -- gcc / == : the current line, like comment.nvim and Vim's ==.
  if not user_mapped(line_lhs, 'n') then
    vim.keymap.set('n', line_lhs, function() return _G.vsneo.operator(command)() .. '_' end,
      { expr = true, desc = desc .. ' line' })
  end
end

------------------------------------------------------------------
-- Syntax text objects and motions
--
-- af/if (function), ac/ic (class), ]m [m ]M [M (method start/end), ]] [[
-- (type start). The best answer available, in order:
--   1. Visual Studio: Roslyn for C# (Editor/SyntaxTargets.cs), its code model
--      for C++ and anything else that has one (Editor/CodeModelTargets.cs).
--      nvim asks
--      with an rpcrequest and waits: an operator-pending or motion key, so
--      the round trip costs nothing anyone feels, and the extension always
--      answers (a timeout answers too). "no_tree" means Roslyn does not own
--      this file; nil means it does and there is no target.
--   2. nvim's treesitter, when nvim has a parser for the file's language
--      (it ships C; C++ and others need one installed). Only the parser is
--      used - VSNeo keeps treesitter's highlighter off.
--   3. Visual Studio's outlining regions, already mirrored in as folds: the
--      innermost region around the cursor for af/if and ac/ic alike (regions
--      do not say what they are), a count going outward.
--   4. For the motions, nvim's built-in key: ]] [[ ]m [m mean something in C
--      and C++ code, and must not turn into nothing there.
--
-- % across #if/#elif/#else/#endif and #region/#endregion needs none of
-- this: nvim's own matchit does it, from the C# and C ftplugins.
------------------------------------------------------------------

local NO_TREE = 'no_tree'

local function vs_syntax(op, count)
  local buf, tick = vim.api.nvim_get_current_buf(), vim.b.changedtick
  local cur = vim.api.nvim_win_get_cursor(0)
  local ok, res = pcall(vim.rpcrequest, chan, 'vsneo_syntax',
    vim.api.nvim_buf_get_name(0), cur[1], cur[2], op, count or 1)
  if not ok then
    -- A failed or timed-out answer is no target, not "no tree": the
    -- fallbacks would answer for a file Visual Studio does own - a C# dac
    -- took the innermost outlining region (the method) for the class.
    vim.api.nvim_echo({ { 'VSNeo: ' .. tostring(res), 'WarningMsg' } }, false, {})
    return nil
  end
  -- nvim services other calls while it waits (a tab switch, a caret or
  -- scroll echo), and an answer about a buffer, text or cursor that has
  -- moved since describes something else: daf deleted rows of whichever
  -- buffer was current by then. Refusing is not enough under an operator:
  -- the cursor's move would be the motion it applies to, so it goes back.
  local now = vim.api.nvim_win_get_cursor(0)
  if vim.api.nvim_get_current_buf() ~= buf then return nil end
  if vim.b.changedtick ~= tick or now[1] ~= cur[1] or now[2] ~= cur[2] then
    pcall(vim.api.nvim_win_set_cursor, 0, cur)
    return nil
  end
  if res == nil or res == vim.NIL then return nil end
  return res
end

-- Linewise when the range owns its lines (starts at the first non-blank,
-- ends at the last), as SyntaxTargets decides for Roslyn. Rows 1-based,
-- columns 0-based bytes, end inclusive - the shape every source returns.
local function owns_lines(sr, sc, er, ec)
  local first = vim.api.nvim_buf_get_lines(0, sr - 1, sr, false)[1] or ''
  local last = vim.api.nvim_buf_get_lines(0, er - 1, er, false)[1] or ''
  return first:sub(1, sc):match('^%s*$') ~= nil and last:sub(ec + 2):match('^%s*$') ~= nil
end

local function range_target(sr, sc, er, ec)
  return { sr, sc, er, ec, owns_lines(sr, sc, er, ec) }
end

-- Between a pair of braces (1-based rows, 0-based byte columns of { and }):
-- the lines strictly inside when each brace stands alone at its end of the
-- body, else the characters between them, whitespace trimmed; nil when
-- nothing is between. The rule SyntaxTargets.BetweenBraces keeps: line
-- distance alone made `{ a = 1;` over `return a; }` empty, and with a line
-- between them dif deleted only that line.
local function between_braces(open_row, open_col, close_row, close_col)
  local function line(r) return vim.api.nvim_buf_get_lines(0, r - 1, r, false)[1] or '' end
  if close_row > open_row
     and line(open_row):sub(open_col + 2):match('^%s*$')
     and line(close_row):sub(1, close_col):match('^%s*$') then
    if close_row - open_row == 1 then return nil end
    return { open_row + 1, 0, close_row - 1, math.max(#line(close_row - 1) - 1, 0), true }
  end
  local parts = vim.api.nvim_buf_get_text(0, open_row - 1, open_col + 1, close_row - 1, close_col, {})
  local si, sc, ei, ec
  for i, p in ipairs(parts) do
    local c = p:find('%S')
    if c then si, sc = i, c - 1; break end
  end
  if not si then return nil end
  for i = #parts, 1, -1 do
    local c = parts[i]:match('.*()%S')
    if c then ei, ec = i, c - 1; break end
  end
  -- The first part starts after the {; the others at their line's start.
  local function col(i, c) return i == 1 and open_col + 1 + c or c end
  return { open_row + si - 1, col(si, sc), open_row + ei - 1, col(ei, ec), false }
end

-- ---- 2. treesitter ------------------------------------------------------

-- Node kinds across the common grammars (C, C++, C#, Java, JS/TS, Rust, Go,
-- Python, Lua). Declarations without a body are not functions here.
local TS_FUNCTION = {
  function_definition = true, function_declaration = true, method_definition = true,
  method_declaration = true, constructor_declaration = true, destructor_declaration = true,
  lambda_expression = true, arrow_function = true, ['function'] = true, function_expression = true,
  function_item = true, local_function_statement = true, func_literal = true,
}
local TS_MEMBER = {   -- for ]m: not lambdas
  function_definition = true, function_declaration = true, method_definition = true,
  method_declaration = true, constructor_declaration = true, destructor_declaration = true,
  function_item = true, local_function_statement = true,
}
local TS_CLASS = {
  class_specifier = true, struct_specifier = true, union_specifier = true, enum_specifier = true,
  class_declaration = true, struct_declaration = true, interface_declaration = true,
  record_declaration = true, enum_declaration = true, class_definition = true, class = true,
  struct_item = true, enum_item = true, impl_item = true, trait_item = true,
}

local function ts_root()
  local ok, parser = pcall(vim.treesitter.get_parser, 0)
  if not ok or not parser then return nil end
  local ok2, trees = pcall(function() return parser:parse() end)
  if not ok2 or not trees or not trees[1] then return nil end
  return trees[1]:root()
end

local function ts_body(node)
  local body = node:field('body')[1]
  if body then return body end
  for child in node:iter_children() do   -- C specifiers: field_declaration_list
    local t = child:type()
    if t == 'field_declaration_list' or t == 'declaration_list' or t == 'class_body'
       or t == 'compound_statement' or t == 'block' or t == 'enumerator_list' then
      return child
    end
  end
  return nil
end

local function ts_matches(node, kinds)
  return kinds[node:type()] and (kinds ~= TS_CLASS or ts_body(node) ~= nil)
end

-- nil only when there is no parser: a tree with nothing around the cursor is
-- false, an answer - not a reason to fall back to the outlining regions (daf
-- in a C #include block took the region of the includes).
local function ts_object(op, count)
  local root = ts_root()
  if not root then return nil end
  local kinds = op:match('^function') and TS_FUNCTION or TS_CLASS
  local cur = vim.api.nvim_win_get_cursor(0)
  local line = vim.api.nvim_get_current_line()
  -- Indentation counts as inside the declaration that starts on the line.
  local col = math.max(cur[2], (line:find('%S') or 1) - 1)
  local node = root:named_descendant_for_range(cur[1] - 1, col, cur[1] - 1, col)
  local depth = 0
  while node do
    if ts_matches(node, kinds) then
      depth = depth + 1
      if depth == count then break end
    end
    node = node:parent()
  end
  if not node then return false end

  if op:match('_outer$') then
    local sr, sc, er, ec = node:range()   -- 0-based, end exclusive
    if ec == 0 and er > sr then er = er - 1; ec = #(vim.api.nvim_buf_get_lines(0, er, er + 1, false)[1] or '') end
    return range_target(sr + 1, sc, er + 1, math.max(ec - 1, 0))
  end
  local body = ts_body(node)
  if not body then return false end
  local br, bc, er, ec = body:range()
  local text = vim.treesitter.get_node_text(body, 0)
  if text:sub(1, 1) == '{' and text:sub(-1) == '}' then
    return between_braces(br + 1, bc, er + 1, ec - 1) or false
  end
  return { br + 1, bc, er + 1, math.max(ec - 1, 0), false }   -- an expression body
end

local function ts_motion(op, count)
  local root = ts_root()
  if not root then return nil end
  local kinds = op:match('^function') and TS_MEMBER or TS_CLASS
  local want_end = op:match('_end$') ~= nil
  local positions = {}
  local function walk(node)
    if ts_matches(node, kinds) then
      local sr, sc, er, ec = node:range()
      if want_end then
        if ec == 0 and er > sr then er = er - 1; ec = #(vim.api.nvim_buf_get_lines(0, er, er + 1, false)[1] or '') end
        positions[#positions + 1] = { er + 1, math.max(ec - 1, 0) }
      else
        positions[#positions + 1] = { sr + 1, sc }
      end
    end
    for child in node:iter_children() do
      if child:named() then walk(child) end
    end
  end
  walk(root)
  table.sort(positions, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
  local cur = vim.api.nvim_win_get_cursor(0)
  local function after(p) return p[1] > cur[1] or (p[1] == cur[1] and p[2] > cur[2]) end
  local function before(p) return p[1] < cur[1] or (p[1] == cur[1] and p[2] < cur[2]) end
  local seen = 0
  if op:match('_next_') then
    for _, p in ipairs(positions) do
      if after(p) then seen = seen + 1; if seen == count then return { p[1], p[2], p[1], p[2], false } end end
    end
  else
    for i = #positions, 1, -1 do
      if before(positions[i]) then seen = seen + 1; if seen == count then return { positions[i][1], positions[i][2], positions[i][1], positions[i][2], false } end end
    end
  end
  return false   -- a tree, and nothing further: not a reason to fall back
end

-- ---- 3. Visual Studio's outlining regions ------------------------------

-- The same regions ar/ir select (region_around); only the shape differs.
local function region_object(op, count)
  local r = region_around(vim.api.nvim_win_get_cursor(0)[1], count)
  if not r then return nil end
  local s, e = r.s, r.e
  local last = vim.api.nvim_buf_get_lines(0, e - 1, e, false)[1] or ''
  if op:match('_outer$') then return { s, 0, e, math.max(#last - 1, 0), true } end
  -- Inner: between the header and the closing line, skipping a lone '{'.
  local is = s + 1
  if (vim.api.nvim_buf_get_lines(0, is - 1, is, false)[1] or ''):match('^%s*{%s*$') then is = is + 1 end
  local ie = e - 1
  if ie < is then return nil end
  local ilast = vim.api.nvim_buf_get_lines(0, ie - 1, ie, false)[1] or ''
  return { is, 0, ie, math.max(#ilast - 1, 0), true }
end

-- ---- the mappings --------------------------------------------------------

-- [startRow, startByte, endRow, endByteInclusive, linewise] as a selection.
-- In operator-pending mode the visual selection is what the operator acts on
-- (the text-object technique); in visual mode the kind switches if needed.
local function select_syntax_target(t)
  local want = t[5] and 'V' or 'v'
  if vim.api.nvim_get_mode().mode ~= want then vim.cmd('normal! ' .. want) end
  vim.api.nvim_win_set_cursor(0, { t[1], t[2] })
  vim.cmd('normal! o')
  vim.api.nvim_win_set_cursor(0, { t[3], t[4] })
end

for _, obj in ipairs({
  { 'af', 'function_outer', 'a function' },
  { 'if', 'function_inner', 'inner function' },
  { 'ac', 'class_outer', 'a class' },
  { 'ic', 'class_inner', 'inner class' },
}) do
  local lhs, op, desc = obj[1], obj[2], obj[3]
  if vim.fn.maparg(lhs, 'x') == '' and vim.fn.maparg(lhs, 'o') == '' then
    vim.keymap.set({ 'x', 'o' }, lhs, function()
      local count = vim.v.count1
      local t = vs_syntax(op, count)
      if t == NO_TREE then
        t = ts_object(op, count)
        if t == nil then t = region_object(op, count) end
      end
      if type(t) == 'table' then select_syntax_target(t) end
    end, { desc = desc })
  end
end

-- Motions: a jumplist entry so '' comes back, and linewise under an operator.
-- A start motion is exclusive there, as Vim's ]m is: d]m takes whole lines up
-- to the line before the next method, d[m from the method's line to the one
-- before the cursor - inclusive, it deleted the next declaration's header and
-- left its { behind. An end motion (]M [M) includes its line. With no tree
-- anywhere, the built-in key runs instead, with the same count - fed
-- noremap, so it is nvim's own, and under an operator it completes it.
for _, m in ipairs({
  { ']m', 'function_next_start', 'next method start' },
  { '[m', 'function_prev_start', 'previous method start' },
  { ']M', 'function_next_end', 'next method end' },
  { '[M', 'function_prev_end', 'previous method end' },
  { ']]', 'class_next_start', 'next type' },
  { '[[', 'class_prev_start', 'previous type' },
}) do
  local lhs, op, desc = m[1], m[2], m[3]
  if vim.fn.maparg(lhs, 'n') == '' and vim.fn.maparg(lhs, 'x') == '' and vim.fn.maparg(lhs, 'o') == '' then
    vim.keymap.set({ 'n', 'x', 'o' }, lhs, function()
      local count = vim.v.count1
      local t = vs_syntax(op, count)
      if t == NO_TREE then
        t = ts_motion(op, count)
        if t == nil then
          local keys = (vim.v.count > 0 and tostring(vim.v.count) or '') .. lhs
          vim.api.nvim_feedkeys(keys, 'n', false)
          return
        end
      end
      if type(t) ~= 'table' then return end
      vim.cmd("normal! m'")
      if vim.api.nvim_get_mode().mode:sub(1, 2) == 'no' then
        if op:match('_start$') then
          local row = vim.api.nvim_win_get_cursor(0)[1]
          local a, b = row, t[1] - 1                     -- down: up to the line before
          if t[1] < row then a, b = t[1], row - 1 end    -- up: from it, not the cursor's
          -- On the cursor's own line the plain move is Vim's exclusive charwise one.
          if t[1] ~= row and b >= a then return select_syntax_target({ a, 0, b, 0, true }) end
        else
          vim.cmd('normal! V')
        end
      end
      vim.api.nvim_win_set_cursor(0, { t[1], t[2] })
    end, { desc = desc })
  end
end

-- These are invariants, not preferences (see the top of this file for why each
-- one matters): the viewport synchroniser, the mirrored buffer and the
-- invisible-chrome layout all assume them. A user rc runs after the initial
-- setup and could casually break any of them with a 'set wrap', so they are
-- asserted again, last, unconditionally - and again after every :source of
-- the rc, which used to bring 'set inccommand=nosplit' (the preview-edit
-- hazard above) or wrap straight back.
-- SourcePost fires for every ftplugin, indent and syntax file sourced on a
-- FileType - half a dozen per opened C# file - and each of the pushes that
-- ride it used to go out for all of them, fanned out as a UI post to every
-- open view. Nothing under $VIMRUNTIME changes a vsneo setting; a user's
-- own :source of any file still does. ColorScheme and doautocmd (no file)
-- pass. The keymap push stays broad on purpose: plugins define mappings.
local runtime_dir = vim.fs.normalize(vim.env.VIMRUNTIME or ''):lower()
local function unless_runtime(fn)
  return function(args)
    if args.event == 'SourcePost' and runtime_dir ~= '' and args.file ~= '' then
      local file = vim.fs.normalize(args.file):lower()
      if file:sub(1, #runtime_dir) == runtime_dir then return end
    end
    fn()
  end
end

-- 'cmdheight' is read, not applied. ext_messages zeroes nvim's at attach, but
-- a later 'set cmdheight=2' sticks and takes rows from the window like a
-- status line does: the window then has N lines fewer than the view, and L,
-- M, <C-d> and the scroll sync all land N lines off. So nvim's stays 0 and
-- the value goes to the extension, where it sets how many lines a message
-- may have before it opens the pager (Vim's more prompt).
local cmdheight, sent_cmdheight = 0, nil
local function send_cmdheight()
  if cmdheight == sent_cmdheight then return end
  sent_cmdheight = cmdheight
  vim.rpcnotify(chan, 'vsneo_cmdheight', cmdheight)
end

-- 'laststatus' the same way: nvim's stays 0, and the value asked for decides
-- whether Visual Studio draws a statusline under each view (2; see
-- 075-statusline.lua). The rc has already run here (060), and nvim's own
-- default is 2 as well, so at load only a value somebody set counts.
local statusline = {
  laststatus = vim.api.nvim_get_option_info2('laststatus', {}).was_set
    and vim.o.laststatus or 0,
}

-- A tabline or a winbar takes a row from nvim's window the way a status line
-- does (bufferline sets showtabline=2, dropbar and barbecue a winbar per
-- window), and every scroll then lands that many lines off. Nothing draws
-- either here, so both stay off; winbar is window-local, so every window.
local function no_window_chrome()
  vim.o.showtabline = 0
  vim.go.winbar = ''
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.wo[win].winbar ~= '' then vim.wo[win].winbar = '' end
  end
end

-- Scroll animation plugins move nvim's own window step by step, and Visual
-- Studio's view follows nvim's topline (see 000-core.lua). Forced like the
-- options below. snacks reads g:snacks_scroll only in its default
-- scroll.filter - a config's own filter never asks - and LazyVim's
-- <leader>uS toggle reads the module's own state, so once the module is
-- loaded it is switched off at the source as well.
local function no_scroll_animation()
  if vim.g.snacks_scroll ~= false then vim.g.snacks_scroll = false end
  if vim.g.minianimate_disable ~= true then vim.g.minianimate_disable = true end
  local scroll = package.loaded['snacks.scroll']
  if type(scroll) == 'table' and scroll.enabled and type(scroll.disable) == 'function' then
    pcall(scroll.disable)
  end
end

-- A toggle mapping flips the globals with no event to catch it (LazyVim's
-- mini.animate extra maps <leader>ua to one): a watcher on g: puts them
-- back, scheduled - a watcher must not write the key it is watching.
_G.VSNeoNoScrollAnimation = function() vim.schedule(no_scroll_animation) end
vim.cmd([[
  function! VSNeoNoScrollAnimationWatch(dict, key, change) abort
    call v:lua.VSNeoNoScrollAnimation()
  endfunction
  call dictwatcheradd(g:, 'snacks_scroll', 'VSNeoNoScrollAnimationWatch')
  call dictwatcheradd(g:, 'minianimate_disable', 'VSNeoNoScrollAnimationWatch')
]])

local function reassert_forced()
  -- Set before the OptionSet below existed (the rc), or with :noautocmd.
  if vim.o.cmdheight ~= 0 then
    cmdheight = vim.o.cmdheight
    vim.o.cmdheight = 0
  end
  send_cmdheight()
  -- Not on the load-time call: that value was read above, and from here on
  -- this sees our own 0 unless a later source set it again.
  if vim.o.laststatus ~= 0 and statusline.push then
    statusline.laststatus = vim.o.laststatus
  end
  if statusline.push then statusline.push() end
  vim.o.wrap = false
  vim.o.sidescrolloff = 0
  vim.o.splitkeep = 'topline'
  vim.o.laststatus = 0
  no_window_chrome()
  vim.o.swapfile = false
  vim.o.inccommand = ''
  -- The key that opens the command-line window from the command line: a
  -- window Visual Studio cannot show (see 030-windows.lua).
  vim.o.cedit = ''
  vim.o.backup = false
  vim.o.writebackup = false
  vim.opt.shortmess:append('A')
  vim.wo.foldmethod = 'manual'
  vim.wo.foldlevel = 99
  no_scroll_animation()
end
reassert_forced()
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = unless_runtime(reassert_forced),
})
-- The ones that size the window are also forced against a live ':set', which
-- fires no SourcePost - and against a plugin's config, which lazy.nvim runs
-- on VeryLazy or an event, long after the config's own SourcePost.
vim.api.nvim_create_autocmd('OptionSet', {
  group = group,
  pattern = { 'showtabline', 'winbar' },
  callback = no_window_chrome,
})
-- OptionSet does not fire for an option set inside another autocmd (they do
-- not nest), and that is where plugins set these: bufferline in lazy's
-- VeryLazy, dropbar and barbecue in BufWinEnter. Checked again once such an
-- event is over.
vim.api.nvim_create_autocmd({ 'BufWinEnter', 'WinNew', 'User' }, {
  group = group,
  callback = function(args)
    if args.event ~= 'User' or args.match == 'VeryLazy' or args.match == 'LazyLoad' then
      vim.schedule(no_window_chrome)
    end
    -- snacks' scroll enables itself in its setup, which lazy.nvim runs
    -- there; switched off once that has happened.
    if args.event == 'User' and (args.match == 'VeryLazy' or args.match == 'LazyLoad') then
      vim.schedule(no_scroll_animation)
    end
  end,
})
vim.api.nvim_create_autocmd('OptionSet', {
  group = group,
  pattern = { 'cmdheight', 'laststatus' },
  callback = function(args)
    if args.match == 'cmdheight' then
      cmdheight = math.max(0, tonumber(vim.v.option_new) or 0)
    else
      statusline.laststatus = tonumber(vim.v.option_new) or 0
    end
    vim.o.cmdheight = 0
    vim.o.laststatus = 0
    send_cmdheight()
    if statusline.push then statusline.push() end
  end,
})

------------------------------------------------------------------
-- Highlight groups as configuration
--
-- nvim renders nothing, but the extension draws search matches and the yank
-- flash as WPF adornments - and their colors come from here, so a ':hi Search
-- guibg=...' line in ~/.vsneorc really does change what Visual Studio shows.
-- Positional args with -1 for "unset": keeps the C# msgpack reader trivial.
-- Runs after the rc precisely so user definitions are the ones we read.
------------------------------------------------------------------

local function hl_bg(name)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  if ok and hl and hl.bg then return hl.bg end
  return -1
end

-- The fourth value is vim.g.vsneo_search_count (on unless false/0): the
-- [3/17] chip Visual Studio draws at the end of the current match's line.
-- It rides this push because it belongs to the same drawing, and SourcePost
-- re-sends it so ':source' toggles it live.
local function send_highlights()
  local cur = hl_bg('CurSearch')
  if cur == -1 then cur = hl_bg('IncSearch') end
  local count = vim.g.vsneo_search_count
  local count_on = not (count == false or count == 0)
  vim.rpcnotify(chan, 'vsneo_highlights', hl_bg('Search'), cur, hl_bg('IncSearch'),
    count_on and 1 or 0)
end

send_highlights()
vim.api.nvim_create_autocmd({ 'ColorScheme', 'SourcePost' }, {
  group = group,
  callback = unless_runtime(send_highlights),   -- see unless_runtime above
})

-- vim.g.vsneo_undo_flash (on unless false/0): u and Ctrl+R flash what they
-- changed (UndoFlashAdornment). Undo is Visual Studio's, so the extension
-- finds the changed text itself; only the switch comes from here, re-sent on
-- SourcePost so ':source' toggles it live.
local function send_undo_flash()
  local v = vim.g.vsneo_undo_flash
  vim.rpcnotify(chan, 'vsneo_undo_flash', (v == false or v == 0) and 0 or 1)
end

send_undo_flash()
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = unless_runtime(send_undo_flash),
})

-- The Seeky picker's 'nvim' theme (Ctrl+T in the picker) and its prompt
-- normal mode. The palette is Telescope's highlight groups where the
-- colorscheme defines them, falling back to the float and core groups, so
-- the picker looks like a Telescope float in this colorscheme. Every value
-- is filled - a missing one would show the default theme's color through.
-- vim.g.vsneo_seeky_prompt_normal (off unless true/1): Escape leaves the
-- prompt for j/k, gg/G, i/a; a second Escape closes.
local function hl_attr(names, attr)
  for _, name in ipairs(names) do
    local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
    if ok and hl and hl[attr] then return string.format('#%06x', hl[attr]) end
  end
end

local function seeky_palette()
  local bg = hl_attr({ 'TelescopeNormal', 'NormalFloat', 'Normal' }, 'bg')
  local fg = hl_attr({ 'TelescopeNormal', 'NormalFloat', 'Normal' }, 'fg')
  if not bg or not fg then return nil end   -- no colorscheme colors to borrow
  local sel = hl_attr({ 'TelescopeSelection', 'Visual', 'PmenuSel' }, 'bg') or bg
  local match_fg = hl_attr({ 'TelescopeMatching' }, 'fg')
  return {
    ['bg'] = bg,
    ['bg-alt'] = hl_attr({ 'TelescopePromptNormal', 'StatusLine', 'Pmenu' }, 'bg') or bg,
    ['bg-sel'] = sel,
    ['border'] = hl_attr({ 'TelescopeBorder', 'FloatBorder', 'WinSeparator' }, 'fg') or fg,
    ['fg'] = fg,
    ['fg-dim'] = hl_attr({ 'Comment', 'NonText' }, 'fg') or fg,
    ['accent'] = hl_attr({ 'TelescopePromptPrefix', 'TelescopeTitle', 'Title', 'Function' }, 'fg') or fg,
    ['hot'] = hl_attr({ 'TelescopeSelection', 'Visual' }, 'fg') or fg,
    ['amber'] = hl_attr({ 'DiagnosticWarn', 'WarningMsg' }, 'fg') or fg,
    ['green'] = hl_attr({ 'DiagnosticOk', 'String' }, 'fg') or fg,
    ['hl'] = hl_attr({ 'CursorLine' }, 'bg') or sel,
    -- TelescopeMatching colors the matched characters; without it, Search's
    -- chip does (its background behind its foreground).
    ['mhl-fg'] = match_fg or hl_attr({ 'Search' }, 'fg') or fg,
    ['mhl-bg'] = match_fg and bg or hl_attr({ 'Search' }, 'bg') or bg,
  }
end

local function send_seeky_config()
  local v = vim.g.vsneo_seeky_prompt_normal
  vim.rpcnotify(chan, 'vsneo_seeky_config', seeky_palette() or vim.NIL,
    (v == true or v == 1) and 1 or 0)
end

send_seeky_config()
vim.api.nvim_create_autocmd({ 'ColorScheme', 'SourcePost' }, {
  group = group,
  callback = unless_runtime(send_seeky_config),
})

-- vim.g.vsneo_esc_closes_popup (off unless true/1): with a completion list
-- or signature help open in insert mode, Escape only closes the popup and
-- insert mode stays; the next Escape leaves insert. Off, one Escape does
-- both. The popup lives in Visual Studio, so the decision is the
-- extension's (VsNeoCommandFilter.TryHandleEscape); this carries the
-- switch, re-sent on SourcePost so ':source' toggles it live.
local function send_esc_closes_popup()
  local v = vim.g.vsneo_esc_closes_popup
  vim.rpcnotify(chan, 'vsneo_esc_closes_popup', (v == true or v == 1) and 1 or 0)
end

send_esc_closes_popup()
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = unless_runtime(send_esc_closes_popup),
})

------------------------------------------------------------------
-- Vertical scroll padding
--
-- ViewportSynchronizer needs the effective window-local value to recognize
-- follow-scrolls and reproduce the padding with Visual Studio's laid-out lines.
-- The second value is vim.g.vsneo_edge_jump: with scrolloff 0, j/k off the
-- window edge jumps half a screen instead of scrolling one line (opt-in).
-- The third is vim.g.vsneo_viewport_owner == 'vs' (see viewport.vs_owns).
------------------------------------------------------------------

local last_scrolloff
local function send_scrolloff()
  local value = math.max(0, vim.wo.scrolloff)
  -- 0 is truthy in Lua: `let g:vsneo_edge_jump = 0` must stay off.
  local v = vim.g.vsneo_edge_jump
  local edge_jump = (v == true or v == 1) and 1 or 0
  -- The one place the owner flag is read: latched here, so the companion
  -- changes mode in the same message that tells the extension.
  viewport.owner = vim.g.vsneo_viewport_owner == 'vs'
  local owner = viewport.owner and 1 or 0
  local key = value .. ':' .. edge_jump .. ':' .. owner
  if key == last_scrolloff then return end
  last_scrolloff = key
  vim.rpcnotify(chan, 'vsneo_scrolloff', value, edge_jump, owner)
end

send_scrolloff()
vim.api.nvim_create_autocmd('OptionSet', {
  group = group,
  pattern = 'scrolloff',
  callback = send_scrolloff,
})
vim.api.nvim_create_autocmd('BufWinEnter', {
  group = group,
  callback = send_scrolloff,
})
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = unless_runtime(send_scrolloff),
})

------------------------------------------------------------------
-- Line number options
--
-- nvim's grid is never displayed, so 'number' and 'relativenumber'
-- render nothing here; they are configuration for the extension's
-- relative line number margin (RelativeLineNumberMargin.cs), which
-- reads them like Vim would. Pushed after the rc so user settings
-- are the ones we read, and again from OptionSet so ':set rnu' and
-- friends toggle the margin live. Both options are window-local;
-- the one-window model makes vim.wo the right read.
--
-- Window-local is also the trap: nvim remembers a window's options per
-- buffer and restores them when the buffer comes back, without
-- OptionSet. A buffer shown before the rc ran (the startup buffer, a
-- document attached early) returned with 'number' off, and the margin
-- drew 0 on the cursor line although the rc said number. There is one
-- margin setting, not one per buffer, so every buffer entry re-applies
-- the global (':set') values, and a :source re-sends.
------------------------------------------------------------------

local last_linenumbers
local function send_linenumbers()
  local nu, rnu = vim.wo.number and 1 or 0, vim.wo.relativenumber and 1 or 0
  local key = nu * 2 + rnu
  if key == last_linenumbers then return end
  last_linenumbers = key
  vim.rpcnotify(chan, 'vsneo_linenumbers', nu, rnu)
end

send_linenumbers()
vim.api.nvim_create_autocmd('OptionSet', {
  group = group,
  pattern = { 'number', 'relativenumber' },
  callback = send_linenumbers,
})
vim.api.nvim_create_autocmd('BufWinEnter', {
  group = group,
  callback = function()
    local win = vim.api.nvim_get_current_win()
    for _, name in ipairs({ 'number', 'relativenumber' }) do
      local global = vim.api.nvim_get_option_value(name, { scope = 'global' })
      if vim.wo[win][name] ~= global then
        vim.api.nvim_set_option_value(name, global, { scope = 'local', win = win })
      end
    end
    send_linenumbers()
  end,
})
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = unless_runtime(send_linenumbers),
})

------------------------------------------------------------------
-- Cursor trail (CursorTrailAdornment.cs)
--
-- Neovide's cursor animation settings, under their Neovide names with a
-- vsneo_ prefix, so a Neovide config ports by renaming:
--   vim.g.vsneo_cursor_animation_length       seconds, 0 turns it off (0.13)
--   vim.g.vsneo_cursor_short_animation_length moves of <= 2 columns on one
--                                             line - typing, h/l (0.04)
-- Smooth scrolling for nvim-driven scrolls (<C-d>, zz, G, ...), Neovide's:
--   vim.g.vsneo_scroll_animation_length       seconds, 0 = instant (0.3)
--   vim.g.vsneo_scroll_animation_far_lines    past one screen, only this many
--                                             lines at the end animate (1)
--   vim.g.vsneo_scroll_edge_animation_length  j/k past the window edge: the
--                                             glide per step, a held key
--                                             retargets it; 0 = instant (0.1)
-- Jump beacon (beacon.nvim): a fading bar at the cursor after a big jump
-- and when a document gains focus:
--   vim.g.vsneo_beacon                        on/off (true)
--   vim.g.vsneo_beacon_min_jump               lines (10)
--   vim.g.vsneo_beacon_width                  columns (40)
--   vim.g.vsneo_beacon_duration               seconds (0.4)
-- Software rendering (Remote Desktop, a GPU-less VM, VS's hardware
-- acceleration off) turns particles, glow, smooth scrolling and the fading
-- blink styles off automatically:
--   vim.g.vsneo_reduce_effects                unset = detect, true = always
--                                             reduce, false = never
--   vim.g.vsneo_cursor_trail_size             0..1, how much it smears (0.8)
--   vim.g.vsneo_cursor_animate_in_insert_mode also animate typing (true)
-- and Neovide's particle effects (off by default, as in Neovide):
--   vim.g.vsneo_cursor_vfx_mode    effect names, a string or a list ('').
--     Neovide's: 'railgun' 'torpedo' 'pixiedust' 'sonicboom' 'ripple'
--     'wireframe' (on jumps). Cyberpunk: 'glitch' (jump, mode change,
--     focus), 'matrix' (jump), 'circuit' (jump), 'scanline' (jump, focus),
--     'sparks' (typing), 'flicker' (mode change, focus). Unknown names are
--     ignored. The effects live in Editor/Effects (ICursorEffect).
--   vim.g.vsneo_cursor_vfx_opacity                      0..255 (200)
--   vim.g.vsneo_cursor_vfx_particle_lifetime            seconds (0.5)
--   vim.g.vsneo_cursor_vfx_particle_highlight_lifetime  seconds (0.2)
--   vim.g.vsneo_cursor_vfx_particle_density             (0.7)
--   vim.g.vsneo_cursor_vfx_particle_speed               (10.0)
--   vim.g.vsneo_cursor_vfx_particle_phase               railgun (1.5)
--   vim.g.vsneo_cursor_vfx_particle_curl                railgun/torpedo (1.0)
-- Sent after the rc, and again on every SourcePost so ':source ~/.vsneorc'
-- applies live. Integers on the wire (ms, per mille).
------------------------------------------------------------------

local function truthy(v, default)
  if v == nil then return default end
  return v ~= false and v ~= 0
end

local function milli(v, default)
  local n = tonumber(v)
  if n == nil then n = default end
  return math.floor(n * 1000 + 0.5)
end

------------------------------------------------------------------
-- Presets (vim.g.vsneo_preset, :VSNeoPreset)
--
-- A preset is a whole look - colors, effects, cursor shape, trail, mode
-- line - under one name. It is never written into vim.g: every setting
-- above is read through opt(), so switching presets leaves nothing behind.
-- Who wins depends on how the preset was chosen:
--   vim.g.vsneo_preset (the rc) - a base: anything the rc sets still wins.
--   :VSNeoPreset <name>         - live, for this session: the preset's look
--                                 wins over the rc, so trying one needs no
--                                 rc edit. :VSNeoPreset none, or :source of
--                                 the rc, goes back to the rc's look.
------------------------------------------------------------------

local PRESETS = {
  -- Sodium-orange city, teal spinner lights, magenta neon, smoke.
  blade_runner = {
    cursor_style = { normal = 'block-outline', insert = 'line', replace = 'underline' },
    cursor_blinking = 'expand',
    cursor_color = { normal = '#FF6C11', insert = '#2DE2E6', replace = '#F706CF', operator = '#FFD319' },
    cursor_glow = true,
    cursor_animation_length = 0.16,
    cursor_trail_size = 0.85,
    cursor_vfx_mode = { 'scanline', 'torpedo', 'flicker', 'sparks' },
    cursor_vfx_opacity = 170,
    cursor_vfx_particle_lifetime = 0.6,
    cursor_vfx_particle_highlight_lifetime = 0.25,
    cursor_vfx_particle_density = 0.6,
    cursor_vfx_particle_speed = 7,
    cursor_vfx_particle_curl = 0.6,
    mode_line = true,
    mode_line_opacity = 0.10,
    beacon_duration = 0.5,
  },
  -- Phosphor green on black, digital rain; red pill replace, blue pill visual.
  matrix = {
    cursor_style = { normal = 'block-outline', insert = 'line', replace = 'underline' },
    cursor_blinking = 'phase',
    cursor_color = { normal = '#00FF41', insert = '#D1FFD6', replace = '#FF2A2A',
                     visual = '#2A7FFF', operator = '#B6FF00' },
    cursor_glow = true,
    cursor_animation_length = 0.12,
    cursor_trail_size = 0.9,
    cursor_vfx_mode = { 'matrix', 'sparks', 'flicker' },
    cursor_vfx_opacity = 220,
    cursor_vfx_particle_lifetime = 0.6,
    cursor_vfx_particle_highlight_lifetime = 0.2,
    cursor_vfx_particle_density = 1.0,
    cursor_vfx_particle_speed = 8,
    mode_line = true,
    mode_line_opacity = 0.08,
  },
  -- Night City yellow, netrunner cyan, Arasaka red.
  cyberpunk2077 = {
    cursor_style = { normal = 'block-outline', insert = 'line', replace = 'underline' },
    cursor_blinking = 'blink',
    cursor_color = { normal = '#FCEE0A', insert = '#00F0FF', replace = '#FF003C',
                     visual = '#FF2A6D', operator = '#FF003C' },
    cursor_glow = 10,
    cursor_animation_length = 0.10,
    cursor_trail_size = 0.7,
    cursor_vfx_mode = { 'glitch', 'circuit', 'scanline', 'sparks' },
    cursor_vfx_opacity = 230,
    cursor_vfx_particle_lifetime = 0.4,
    cursor_vfx_particle_highlight_lifetime = 0.18,
    cursor_vfx_particle_density = 0.8,
    cursor_vfx_particle_speed = 12,
    mode_line = true,
    mode_line_opacity = 0.10,
    beacon_duration = 0.3,
  },
  -- Editor themes rather than films: the theme's own accents per mode,
  -- a smooth blink and quiet effects, so the cursor sits in the palette
  -- instead of shouting over it. Light flavors skip the glow, which reads
  -- as a smudge on a light background.
  -- Tokyo Night (the VS Code theme): blue, green, red, purple, orange on #1A1B26.
  tokyo_night = {
    cursor_style = { normal = 'block', insert = 'line', replace = 'underline' },
    cursor_blinking = 'smooth',
    cursor_color = { normal = '#7AA2F7', insert = '#9ECE6A', replace = '#F7768E',
                     visual = '#BB9AF7', operator = '#FF9E64' },
    cursor_glow = 8,
    cursor_animation_length = 0.13,
    cursor_trail_size = 0.7,
    cursor_vfx_mode = { 'pixiedust' },
    cursor_vfx_opacity = 170,
    cursor_vfx_particle_lifetime = 0.5,
    cursor_vfx_particle_density = 0.5,
    cursor_vfx_particle_speed = 6,
    mode_line = true,
    mode_line_opacity = 0.08,
  },
  -- Tokyo Night Light: the same roles in its ink tones for a light background; no glow.
  tokyo_night_light = {
    cursor_style = { normal = 'block', insert = 'line', replace = 'underline' },
    cursor_blinking = 'smooth',
    cursor_color = { normal = '#2959AA', insert = '#33635C', replace = '#8C4351',
                     visual = '#7B43BA', operator = '#965027' },
    cursor_animation_length = 0.13,
    cursor_trail_size = 0.7,
    cursor_vfx_mode = { 'ripple' },
    cursor_vfx_opacity = 150,
    cursor_vfx_particle_lifetime = 0.5,
    cursor_vfx_particle_density = 0.5,
    cursor_vfx_particle_speed = 6,
    mode_line = true,
    mode_line_opacity = 0.10,
  },
  -- Catppuccin Mocha: lavender, green, red, mauve, peach.
  catppuccin_mocha = {
    cursor_style = { normal = 'block', insert = 'line', replace = 'underline' },
    cursor_blinking = 'smooth',
    cursor_color = { normal = '#B4BEFE', insert = '#A6E3A1', replace = '#F38BA8',
                     visual = '#CBA6F7', operator = '#FAB387' },
    cursor_glow = 8,
    cursor_animation_length = 0.13,
    cursor_trail_size = 0.7,
    cursor_vfx_mode = { 'ripple', 'pixiedust' },
    cursor_vfx_opacity = 170,
    cursor_vfx_particle_lifetime = 0.5,
    cursor_vfx_particle_density = 0.5,
    cursor_vfx_particle_speed = 6,
    mode_line = true,
    mode_line_opacity = 0.08,
  },
  -- Catppuccin Macchiato.
  catppuccin_macchiato = {
    cursor_style = { normal = 'block', insert = 'line', replace = 'underline' },
    cursor_blinking = 'smooth',
    cursor_color = { normal = '#B7BDF8', insert = '#A6DA95', replace = '#ED8796',
                     visual = '#C6A0F6', operator = '#F5A97F' },
    cursor_glow = 8,
    cursor_animation_length = 0.13,
    cursor_trail_size = 0.7,
    cursor_vfx_mode = { 'ripple', 'pixiedust' },
    cursor_vfx_opacity = 170,
    cursor_vfx_particle_lifetime = 0.5,
    cursor_vfx_particle_density = 0.5,
    cursor_vfx_particle_speed = 6,
    mode_line = true,
    mode_line_opacity = 0.08,
  },
  -- Catppuccin Frappe.
  catppuccin_frappe = {
    cursor_style = { normal = 'block', insert = 'line', replace = 'underline' },
    cursor_blinking = 'smooth',
    cursor_color = { normal = '#BABBF1', insert = '#A6D189', replace = '#E78284',
                     visual = '#CA9EE6', operator = '#EF9F76' },
    cursor_glow = 8,
    cursor_animation_length = 0.13,
    cursor_trail_size = 0.7,
    cursor_vfx_mode = { 'ripple', 'pixiedust' },
    cursor_vfx_opacity = 170,
    cursor_vfx_particle_lifetime = 0.5,
    cursor_vfx_particle_density = 0.5,
    cursor_vfx_particle_speed = 6,
    mode_line = true,
    mode_line_opacity = 0.08,
  },
  -- Catppuccin Latte, the light flavor; no glow.
  catppuccin_latte = {
    cursor_style = { normal = 'block', insert = 'line', replace = 'underline' },
    cursor_blinking = 'smooth',
    cursor_color = { normal = '#7287FD', insert = '#40A02B', replace = '#D20F39',
                     visual = '#8839EF', operator = '#FE640B' },
    cursor_animation_length = 0.13,
    cursor_trail_size = 0.7,
    cursor_vfx_mode = { 'ripple' },
    cursor_vfx_opacity = 150,
    cursor_vfx_particle_lifetime = 0.5,
    cursor_vfx_particle_density = 0.5,
    cursor_vfx_particle_speed = 6,
    mode_line = true,
    mode_line_opacity = 0.10,
  },
  -- Neovide out of the box: its trail timings, and nothing else. Every other
  -- look key is left out on purpose - live, that means no colors, no effects,
  -- no glow, Visual Studio's own caret.
  neovide = {
    cursor_animation_length = 0.15,
    cursor_trail_size = 1.0,
  },
}
local PRESET_NAMES = {
  'blade_runner', 'catppuccin_frappe', 'catppuccin_latte', 'catppuccin_macchiato',
  'catppuccin_mocha', 'cyberpunk2077', 'matrix', 'neovide', 'tokyo_night', 'tokyo_night_light',
}

-- 'Blade-Runner', 'blade runner' and 'blade_runner' are one name.
local function preset_key(name)
  if type(name) ~= 'string' then return nil end
  local key = vim.trim(name):lower():gsub('[%s%-]+', '_')
  return key
end

-- Every setting some preset defines: the "look". While a preset is live,
-- all of these come from it - a key it leaves out is the default, not the
-- rc's value, so the look is exactly the preset's whatever the rc holds.
local LOOK = {}
for _, preset in pairs(PRESETS) do
  for name in pairs(preset) do LOOK[name] = true end
end

-- The preset :VSNeoPreset chose, winning over the rc; nil when none is.
local live_preset = nil

local function active_preset()
  local key = live_preset or preset_key(vim.g.vsneo_preset)
  if key and PRESETS[key] then return key, PRESETS[key] end
  return nil, nil
end

--- A vsneo_<name> setting. A live preset owns the look; otherwise the
--- user's vim.g value, else the rc preset's.
local function opt(name)
  if live_preset and LOOK[name] then return PRESETS[live_preset][name] end
  local v = vim.g['vsneo_' .. name]
  if v ~= nil then return v end
  local _, preset = active_preset()
  return preset and preset[name]
end

-- Re-sourcing the rc is asking for the rc's look back. Registered before the
-- SourcePost pushes below, which then send it.
-- Paths compared normalized, not as an autocmd pattern: on Windows the
-- rc path is full of backslashes, which patterns treat as escapes.
local function rc_path(file) return vim.fs.normalize(vim.fn.fnamemodify(file, ':p')):lower() end
local RC_PATHS = { [rc_path('~/.vsneorc')] = true, [rc_path('~/.vsneorc.lua')] = true }
if user_init then RC_PATHS[rc_path(user_init)] = true end
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = function(args)
    if live_preset and RC_PATHS[rc_path(args.file)] then live_preset = nil end
  end,
})

local function vfx_modes()
  local m = opt('cursor_vfx_mode')
  if type(m) == 'table' then return table.concat(m, ',') end
  if type(m) == 'string' then return m end
  return ''
end

-- nil -> -1 (detect), truthy -> 1 (always reduce), false/0 -> 0 (never).
local function reduce_effects()
  local v = vim.g.vsneo_reduce_effects
  if v == nil then return -1 end
  return truthy(v, false) and 1 or 0
end

-- Do not disturb (vim.g.vsneo_dnd, :VSNeoDnd): every animation and effect
-- off at once - trail, effects, smooth scrolling, beacon, custom cursor,
-- glow, mode line - so Visual Studio's plain caret is all there is. The
-- other settings are left alone and come back when it is turned off.
local function dnd() return truthy(vim.g.vsneo_dnd, false) end

local function send_cursor_animation()
  local quiet = dnd()
  local length = quiet and 0 or (tonumber(opt('cursor_animation_length')) or 0.13)
  local trail = tonumber(opt('cursor_trail_size')) or 0.8
  trail = math.max(0, math.min(1, trail))
  local opacity = tonumber(opt('cursor_vfx_opacity')) or 200
  vim.rpcnotify(chan, 'vsneo_cursor_animation',
    math.floor(math.max(0, length) * 1000 + 0.5),
    math.floor(trail * 1000 + 0.5),
    truthy(opt('cursor_animate_in_insert_mode'), true) and 1 or 0,
    quiet and '' or vfx_modes(),
    math.floor(math.max(0, math.min(255, opacity)) + 0.5),
    math.max(0, milli(opt('cursor_vfx_particle_lifetime'), 0.5)),
    math.max(0, milli(opt('cursor_vfx_particle_highlight_lifetime'), 0.2)),
    math.max(0, milli(opt('cursor_vfx_particle_density'), 0.7)),
    math.max(0, milli(opt('cursor_vfx_particle_speed'), 10.0)),
    milli(opt('cursor_vfx_particle_phase'), 1.5),
    milli(opt('cursor_vfx_particle_curl'), 1.0),
    quiet and 0 or math.max(0, milli(opt('cursor_short_animation_length'), 0.04)),
    quiet and 0 or math.max(0, milli(opt('scroll_animation_length'), 0.3)),
    math.max(0, math.floor(tonumber(opt('scroll_animation_far_lines')) or 1)),
    (not quiet and truthy(opt('beacon'), true)) and 1 or 0,
    math.max(1, math.floor(tonumber(opt('beacon_min_jump')) or 10)),
    math.max(1, math.floor(tonumber(opt('beacon_width')) or 40)),
    math.max(0, milli(opt('beacon_duration'), 0.4)),
    reduce_effects(),
    quiet and 0 or math.max(0, milli(opt('scroll_edge_animation_length'), 0.1)))
end

send_cursor_animation()
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = unless_runtime(send_cursor_animation),
})

------------------------------------------------------------------
-- VSNeo's own cursor (CustomCursorAdornment.cs)
--
-- Opt-in: while neither variable is set, Visual Studio draws its caret as
-- it always did. Set either and VSNeo hides the caret and draws its own:
--   opt('cursor_style')     'block' | 'block-outline' | 'line' |
--                                'line-thin' | 'underline' | 'underline-thin'
--     A string sets the normal-mode cursor; a table sets any of
--     normal, insert, replace, visual, operator, cmdline.
--     Defaults: block, line, underline, block, underline, (normal's).
--   opt('cursor_blinking')  'blink' | 'smooth' | 'phase' | 'expand' |
--                                'solid'   (VS Code's cursorBlinking; 'blink')
--   opt('cursor_color')     '#rrggbb' or a highlight group name (its bg,
--     else its fg), for every mode; or a table per mode like the style.
--     Unset modes use the theme's caret color. The trail and particles
--     follow it.
--   opt('cursor_glow')      true (12 px) or a blur radius in px: a neon
--     halo in the cursor's color. Off by default.
--   opt('mode_line')        tint the cursor line with the mode's color
--     (modes.nvim). Colors come from vsneo_cursor_color; uncolored modes use
--     modes.nvim's palette, normal stays untinted. Off by default.
--   opt('mode_line_opacity')  0..1 (0.12)
-- Visual mode is drawn by the visual-selection block either way.
------------------------------------------------------------------

local cursor_style_defaults = {
  normal = 'block', insert = 'line', replace = 'underline',
  visual = 'block', operator = 'underline',
}

-- '#rrggbb' -> 0xRRGGBB; a highlight group name -> its bg (else fg);
-- anything unusable -> -1, "the theme's caret color".
local function color_int(v)
  if type(v) == 'number' then return (v >= 0 and v <= 0xFFFFFF) and math.floor(v) or -1 end
  if type(v) ~= 'string' or v == '' then return -1 end
  if v:sub(1, 1) == '#' then
    local n = #v == 7 and tonumber(v:sub(2), 16) or nil
    return n or -1
  end
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = v, link = false })
  if ok and type(hl) == 'table' then return hl.bg or hl.fg or -1 end
  return -1
end

local cursor_modes = { 'normal', 'insert', 'replace', 'visual', 'operator', 'cmdline' }

local function send_cursor_style()
  local s = opt('cursor_style')
  local b = opt('cursor_blinking')
  local c = opt('cursor_color')
  local quiet = dnd()
  local enabled = not quiet and (truthy(s, false) or truthy(b, false) or truthy(c, false))

  -- A single color is every mode's; a table names modes, and cmdline
  -- follows normal unless named.
  local colors = {}
  for i, mode in ipairs(cursor_modes) do
    if type(c) == 'table' then
      colors[i] = color_int(c[mode])
    else
      colors[i] = color_int(c)
    end
  end
  if type(c) == 'table' and c.cmdline == nil then colors[6] = colors[1] end

  local glow = opt('cursor_glow')
  if glow == true then glow = 12 end
  glow = quiet and 0 or math.max(0, math.min(60, math.floor(tonumber(glow) or 0)))

  local styles = vim.deepcopy(cursor_style_defaults)
  if type(s) == 'string' then
    styles.normal = s
  elseif type(s) == 'table' then
    for k, v in pairs(s) do styles[k] = v end
  end
  if styles.cmdline == nil then styles.cmdline = styles.normal end

  vim.rpcnotify(chan, 'vsneo_cursor_style', enabled and 1 or 0,
    tostring(styles.normal), tostring(styles.insert), tostring(styles.replace),
    tostring(styles.visual), tostring(styles.operator), tostring(styles.cmdline),
    type(b) == 'string' and b or 'blink',
    colors[1], colors[2], colors[3], colors[4], colors[5], colors[6],
    glow,
    (not quiet and truthy(opt('mode_line'), false)) and 1 or 0,
    math.floor(math.max(0, math.min(1, tonumber(opt('mode_line_opacity')) or 0.12)) * 1000 + 0.5))
end

send_cursor_style()
-- ColorScheme too: a color given as a highlight group name follows the
-- colorscheme.
vim.api.nvim_create_autocmd({ 'SourcePost', 'ColorScheme' }, {
  group = group,
  callback = unless_runtime(send_cursor_style),
})

-- :VSNeoDnd [on|off] - toggles do-not-disturb (see dnd() above) live;
-- no argument flips it.
vim.api.nvim_create_user_command('VSNeoDnd', function(opts)
  local arg = vim.trim(opts.args):lower()
  local on
  if arg == 'on' then on = true
  elseif arg == 'off' then on = false
  elseif arg == '' then on = not dnd()
  else
    vim.api.nvim_echo({ { 'VSNeoDnd: expected on, off or nothing', 'ErrorMsg' } }, true, {})
    return
  end
  vim.g.vsneo_dnd = on
  send_cursor_animation()
  send_cursor_style()
  vim.api.nvim_echo({ { on and 'VSNeo: do not disturb - animations off'
                           or 'VSNeo: animations back on' } }, false, {})
end, {
  nargs = '?',
  complete = function() return { 'on', 'off' } end,
  desc = 'VSNeo: turn every cursor animation and effect off (or back on)',
})

-- :VSNeoPreset [name|none] - switches the preset live, for this session,
-- over whatever the rc sets (vim.g.vsneo_preset in the rc makes one stick,
-- as a base the rc can still override). none goes back to the rc's look. No
-- argument lists them.

vim.api.nvim_create_user_command('VSNeoPreset', function(opts)
  local arg = preset_key(opts.args) or ''
  if arg == '' then
    local current = active_preset() or 'none'
    local chunks = { { 'VSNeo presets: ' } }
    local names = vim.list_extend(vim.deepcopy(PRESET_NAMES), { 'none' })
    for i, name in ipairs(names) do
      if i > 1 then chunks[#chunks + 1] = { '  ' } end
      chunks[#chunks + 1] = name == current and { '[' .. name .. ']', 'Special' } or { name }
    end
    vim.api.nvim_echo(chunks, false, {})
    return
  end

  -- live_preset only, never vim.g: presets are read-through (opt), and
  -- writing the choice into vim.g.vsneo_preset destroyed the rc's own
  -- setting - "none" then left no preset at all instead of the rc's look.
  if arg == 'none' or arg == 'off' then
    live_preset = nil
  elseif PRESETS[arg] then
    live_preset = arg
  else
    vim.api.nvim_echo({ { 'VSNeoPreset: unknown preset "' .. vim.trim(opts.args) .. '" - one of '
                          .. table.concat(PRESET_NAMES, ', ') .. ', none', 'ErrorMsg' } }, true, {})
    return
  end
  send_cursor_animation()
  send_cursor_style()

  local key = active_preset()
  local msg = live_preset and ('VSNeo: preset ' .. live_preset .. ' (over your rc until :VSNeoPreset none)')
    or key and ('VSNeo: preset ' .. key .. " (your rc's)")
    or "VSNeo: no preset - your rc's look"
  vim.api.nvim_echo({ { msg } }, false, {})
end, {
  nargs = '?',
  complete = function(lead)
    local out = {}
    for _, name in ipairs(vim.list_extend(vim.deepcopy(PRESET_NAMES), { 'none' })) do
      if name:find(lead or '', 1, true) == 1 then out[#out + 1] = name end
    end
    return out
  end,
  desc = 'VSNeo: switch the cursor/effects preset (no argument lists them)',
})
------------------------------------------------------------------
-- Statusline (laststatus=2)
--
-- nvim's own status line stays off: its row would be a row nvim's window
-- lacks next to the Visual Studio view (070-visual.lua). The 'statusline'
-- the user asked for is still evaluated here, by nvim_eval_statusline, and
-- Visual Studio draws the result under each view (StatusLineMargin). So a
-- hand-written %-format, lualine and heirline all work - nvim renders them.
-- Click handlers (%@) do not.
--
-- vsneo_statusline is [laststatus, fg, bg, segments]: fg/bg are the
-- StatusLine group's (-1 unset), segments are {text, fg, bg, bold}. Sent
-- only when something changed; with laststatus ~= 2 the segments are empty.
------------------------------------------------------------------

local mode_names = {
  n = { 'NORMAL', 'Normal' }, no = { 'O-PENDING', 'Pending' },
  i = { 'INSERT', 'Insert' }, R = { 'REPLACE', 'Replace' },
  v = { 'VISUAL', 'Visual' }, V = { 'V-LINE', 'Visual' }, ['\22'] = { 'V-BLOCK', 'Visual' },
  s = { 'SELECT', 'Visual' }, S = { 'S-LINE', 'Visual' }, ['\19'] = { 'S-BLOCK', 'Visual' },
  c = { 'COMMAND', 'Command' }, t = { 'TERMINAL', 'Terminal' },
}

-- The mode as a colored chip, for the default line and for users' own:
-- set statusline=%{%v:lua.vsneo.statusline_mode()%}\ %f
function vsneo.statusline_mode()
  local m = vim.api.nvim_get_mode().mode
  local entry = mode_names[m:sub(1, 2)] or mode_names[m:sub(1, 1)] or { m, 'Normal' }
  return '%#VSNeoStatusMode' .. entry[2] .. '# ' .. entry[1] .. ' %*'
end

-- The mode badge's palette (ModeStatusBarItem), as ordinary highlight
-- groups: default = true, so a colorscheme or the rc can restyle them.
local function define_mode_colors()
  local dark, light = 0x1E1E1E, 0xF5F5F5
  for group, c in pairs({
    Normal = { 0x5B8C3E, dark }, Pending = { 0x556070, light },
    Insert = { 0x2F6FBF, light }, Replace = { 0xB0392E, light },
    Visual = { 0x8A4FA3, light }, Command = { 0xB07D1E, dark },
    Terminal = { 0x2E8B8B, light },
  }) do
    vim.api.nvim_set_hl(0, 'VSNeoStatusMode' .. group,
      { bg = c[1], fg = c[2], bold = true, default = true })
  end
end
define_mode_colors()

local default_statusline = '%{%v:lua.vsneo.statusline_mode()%} %t%( %m%r%)%=%l:%c  %P '
-- nvim 0.11+ ships a non-empty default; that is no more a choice than ''.
local nvim_default_statusline = vim.api.nvim_get_option_info2('statusline', {}).default

local function colors(name)
  local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
  if not ok or not hl then return -1, -1, false end
  local fg, bg = hl.fg or -1, hl.bg or -1
  if hl.reverse then fg, bg = bg, fg end
  return fg, bg, hl.bold == true
end

-- One evaluation, run under :silent! (nvim_cmd's emsg_silent). A failing
-- %{} does not throw: it gives an error message and still returns a line,
-- so unsilenced, one broken function in a user's line was an error on
-- every key. Silenced, the error lands only in v:errmsg, which is read for
-- reporting and then put back: the user's last error is theirs, and
-- mappings and plugins read it. Each distinct error is reported once.
-- The line is never set aside for an error: a component may run
-- `silent! cmd` that fails on purpose, which sets v:errmsg too.
local eval_args, eval_ok, eval_result
function vsneo._eval_statusline()
  eval_ok, eval_result = pcall(vim.api.nvim_eval_statusline, eval_args[1], eval_args[2])
end
local eval_cmd = { cmd = 'lua', args = { 'vsneo._eval_statusline()' }, mods = { emsg_silent = true } }

local reported_error
local function eval_statusline(fmt, opts)
  local saved = vim.v.errmsg
  vim.v.errmsg = ''
  eval_args, eval_ok, eval_result = { fmt, opts }, false, nil
  pcall(vim.api.nvim_cmd, eval_cmd, {})
  local err = vim.v.errmsg
  vim.v.errmsg = saved
  if not eval_ok then err = tostring(eval_result) end
  -- The first line: a Lua error carries a traceback that differs per call,
  -- so whole, the same error never compared equal.
  err = err:match('^[^\n]*')
  if err ~= '' and err ~= reported_error then
    reported_error = err
    vim.notify('VSNeo: statusline: ' .. err, vim.log.levels.WARN)
  end
  if not eval_ok then
    return { str = 'statusline: ' .. err, highlights = {} }
  end
  return eval_result
end

local sent_statusline
local function push_statusline()
  local base_fg, base_bg = colors('StatusLine')
  local segments, key = {}, { statusline.laststatus, base_fg, base_bg }
  if statusline.laststatus == 2 then
    local fmt = vim.o.statusline
    if fmt == '' or fmt == nvim_default_statusline then fmt = default_statusline end
    local r = eval_statusline(fmt, { winid = 0, highlights = true, maxwidth = statusline.width })
    local hls = r.highlights
    if #hls == 0 or hls[1].start > 0 then
      table.insert(hls, 1, { start = 0, group = 'StatusLine' })
    end
    for i, h in ipairs(hls) do
      local stop = hls[i + 1] and hls[i + 1].start or #r.str
      local text = r.str:sub(h.start + 1, stop)
      if text ~= '' then
        -- 0.11+ reports stacked groups; the last one is the one on top.
        local group = h.group or (h.groups and h.groups[#h.groups]) or 'StatusLine'
        local fg, bg, bold = colors(group)
        if fg == -1 then fg = base_fg end
        if bg == -1 then bg = base_bg end
        segments[#segments + 1] = { text, fg, bg, bold }
        key[#key + 1] = text .. '\0' .. fg .. '\0' .. bg .. '\0' .. tostring(bold)
      end
    end
  end
  key = table.concat(key, '\1')
  if key == sent_statusline then return end
  sent_statusline = key
  vim.rpcnotify(chan, 'vsneo_statusline', statusline.laststatus, base_fg, base_bg, segments)
end

-- The margin's width in columns. It spans the whole view - line numbers,
-- glyph margin, scrollbar - while nvim's window is only the text area, so
-- with the window's width %= left the right part a scrollbar-and-gutter
-- short of the edge. Sent on resize, zoom and focus, never per key.
function vsneo.statusline_width(columns)
  columns = tonumber(columns)
  statusline.width = columns and columns > 0 and math.floor(columns) or nil
  statusline.push()
end

-- Every trigger of a key lands here; one evaluation per batch.
local statusline_scheduled = false
function statusline.push()
  if statusline_scheduled then return end
  statusline_scheduled = true
  vim.schedule(function()
    statusline_scheduled = false
    push_statusline()
  end)
end

local statusline_events = {
  'CursorMoved', 'CursorMovedI', 'ModeChanged', 'BufEnter',
  'BufWritePost', 'RecordingEnter', 'RecordingLeave', 'WinResized', 'DiagnosticChanged',
}
-- Before 0.13 a save clears 'modified' without OptionSet; only this hears it.
if vim.fn.exists('##BufModifiedSet') == 1 then table.insert(statusline_events, 'BufModifiedSet') end
vim.api.nvim_create_autocmd(statusline_events, {
  group = group,
  callback = statusline.push,
})

-- A live ':set statusline=...' moves nothing else. 'modified' is how %m
-- hears of a save (BufModifiedSet before 0.13, which removed it).
vim.api.nvim_create_autocmd('OptionSet', {
  group = group,
  pattern = { 'statusline', 'modified' },
  callback = statusline.push,
})

vim.api.nvim_create_autocmd('ColorScheme', {
  group = group,
  callback = function()
    define_mode_colors()
    statusline.push()
  end,
})

statusline.push()

------------------------------------------------------------------
-- Mapping table push (which-key data)
--
-- The extension renders pending-prefix hints itself; all it needs from here
-- is the mapping table, because user mappings are the point of the popup.
-- nvim_get_keymap reports lhs with <Leader> already expanded; the extension
-- normalizes <...> token casing and <Space> on its side, so the lhs crosses
-- the wire exactly as nvim reports it. <Plug> mappings are plugin plumbing,
-- never something to hint at. Buffer-local mappings are included: Visual
-- Studio shows exactly nvim's current buffer, so they always apply.
--
-- nvim has no "a mapping was added" event, so the table is refreshed on
-- every SourcePost (a lazy :packadd, a manual :source - debounced, one table
-- per plugin, not per file), on every BufEnter (buffer-local mappings are
-- per buffer), and through vsneo.keymaps_refresh() for mappings defined
-- interactively on the command line.
------------------------------------------------------------------

local function collect_keymaps(mode)
  local items = {}
  local seen = {}
  local function add(maps)
    for _, m in ipairs(maps) do
      if not m.lhs:find('<Plug>', 1, true) and not seen[m.lhs] then
        seen[m.lhs] = true
        table.insert(items, { m.lhs, m.desc or m.rhs or '' })
      end
    end
  end
  -- Buffer-local first: it shadows a global with the same lhs (that is what
  -- nvim itself does), and the extension dedupes the table first-wins, so a
  -- global added earlier would hide the buffer-local mapping's desc.
  add(vim.api.nvim_buf_get_keymap(0, mode))
  add(vim.api.nvim_get_keymap(mode))
  return items
end

-- Insert-mode mappings the user declared on named keys (<Left>, <C-x>).
-- Only a single <...> token can ever be claimed: a printable lhs arrives in
-- Visual Studio as text, not as a key, so no interception point ever sees
-- it - that is why 'imap a A' can never work here, and why nvim's defaults
-- are filtered out (claiming a default <C-W> or <Tab> would steal the key
-- from Visual Studio for every user, mapping or not). The rhs deliberately
-- does not cross the wire: the extension feeds the lhs back through
-- nvim_input and nvim runs the mapping itself, so string, Lua-callback and
-- expr rhs all work untouched.
--
-- The typing keys (TYPING_KEYS, with the user's-config rule beside it) are
-- held to a stricter rule. Completion and pairing plugins (nvim-autopairs,
-- nvim-cmp, blink) map exactly these, lazily on InsertEnter and often
-- buffer-local, and none of that is the user asking for the key: claimed,
-- Enter and Tab stop reaching IntelliSense and smart indent for good. They
-- count only as a global mapping the user's config made (re-sourcing it
-- counts too), or one present at an explicit vsneo.keymaps_refresh();
-- :Sethandler <key> i:vim claims one outright.
local refreshed_claims = {}

local function typing_key_allowed(m, buffer_local)
  if not TYPING_KEYS[m.lhs] then return true end
  if buffer_local then return false end
  if typing_map_is_users(m) then return true end
  local c = refreshed_claims[m.lhs]
  return c ~= nil and c.rhs == (m.rhs or '') and c.callback == m.callback
end

local function collect_imaps()
  local items = {}
  local seen = {}
  local function add(maps, buffer_local)
    for _, m in ipairs(maps) do
      local lhs = m.lhs
      if not seen[lhs]
        and lhs:match('^<[^>]+>$')
        and not lhs:find('<Plug>', 1, true)
        and typing_key_allowed(m, buffer_local) then
        -- Buffer-local mappings are always the user's (nvim's defaults are
        -- never buffer-local); a global counts when it is new or its rhs
        -- or callback differs from the shipped default.
        local d = default_imaps[lhs]
        if buffer_local or d == nil or d.rhs ~= (m.rhs or '') or d.callback ~= m.callback then
          seen[lhs] = true
          table.insert(items, lhs)
        end
      end
    end
  end
  -- Buffer-local first, same shadowing rule as collect_keymaps.
  add(vim.api.nvim_buf_get_keymap(0, 'i'), true)
  add(vim.api.nvim_get_keymap('i'), false)
  return items
end

local function send_keymaps()
  for _, mode in ipairs({ 'n', 'x' }) do
    vim.rpcnotify(chan, 'vsneo_keymaps', mode, collect_keymaps(mode))
  end
  vim.rpcnotify(chan, 'vsneo_imaps', collect_imaps())
end

local keymaps_timer = nil
vim.api.nvim_create_autocmd('SourcePost', {
  group = group,
  callback = function()
    -- close as well as stop: defer_fn only closes a timer that fires, so a
    -- restarted one leaked a uv handle per SourcePost burst.
    if keymaps_timer and not keymaps_timer:is_closing() then
      keymaps_timer:stop()
      keymaps_timer:close()
    end
    keymaps_timer = vim.defer_fn(function()
      keymaps_timer = nil
      send_keymaps()
    end, 300)
  end,
})

-- Created after the vsneo_buf_enter autocmd at the top, so buffer identity
-- still rides ahead of everything else on the wire.
vim.api.nvim_create_autocmd('BufEnter', {
  group = group,
  callback = send_keymaps,
})

_G.vsneo.keymaps_refresh = function()
  refreshed_claims = {}
  for _, m in ipairs(vim.api.nvim_get_keymap('i')) do
    if TYPING_KEYS[m.lhs] then refreshed_claims[m.lhs] = { rhs = m.rhs or '', callback = m.callback } end
  end
  send_keymaps()
end

send_keymaps()

------------------------------------------------------------------
-- Yank flash (LazyVim's 'highlight on yank', bridged)
--
-- TextYankPost also fires for deletions; only 'y' is a yank. Segments are
-- [line, startByte, endByte] triples like search matches, 0-based. The marks
-- are 1-based inclusive byte columns, so the end column gains the byte length
-- of its character to keep multibyte tails inside the flash.
--
-- A put flashes the same way (nvim 0.13's TextPutPost): '[ and '] bracket
-- the text p/P wrote. Its lines event is on the wire ahead of this
-- notification, so the text is in Visual Studio before the flash is drawn.
------------------------------------------------------------------

local function flash_changed_region()
    local s = vim.fn.getpos("'[")
    local e = vim.fn.getpos("']")
    if s[2] == 0 or e[2] == 0 then return end

    -- An empty register puts nothing, and the marks still span a character.
    if table.concat(vim.v.event.regcontents or {}, '') == '' then return end

    local linewise = vim.v.event.regtype:sub(1, 1) == 'V'
    -- Blockwise: "\22" and the block's width in screen columns. The marks
    -- are its corners, so the charwise rule flashed whole middle lines.
    local block_width = tonumber(vim.v.event.regtype:match('^\22(%d+)'))
    local block_left = block_width and vim.fn.virtcol("'[", 1)[1]
    local lines = vim.api.nvim_buf_get_lines(0, s[2] - 1, e[2], false)
    if #lines == 0 then return end

    local segments = {}
    for i, text in ipairs(lines) do
      local first, last
      if linewise then
        first, last = 0, #text
      elseif block_width then
        -- The same screen columns on every line; a line that ends left of
        -- the block has nothing in it.
        local lnum = s[2] + i - 1
        local line_end = vim.fn.virtcol({ lnum, '$' }) - 1
        first, last = 0, 0
        if block_left <= line_end then
          first = vim.fn.virtcol2col(0, lnum, block_left) - 1
          local right = vim.fn.virtcol2col(0, lnum, math.min(block_left + block_width - 1, line_end))
          last = right - 1 + #vim.fn.strcharpart(text:sub(right), 0, 1)
        end
      else
        -- Charwise: clamp the marks to this line.
        first = (i == 1) and (s[3] - 1) or 0
        last = #text
        if i == #lines then
          local ch = vim.fn.strcharpart(text, vim.fn.charidx(text, e[3] - 1), 1)
          last = math.min(e[3] - 1 + #ch, #text)
        end
      end
      if last > first then
        table.insert(segments, { s[2] - 1 + i - 1, first, last })
      end
    end

    if #segments > 0 then
      vim.rpcnotify(chan, 'vsneo_yank', segments)
    end
end

vim.api.nvim_create_autocmd('TextYankPost', {
  group = group,
  callback = function()
    if vim.v.event.operator == 'y' then flash_changed_region() end
  end,
})
if vim.fn.exists('##TextPutPost') == 1 then
  vim.api.nvim_create_autocmd('TextPutPost', { group = group, callback = flash_changed_region })
end

------------------------------------------------------------------
-- Macro recording indicator
--
-- The one piece of Vim state nothing else reports: msg_showmode does not
-- carry it and the state push has no field for it. The extension draws it as
-- a red badge next to the mode (ModeStatusBarItem.cs), noice-style.
--
-- The leave side pushes '' unconditionally rather than reading
-- reg_recording(): when the stop key arrives over nvim_input (the only way
-- keys arrive), nvim 0.12 fires RecordingLeave BEFORE clearing the register,
-- so the callback would push the register again and the badge would latch on.
------------------------------------------------------------------

vim.api.nvim_create_autocmd('RecordingEnter', {
  group = group,
  callback = function()
    vim.rpcnotify(chan, 'vsneo_recording', vim.fn.reg_recording())
  end,
})
vim.api.nvim_create_autocmd('RecordingLeave', {
  group = group,
  callback = function()
    vim.rpcnotify(chan, 'vsneo_recording', '')
  end,
})

------------------------------------------------------------------
-- Dot-repeat for changes whose text never reached nvim
--
-- Insert mode is passthrough: text typed in Visual Studio arrives through
-- the buffer mirror, never as keystrokes. nvim's redo record is
-- keystroke-based, so for any change that passes through insert (cw, cgn,
-- ci", o, A, ...) the record holds the operator and an EMPTY insertion,
-- and native '.' replays exactly that - deleting the next target while
-- inserting nothing, which is worse than doing nothing.
--
-- The companion reconstructs such changes itself:
--   * vim.on_key accumulates keys pressed in normal and operator-pending
--     mode. The ModeChanged n:no transition marks the operator's position
--     in that list, which is what separates the 'cw' that matters from
--     the 'jj' typed before it. A count directly before the operator
--     belongs to it; register prefixes are dropped (native '.' reuses
--     them, this replay does not).
--   * the inserted text is read back off the buffer: a bracket opened at
--     the insertion point follows whatever the session inserts, whether
--     it arrived as keystrokes or over the API (see ins_begin below).
--
-- '.' is then mapped to a replay that feeds the change keys - nvim's own
-- semantics find the target and perform the deletion - reads the
-- insertion point off the ModeChanged *:i that fires during the feed, and
-- writes the recorded text there with nvim_buf_set_text. It never enters
-- insert itself: feedkeys cannot hold insert once its input runs out, so
-- the whole replay runs in normal mode. With empty recorded text there is
-- nothing to write, and the fed keys' own insert exit has already settled
-- the cursor exactly like the original Esc.
--
-- Falls back to native '.' when there is no recorded insert-change: a
-- change that never entered insert (dd, x) replays natively just fine.
-- Native fallback also covers changes made from a visual selection (their
-- replay needs the selection, not just keys) and replace-mode sessions
-- (this replay inserts; it cannot overwrite). The recorded change is
-- discarded when the buffer it belongs to has moved on (changedtick) or
-- the active buffer is another one - some other edit owns redo then.
--
-- "Moved on" means a change nvim made itself. A write the mirror makes for
-- Visual Studio is not a Vim change and takes nothing from redo: u and
-- <C-r> run against Visual Studio's history and come back as mirror writes,
-- and so do a refactoring, a format, a drift repair. The recorded change
-- rides its tick across those (mirror_wrote); it used to go stale instead,
-- and change, u, '.' - the first thing anyone tries - fell back to native
-- redo and deleted the next target without inserting anything.
------------------------------------------------------------------

local dr = {
  pending = {},       -- keys seen in normal/operator-pending, oldest first
  op_start = nil,     -- index into pending of the in-flight operator key
  visual = false,     -- the in-flight change came from a visual selection
  entry = nil,        -- the open insert session (ins_begin)
  candidate = nil,    -- {keys, visual} captured at insert entry
  change = nil,       -- last insert-change: {buf, tick, keys, text}, {visual=true},
                      -- or {rejected=why, buf, tick} when its text was not captured
  replay_entry = nil, -- {row0, col0} captured during a replay's insert flap
  replaying = false,  -- fed keys and their events must not be tracked
  -- nvim 0.13+: CmdAtom names each change's keys (operator, motion, count),
  -- so the key log below (pending, op_start) stands down. The inserted text
  -- still comes from the bracket: an atom's text misses the mirror's writes.
  -- vim.g.vsneo_cmdatom = false keeps the key log on 0.13 as well.
  -- Read once, after the rc: the CmdAtom handlers are registered or not here.
  atoms = vim.fn.exists('##CmdAtom') == 1 and opt('cmdatom') ~= false,
  awaiting = {},      -- 0.13: changes waiting for their CmdAtom, oldest first
  multi_caret = false, -- the insert about to start is a multi-caret session
}

-- Multi-edit state, filled in by the section further down. Forward
-- declared: the ModeChanged autocmd below consumes the arming when the
-- change it was waiting for is captured.
local dr_multi = nil         -- armed: {buf, marks={...}}; nil when idle
local dr_finish_multi = nil  -- function assigned in the multi-edit section

local function dr_is_visual(mode)
  return mode == 'v' or mode == 'V' or mode == '\22'
end

vim.on_key(function(key)
  -- On 0.13 the key log runs only inside a macro: its CmdAtoms arrive when
  -- the macro ends, too late for a '.' inside the same macro.
  local mode = vim.api.nvim_get_mode().mode
  -- An i_CTRL-O excursion's keys are logged on 0.13 too: they say whether
  -- the excursion started an insert of its own (<C-o>A).
  if dr.replaying or (dr.atoms and vim.fn.reg_executing() == '' and mode:sub(1, 3) ~= 'niI') then return end
  if mode:sub(1, 1) == 'n' or dr_is_visual(mode) then
    dr.pending[#dr.pending + 1] = key
    -- Motions pile up between changes; nothing this old can still matter.
    if #dr.pending > 64 then table.remove(dr.pending, 1) end
  end
end)

dot_forget = function() dr.change = nil end

mirror_wrote = function(buf, before, after)
  if buf == 0 then buf = vim.api.nvim_get_current_buf() end
  local change = dr.change
  if change ~= nil and change.buf == buf and change.tick == before then
    change.tick = after
  end
end

-- The keys that led into insert, without the motions typed before them.
local function dr_change_keys()
  local n = #dr.pending
  if n == 0 then return nil end
  local s = dr.op_start or n
  -- a count directly before the operator (or the insert key) belongs to it
  while s > 1 and #dr.pending[s - 1] == 1 and dr.pending[s - 1]:match('%d') do
    s = s - 1
  end
  if dr.pending[s] == '0' and s < n then s = s + 1 end  -- 0 is a motion, not a count
  return table.concat(dr.pending, '', s, n)
end

-- Text inserted during an insert session, read off the buffer when the
-- session ends.
--
-- The session keeps a bracket: two positions that start out together at the
-- insertion point and are carried through every buffer change while the
-- session is open (on_bytes, attached for the session only). Text written
-- at the bracket's end moves the end along; text written at its start stays
-- inside; changes before it shift both edges; changes after it touch
-- nothing. At insert leave the bracket spans exactly what the session
-- inserted - typed as keys or written by the mirror, wherever the cursor is.
--
-- The cursor is the one thing this must not depend on. The first version
-- read the slice from the cursor at insert entry to the settled cursor after
-- leave, and the text was only as good as that cursor: an insert mapping that
-- moves after leaving (imap <Down> <Esc><Down><Right>) captured a line and a
-- half, a caret push that reached nvim ahead of its edit captured one
-- character too many, a session with no caret push before <Esc> captured
-- nothing - '.' then deleted the next target and inserted nothing - and a
-- caret that jumped mid-insert captured whole spans of buffer (observed live:
-- a 92-line insertion per match, then mirror resync storms).
--
-- A change that replaces a span reaching across an edge of the bracket (the
-- mirror re-priming the buffer, a whole-line replacement) leaves no way to
-- say what was typed, and taints the session. A tainted session yields nil,
-- and so does one past the size limits below - a backstop, not the
-- mechanism: the change is then not repeatable, and says so.
--
-- One case stays ambiguous by nature: text written exactly at the bracket's
-- start counts as inserted, whoever wrote it (a formatter adding indent
-- there looks the same as the typist going back to the start).
local INS_MAX_TEXT_LINES = 50
local INS_MAX_TEXT_BYTES = 8000

local function ins_before(r1, c1, r2, c2)
  return r1 < r2 or (r1 == r2 and c1 < c2)
end

-- Opens a session at the cursor. Call on insert entry.
local function ins_begin()
  local buf = vim.api.nvim_get_current_buf()
  local cur = vim.api.nvim_win_get_cursor(0)
  local row, col = cur[1] - 1, cur[2]
  -- row/col: where the session started. from/to: the bracket, as {row, col}.
  local s = { buf = buf, row = row, col = col, from = { row, col }, to = { row, col } }
  local function taint() s.tainted = true end
  local ok = pcall(vim.api.nvim_buf_attach, buf, false, {
    -- A span starting at (srow, scol) was replaced. The old and new extents
    -- arrive relative to the start: rows as a count, the column absolute
    -- only when the extent ends on a later row.
    on_bytes = function(_, _, _, srow, scol, _, old_rows, old_col, _, new_rows, new_col)
      if s.done then return true end  -- session over: detach
      if s.tainted then return end
      local oer, oec = srow + old_rows, (old_rows == 0) and (scol + old_col) or old_col
      local ner, nec = srow + new_rows, (new_rows == 0) and (scol + new_col) or new_col
      -- A position at or behind the replaced span's end rides along with
      -- the text that follows the span.
      local function carried(p)
        if p[1] == oer then return { ner, nec + (p[2] - oec) } end
        return { p[1] + (ner - oer), p[2] }
      end
      local a, b = s.from, s.to
      if not ins_before(a[1], a[2], oer, oec) then
        -- The span ends at or before the start edge. Text written exactly
        -- there is the session's own; everything else - a deletion backing
        -- over what was there before, a rewritten indent - precedes it.
        local typed_here = old_rows == 0 and old_col == 0 and srow == a[1] and scol == a[2]
        if not typed_here then a = carried(a) end
      elseif ins_before(srow, scol, a[1], a[2]) then
        return taint()  -- starts before the edge and ends past it
      end
      if not ins_before(b[1], b[2], oer, oec) then
        b = carried(b)  -- includes text written exactly at the end edge
      elseif ins_before(srow, scol, b[1], b[2]) then
        return taint()
      end
      s.from, s.to = a, b
    end,
    on_reload = taint,
    on_detach = taint,
  })
  if not ok then taint() end
  return s
end

-- Closes a session. Returns the inserted text ('' when nothing was), or nil
-- and the reason when it cannot be trusted.
local function ins_end(s)
  s.done = true
  if s.tainted then return nil, 'the text around the insert was rewritten' end
  local a, b = s.from, s.to
  if not ins_before(a[1], a[2], b[1], b[2]) then return '' end
  if b[1] - a[1] + 1 > INS_MAX_TEXT_LINES then return nil, 'the insert is too large' end
  local ok, lines = pcall(vim.api.nvim_buf_get_text, s.buf, a[1], a[2], b[1], b[2], {})
  if not ok then return nil, 'the text around the insert was rewritten' end
  local text = table.concat(lines, '\n')
  if #text > INS_MAX_TEXT_BYTES then return nil, 'the insert is too large' end
  return text
end

-- 0-based byte column of a line's last character (the cursor wants the
-- character's start, not one past its final byte).
local function dr_last_char_col(line)
  local i = #line
  if i == 0 then return 0 end
  while i > 1 and line:byte(i) >= 0x80 and line:byte(i) < 0xC0 do
    i = i - 1
  end
  return i - 1
end

vim.api.nvim_create_autocmd('ModeChanged', {
  group = group,
  pattern = '*:*',
  callback = function()
    local old, new = vim.fn.expand('<amatch>'):match('^([^:]*):(.*)$')
    if old == nil then return end

    if dr.replaying then
      -- The replay's own insert flap: this is where the text has to go.
      if new == 'i' then
        local cur = vim.api.nvim_win_get_cursor(0)
        dr.replay_entry = { cur[1] - 1, cur[2] }
      end
      return
    end

    -- CTRL-R = (the macro rewrite's <C-r><C-o>=) visits the command line:
    -- the same session, not a leave and a new entry.
    if (old == 'i' and new == 'c') or (old == 'c' and new == 'i') then
      return
    end
    -- i_CTRL-O splits the session as Vim's redo does: the part before it is
    -- a change of its own (cw's atom ends at the <C-o> on 0.13), and the
    -- insert it comes back to repeats as i plus what was typed after - or,
    -- with nothing typed, leaves the earlier change as the one '.' repeats.
    -- An excursion that starts an insert of its own (<C-o>A, <C-o>o, <C-o>cw)
    -- is that command's change, as in Vim; its keys are the excursion's.
    local resumed = new == 'i' and old:sub(1, 3) == 'niI'
    local excursion = resumed and table.concat(dr.pending) or nil
    if excursion ~= nil then
      -- Register and count come in either order, or both ways (2"a3cw).
      local cmd = excursion:gsub('^%d+', ''):gsub('^".', ''):gsub('^%d+', '')
      if cmd:match('^[aAiIoOsSCc]') or cmd:match('^g[iI]') then
        resumed = false
      else
        excursion = nil
      end
    end

    if new == 'i' then
      -- Entered again without a leave, on the way out of an insert begun with
      -- nvim's cursors (110-multi.lua): the session goes on.
      if dr.entry ~= nil and dr.candidate ~= nil and dr.candidate.cursors then return end
      if dr.entry ~= nil then ins_end(dr.entry) end  -- a session whose leave never came
      dr.entry = ins_begin()
      -- keys false: the CmdAtom that ends this session will name them.
      local keys = false
      local fallback = nil
      if resumed then
        keys = 'i'
      elseif excursion ~= nil then
        keys = excursion
      elseif not dr.atoms then
        keys = dr_change_keys()
      elseif vim.fn.reg_executing() ~= '' then
        -- Still queued for its atom, which keeps the pairing in order; the
        -- logged keys stand in until it comes (a '.' later in the macro).
        fallback = dr_change_keys()
      end
      dr.candidate = { keys = keys, visual = dr.visual or dr_is_visual(old), fallback = fallback,
        multi_caret = dr.multi_caret, scripted = dr.multi_caret, resumed = resumed }
      dr.pending = {}
      dr.op_start = nil
      dr.visual = false
      dr.multi_caret = false
      return
    end

    if old == 'i' then
      local entry, candidate = dr.entry, dr.candidate
      dr.entry, dr.candidate = nil, nil
      if entry == nil or candidate == nil then return end
      -- Read here, not in a scheduled callback: when an insert mapping's rhs
      -- carries on after leaving (imap <F5> <Esc>dd), whatever it does next
      -- must find the change already recorded, with the tick it left behind.
      local text, why = ins_end(entry)
      local multi = dr_multi
      dr_multi = nil  -- one-shot, replayed or not
      if multi ~= nil and (candidate.resumed or new:sub(1, 3) == 'niI') then
        -- Split by an i_CTRL-O, the change is two: neither is the one armed.
        multi = nil
        vim.api.nvim_echo({ { 'multi-edit: cancelled (the change used <C-o>)', 'WarningMsg' } }, true, {})
      end
      if candidate.resumed and text == '' then return end  -- nothing typed after the <C-o>
      local ok, tick = pcall(vim.api.nvim_buf_get_changedtick, entry.buf)
      if not ok then
        dr.change = nil
        return
      end
      -- A session refused below still gets its CmdAtom when keys entered it
      -- (cw with nvim's cursors, a capture too large): a slot in the queue
      -- takes that atom, or in a burst it would pair with the next change.
      -- Not for an insert the companion started (vsneo.multi_caret's
      -- startinsert): no session atom comes for it.
      local function hold_atom_slot()
        if candidate.keys == false and not candidate.scripted then table.insert(dr.awaiting, {}) end
      end
      if candidate.multi_caret then
        hold_atom_slot()
        -- Typed at several Visual Studio carets, of which this session saw
        -- one. Not a visual change either: native '.' would redo whatever
        -- came before it (startinsert records nothing), deleting a line
        -- after an earlier dd. Refused instead.
        dr.change = { rejected = 'a multi-caret insert', buf = entry.buf, tick = tick }
        return
      end
      if candidate.visual or candidate.keys == nil then
        dr.change = { visual = true }
        return
      end
      if text == nil then
        hold_atom_slot()
        -- Rejected capture: replaying a guessed-at text is how buffers
        -- explode, and native '.' would replay the keys with no text at
        -- all. The change stays on record as unrepeatable, so '.' can
        -- refuse it instead.
        dr.change = { rejected = why, buf = entry.buf, tick = tick }
        vim.api.nvim_echo({ { 'dot-repeat: change not captured (' .. why .. ')', 'WarningMsg' } }, true, {})
        return
      end
      local change = { buf = entry.buf, tick = tick, keys = candidate.keys or nil, text = text,
        awaiting = candidate.keys == false, fallback = candidate.fallback }
      dr.change = change
      if change.awaiting then
        table.insert(dr.awaiting, change)
        -- A backstop: sessions whose atom never comes are refused below,
        -- but a queue must not grow without bound if that ever misses.
        if #dr.awaiting > 16 then
          local stale = table.remove(dr.awaiting, 1)
          stale.awaiting, stale.rejected = nil, 'its keys were never reported'
        end
      end
      if multi ~= nil and multi.buf == change.buf then
        -- The fan-out feeds keys, which an autocmd must not do mid-leave.
        local function finish()
          vim.schedule(function()
            if dr.replaying or dr.change ~= change or change.keys == nil then return end
            dr_finish_multi(change, multi, { entry.row, entry.col })
            change.tick = vim.api.nvim_buf_get_changedtick(change.buf)
          end)
        end
        if change.awaiting then change.on_keys = finish else finish() end
      end
      return
    end

    if (old == 'n' or old:sub(1, 3) == 'niI') and new:sub(1, 2) == 'no' then
      -- Every operator marks its own start, so 'ddcw' still resolves to
      -- 'cw': the second n:no transition overwrites the first. <C-o>cw too.
      dr.op_start = #dr.pending
      return
    end
    if dr_is_visual(old) and new:sub(1, 2) == 'no' then
      dr.visual = true
      dr.op_start = #dr.pending
      return
    end
    if old:sub(1, 2) == 'no' and new == 'n' then
      dr.op_start = nil
      dr.visual = false
      return
    end
  end,
})

-- nvim 0.13+: the keys of a change, from the CmdAtom of its insert session.
-- Atoms are deferred until typeahead drains, so several changes can be
-- waiting (a macro's, a fast burst); they queue in dr.awaiting and pair with
-- the session atoms in order. A macro or mapping arrives as one composite
-- atom whose subatoms are the sessions, so the tree is flattened first.
-- A session atom is type "insert", or "operator" with c (cgn); dw is an
-- operator atom too, and owns no session.
--
-- The keys are rebuilt from the atom's fields, never taken whole: `keys`
-- runs to the session's end and holds keys nvim saw inside insert (letters
-- routed behind a remote edit, a claimed imap), which a replay would type
-- a second time. count..operator..cmd is exactly what entered insert, with
-- the register split off and counts merged (2c3w is 6cw).
--
-- Sessions with no atom of their own - :normal Afoo, a script's feedkeys -
-- show as an Ex command or mapping that changed the buffer but holds no
-- session atom; the oldest waiting change is theirs, and is refused rather
-- than paired with the next session's keys. VSNeo's own '.' is such a
-- mapping too, but its replay is never queued, so its atom is skipped.
local function dr_settle(change, atom)
  change.awaiting = nil
  if atom == nil or atom.cmd == nil then
    change.rejected = 'its keys were never reported'
    return
  end
  local head = (atom.count and tostring(atom.count) or '') .. (atom.operator or '')
    .. (atom.motionforce or '')
  local keys = vim.keycode(head .. atom.cmd .. (atom.cmdarg or ''))
  if atom.cmdarg ~= nil and atom.keys ~= nil then
    -- Some commands carry their operand in cmd already (ct) is cmd "t)").
    local typed = atom.keys
    if atom.reg ~= nil and typed:sub(1, 1) == '"' then typed = typed:sub(3) end
    if not vim.startswith(typed, keys) then keys = vim.keycode(head .. atom.cmd) end
  end
  change.keys = keys
  if change.on_keys then change.on_keys() end
end

if dr.atoms then
  -- Once nvim has settled and its queued events have run, a change still
  -- waiting never gets an atom: its session was not user input (:normal, a
  -- script's feedkeys). Refused then, so it cannot take the next session's
  -- atom and shift every pairing after it by one. SafeState itself comes
  -- before the deferred atoms, so the sweep is scheduled from it, and only
  -- covers changes that were already waiting at SafeState.
  vim.api.nvim_create_autocmd('SafeState', {
    group = group,
    callback = function()
      if #dr.awaiting == 0 then return end
      local seen = {}
      for _, change in ipairs(dr.awaiting) do seen[change] = true end
      vim.schedule(function()
        for i = #dr.awaiting, 1, -1 do
          local change = dr.awaiting[i]
          if seen[change] then dr_settle(table.remove(dr.awaiting, i), nil) end
        end
      end)
    end,
  })

  vim.api.nvim_create_autocmd('CmdAtom', {
    group = group,
    callback = function(ev)
      if dr.replaying or #dr.awaiting == 0 then return end
      local d = ev.data or {}
      if d.lhs == '.' then return end
      local sessions = {}
      local function walk(atom, kind)
        if kind == 'insert' or (kind == 'operator' and atom.operator == 'c') then
          sessions[#sessions + 1] = atom
        elseif atom.atoms then
          for _, sub in ipairs(atom.atoms) do walk(sub, sub.type) end
        end
      end
      walk(d, ev.match)
      if #sessions == 0 then
        if d.changed and (ev.match == 'excmd' or ev.match == 'mapping') then
          dr_settle(table.remove(dr.awaiting, 1), nil)
        end
        return
      end
      for _, atom in ipairs(sessions) do
        local change = table.remove(dr.awaiting, 1)
        if change == nil then break end
        dr_settle(change, atom)
      end
    end,
  })
end

-- One replay pass: feed the change keys (nvim's own semantics find the
-- target and do the deletion), then write the recorded text at the
-- insertion point the fed keys entered insert at. False when the keys
-- found no target (cgn past the last match).
local function dr_replay_once(change)
  vim.fn.feedkeys(change.keys, 'x')
  local entry = dr.replay_entry
  dr.replay_entry = nil
  if entry == nil then return false end
  if change.text ~= '' then
    local lines = vim.split(change.text, '\n', { plain = true })
    vim.api.nvim_buf_set_text(0, entry[1], entry[2], entry[1], entry[2], lines)
    local last_row = entry[1] + #lines - 1
    local base = (#lines == 1) and entry[2] or 0
    vim.api.nvim_win_set_cursor(0, { last_row + 1, base + dr_last_char_col(lines[#lines]) })
  end
  return true
end

local function dr_replay(change, times)
  dr.replaying = true
  -- pcall: an error out of feedkeys or set_text used to leave replaying
  -- latched, which switched key tracking, insert capture and macro capture
  -- off for the rest of the session.
  local ok, err = pcall(function()
    for _ = 1, times do
      if not dr_replay_once(change) then break end
    end
  end)
  dr.replaying = false
  if not ok then vim.notify('VSNeo: . failed: ' .. tostring(err), vim.log.levels.WARN) end
end

vim.keymap.set('n', '.', function()
  local change = dr.change
  dr.pending = {}   -- the '.' itself was tracked; it is not a change prefix
  dr.op_start = nil

  local here = vim.api.nvim_get_current_buf()
  local current = change ~= nil and here == change.buf
      and vim.api.nvim_buf_get_changedtick(here) == change.tick

  if current and change.awaiting then
    -- 0.13: the change left insert but its CmdAtom, a deferred event, has
    -- not run yet - <Esc> and '.' arrived in one burst, or a mapping or
    -- macro holds both. Running the event loop delivers it; typeahead is
    -- not consumed by the wait.
    vim.wait(50, function() return not change.awaiting end, 1)
  end
  if current and change.awaiting and change.fallback ~= nil then
    -- Inside the macro that made the change: its atom comes at the end.
    dr_replay({ keys = change.fallback, text = change.text }, vim.v.count1)
    change.tick = vim.api.nvim_buf_get_changedtick(0)
    return
  end
  if current and change.awaiting then
    vim.api.nvim_echo({ { 'dot-repeat: the last change is still being recorded', 'WarningMsg' } }, true, {})
    return
  end

  if current and change.rejected then
    -- The last change went through insert and its text was not captured.
    -- Native '.' would replay its keys with an empty insertion.
    vim.api.nvim_echo({ { 'dot-repeat: the last change was not captured (' .. change.rejected .. ')',
      'WarningMsg' } }, true, {})
    return
  end

  if not current or change.visual or change.keys == nil then
    -- Native dot: right for changes that never entered insert. With the
    -- count typed before it - fed bare, 3. after dd or gcc ran once.
    vim.fn.feedkeys((vim.v.count > 0 and tostring(vim.v.count) or '') .. '.', 'n')
    return
  end

  dr_replay(change, vim.v.count1)
  change.tick = vim.api.nvim_buf_get_changedtick(0)  -- the replay itself moved it
end, { silent = true, desc = 'VSNeo: repeat last change' })

------------------------------------------------------------------
-- Macros that keep their inserted text
--
-- The same passthrough hole as '.': a register records keys, and text typed
-- in Visual Studio never arrives as keys. qa cw <typing> <Esc> q recorded
-- "cw<Esc>", and @a deleted the next word and inserted nothing.
--
-- While a recording runs, the companion keeps its own log of the keys nvim
-- receives - the typed form from vim.on_key, which is exactly what the
-- register stores - and marks where each insert session starts and ends.
-- When the session ends, its inserted text is read back off the buffer,
-- through the same bracket '.' uses (ins_begin). When the recording
-- stops, each session's keys are replaced by that text and the register is
-- rewritten.
--
-- The text goes in as <C-r><C-o>= and a Vimscript string: CTRL-R CTRL-O
-- inserts literally with no auto-indent, so a recorded "\n    body" does
-- not pick up a second indent on replay, and the string literal escapes
-- every byte outside printable ASCII - a raw UTF-8 continuation byte 0x80
-- inside a register would be read back as the start of a special key.
--
-- Safety first: the rewrite happens only when the logged keys can be placed
-- in nvim's own register (minus the stop key) without doubt. From 0.13 on the
-- log has gaps: on_key never hears the keys a mapping reads with getchar()
-- (sd" of a surround plugin logs as sd), but the register has them, so they
-- are kept from there (mr_align). Anything else this log did not model leaves
-- nvim's register exactly as recorded, with a warning when that loses
-- inserted text. Replace-mode sessions are left alone (this
-- inserts; it cannot overwrite), and so is a session whose text could not
-- be trusted (see ins_end) - that one echoes a warning.
------------------------------------------------------------------

-- Keys that end an insert session and must stay in the register: <Esc>,
-- <C-c>, and <C-o> (a one-command excursion that comes back to insert).
local MR_EXIT_KEYS = { ['\27'] = true, ['\3'] = true, ['\15'] = true }

local mr = nil  -- while recording: { reg, log = {typed keys}, sessions = {}, open = nil }

vim.on_key(function(_, typed)
  if mr == nil or typed == nil or typed == '' then return end
  mr.log[#mr.log + 1] = typed
end)

-- A Vimscript double-quoted string for any byte string, pure ASCII.
local function mr_vim_string(text)
  local out = { '"' }
  for i = 1, #text do
    local b = text:byte(i)
    if b == 92 then out[#out + 1] = '\\\\'
    elseif b == 34 then out[#out + 1] = '\\"'
    elseif b == 10 then out[#out + 1] = '\\n'
    elseif b == 9 then out[#out + 1] = '\\t'
    elseif b < 32 or b >= 127 then out[#out + 1] = string.format('\\x%02x', b)
    else out[#out + 1] = string.char(b) end
  end
  out[#out + 1] = '"'
  return table.concat(out)
end

vim.api.nvim_create_autocmd('RecordingEnter', {
  group = group,
  callback = function()
    local reg = vim.fn.reg_recording()
    -- qA appends: what the register held before is not this recording's.
    local before = reg:match('%u') and vim.fn.getreg(reg:lower()) or ''
    mr = { reg = reg, before = before, log = {}, sessions = {}, open = nil }
  end,
})

vim.api.nvim_create_autocmd('ModeChanged', {
  group = group,
  pattern = '*:*',
  callback = function()
    -- A '.' replay inside a recording writes its text over the API; the
    -- register holds the '.', which replays it again. Nothing to capture.
    if mr == nil or dr.replaying then return end
    local old, new = vim.fn.expand('<amatch>'):match('^([^:]*):(.*)$')
    if old == nil then return end

    if new == 'i' and old ~= 'i' then
      if mr.open ~= nil and mr.open.cursors then return end  -- the same session (see 110-multi.lua)
      if mr.open ~= nil then ins_end(mr.open.ins) end  -- a session whose leave never came
      mr.open = { s = #mr.log, ins = ins_begin() }
      return
    end

    if old == 'i' and new ~= 'i' and mr.open ~= nil then
      local session = mr.open
      mr.open = nil
      local last = mr.log[#mr.log]
      if last ~= nil and #mr.log > session.s and MR_EXIT_KEYS[last] then
        session.e = #mr.log          -- the exit key, kept in the register
      else
        session.e = #mr.log + 1      -- left without a key: add an <Esc>
        session.add_esc = true
      end
      mr.sessions[#mr.sessions + 1] = session
      session.text = ins_end(session.ins)  -- nil when it cannot be trusted
      session.ins = nil
    end
  end,
})

-- A register's keys one by one: a special key is three bytes (0x80 and two
-- more), and its tail must not be taken for the letters it looks like.
local function mr_split_keys(s)
  local out, i = {}, 1
  while i <= #s do
    local n = s:byte(i) == 0x80 and 3 or 1
    out[#out + 1] = s:sub(i, i + n - 1)
    i = i + n
  end
  return out
end

-- The log with its gaps filled from what nvim recorded: each entry gets the
-- keys on_key did not report after it, so the entries together are the
-- recording again and the sessions' indexes still hold. A gap stays with the
-- entry before it - the mapping that read the keys was typed before them -
-- which keeps it ahead of the text of a session that starts there.
--
-- Nil when the log does not fit, or when a session's edge fits in more than
-- one place (compared between the earliest and the latest fit): the text
-- would then be a guess.
local function mr_align(rec, recorded)
  local want = mr_split_keys(recorded)
  local entries = {}
  for k, typed in ipairs(rec.log) do entries[k] = mr_split_keys(typed) end

  local function fits(keys, at)
    for j, key in ipairs(keys) do
      if want[at + j - 1] ~= key then return false end
    end
    return true
  end

  local early, late = {}, {}
  local at = 1
  for k = 1, #entries do
    while at + #entries[k] - 1 <= #want and not fits(entries[k], at) do at = at + 1 end
    if at + #entries[k] - 1 > #want then return nil end
    early[k] = at
    at = at + #entries[k]
  end
  at = #want + 1
  for k = #entries, 1, -1 do
    at = at - #entries[k]
    while at >= 1 and not fits(entries[k], at) do at = at - 1 end
    if at < 1 then return nil end  -- cannot happen once the early pass fit
    late[k] = at
  end

  for _, sn in ipairs(rec.sessions) do
    -- The text goes in before the first key after the session's start, and
    -- the session's own keys end at its exit key.
    for _, k in ipairs({ sn.s + 1, sn.e }) do
      if entries[k] ~= nil and early[k] ~= late[k] then return nil end
    end
  end

  local filled = {}
  for k = 1, #entries do
    filled[k] = table.concat(want, '', k == 1 and 1 or late[k], (late[k + 1] or #want + 1) - 1)
  end
  return filled
end

local function mr_finish(rec)
  local reg = rec.reg:lower()
  local current = vim.fn.getreg(reg)
  local plain = table.concat(rec.log)
  if plain == '' then return end
  if current:sub(-#plain) ~= plain then
    local filled = nil
    if vim.startswith(current, rec.before) then
      plain = current:sub(#rec.before + 1)
      filled = mr_align(rec, plain)
    end
    if filled == nil then
      -- The log cannot be placed in what nvim recorded: leave it untouched.
      for _, sn in ipairs(rec.sessions) do
        if sn.text ~= '' then
          vim.api.nvim_echo({ { 'macro: inserted text not captured (the recorded keys could not be matched)',
            'WarningMsg' } }, true, {})
          break
        end
      end
      return
    end
    rec.log = filled
  end

  local out, i, lost = {}, 1, false
  for _, sn in ipairs(rec.sessions) do
    for k = i, math.min(sn.s, #rec.log) do out[#out + 1] = rec.log[k] end
    local inner_end = math.min(sn.e - 1, #rec.log)
    if sn.text == nil then
      -- Keep whatever keys the session had; its typed text is lost.
      for k = sn.s + 1, inner_end do out[#out + 1] = rec.log[k] end
      lost = true
    elseif sn.text ~= '' then
      out[#out + 1] = '\18\15=' .. mr_vim_string(sn.text) .. '\r'
    end
    if sn.add_esc then out[#out + 1] = '\27' end
    i = sn.e
  end
  for k = i, #rec.log do out[#out + 1] = rec.log[k] end

  vim.fn.setreg(reg, current:sub(1, #current - #plain) .. table.concat(out), 'c')
  if lost then
    vim.api.nvim_echo({ { 'macro: inserted text not captured for one insert (rewritten around it, or too large)',
      'WarningMsg' } }, true, {})
  end
end

vim.api.nvim_create_autocmd('RecordingLeave', {
  group = group,
  callback = function()
    local rec = mr
    mr = nil
    if rec == nil then return end
    -- Stopped from inside insert (<C-o>q): that session never gets its leave.
    if rec.open ~= nil then ins_end(rec.open.ins) end
    if #rec.sessions == 0 then return end
    -- The stop key ('q') is logged but never part of the register.
    table.remove(rec.log)
    -- nvim writes the register after this event, so the rewrite waits a turn.
    vim.schedule(function() mr_finish(rec) end)
  end,
})

------------------------------------------------------------------
-- Multi-edit: one change, replayed at every match
--
-- vsneo.multi_edit() arms the next insert-change: all matches of the last
-- search pattern (@/, so both /foo and * work) are stored as extmarks.
-- Change one match the usual way (cgn, type, Esc); when the change is
-- captured, it is replayed at every other stored position - cursor to the
-- extmark, change keys fed, recorded text written at the insertion point,
-- exactly the '.' replay. Extmarks track through the edits, so positions
-- stay honest as earlier replays shift the buffer, and iterating a stored
-- list instead of re-searching means a replacement that itself matches
-- the pattern cannot loop (target -> targetX terminates). The user's match
-- is skipped by its original span; a change outside every span skips its
-- whole origin line. One-shot: the next captured change consumes the arming.
-- Undo is per replay pass, not one atomic step.
------------------------------------------------------------------

local dr_multi_ns = vim.api.nvim_create_namespace('vsneo_multi_edit')

function _G.vsneo.multi_edit()
  local pat = vim.fn.getreg('/')
  if pat == '' then
    -- No nvim search, nothing to arm. The classic cause: the matches were
    -- found with Visual Studio's Ctrl+F, which never touches @/ - and the
    -- cgn that follows then fails (E35) and the next typed keys land as
    -- normal-mode commands. Say so instead of arming nothing.
    vim.api.nvim_echo({ { 'multi-edit: no search pattern - search with / or * first', 'WarningMsg' } },
      true, {})
    return
  end
  -- /\( fails with E54 but still sets @/: searchpos would throw after the
  -- walk moved the cursor to line 1, before winrestview.
  if not pcall(vim.regex, pat) then
    vim.api.nvim_echo({ { 'multi-edit: invalid search pattern ' .. pat, 'WarningMsg' } }, true, {})
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_clear_namespace(buf, dr_multi_ns, 0, -1)
  local marks = {}
  -- winsaveview, not the cursor alone: nvim_win_set_cursor runs
  -- update_topline, so the walk below re-centred the window, WinScrolled
  -- pushed that, and Visual Studio's view jumped on arming.
  local save = vim.fn.winsaveview()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local flags = 'cW'  -- 'c' once: a match starting at (1,0) is still a match
  local multiline = 0
  local ok = pcall(function()
    while #marks < 1000 do
      local s = vim.fn.searchpos(pat, flags)     -- no wraparound
      flags = 'W'
      if s[1] == 0 then break end
      local e = vim.fn.searchpos(pat, 'ceW')   -- end of the match at the cursor
      if e[1] == s[1] then
        marks[#marks + 1] = {
          id = vim.api.nvim_buf_set_extmark(buf, dr_multi_ns, s[1] - 1, s[2] - 1, {}),
          row = s[1] - 1, col = s[2] - 1, endcol = e[2] - 1,
        }
      else
        -- A match spanning lines cannot round-trip here: its replay deletes
        -- across the boundary, the next extmark collapses into the deletion,
        -- and every later pass eats another line (observed: a file consumed
        -- line by line, "lines 31-32 replaced by 1" twelve times over).
        multiline = multiline + 1
      end
    end
  end)
  vim.fn.winrestview(save)
  if not ok then
    vim.api.nvim_buf_clear_namespace(buf, dr_multi_ns, 0, -1)
    dr_multi = nil
    vim.api.nvim_echo({ { 'multi-edit: search failed for ' .. pat, 'WarningMsg' } }, true, {})
    return
  end
  dr_multi = #marks > 0 and { buf = buf, pat = pat, marks = marks } or nil
  -- Arming is otherwise invisible; the count is the only feedback that the
  -- next change will fan out. Rides msg_show into the status bar.
  local msg = ('multi-edit: armed on %d matches'):format(#marks)
  if multiline > 0 then
    msg = msg .. (', %d multi-line skipped'):format(multiline)
  end
  vim.api.nvim_echo({ { msg } }, true, {})
end

-- Whether a match of pat still starts at pos (0-based row and column), asked
-- the way arming found it: searchpos from that position, limited to its line.
-- A buffer search sees the whole line, so foo\zsbar and lookbehinds match at
-- their column - matchstrpos from the stored column cut the context off, every
-- other target counted as dead, and the multi-edit edited nothing - and it
-- applies smartcase as arming did. One search per target: walking the line's
-- matches from column 0 grew with the square of the matches before it.
local function dr_multi_target_alive(pos, pat)
  if pos[1] >= vim.api.nvim_buf_line_count(0) then return false end
  local save = vim.fn.winsaveview()
  local ok, s = pcall(function()
    vim.api.nvim_win_set_cursor(0, { pos[1] + 1, pos[2] })
    return vim.fn.searchpos(pat, 'cnW', pos[1] + 1)
  end)
  vim.fn.winrestview(save)
  return ok and s[1] == pos[1] + 1 and s[2] - 1 == pos[2]
end

-- Runs inside the capture schedule, right after the armed change has been
-- recorded. origin is the insertion point of the user's own edit (in the
-- pre-edit coordinates the arm-time spans are stored in).
dr_finish_multi = function(change, multi, origin)
  dr.replaying = true
  local own_span = nil
  for _, m in ipairs(multi.marks) do
    if m.row == origin[1] and origin[2] >= m.col and origin[2] <= m.endcol then
      own_span = m.id
      break
    end
  end
  local ok, err = pcall(function()
  for _, m in ipairs(multi.marks) do
    -- A span-targeted change skips its own match. A change inserted elsewhere
    -- on the line already edited that line, possibly across several matches.
    local own_line = own_span == nil and m.row == origin[1]
    if m.id ~= own_span and not own_line then
      local pos = vim.api.nvim_buf_get_extmark_by_id(0, dr_multi_ns, m.id, {})
      if #pos > 0 and dr_multi_target_alive(pos, multi.pat) then
        vim.api.nvim_win_set_cursor(0, { pos[1] + 1, pos[2] })
        vim.fn.feedkeys(change.keys, 'x')
        local entry = dr.replay_entry
        dr.replay_entry = nil
        -- The fed keys must enter insert on the extmark's own line; anything
        -- else means the change found a different target than the stored
        -- match, and continuing would spray text across the buffer.
        if entry == nil or entry[1] ~= pos[1] then break end
        if change.text ~= '' then
          local lines = vim.split(change.text, '\n', { plain = true })
          vim.api.nvim_buf_set_text(0, entry[1], entry[2], entry[1], entry[2], lines)
          local last_row = entry[1] + #lines - 1
          local base = (#lines == 1) and entry[2] or 0
          vim.api.nvim_win_set_cursor(0, { last_row + 1, base + dr_last_char_col(lines[#lines]) })
        end
      end
    end
  end
  end)
  -- Same latch as dr_replay: replaying must come back down whatever happened.
  dr.replaying = false
  vim.api.nvim_buf_clear_namespace(multi.buf, dr_multi_ns, 0, -1)
  if not ok then vim.notify('VSNeo: multi-edit failed: ' .. tostring(err), vim.log.levels.WARN) end
end

-- Multi-caret insert sessions. Every way of getting several carets - the
-- matches of @/ (vsneo.multi_caret), a blockwise visual I / A / c
-- (vsneo.block_carets), Visual Studio's own gestures (vsneo.vs_carets) -
-- ends the same way: nvim in insert mode, Visual Studio's carets placed,
-- and Visual Studio's typing landing at all of them, IntelliSense included.
-- <Esc> ends the session and the extension drops the extra carets.
--
-- vsneo_multi_carets is [primary index, flat {row, start byte, end byte,
-- pad} per caret], 0-based, end exclusive. pad 0: the span as is (a caret
-- when empty, a selection typing replaces otherwise); pad > 0: that many
-- spaces appended to the line first, the caret after them (A on a short
-- line); pad -1: the span deleted first, the caret at its start (c). Those
-- edits are made in Visual Studio: a deletion through nvim would arrive as
-- a remote edit, and while one is pending typed text is routed through nvim,
-- which has one cursor.
--
-- The text typed at the other carets never passes through this insert
-- session, so '.' cannot replay it, and refuses it with a message: native
-- '.' would redo whatever change came before (startinsert records
-- nothing). Macros do not record it either.
-- A function of its own: the companion is one chunk, and Lua allows a
-- function 200 active locals - a do block's count against the chunk's.
-- Everything below is reached through _G.vsneo or autocmds.
(function()
  local carets_from_vsneo = false   -- this insert is ours: nvim's cursors stay out of it

  -- nvim's own cursors (0.13, :h multicursor); see the bridge further down.
  local function mc_ns() return vim.api.nvim_get_namespaces()['nvim.multicursor'] end

  local function mc_cascading()
    local ok, v = pcall(function() return vim.v.cascading end)
    return ok and (v == 1 or v == true)
  end

  local function begin_multi_carets(primary, flat)
    carets_from_vsneo = true
    dr.multi_caret = true   -- '.' refuses it (090-dot.lua)
    if #flat > 0 then
      vim.rpcnotify(chan, 'vsneo_multi_carets', primary, flat, vim.api.nvim_buf_get_name(0))
    end
    vim.cmd('startinsert')
  end

  -- vsneo.multi_caret(where): a Visual Studio caret on every match of @/.
  -- nvim only finds the matches; the extension places the selections.
  -- where: nil selects each match (typing replaces it), 'start' / 'end' put an
  -- empty caret before / after it.
  function _G.vsneo.multi_caret(where)
    local function warn(text)
      vim.api.nvim_echo({ { 'multi-caret: ' .. text, 'WarningMsg' } }, true, {})
    end
    -- 'c': run as :lua from a mapping; startinsert takes effect once the
    -- command line is done.
    local mode = vim.api.nvim_get_mode().mode
    if mode ~= 'n' and mode ~= 'c' then return warn('normal mode only') end
    local pat = vim.fn.getreg('/')
    if pat == '' then return warn('no search pattern - search with / or * first') end
    -- matchbufline sees the whole line (foo\zsbar keeps its context) and gives
    -- each match's width, which searchpos cannot for a zero-width one. It
    -- follows 'ignorecase' but not 'smartcase'; escapes (\S, \U) are not
    -- uppercase letters to smartcase either.
    if vim.o.ignorecase and vim.o.smartcase and pat:gsub('\\.', ''):find('%u') then
      pat = '\\C' .. pat
    end
    local ok, found = pcall(vim.fn.matchbufline, vim.api.nvim_get_current_buf(), pat, 1, '$')
    if not ok then return warn('invalid search pattern ' .. pat) end
    if #found == 0 then return warn('no matches') end
    -- ponytail: no more carets than one batch of spans holds
    -- (BufferMirror.MaxSpansPerEdit); past it every keystroke would resend
    -- the whole buffer. Keep the two in step.
    local count = math.min(#found, 1000)
    local cur = vim.api.nvim_win_get_cursor(0)
    local flat, primary = {}, nil
    for i = 1, count do
      local m = found[i]
      local s, e = m.byteidx, m.byteidx + #m.text
      if where == 'start' then e = s elseif where == 'end' then s = e end
      flat[#flat + 1] = m.lnum - 1
      flat[#flat + 1] = s
      flat[#flat + 1] = e
      flat[#flat + 1] = 0
      -- The primary caret (the one nvim's cursor follows): the match under the
      -- cursor, else the next one.
      if primary == nil and (m.lnum > cur[1] or (m.lnum == cur[1] and m.byteidx + #m.text > cur[2])) then
        primary = i - 1
      end
    end
    begin_multi_carets(primary or 0, flat)
    vim.api.nvim_echo({ { ('multi-caret: %d matches'):format(count) } }, true, {})
  end

  -- vsneo.vs_carets(): Visual Studio already has the carets - Ctrl+Alt+click,
  -- Shift+Alt+. / ; , Shift+Alt+arrows - made in normal or visual mode, where
  -- typed keys are nvim's commands and the next cursor report would collapse
  -- them. The extension calls this to turn them into a session: out of
  -- visual, into insert, nothing to place.
  function _G.vsneo.vs_carets()
    if vim.fn.mode():match('^[vVsS\22\19]') then vim.cmd('normal! \27') end
    if vim.api.nvim_get_mode().mode ~= 'n' then return end
    begin_multi_carets(0, {})
  end

  -- One character of a line at a byte offset (0-based): its length in bytes
  -- and its display width, a tab's measured from the column it starts at.
  local function cell(line, byte, vcol)
    local n = vim.str_utf_end(line, byte + 1) + 1
    local ch = line:sub(byte + 1, byte + n)
    return n, math.max(1, vim.fn.strdisplaywidth(ch, vcol))
  end

  -- A line's part of a block spanning display columns [left, right], 1-based
  -- and inclusive: the first byte of the first character reaching into it and
  -- the byte after the last one starting in it (nil when the line ends before
  -- the block), and the line's whole display width.
  local function block_span(line, left, right)
    local byte, vcol, first, after = 0, 0, nil, nil
    while byte < #line do
      local n, w = cell(line, byte, vcol)
      if vcol + 1 > right then break end
      if first == nil and vcol + w >= left then first = byte end
      if first ~= nil then after = byte + n end
      byte, vcol = byte + n, vcol + w
    end
    return first, after, vim.fn.strdisplaywidth(line)
  end

  -- A tab the block's edge falls inside, as the spaces it shows as: Vim splits
  -- such a tab, so the text lands at the edge and c takes only the columns
  -- selected. Only noted here (splits: the edits to make, in order, and each
  -- line as it will read); block_carets makes them. I has only a left edge, A
  -- only a right one, and neither is an edge after $.
  local function split_tabs(splits, lnum, left, right, key, to_eol)
    local line = splits.lines[lnum] or vim.fn.getline(lnum)
    local edges = {}
    if key ~= 'A' then edges[#edges + 1] = left - 1 end
    if key ~= 'I' and not to_eol then edges[#edges + 1] = right end
    local byte, vcol = 0, 0
    while byte < #line do
      local n, w = cell(line, byte, vcol)
      local next_byte = byte + n
      if line:byte(byte + 1) == 9 then
        for _, edge in ipairs(edges) do
          if vcol < edge and edge < vcol + w then
            splits[#splits + 1] = { lnum - 1, byte, w }
            line = line:sub(1, byte) .. (' '):rep(w) .. line:sub(byte + 2)
            next_byte = byte + w
            break
          end
        end
      end
      byte, vcol = next_byte, vcol + w
    end
    splits.lines[lnum] = line
    return line
  end

  -- The blocks selected: the cursor's own first, then one per nvim cursor,
  -- which keeps its selection as two marks - where it started, where its end
  -- is now. Each as its two corners, in getpos() form.
  local function selected_blocks()
    local blocks = { { vim.fn.getpos('v'), vim.fn.getcurpos() } }
    local ns, ends = mc_ns(), vim.api.nvim_get_namespaces()['nvim.multicursor.cursor']
    if not ns or not ends then return blocks end
    local starts = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do starts[m[1]] = m end
    for _, e in ipairs(vim.api.nvim_buf_get_extmarks(0, ends, 0, -1, {})) do
      local s = starts[e[1]]
      if s then blocks[#blocks + 1] = { { 0, s[2] + 1, s[3] + 1, 0 }, { 0, e[2] + 1, e[3] + 1, 0 } } end
    end
    return blocks
  end

  -- vsneo.block_carets(key): blockwise visual I, A or c with a Visual Studio
  -- caret on every line of the block, so the typing shows on all of them as
  -- it happens and IntelliSense works - nvim's own block insert copies the
  -- text to the other lines only at <Esc>, and the text typed here never
  -- reaches nvim as keys at all. Vim's rules for the lines: I skips lines that
  -- end left of the block's left edge; A appends after the block, padding short lines with
  -- spaces, or at every line's end after $; c deletes the block and inserts
  -- in its place, skipping the same short lines as I. With nvim's own cursors
  -- every cursor's block takes part.
  local function block_edges(v, c)
    local first_line, last_line = math.min(v[2], c[2]), math.max(v[2], c[2])
    -- The block's columns, from its two corners: each corner character's
    -- first and last display column.
    local function corner(pos)
      local line = vim.fn.getline(pos[2])
      local byte = math.max(0, pos[3] - 1)
      if byte >= #line then
        -- An empty line, or past the end with virtualedit=block: no character
        -- to measure, one virtual column (plus the getpos offset).
        local col = vim.fn.strdisplaywidth(line) + 1 + (pos[4] or 0)
        return col, col
      end
      local before = vim.fn.strdisplaywidth(line:sub(1, byte))
      local _, w = cell(line, byte, before)
      return before + 1, before + w
    end
    local vl, vr = corner(v)
    local cl, cr = corner(c)
    local left, right = math.min(vl, cl), math.max(vr, cr)

    return { first = first_line, last = last_line, left = left, right = right }
  end

  -- On the lines as split_tabs left them, for every block: a block measured
  -- before another one split a tab ahead of it had its bytes shifted.
  local function block_spans(key, edges, to_eol, splits)
    local first_line, last_line, left, right = edges.first, edges.last, edges.left, edges.right
    local flat, deleted = {}, {}
    for lnum = first_line, last_line do
      local line = splits.lines[lnum]
      local first, after, width = block_span(line, left, right)
      -- A line ending right where the block starts (an empty line under a
      -- column-1 block included) still takes I's and c's text, at its end:
      -- Vim skips only lines that end further left.
      if first == nil and key ~= 'A' and width >= left - 1 then first, after = #line, #line end
      local row = lnum - 1
      if key == 'c' then
        deleted[#deleted + 1] = first and line:sub(first + 1, to_eol and #line or after) or ''
      end
      if key == 'A' then
        if to_eol then
          vim.list_extend(flat, { row, #line, #line, 0 })
        elseif width >= right and after ~= nil then
          vim.list_extend(flat, { row, after, after, 0 })
        else
          vim.list_extend(flat, { row, #line, #line, right - width })
        end
      elseif first ~= nil then
        if key == 'I' then
          vim.list_extend(flat, { row, first, first, 0 })
        else -- c
          vim.list_extend(flat, { row, first, to_eol and #line or after, -1 })
        end
      end
    end
    return flat, deleted, first_line == last_line
  end

  function _G.vsneo.block_carets(key)
    local to_eol = vim.fn.getcurpos()[5] == vim.v.maxcol
    local spans, deleted, one_line = {}, nil, false
    local splits = { lines = {} }
    local blocks = {}
    for i, b in ipairs(selected_blocks()) do
      blocks[i] = block_edges(b[1], b[2])
      for lnum = blocks[i].first, blocks[i].last do
        split_tabs(splits, lnum, blocks[i].left, blocks[i].right, key, to_eol)
      end
    end
    for i, edges in ipairs(blocks) do
      local part, text, single = block_spans(key, edges, to_eol, splits)
      if i == 1 then deleted, one_line = text, single end   -- the registers are the cursor's own
      for k = 1, #part, 4 do
        spans[#spans + 1] = { part[k], part[k + 1], part[k + 2], part[k + 3], first = i == 1 and k == 1 }
      end
    end
    table.sort(spans, function(a, b)
      if a[1] ~= b[1] then return a[1] < b[1] end
      if a[2] ~= b[2] then return a[2] < b[2] end
      return a.first and not b.first
    end)
    -- Blocks of two cursors can overlap; the text goes in once there.
    local flat, primary, last = {}, 0, nil
    for _, s in ipairs(spans) do
      if last ~= nil and last[1] == s[1] and (s[2] < last[3] or s[2] == last[2]) then
        if s.first then primary = #flat / 4 - 1 end
        if s[3] > last[3] then
          last[3] = s[3]
          flat[#flat - 1] = s[3]
        end
      else
        if s.first then primary = #flat / 4 end
        vim.list_extend(flat, { s[1], s[2], s[3], s[4] })
        last = s
      end
    end

    -- c's deletion is made in Visual Studio, so the registers are written
    -- here as Vim's block delete writes them: the named register asked for,
    -- else "1 (shifting the others) and the unnamed register pointing at it -
    -- and the clipboard, which 'clipboard' (unnamedplus, set above) makes
    -- v:register for every unnamed delete.
    local reg = vim.v.register
    local clip = (reg == '+' or reg == '*') and vim.o.clipboard:find('unnamed') ~= nil
    vim.cmd('normal! \27')
    -- After visual mode is left, ahead of the caret request: one u takes the
    -- split back with the rest. The extension counts an edit into the coming
    -- insert only if no mode change comes between them (BufferMirror's
    -- pending undo start); made in visual mode it was a step of its own.
    for _, s in ipairs(splits) do
      vim.api.nvim_buf_set_text(0, s[1], s[2], s[1], s[2] + 1, { (' '):rep(s[3]) })
    end
    if key == 'c' and #flat > 0 then
      if clip then vim.fn.setreg(reg, deleted, 'b') end
      if reg ~= '"' and not clip then
        vim.fn.setreg(reg, deleted, 'b')
      elseif one_line then
        -- within one line: a small delete, "- and not the numbered ones
        vim.fn.setreg('-', { regcontents = deleted, regtype = 'b', isunnamed = true })
      else
        for i = 9, 2, -1 do
          local info = vim.fn.getreginfo(tostring(i - 1))
          vim.fn.setreg(tostring(i), { regcontents = info.regcontents or {}, regtype = info.regtype or 'v' })
        end
        vim.fn.setreg('1', { regcontents = deleted, regtype = 'b', isunnamed = true })
      end
    end
    if #flat == 0 then
      vim.api.nvim_echo({ { 'block: no line reaches into the block', 'WarningMsg' } }, true, {})
      return
    end
    -- Vim leaves the cursor at the block's top left; that caret is the
    -- primary, the one nvim's cursor follows.
    vim.api.nvim_win_set_cursor(0, { flat[primary * 4 + 1] + 1, flat[primary * 4 + 2] })
    begin_multi_carets(primary, flat)
  end

  -- I, A and c in blockwise visual become block_carets; in charwise and
  -- linewise visual they stay Vim's own. A mapping the rc made on any of
  -- them wins, and vim.g.vsneo_block_carets = false keeps nvim's block insert.
  if opt('block_carets') ~= false then
    for _, key in ipairs({ 'I', 'A', 'c' }) do
      if vim.fn.maparg(key, 'x') == '' then
        vim.keymap.set('x', key, function()
          -- Keys already waiting behind this one (a macro, :normal, a fast
          -- burst) mean nvim runs the insert on its own before any caret
          -- could be placed: its native block insert does the job then.
          if vim.fn.mode() ~= '\22' or vim.fn.getchar(1) ~= 0 then return key end
          return '<Cmd>lua vsneo.block_carets("' .. key .. '")<CR>'
        end, { expr = true, desc = 'VSNeo: block ' .. key .. ' with a caret per line' })
      end
    end
  end

  -- nvim's own multiple cursors (:h multicursor, Neovim 0.13): extmarks in
  -- the nvim.multicursor namespace, made with Q, zq, v_Q, ]C... Normal-mode
  -- commands cascade to them inside nvim and come back through on_lines like
  -- any other edit. Two things nvim cannot do here: show them (hl-MCursor is
  -- drawn into a grid Visual Studio never draws), and repeat insert typing,
  -- which reaches nvim as the mirror's API writes, never as keys - and those
  -- do not cascade. So the cursors are pushed for drawing (vsneo_mcursors
  -- [path, flat {row, byte col}]), and an insert entered with cursors becomes
  -- a multi-caret session at their positions. nvim's cursors are set aside
  -- for the session (vsneo_mcursor_keep tracks them through the typing) and
  -- come back at <Esc>, one column left as the cursor goes.
  --
  -- The carets can only go where the command has already run, and nvim runs
  -- it at the other cursors in one of three places. Most commands (i, A, cw,
  -- ciw, C, s, v..c): at once. Linewise changes and o / O: at the first key
  -- typed, and what Visual Studio types is no key - so one is typed and taken
  -- back here (mc_nudge). With a count (3s, 2cw, 3A): only at <Esc>, as the
  -- count may repeat the text - too late for carets, so the insert stays at
  -- the main cursor and says so.
  local mc_keep_ns = vim.api.nvim_create_namespace('vsneo_mcursor_keep')
  local mc_restore_buf = nil

  local sent_mcursors = nil
  local function send_mcursors()
    local ns = mc_ns()
    if not ns then return end
    local buf = vim.api.nvim_get_current_buf()
    local path = vim.api.nvim_buf_get_name(buf)
    if path == '' then return end
    local flat = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})) do
      flat[#flat + 1] = m[2]
      flat[#flat + 1] = m[3]
    end
    local signature = path .. '|' .. table.concat(flat, ',')
    if signature == sent_mcursors then return end
    sent_mcursors = signature
    vim.rpcnotify(chan, 'vsneo_mcursors', path, flat)
  end
  _G.vsneo.send_mcursors = send_mcursors   -- tests

  -- Every place nvim has a cursor, its own included, once each and from the
  -- bottom up, so an edit at one leaves the others' positions good.
  local function mc_positions(ns)
    local cur = vim.api.nvim_win_get_cursor(0)
    local all = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    all[#all + 1] = { 0, cur[1] - 1, cur[2] }
    table.sort(all, function(a, b) return a[2] > b[2] or (a[2] == b[2] and a[3] > b[3]) end)
    local out = {}
    for _, m in ipairs(all) do
      local last = out[#out]
      if last == nil or last[2] ~= m[2] or last[3] ~= m[3] then out[#out + 1] = m end
    end
    return out
  end

  -- Types one character and takes it out again, then calls on: nvim runs a
  -- command it was holding back at its other cursors. Untyped ('n'), so a
  -- macro being recorded does not get it. Taken out by an edit, not a <BS>:
  -- where the change left several cursors on one spot (cj, cip), the <BS>
  -- ran more often than the character was typed and joined lines.
  -- 'textwidth' is off meanwhile: the character must not wrap a long line.
  local mc_nudge_restore, mc_nudge_on = nil, nil
  local function mc_nudge(on)
    if mc_nudge_restore ~= nil then return end   -- one is on its way (o..<Esc>o in one burst)
    local buf, tw, wm = vim.api.nvim_get_current_buf(), vim.bo.textwidth, vim.bo.wrapmargin
    if tw ~= 0 then vim.bo.textwidth = 0 end
    if wm ~= 0 then vim.bo.wrapmargin = 0 end
    mc_nudge_restore = function()
      mc_nudge_restore = nil
      if vim.api.nvim_buf_is_valid(buf) then
        if tw ~= 0 then vim.bo[buf].textwidth = tw end
        if wm ~= 0 then vim.bo[buf].wrapmargin = wm end
      end
    end
    mc_nudge_on = on
    vim.api.nvim_feedkeys(vim.keycode('X<Cmd>lua vsneo.mc_nudged()<CR>'), 'ni', false)
  end
  -- Run by the key behind the character: the cascade is done by then, and
  -- nothing typed since (a fast <Esc>) has run yet.
  function _G.vsneo.mc_nudged()
    if mc_nudge_restore == nil then return end
    mc_nudge_restore()
    mc_nudge_on()
  end
  -- With nvim's cursors set aside (ns), or it repeats the edit at each of
  -- them. The character also tells which cursors still stand somewhere: where
  -- linewise changes overlapped, one of them deleted the line the main cursor
  -- was on (Qj then cj), and nvim left that one on whatever came next. A
  -- cursor without the character goes; the main one moves to one that has it.
  -- True when it moved.
  local function mc_take_out_nudge(ns)
    local main_lost = false
    for _, m in ipairs(mc_positions(ns)) do
      local id, row, col = m[1], m[2], m[3]
      local line = vim.api.nvim_buf_get_lines(0, row, row + 1, false)[1] or ''
      if col > 0 and line:sub(col, col) == 'X' then
        vim.api.nvim_buf_set_text(0, row, col - 1, row, col, { '' })
      elseif id == 0 then
        main_lost = true
      else
        vim.api.nvim_buf_del_extmark(0, ns, id)
      end
    end
    if not main_lost then return false end
    local left = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})
    local to = left[#left]
    if to == nil then return false end
    vim.api.nvim_win_set_cursor(0, { to[2] + 1, to[3] })
    return true
  end

  -- The indent of lines opened or emptied with a nudge, {extmark} per line:
  -- nvim drops an autoindent nothing was typed after (cc<Esc>), but the nudge
  -- was typing to it. Before insert is left, so it is part of the same undo.
  local mc_indent_ns = vim.api.nvim_create_namespace('vsneo_mcursor_indent')
  local mc_indents = nil
  local function mc_note_indents(ns)
    local buf = vim.api.nvim_get_current_buf()
    mc_indents = { buf = buf }
    for _, m in ipairs(mc_positions(ns)) do
      local line = vim.api.nvim_buf_get_lines(buf, m[2], m[2] + 1, false)[1] or ''
      if line:match('^%s+$') and vim.bo.autoindent then
        mc_indents[vim.api.nvim_buf_set_extmark(buf, mc_indent_ns, m[2], 0, { right_gravity = false })] = line
      end
    end
  end
  local function mc_drop_indents()
    local noted = mc_indents
    mc_indents = nil
    if noted == nil or not vim.api.nvim_buf_is_valid(noted.buf) then return end
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(noted.buf, mc_indent_ns, 0, -1, {})) do
      local line = vim.api.nvim_buf_get_lines(noted.buf, m[2], m[2] + 1, false)[1]
      if line ~= nil and line == noted[m[1]] then
        vim.api.nvim_buf_set_text(noted.buf, m[2], 0, m[2], #line, { '' })
      end
    end
    vim.api.nvim_buf_clear_namespace(noted.buf, mc_indent_ns, 0, -1)
  end
  vim.api.nvim_create_autocmd('InsertLeavePre', {
    group = group,
    callback = function()
      mc_drop_indents()
      if mc_nudge_restore ~= nil then mc_nudge_restore() end   -- its keys never ran
    end,
  })

  local mc_last_key = ''   -- the last normal-mode key: which command entered insert

  local function mc_begin_insert(count, nudged)
    if mc_cascading() or vim.api.nvim_get_mode().mode ~= 'i' then return end
    local ns = mc_ns()
    if not ns then return end
    local buf = vim.api.nvim_get_current_buf()
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})
    -- After a nudge even with none left (cip with every cursor in the one
    -- paragraph merges them): its character has to go.
    if #marks == 0 and not nudged then return end

    if not carets_from_vsneo and (count or 0) == 0 and not nudged then
      -- Held back until a key is typed: o and O, and a linewise change, which
      -- leaves the line blank up to its indent. A charwise change that empties
      -- its line looks the same and has run already; the key does no harm.
      if mc_last_key == 'o' or mc_last_key == 'O' or not vim.api.nvim_get_current_line():find('%S') then
        return mc_nudge(function() mc_begin_insert(0, true) end)
      end
    end

    -- Set aside for every insert, whoever made it: left in place, nvim
    -- mirrors the mirror's writes at the primary onto them too, so a session
    -- of Visual Studio carets (typing at each already) would land twice.
    vim.api.nvim_buf_clear_namespace(buf, mc_keep_ns, 0, -1)
    for _, m in ipairs(marks) do
      vim.api.nvim_buf_set_extmark(buf, mc_keep_ns, m[2], m[3], { right_gravity = true })
    end
    vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    mc_restore_buf = buf
    local moved = false
    if nudged then
      moved = mc_take_out_nudge(mc_keep_ns)
      mc_note_indents(mc_keep_ns)
      marks = vim.api.nvim_buf_get_extmarks(buf, mc_keep_ns, 0, -1, {})
    end
    -- nvim 0.13 enters insert a second time on the way out of a session that
    -- began with cursors (n:i, then i:n): the same session to '.' and macros.
    if dr.candidate ~= nil then dr.candidate.cursors = true end
    if mr ~= nil and mr.open ~= nil then mr.open.cursors = true end
    if carets_from_vsneo then return send_mcursors() end   -- that session places its own carets
    if (count or 0) > 0 then
      vim.api.nvim_echo({ { 'multi-caret: a count edits at the main cursor only', 'WarningMsg' } }, true, {})
      return send_mcursors()
    end

    local cur = vim.api.nvim_win_get_cursor(0)
    local pos = { { cur[1] - 1, cur[2], true } }
    for _, m in ipairs(marks) do pos[#pos + 1] = { m[2], m[3], false } end

    table.sort(pos, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
    local flat, primary, last = {}, 0, nil
    for _, p in ipairs(pos) do
      local key = p[1] .. ':' .. p[2]
      if key ~= last then
        last = key
        if p[3] then primary = #flat / 4 end
        vim.list_extend(flat, { p[1], p[2], p[2], 0 })
      elseif p[3] then
        primary = #flat / 4 - 1   -- a cursor on the primary's spot: the primary
      end
    end
    if #flat >= 8 or moved then   -- else only the primary is left: plain insert
      -- '.' cannot repeat typing it never saw (begin_multi_carets). This runs
      -- scheduled, after 090-dot.lua built the session's candidate: mark that
      -- one, not dr.multi_caret, which the next insert would pick up.
      if dr.candidate ~= nil then dr.candidate.multi_caret = true end
      vim.rpcnotify(chan, 'vsneo_multi_carets', primary, flat, vim.api.nvim_buf_get_name(buf))
    end
    send_mcursors()
  end
  _G.vsneo.mc_begin_insert = mc_begin_insert   -- tests

  vim.api.nvim_create_autocmd('ModeChanged', {
    group = group,
    pattern = '*:i',
    -- Scheduled: the cascade of the insert-entering command runs first.
    callback = function()
      local count = vim.v.count   -- the entering command's own, 2 for c2l too
      -- Back from an i_CTRL-O motion (<C-o>2w): that count is the motion's.
      if dr.candidate ~= nil and dr.candidate.resumed then count = 0 end
      vim.schedule(function() mc_begin_insert(count) end)
    end,
  })

  -- Restored a tick after InsertLeave: nvim's <Esc> moves its cursors one
  -- column left after the autocmd, and would move these as well. An
  -- i_CTRL-O excursion fires InsertLeave too, but its cursor stays put:
  -- shifted there, the carets re-sent on the way back came one column left.
  local mc_excursion = false
  local function mc_note_excursion() mc_excursion = true end
  _G.vsneo.mc_note_excursion = mc_note_excursion   -- tests
  vim.api.nvim_create_autocmd('ModeChanged', { group = group, pattern = 'i:niI', callback = mc_note_excursion })

  local function mc_restore(buf, shift)
    local ns = mc_ns()
    if ns and vim.api.nvim_buf_is_valid(buf) then
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, mc_keep_ns, 0, -1, {})) do
        -- One character left, as <Esc> moves: the start byte of the
        -- character before the mark, never the middle of a multibyte one.
        local col = m[3]
        if shift and col > 0 then
          local line = vim.api.nvim_buf_get_lines(buf, m[2], m[2] + 1, false)[1] or ''
          col = col - 1
          col = col + vim.str_utf_start(line, col + 1)
        end
        pcall(vim.api.nvim_buf_set_extmark, buf, ns, m[2], col, {})
      end
      vim.api.nvim_buf_clear_namespace(buf, mc_keep_ns, 0, -1)
    end
    send_mcursors()
  end

  vim.api.nvim_create_autocmd('InsertLeave', {
    group = group,
    callback = function()
      carets_from_vsneo = false
      local buf = mc_restore_buf
      mc_restore_buf = nil
      -- Scheduled, so the i:niI ModeChanged right behind this has run; the
      -- flag is consumed either way, never left for the next <Esc>.
      vim.schedule(function()
        local shift = not mc_excursion
        mc_excursion = false
        if buf ~= nil then mc_restore(buf, shift) end
      end)
    end,
  })

  -- Only where nvim has cursors (the namespace exists from startup on 0.13):
  -- on 0.12 every key would arm a timer for nothing.
  if mc_ns() then
    local mcursors_on_key_ns = vim.api.nvim_create_namespace('vsneo_mcursors')
    vim.on_key(function(key)
      if key ~= '' and vim.api.nvim_get_mode().mode:sub(1, 1) == 'n' then mc_last_key = key end
      schedule_search_scan('mcursors', 40, send_mcursors)
    end, mcursors_on_key_ns)

    vim.api.nvim_create_autocmd({ 'BufEnter', 'TextChanged' }, {
      group = group,
      callback = function() schedule_search_scan('mcursors', 40, send_mcursors) end,
    })
  end
end)()

-- The extension checks this after nvim_exec_lua: bump it together with
-- Nvim/NvimProtocol.cs when the rpcnotify/rpcrequest contract changes.
return 6
