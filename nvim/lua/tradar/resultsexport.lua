-- Using a whole result outside the buffer: load every row, then yank it or
-- write it to a file as csv / json / md / tsv.
local ctx = require('tradar.ctx')
local M = ctx.M
local render = ctx.render
local state = ctx.state
local notify = ctx.notify

local function all_rows(cb)
  local r = state.result
  if not r then return notify('no result to use', vim.log.levels.WARN) end
  if r.shown >= r.total then return cb(r) end
  if r.closed then
    notify(('only the %d rows loaded before a newer result closed this one'):format(r.shown), vim.log.levels.WARN)
    return cb(r)
  end
  local function step()
    if r.shown >= r.total or state.result ~= r then return cb(r) end
    M.more(step)
  end
  notify(('loading the remaining %d rows…'):format(r.total - r.shown))
  step()
end

local function export_text(fmt, r)
  if r.kind == 'text' then return table.concat(r.lines, '\n') .. '\n' end
  local columns, rows = r.columns, r.rows
  if r.kind == 'documents' then
    -- Documents keep their real structure as JSON; the flat formats use the
    -- same flattened columns as the table view.
    if fmt == 'json' then
      local text = render.pretty(r.rows)
      if r.field_order then
        -- Rebuild per item so each keeps its stored top-level order.
        local parts = {}
        for i, item in ipairs(r.rows) do parts[i] = render.pretty(item, r.field_order[i], '  ') end
        text = '[\n' .. table.concat(vim.tbl_map(function(p) return '  ' .. p end, parts), ',\n') .. '\n]'
      end
      return text .. '\n'
    end
    columns, rows = render.flatten(r.rows, r.field_order)
  end
  if fmt == 'csv' then return render.csv(columns, rows) end
  if fmt == 'json' then return render.json(columns, rows) end
  if fmt == 'md' or fmt == 'markdown' then return render.markdown(columns, rows) end
  if fmt == 'tsv' then return render.tsv(columns, rows, true) .. '\n' end
  return nil, 'unknown format `' .. tostring(fmt) .. '` (csv, json, md, tsv)'
end

--- " — NOT the whole result …" when the server stopped reading early: an
--- export or yank of a cut-short result must not look complete.
local function cut_note(r)
  if r.closed and r.shown < r.total then
    return (' — NOT the whole result: only the %d of %d rows loaded before a newer result closed it'):format(r.shown, r.total)
  end
  if not r.truncated then return '' end
  return (' — NOT the whole result: stopped at %d rows (setup{ max_rows } reads more)'):format(#r.rows)
end

--- Yanks the whole result (every row, loading what's missing) in `fmt`.
function M.yank_all(fmt)
  all_rows(function(r)
    local text, err = export_text(fmt, r)
    if not text then return notify(err, vim.log.levels.WARN) end
    ctx.yank(text, ('%d rows as %s%s'):format(#r.rows, fmt, cut_note(r)))
  end)
end

--- Writes the whole result to `path` (asks if omitted).
function M.export(fmt, path)
  fmt = fmt or 'csv'
  all_rows(function(r)
    local text, err = export_text(fmt, r)
    if not text then return notify(err, vim.log.levels.WARN) end
    local function write(target)
      if not target or target == '' then return end
      local f, open_err = io.open(vim.fn.expand(target), 'w')
      if not f then return notify(open_err, vim.log.levels.ERROR) end
      f:write(text)
      f:close()
      notify(('wrote %d rows to %s%s'):format(#r.rows, target, cut_note(r)), r.truncated and vim.log.levels.WARN or nil)
    end
    if path and path ~= '' then return write(path) end
    vim.ui.input({ prompt = 'Export to: ', default = 'result.' .. fmt, completion = 'file' }, write)
  end)
end
