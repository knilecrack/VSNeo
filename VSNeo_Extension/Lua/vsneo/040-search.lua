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
