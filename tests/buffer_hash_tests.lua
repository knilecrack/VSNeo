-- vsneo.buffer_hash(buf, known_tick): the mirror's drift check
-- (BufferMirror.Verify). { sha256 of the lines joined with '\n', line count,
-- changedtick }; when the buffer is still at known_tick, { '', count, tick }
-- without hashing - the settled pass that costs neither side a file read.

local t = dofile('tests/helper.lua')
local h = t.setup({ name = 'C:/test/buffer_hash.lua', lines = { 'alpha', 'béta 🎉', '', 'gamma' } })
local buf = vim.api.nvim_get_current_buf()

local r = vsneo.buffer_hash(buf)
t.eq(r[1], vim.fn.sha256('alpha\nbéta 🎉\n\ngamma'), "hash of the lines joined with '\\n'")
t.eq(r[2], 4, 'line count')
t.eq(r[3], vim.api.nvim_buf_get_changedtick(buf), 'changedtick')

-- No known tick (an old caller, or no agreement yet): always hashes.
t.eq(vsneo.buffer_hash(buf, -1)[1], r[1], '-1 hashes')

-- Still at the agreed tick: no hash.
local same = vsneo.buffer_hash(buf, r[3])
t.eq(same[1], '', 'unchanged since the agreement: empty hash, nothing read')
t.eq(same[2], 4, 'line count still reported')
t.eq(same[3], r[3], 'tick still reported')

-- Any edit moves the tick, and the full answer comes back.
vim.api.nvim_buf_set_lines(buf, 0, 1, false, { 'ALPHA' })
local moved = vsneo.buffer_hash(buf, r[3])
t.expect(moved[3] > r[3], 'an edit moves the tick')
t.eq(moved[1], vim.fn.sha256('ALPHA\nbéta 🎉\n\ngamma'), 'moved: hashed again')

-- Narrowed: with the previous call's tick named as the agreement, only the
-- stretch either side changed since is hashed. Visual Studio reports its own
-- untouched head and tail (vs_prefix, vs_suffix); nvim tracks its own.
local lines = {}
for i = 1, 100 do lines[i] = 'line ' .. i end
vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
local base = vsneo.buffer_hash(buf, -1)
t.eq(base[4], 0, 'no agreement named: prefix 0')
t.eq(base[5], 0, 'no agreement named: suffix 0')

-- nvim edits line 50 (0-based 49); Visual Studio changed nothing.
vim.api.nvim_buf_set_lines(buf, 49, 50, false, { 'changed' })
local big = 2147483647
local n1 = vsneo.buffer_hash(buf, -1, base[3], big, big)
t.eq(n1[4], 49, 'prefix: the 49 lines above the edit')
t.eq(n1[5], 50, 'suffix: the 50 lines below it')
t.eq(n1[1], vim.fn.sha256('changed'), 'only the edited line is hashed')

-- Visual Studio's own changes widen the stretch.
local n2 = vsneo.buffer_hash(buf, -1, n1[3], 10, 80)
t.eq(n2[4], 10, 'Visual Studio\'s prefix when it is the smaller')
t.eq(n2[5], 80, 'and its suffix')
local mid = vim.api.nvim_buf_get_lines(buf, 10, 20, false)
t.eq(n2[1], vim.fn.sha256(table.concat(mid, '\n')), 'lines 10..19 hashed')

-- An insertion counts its lines into neither end.
vim.api.nvim_buf_set_lines(buf, 0, 0, false, { 'new first' })
local n3 = vsneo.buffer_hash(buf, -1, n2[3], big, big)
t.eq(n3[2], 101, 'one more line')
t.eq(n3[4], 0, 'inserted at the top: prefix 0')
t.eq(n3[5], 100, 'everything below is untouched')

-- A stale agreement (not the previous call's tick) hashes everything.
local n4 = vsneo.buffer_hash(buf, -1, base[3], big, big)
t.eq(n4[4], 0, 'stale agreement: prefix 0')
t.eq(n4[5], 0, 'stale agreement: suffix 0')

-- Nothing changed at all: an empty middle.
local n5 = vsneo.buffer_hash(buf, -1, n4[3], big, big)
t.eq(n5[4] + n5[5], 101, 'unchanged: prefix and suffix cover the buffer')
t.eq(n5[1], vim.fn.sha256(''), 'the empty middle hashes as the empty string')

-- The repair: only the middle replaced.
local tick = vsneo.set_lines_range(buf, 1, 3, { 'x', 'y', 'z' })
t.eq(tick, vim.api.nvim_buf_get_changedtick(buf), 'set_lines_range returns the tick')
t.eq(table.concat(vim.api.nvim_buf_get_lines(buf, 0, 5, false), ','), 'new first,x,y,z,line 3',
  'lines 1..2 replaced by three')

print('buffer_hash_tests: ok')
