-- The request workbench against a real gRPC server (no stubbed rpc): the toy
-- `greeter.Greeter` of crates/tradar-server/examples/greeter_fixture.rs, with
-- reflection on. Unary, server / client / bidi streams, metadata, deadline,
-- cancel, completion from reflection, a direct `GRPC host:port ...` request.
local H = dofile('nvim/tests/helpers.lua')

local fixture = vim.fn.getcwd() .. '/target/debug/examples/greeter_fixture'
if vim.fn.executable(fixture) ~= 1 then
  H.check('the gRPC fixture is built (cargo build -p tradar-server --example greeter_fixture)', false, fixture)
  return H.done()
end

local port
local job = vim.fn.jobstart({ fixture }, {
  stdout_buffered = false,
  on_stdout = function(_, data)
    for _, l in ipairs(data) do
      local p = l:match('^PORT (%d+)')
      if p then port = p end
    end
  end,
})
H.check('the gRPC fixture server starts', H.wait(10000, function() return port ~= nil end))
if not port then return H.done() end

local f = io.open(os.getenv('XDG_CONFIG_HOME') .. '/tradar/connections.toml', 'a')
f:write(('\n[[connections]]\nname = "rpc"\ndriver = "grpc"\ntarget = "127.0.0.1:%s"\n'):format(port))
f:close()

local t = H.setup()
local ctx = require('tradar.ctx')
local state = ctx.state
local rb = require('tradar.restbench')

local function row_of(buf, pattern)
  for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if l:match(pattern) then return i end
  end
end
local function run_at(buf, pattern)
  vim.api.nvim_set_current_win(vim.fn.bufwinid(buf))
  vim.api.nvim_win_set_cursor(0, { row_of(buf, pattern), 0 })
  rb.run(buf)
end
local function shown(label) return H.wait(8000, function() return state.result and state.result.label == label end) end
local function body() return table.concat(state.result.lines, '\n') end

-- a method picked from the list adds its block with the real skeleton
rb.insert_grpc('rpc', 'greeter.Greeter', 'SayHello', { client_streaming = false, server_streaming = false })
H.check('a picked method opens the connection\'s workbench with its block', H.wait(8000, function() return vim.b.tradar_rest and vim.b.tradar_rest.connection == 'rpc' and vim.fn.search('^GRPC greeter.Greeter/SayHello$', 'nw') > 0 end), vim.inspect(H.notes))
local buf = vim.api.nvim_get_current_buf()
local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
H.check('...with the skeleton the server derived from the message type', text:find('### SayHello\nGRPC greeter.Greeter/SayHello\n\n{\n  "name": ""\n}', 1, true) ~= nil, text)

-- unary, with metadata
local function set_body(name, extra)
  local lines = {
    '### call',
    'GRPC greeter.Greeter/SayHello',
  }
  vim.list_extend(lines, extra or {})
  vim.list_extend(lines, { '', ('{"name": "%s"}'):format(name) })
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
end
set_body('World', { 'x-token: abc' })
run_at(buf, '^GRPC greeter')
H.check('a unary call opens a tab named after the method', shown('SayHello'))
H.check('the reply is the real one, with the metadata the call carried', body():find('"message": "Hello, World! [token=abc]"', 1, true) ~= nil and body():find('"length": 5', 1, true) ~= nil, body())
H.check('the status and the badge say OK', state.result.status == 'OK' and state.result.badge == 'OK')
require('tradar').toggle_head()
H.check('<leader>rH shows the response headers', H.text():find('x-served-by: greeter', 1, true) ~= nil, H.text())
require('tradar').toggle_head()

