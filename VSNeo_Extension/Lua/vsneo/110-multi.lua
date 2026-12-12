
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
return 5
