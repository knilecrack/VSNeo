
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
-- session, so '.' cannot replay it; marked like a visual-mode change, it
-- falls back to native '.' instead of repeating a fraction. Macros do not
-- record it either.
local function begin_multi_carets(primary, flat)
  dr.visual = true
  if #flat > 0 then vim.rpcnotify(chan, 'vsneo_multi_carets', primary, flat) end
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
  if vim.api.nvim_get_mode().mode ~= 'n' then return warn('normal mode only') end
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
  -- ponytail: past 64 carets every keystroke is a whole-buffer resend
  -- (BufferMirror.MaxSpansPerEdit). Fine for a rename, slow in a huge file;
  -- lower this cap if it ever bites.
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

-- vsneo.block_carets(key): blockwise visual I, A or c with a Visual Studio
-- caret on every line of the block, so the typing shows on all of them as
-- it happens and IntelliSense works - nvim's own block insert copies the
-- text to the other lines only at <Esc>, and the text typed here never
-- reaches nvim as keys at all. Vim's rules for the lines: I skips lines that
-- end before the block; A appends after the block, padding short lines with
-- spaces, or at every line's end after $; c deletes the block and inserts
-- in its place, skipping short lines.
function _G.vsneo.block_carets(key)
  local v, c = vim.fn.getpos('v'), vim.fn.getcurpos()
  local to_eol = c[5] == vim.v.maxcol
  local first_line, last_line = math.min(v[2], c[2]), math.max(v[2], c[2])
  -- The block's columns, from its two corners: each corner character's
  -- first and last display column.
  local function corner(pos)
    local line = vim.fn.getline(pos[2])
    local byte = math.max(0, pos[3] - 1)
    local before = vim.fn.strdisplaywidth(line:sub(1, byte))
    -- An empty line (or the cursor past its end) has no character there.
    if byte >= #line then return before + 1, before + 1 end
    local _, w = cell(line, byte, before)
    return before + 1, before + w
  end
  local vl, vr = corner(v)
  local cl, cr = corner(c)
  local left, right = math.min(vl, cl), math.max(vr, cr)

  local flat, deleted = {}, {}
  for lnum = first_line, last_line do
    local line = vim.fn.getline(lnum)
    local first, after, width = block_span(line, left, right)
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

  -- c's deletion is made in Visual Studio, so the registers are written
  -- here as Vim's block delete writes them: the named register asked for,
  -- else "1 (shifting the others) and the unnamed register pointing at it -
  -- and the clipboard, which 'clipboard' (unnamedplus, set above) makes
  -- v:register for every unnamed delete.
  local reg = vim.v.register
  local clip = (reg == '+' or reg == '*') and vim.o.clipboard:find('unnamed') ~= nil
  vim.cmd('normal! \27')
  if key == 'c' and #flat > 0 then
    if clip then vim.fn.setreg(reg, deleted, 'b') end
    if reg ~= '"' and not clip then
      vim.fn.setreg(reg, deleted, 'b')
    elseif first_line == last_line then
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
  -- Vim leaves the cursor at the block's top left; the first caret is the
  -- primary, the one nvim's cursor follows.
  vim.api.nvim_win_set_cursor(0, { flat[1] + 1, flat[2] })
  begin_multi_carets(0, flat)
end

-- I, A and c in blockwise visual become block_carets; in charwise and
-- linewise visual they stay Vim's own. A mapping the rc made on any of
-- them wins, and vim.g.vsneo_block_carets = false keeps nvim's block insert.
if opt('block_carets') ~= false then
  for _, key in ipairs({ 'I', 'A', 'c' }) do
    if vim.fn.maparg(key, 'x') == '' then
      vim.keymap.set('x', key, function()
        if vim.fn.mode() ~= '\22' then return key end
        return '<Cmd>lua vsneo.block_carets("' .. key .. '")<CR>'
      end, { expr = true, desc = 'VSNeo: block ' .. key .. ' with a caret per line' })
    end
  end
end

-- The extension checks this after nvim_exec_lua: bump it together with
-- Nvim/NvimProtocol.cs when the rpcnotify/rpcrequest contract changes.
return 3
