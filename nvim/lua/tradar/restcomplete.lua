-- Completion in the request workbench (`restbench.lua`): `{{variables}}`, HTTP
-- verbs, gRPC `service/Method` from reflection, header names and well-known
-- header values. Installed onto the workbench's `M` (`complete_at`, `omni`).
local rpc = require('tradar.rpc')
local reqparse = require('tradar.reqparse')

return function(M, context)
  local HEADERS = {
    'Accept', 'Accept-Encoding', 'Accept-Language', 'Authorization', 'Cache-Control', 'Content-Type', 'Content-Length',
    'Cookie', 'If-Match', 'If-Modified-Since', 'If-None-Match', 'Origin', 'Range', 'Referer', 'User-Agent',
    'X-API-Key', 'X-Request-ID', 'X-Requested-With',
  }
  local HEADER_VALUES = {
    ['content-type'] = { 'application/json', 'application/x-www-form-urlencoded', 'multipart/form-data', 'text/plain', 'application/xml' },
    accept = { 'application/json', 'text/plain', 'text/html', '*/*' },
    ['accept-encoding'] = { 'gzip', 'identity' },
    ['cache-control'] = { 'no-cache', 'no-store', 'max-age=0' },
  }
  local HTTP_VERBS = { 'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS', 'GRPC' }
  local GRPC_META = { 'authorization', 'deadline', 'x-request-id' }

  local function starts(list, base)
    local out = {}
    for _, item in ipairs(list) do
      if base == '' or item:lower():sub(1, #base) == base:lower() then out[#out + 1] = item end
    end
    return out
  end

  --- What can be completed before the cursor on a workbench line: `{{variables}}`,
  --- the request line (HTTP verbs, gRPC `service/Method` from reflection), header
  --- names and well-known header values. Returns `start_col, words`.
  local remote_cache = {}

  --- A reflection answer for completion. Sync (`<C-x><C-o>`): asks and waits a
  --- moment. Async (blink.cmp, which must not block typing): the cached answer,
  --- or nothing yet -- the call goes out and a later keystroke finds it;
  --- the second value says it is still on its way.
  local function remote(method, params, async)
    if not async then
      local err, result = rpc.request_sync(method, params, 1500)
      return (not err) and result or nil
    end
    local key = method .. '\n' .. vim.json.encode(params)
    local hit = remote_cache[key]
    if hit and not hit.pending and os.time() - hit.at < 30 then return hit.value end
    if hit and hit.pending then return nil, true end
    remote_cache[key] = { pending = true, at = 0 }
    rpc.request(method, params, function(err, result)
      remote_cache[key] = { at = os.time(), value = (not err) and result or nil }
    end)
    return nil, true
  end

  function M.complete_at(buf, row, col, opts)
    local async = opts and opts.async
    local c = context(buf, row)
    if not c then return nil end
    local lines = c.lines
    local before = (lines[c.row] or ''):sub(1, col)
    local driver = c.driver

    local open = before:match('{{%s*()[%w_%.%$]*$')
    if open then
      local base = before:sub(open)
      local names = {}
      for k in pairs(reqparse.variables(c.all, M.base_vars(c.conn))) do names[#names + 1] = k end
      table.sort(names)
      vim.list_extend(names, { '$uuid', '$timestamp', '$isoTimestamp', '$env.' })
      return open - 1, starts(names, base)
    end

    -- Where in the block are we: before / on the request line, headers, or body?
    local block = reqparse.block_at(lines, c.row)
    local request_row
    for i = block.first, c.row do
      local l = lines[i]
      if not (l:match('^###') or l:match('^%s*$') or l:match('^%s*#') or l:match('^%s*//') or l:match('^@')) then
        request_row = i
        break
      end
    end
    if request_row and request_row < c.row then
      -- a blank line between the request line and here means the body
      for i = request_row + 1, c.row - 1 do
        if lines[i]:match('^%s*$') then return nil end
      end
      if lines[request_row]:match('^%s*[Gg][Rr][Pp][Cc]%s') then driver = 'grpc' end
    end
    if not request_row or request_row == c.row then
      if before:match('^%s*[Gg][Rr][Pp][Cc]%s+') then
        local typed = before:match('^%s*[Gg][Rr][Pp][Cc]%s+(%S*)$')
        if not typed or not c.conn then return nil end
        local start = #before - #typed
        local service = typed:match('^(.-)/')
        local words, pending = {}, nil
        if service then
          local methods
          methods, pending = remote('grpc.methods', { connection = c.conn, service = service }, async)
          for _, m in ipairs(methods or {}) do words[#words + 1] = service .. '/' .. m.name end
        else
          local services
          services, pending = remote('grpc.services', { connection = c.conn }, async)
          for _, svc in ipairs(services or {}) do words[#words + 1] = svc end
        end
        return start, starts(words, typed), pending
      end
      local typed = before:match('^%s*(%a*)$')
      if typed then return #before - #typed, starts(HTTP_VERBS, typed) end
      return nil
    end

    -- a header line
    local name, value = before:match('^%s*([%w%-]+)%s*:%s*(.*)$')
    if name then
      local values = driver ~= 'grpc' and HEADER_VALUES[name:lower()] or nil
      if not values then return nil end
      return #before - #value, starts(values, value)
    end
    local typed = before:match('^%s*([%w%-]*)$')
    if typed then
      return #before - #typed, starts(driver == 'grpc' and GRPC_META or HEADERS, typed)
    end
  end

  --- `omnifunc` of the workbench (`<C-x><C-o>`).
  function M.omni(findstart, base)
    local buf = vim.api.nvim_get_current_buf()
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    if findstart == 1 then
      local start, words = M.complete_at(buf, row, col)
      vim.b[buf].tradar_rest_words = words
      return start or -3
    end
    local words = vim.b[buf].tradar_rest_words or {}
    vim.b[buf].tradar_rest_words = nil
    return starts(words, base)
  end
end
