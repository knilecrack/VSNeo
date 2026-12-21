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