-- running it again keeps the earlier run
set_body('Again', { 'x-token: abc' })
run_at(buf, '^GRPC greeter')
H.check('the same method again replaces its tab and keeps the earlier run', H.wait(8000, function() return state.result and body():find('Again', 1, true) and #state.result.history == 1 end), vim.inspect(state.result and state.result.lines))

-- an error status
set_body('boom')
H.notes = {}
run_at(buf, '^GRPC greeter')
H.check('a gRPC error is reported with the server\'s message', H.wait(8000, function() return #H.notes_with("name must not be 'boom'") >= 1 end), vim.inspect(H.notes))
H.check('...as an error, not a response tab', H.notes[#H.notes].level == vim.log.levels.ERROR and body():find('Again', 1, true) ~= nil)

-- a deadline
set_body('slow', { 'deadline: 500ms' })
H.notes = {}
local started = vim.uv.hrtime()
run_at(buf, '^GRPC greeter')
H.check('a deadline shorter than the call ends it with an error', H.wait(8000, function() return #H.notes > 0 end), vim.inspect(H.notes))
H.check('...well before the 3s the call takes', (vim.uv.hrtime() - started) / 1e9 < 2.5)
H.check('...and says it was the deadline', (H.notes[#H.notes].msg or ''):lower():find('deadline', 1, true) ~= nil, vim.inspect(H.notes))

-- cancel
set_body('slow')
H.notes = {}
run_at(buf, '^GRPC greeter')
H.sleep(300)
rb.cancel(buf)
H.check('<leader>rx cancels it', H.wait(5000, function() return #H.notes_with('cancelled') >= 1 end), vim.inspect(H.notes))
H.sleep(300)
run_at(buf, '^GRPC greeter')
H.check('and the tab is free to run again', H.wait(8000, function() return #H.notes_with('is still running') == 0 end), vim.inspect(H.notes))
rb.cancel(buf)
H.sleep(300)

-- server stream
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '### count', 'GRPC greeter.Greeter/Countdown', '', '{"name": "n"}' })
run_at(buf, '^GRPC greeter')
H.check('a server stream opens a transcript tab', shown('Countdown'))
H.check('every message arrives, then the end', H.wait(8000, function()
  local b = body()
  return b:find('n #1', 1, true) and b:find('n #2', 1, true) and b:find('n #3', 1, true) and b:find('# end of stream', 1, true)
end), vim.inspect(state.result and state.result.lines))
H.check('the messages are in order', (function()
  local b = body()
  return b:find('n #1', 1, true) < b:find('n #2', 1, true) and b:find('n #2', 1, true) < b:find('n #3', 1, true)
end)())

-- client stream: messages are sent one block run at a time, <leader>rc closes
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '### collect', 'GRPC greeter.Greeter/Collect', '', '{"name": "a"}' })
run_at(buf, '^GRPC greeter')
H.check('a client stream opens a transcript tab', shown('Collect'))
H.check('the first message is sent', H.wait(8000, function() return body():find('› {"name":"a"}', 1, true) ~= nil end), vim.inspect(state.result and state.result.lines))
vim.api.nvim_buf_set_lines(buf, 3, 4, false, { '{"name": "b"}' })
run_at(buf, '^GRPC greeter')
H.check('running the block again sends another message on the same stream', H.wait(8000, function() return body():find('› {"name":"b"}', 1, true) ~= nil end), vim.inspect(state.result and state.result.lines))
rb.close_send(buf)
H.check('<leader>rc closes the send side and the single reply comes back', H.wait(8000, function()
  local b = body()
  return b:find('# send side closed', 1, true) and b:find('"message": "a+b"', 1, true) and b:find('# end of stream', 1, true)
end), vim.inspect(state.result and state.result.lines))

-- bidi
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '### chat', 'GRPC greeter.Greeter/Chat', '', '{"name": "x"}' })
run_at(buf, '^GRPC greeter')
H.check('a bidi stream echoes what is sent', H.wait(8000, function() return state.result and state.result.label == 'Chat' and body():find('echo x', 1, true) ~= nil end), vim.inspect(state.result and state.result.lines))
vim.api.nvim_buf_set_lines(buf, 3, 4, false, { '{"name": "y"}' })
run_at(buf, '^GRPC greeter')
H.check('...message after message', H.wait(8000, function() return body():find('echo y', 1, true) ~= nil end), vim.inspect(state.result and state.result.lines))
rb.cancel(buf)
H.check('<leader>rx stops a stream', H.wait(5000, function() return body():find('# stopped', 1, true) ~= nil end), vim.inspect(state.result and state.result.lines))

-- completion from reflection (async, as blink.cmp asks)
local function complete(line)
  local b = vim.api.nvim_create_buf(false, true)
  vim.b[b].tradar_rest = vim.b[buf].tradar_rest
  vim.api.nvim_buf_set_lines(b, 0, -1, false, { line })
  local start, words, pending = rb.complete_at(b, 1, #line, { async = true })
  return start, words, pending
end
local _, _, pending = complete('GRPC gr')
H.check('the first ask for services is still on its way', pending == true)
local words
H.check('...then the real service from reflection is offered', H.wait(5000, function()
  local _, w = complete('GRPC gr')
  words = w
  return w and vim.tbl_contains(w, 'greeter.Greeter')
end), vim.inspect(words))
H.wait(5000, function() local _, _, p = complete('GRPC greeter.Greeter/S') return p ~= true end)
local mstart, mwords
H.check('after the slash, the real methods', H.wait(5000, function()
  mstart, mwords = complete('GRPC greeter.Greeter/S')
  return mwords and vim.tbl_contains(mwords, 'greeter.Greeter/SayHello')
end), vim.inspect(mwords))
H.check('...filtered by what is typed', mwords and not vim.tbl_contains(mwords, 'greeter.Greeter/Chat'), vim.inspect(mwords))

-- no saved connection: GRPC host:port service/Method
local dbuf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(dbuf)
vim.api.nvim_buf_set_name(dbuf, H.tmp .. '/direct.tdb')
vim.api.nvim_buf_set_lines(dbuf, 0, -1, false, {
  '```grpc',
  ('GRPC 127.0.0.1:%s greeter.Greeter/SayHello'):format(port),
  '',
  '{"name": "direct"}',
  '```',
})
vim.bo[dbuf].filetype = 'tdb'
vim.api.nvim_win_set_cursor(0, { 2, 0 })
t.run()
H.check('a request with its own address needs no saved connection', H.wait(8000, function() return state.result and state.result.label == 'SayHello' and body():find('Hello, direct!', 1, true) ~= nil end), vim.inspect(state.result and { state.result.conn, state.result.lines }))
H.check('...and runs on an ad-hoc connection', state.result.conn == '@127.0.0.1:' .. port, state.result.conn)
vim.fn.setreg('"', '')
rb.copy(dbuf)
H.check('...and copies as grpcurl against that address', H.wait(3000, function() return vim.fn.getreg('"'):find('127.0.0.1:' .. port, 1, true) ~= nil end), vim.fn.getreg('"'))

-- a method the server does not have
vim.api.nvim_set_current_buf(buf)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'GRPC greeter.Greeter/Nope', '', '{}' })
H.notes = {}
run_at(buf, '^GRPC greeter')
H.check('an unknown method is an error that names it', H.wait(8000, function() return #H.notes_with('Nope') >= 1 end), vim.inspect(H.notes))

vim.fn.jobstop(job)
H.done()
