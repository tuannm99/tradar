-- Comparing two results (`<leader>rD`, `:TradarDiff`): rows added, removed
-- and cells changed, or a unified diff of two responses.
local ctx = require('tradar.ctx')
local M = ctx.M
local render = ctx.render
local state = ctx.state
local notify = ctx.notify
local rdiff = require('tradar.rdiff')
local scratch, set_lines = ctx.scratch, ctx.set_lines
local results_blocked = ctx.results_blocked

--- A result's whole grid as `columns, rows` -- every loaded row, whatever
--- filter or sort is on; documents flattened as in the table view.
local function full_grid(r)
  if r.kind == 'documents' then return render.flatten(r.rows, r.field_order) end
  return r.columns, r.rows
end

local function run_title(r)
  return ('%s%s'):format(r.label or 'result', r.at and (' @' .. os.date('%H:%M:%S', r.at)) or '')
end

local function show_diff(a, b)
  local lines
  if a.kind == 'text' or b.kind == 'text' then
    if a.kind ~= b.kind then return notify('a response can only be compared with another response', vim.log.levels.WARN) end
    local d = vim.diff(table.concat(a.lines, '\n') .. '\n', table.concat(b.lines, '\n') .. '\n', { result_type = 'unified', ctxlen = 3 })
    lines = { ('tradar diff  %s  →  %s'):format(run_title(a), run_title(b)) }
    if d == '' then
      lines[#lines + 1] = 'no differences in the body'
    else
      vim.list_extend(lines, vim.split(d, '\n', { plain = true, trimempty = true }))
    end
  else
    local ca, ra = full_grid(a)
    local cb, rb = full_grid(b)
    local keys = (b.edit and b.edit.keys) or (a.edit and a.edit.keys)
    local d, err = rdiff.compare(ca, ra, cb, rb, keys)
    if not d then return notify(err, vim.log.levels.WARN) end
    local note = (a.shown < a.total or b.shown < b.total) and ' (rows not loaded are not compared)' or ''
    lines = rdiff.lines(d, run_title(a), run_title(b))
    if note ~= '' then lines[2] = lines[2] .. note end
  end
  local buf = scratch('tradar://diff', state.diff_buf)
  state.diff_buf = buf
  set_lines(buf, lines)
  vim.api.nvim_buf_call(buf, function()
    vim.cmd([[syntax match DiffAdd /^+.*/]])
    vim.cmd([[syntax match DiffDelete /^-.*/]])
    vim.cmd([[syntax match DiffChange /^\~.*/]])
    vim.cmd([[syntax match DiffChange /^@@.*/]])
    vim.cmd([[syntax match Comment /^tradar diff.*\|^matched by.*\|^only .*/]])
  end)
  vim.keymap.set('n', 'q', function()
    local w = vim.fn.bufwinid(buf)
    if w ~= -1 then vim.api.nvim_win_close(w, true) end
  end, { buffer = buf, desc = 'tradar: close the diff' })
  if vim.fn.bufwinid(buf) == -1 then
    local origin = vim.api.nvim_get_current_win()
    vim.cmd(('botright %dsplit'):format(math.min(math.max(#lines + 1, 6), 20)))
    vim.api.nvim_win_set_buf(0, buf)
    vim.wo.wrap = false
    vim.api.nvim_set_current_win(origin)
  end
end

--- `<leader>rD` / `:TradarDiff [n]`: what changed between two results of the
--- same shape -- rows added, removed and cells changed, matched by the key
--- column(s). With no argument: the tab's previous run against the latest
--- (or, while looking at an earlier run with `[R`, that run against the
--- latest); with none to compare, pick another tab. `n`: tab `n` (before)
--- against the one on screen (after).
function M.diff_result(arg)
  if results_blocked() then return end
  local log = state.result_log
  local e = log[state.result_pos or 0]
  if not e or e.kind == 'affected' then return notify('no table result on screen to compare', vim.log.levels.WARN) end
  local n = tonumber(arg)
  if n then
    local a = log[n]
    if not a or a.kind == 'affected' or a == e or (a.kind == 'text') ~= (e.kind == 'text') then return notify(('tab %s is not another result of the same kind'):format(arg), vim.log.levels.WARN) end
    return show_diff(a, e)
  end
  if state.result ~= e and state.result and state.result.hist then return show_diff(state.result, e) end
  if e.history and #e.history > 0 then return show_diff(e.history[1], e) end
  local items = {}
  for i, other in ipairs(log) do
    if other ~= e and other.kind ~= 'affected' and (other.kind == 'text') == (e.kind == 'text') then items[#items + 1] = i end
  end
  if #items == 0 then return notify('nothing to compare with yet — run it again, or open another result', vim.log.levels.WARN) end
  vim.ui.select(items, {
    prompt = 'compare with (before)',
    format_item = function(i) return ('%d  %s  (%d rows)'):format(i, log[i].label or '', log[i].total or 0) end,
  }, function(i)
    if i then show_diff(log[i], e) end
  end)
end
