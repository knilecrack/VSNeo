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

