-- needs: mysql
-- The results grid against a real MySQL: types, editing, <leader>rA, paging,
-- foreign keys, transactions, cancel, errors.
local H = dofile('nvim/tests/helpers.lua')
H.mysql([[
drop database if exists tradar_test; drop database if exists tradar_other;
create database tradar_test; create database tradar_other;
use tradar_test;
create table people(id int primary key auto_increment, name varchar(50) not null, age int, mood enum('sad','ok','happy') default 'ok', vip boolean default false);
insert into people(name, age, mood, vip) values
  ('ann', 31, 'happy', true), ('bob', 25, 'sad', false), ('cid', 40, 'ok', false), ('dee', null, 'ok', true),
  ('eve', 9, 'happy', false), ('Fay', 52, 'sad', true), ('gus', 33, 'ok', false);
create table kinds(id int primary key, amount decimal(12,2), at datetime, doc json, raw blob, flags bit(4), tags set('x','y'), txt varchar(60), note text);
insert into kinds values (1, 1234567.80, '2026-01-02 03:04:05', '{"a": [1, 2]}', x'deadbeef', b'101', 'x,y', 'a', null);
create table uuids(id binary(4) primary key, v varchar(20)); insert into uuids values (x'ff00aa01', 'one'), (x'ff00aa02', 'two');
create table wallets(addr varchar(40) primary key, v varchar(20)); insert into wallets values ('0xdeadbeef', 'eth');
create table switches(k boolean, n int, v varchar(20), primary key (k, n)); insert into switches values (true, 1, 'on'), (false, 1, 'off');
create table `Order Items`(`Order Id` int, `Line` int, person_id int, qty int, primary key (`Order Id`, `Line`), foreign key (person_id) references people(id));
insert into `Order Items` values (1, 1, 2, 5), (1, 2, 4, 6), (2, 1, 2, 7);
create table nokey(a int); insert into nokey values (1), (1);
create table dup(id int primary key, v varchar(20)); insert into dup values (1, 'mine');
create table tradar_other.dup(id int primary key, v varchar(20)); insert into tradar_other.dup values (1, 'other');
create table tradar_other.lone(id int primary key, v varchar(20)); insert into tradar_other.lone values (1, 'far');
create table child(id int primary key, dup_id int, lone_id int, foreign key (dup_id) references tradar_other.dup(id), foreign key (lone_id) references tradar_other.lone(id));
insert into child values (5, 1, 1);
]])
local function my(sql) return H.mysql('use tradar_test; ' .. sql) end
H.add_connection('my', 'mysql', os.getenv('TRADAR_TEST_MYSQL') .. 'tradar_test')
local t = H.setup({ page_size = 20 })
local state = require('tradar.ctx').state
H.sql_buffer('my.sql', { '' })
t.connect('my')
H.check('connects', H.wait(10000, function() return t.is_connected('my') end), vim.inspect(H.notes))

local function footer() return H.lines()[#H.lines()] or '' end
local function in_results() vim.api.nvim_set_current_win(vim.fn.bufwinid(H.rbuf())) end
--- Runs `sql` and waits for *its* result.
local function run(sql)
  local before = state.result
  H.notes = {}
  H.run(sql)
  return H.wait(8000, function() return state.result ~= before and not state.running and state.result and state.result.query == sql end)
end
local function editable() return H.wait(3000, function() return vim.bo[H.rbuf()].modifiable end) end
--- The grid line holding `needle`.
local function line_of(needle)
  for i, l in ipairs(H.lines()) do if i > 2 and l:find(needle, 1, true) then return i, l end end
end
local function edit_line(needle, from, to)
  local i, l = line_of(needle)
  if not i then return end
  pcall(vim.api.nvim_buf_set_lines, H.rbuf(), i - 1, i, false, { (l:gsub(vim.pesc(from), (to:gsub('%%', '%%%%')), 1)) })
end
local function preview()
  local b = vim.fn.bufnr('tradar://commit')
  return b ~= -1 and vim.fn.bufwinid(b) ~= -1 and b or nil
end
local function preview_text() local b = preview() return b and table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), '\n') or '' end
--- `:w` in the grid, up to the preview; then runs it when `go`.
local function write(go)
  in_results()
  H.notes = {}
  t.write()
  local ok = H.wait(4000, function() return preview() ~= nil end)
  local text = preview_text()
  if ok and go then
    vim.api.nvim_set_current_win(vim.fn.bufwinid(preview()))
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'x', false)
    H.wait(6000, function() return #H.notes_with('committed') > 0 or preview_text():find('rolled back', 1, true) ~= nil end)
    H.wait(4000, function() return not state.running end)
    H.sleep(150)
  end
  return text
end

--- Checks what the database holds; the detail shows it, and the messages.
local function holds(name, sql, want)
  local got = my(sql)
  H.check(name, got == want, got .. vim.inspect(H.notes) .. preview_text())
  if preview() then vim.api.nvim_win_close(vim.fn.bufwinid(preview()), true) end
end

-- ── types ──────────────────────────────────────────────────────────────
H.check('every type runs', run('select * from kinds'), vim.inspect(H.notes))
local cols, rows = require('tradar.ctx').tabular(state.result)
local got = {}
for i, c in ipairs(cols) do got[c] = rows[1][i] end
H.check('decimal, datetime, json, blob, set read as the client prints them',
  got.amount == '1234567.80' and got.at == '2026-01-02 03:04:05' and got.doc == '{"a": [1, 2]}' and got.raw == '0xdeadbeef' and got.tags == 'x,y', vim.inspect(got))
H.check('a BIT is a number', got.flags == '5', vim.inspect(got.flags))
H.check('a null is NULL', got.note == 'NULL')

-- ── editing ────────────────────────────────────────────────────────────
H.check('a grid of odd types is editable', editable(), state.result.edit_reason)
edit_line('1234567.80', '1234567.80', '99.50')
edit_line('99.50', ' a ', [[ c:\new 'x' ]])
write(true)
holds('decimal and text with a backslash and quotes are written', 'select amount, txt, hex(raw) from kinds', [[99.50|c:\new 'x'|DEADBEEF]])
run('select id, raw, flags from kinds'); editable()
edit_line('0xdeadbeef', '0xdeadbeef', '0x00ff')
edit_line('0x00ff', '5', '9')
write(true)
holds('a blob is written as bytes, a BIT as a number', 'select hex(raw), flags + 0 from kinds', '00FF|9')

H.check('people', run('select * from people order by id') and editable(), H.text())
edit_line('ann', 'happy', 'sad')
edit_line('ann', 'true', 'false')
edit_line('bob', '25', 'NULL')
edit_line('eve', 'false', 'true')
local i = line_of('cid')
pcall(vim.api.nvim_buf_set_lines, H.rbuf(), i - 1, i, false, {})
write(true)
holds('enum, booleans, NULL and a delete are committed', 'select id, age, mood, vip from people where id < 6 order by id', '1|31|sad|0\n2|NULL|sad|0\n4|NULL|ok|1\n5|9|happy|1')

editable(); in_results()
local n = line_of('dee')
pcall(vim.api.nvim_buf_set_lines, H.rbuf(), n, n, false, { ' │ hal │ 60 │  │ ' })
write(true)
holds('an INSERT leaves out the empty cells', "select id, age, mood, vip from people where name = 'hal'", '8|60|ok|0')

H.check('people again', run('select * from people order by id') and editable())
edit_line('ann', '31', '32')
edit_line('dee', 'ok', 'angry')
write(true)
H.check('a bad enum value is refused and shown', preview_text():find('rolled back, nothing was applied', 1, true) ~= nil, preview_text())
holds('...and rolls everything back', 'select age from people where id = 1', '31')

H.check('binary keys', run('select * from uuids order by id') and editable(), H.text())
edit_line('two', 'two', 'deux')
write(true)
holds('a binary key addresses its row', 'select v from uuids order by id', 'one\ndeux')
run('select * from wallets'); editable()
edit_line('eth', 'eth', 'ether')
write(true)
holds('a text key that looks like hex stays text', 'select v from wallets', 'ether')
run('select * from switches'); editable()
edit_line('on', 'on', 'ON!')
write(true)
holds('a boolean in the key', 'select v from switches order by k', 'off\nON!')

H.check('a quoted table', run('select * from `Order Items` order by 1, 2') and editable(), tostring(state.result.edit_reason))
pcall(vim.api.nvim_buf_set_lines, H.rbuf(), 3, 4, false, { (H.lines()[4]:gsub('6', '60')) })
write(true)
holds('a composite key addresses one row', 'select `Order Id`, `Line`, qty from `Order Items` order by 1, 2', '1|1|5\n1|2|60\n2|1|7')

H.check('tradar_other.dup', run('select * from tradar_other.dup') and editable(), tostring(state.result.edit_reason))
edit_line('other', 'other', 'edited')
write(true)
holds('the edit goes to that database', 'select (select v from tradar_other.dup), (select v from dup)', 'edited|mine')
H.check('bare dup', run('select * from dup') and editable(), tostring(state.result.edit_reason))
edit_line('mine', 'mine', 'here')
write(true)
holds('a bare name is the one of the connected database', 'select (select v from tradar_other.dup), (select v from dup)', 'edited|here')

run('select id as age, age as id from people'); H.sleep(300)
H.check('renamed columns: read-only', not vim.bo[H.rbuf()].modifiable, state.result.edit_reason)
run('select * from nokey'); H.sleep(300)
H.check('no primary key: read-only, and says so', not vim.bo[H.rbuf()].modifiable and (state.result.edit_reason or ''):find('no primary key', 1, true) ~= nil, state.result.edit_reason)

-- ── generated statements ───────────────────────────────────────────────
local function snippet(params)
  local snip
  require('tradar.rpc').request('snippet', vim.tbl_extend('force', { connection = 'my', op = 'read' }, params), function(e, r) snip = e or r.text end)
  H.wait(3000, function() return snip ~= nil end)
  return snip
end
local text = snippet({ name = 'Order Items' })
H.check('a generated SELECT runs', run((text:gsub(';%s*$', ''))) and H.text():find('60', 1, true) ~= nil, text .. vim.inspect(H.notes))
text = snippet({ name = 'lone', schema = 'tradar_other' })
H.check('...in another database too', run((text:gsub(';%s*$', ''))) and H.text():find('far', 1, true) ~= nil, text .. vim.inspect(H.notes))

-- ── foreign keys ───────────────────────────────────────────────────────
local function follow(sql, col)
  run(sql); H.sleep(200); in_results()
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd(('normal! %d|'):format(state.result.spans[col][1]))
  local before = state.result
  t.follow_fk()
  return H.wait(4000, function() return state.result ~= before and not state.running end)
end
H.check('gd on a foreign key', follow('select * from `Order Items` order by 1, 2', 3) and H.text():find('bob', 1, true) ~= nil, H.text() .. vim.inspect(H.notes))
H.check('gd into another database, same table name', follow('select * from child', 2) and H.text():find('edited', 1, true) ~= nil, H.text() .. vim.inspect(H.notes))
H.check('gd into another database', follow('select * from child', 3) and H.text():find('far', 1, true) ~= nil, H.text() .. vim.inspect(H.notes))

-- ── paging, <leader>rF / rA ────────────────────────────────────────────
my("update people set age = 25 where name = 'bob'; update people set vip = 0 where name = 'eve'")
require('tradar.ctx').opts.page_size = 3
local base = 'select id, name, age, mood, vip from people order by id'
local function server(filter, sort_col, desc)
  run(base); in_results()
  if filter then t.set_filter(filter) end
  if sort_col then
    vim.api.nvim_win_set_cursor(0, { math.min(3, #H.lines()), 0 })
    vim.cmd(('normal! %d|'):format(state.result.spans[sort_col][1]))
    t.toggle_sort()
    if desc then t.toggle_sort() end
  end
  H.notes = {}
  t.apply_server_view()
  H.wait(4000, function() return state.result and state.result.server_view ~= nil and not state.running end)
  return footer()
end
run(base); in_results()
H.check('first page', footer():find('3/7', 1, true) ~= nil, footer())
t.more()
H.check('the next page', H.wait(3000, function() return footer():find('6/7', 1, true) ~= nil end), footer())
local function asks(name, filter, want)
  H.check(name, server(filter):find(want, 1, true) ~= nil, footer() .. H.text() .. vim.inspect(H.notes))
end
asks('rA: a number', 'age >= 33', '3/3')
asks('rA: text contains, any case', 'name ~ F', '1/1')
asks('rA: `~` on a number', 'age ~ 3', '2/2')
asks('rA: = on an enum', 'mood = sad', '3/3')
asks('rA: = true on a boolean', 'vip = true', '2/2')
H.check('...the right rows', line_of('dee') ~= nil and line_of('Fay') ~= nil, H.text())
asks('rA: != true', 'vip != true', '/5')
asks('rA: = false', 'vip = false', '/5')
asks('rA: = NULL', 'age = NULL', '1/1')
asks('rA: != keeps nulls, as on the grid', 'age != 9', '/6')
server(nil, 3, true)
H.check('rA: descending', (H.lines()[3] or ''):find('hal', 1, true) ~= nil, H.text())
server(nil, 3, false)
H.check('rA: ascending keeps NULL last, as on the grid', (H.lines()[3] or ''):find('eve', 1, true) ~= nil, H.text())

-- ── transactions ───────────────────────────────────────────────────────
H.run('begin'); H.wait(3000, function() return not state.running end); H.sleep(200)
H.run('update people set age = 99 where id = 1'); H.sleep(400)
H.check('an open transaction is not visible outside', my('select age from people where id = 1') == '31')
H.run('rollback'); H.sleep(400)
H.check('rolled back', my('select age from people where id = 1') == '31')

-- ── errors, cancel ─────────────────────────────────────────────────────
H.notes = {}
H.run('select nope from people')
H.check('an error names the column', H.wait(4000, function() return #H.notes_with('nope') > 0 or H.text():find("'nope'", 1, true) ~= nil end), vim.inspect(H.notes))
local function sleeping() return my("select count(*) from information_schema.processlist where info like 'select sleep(30)%'") end
H.run('select sleep(30)')
H.sleep(500)
H.check('it is running in the database', sleeping() == '1', sleeping())
t.cancel()
H.check('cancel stops it in the database', H.wait(3000, function() return sleeping() == '0' end), sleeping())
H.check('and the next query runs at once', run('select 42 as answer') and H.text():find('42', 1, true) ~= nil, vim.inspect(H.notes))
-- inside a transaction: the statement stops, the transaction stays usable
H.run('begin'); H.sleep(300)
H.run('update people set age = 77 where id = 1'); H.sleep(300)
H.run('select sleep(30)'); H.sleep(500)
t.cancel()
H.check('cancel inside a transaction', H.wait(3000, function() return sleeping() == '0' end), sleeping())
H.check('...which still sees its own change', run('select age from people where id = 1') and H.text():find('77', 1, true) ~= nil, H.text() .. vim.inspect(H.notes))
H.run('rollback'); H.sleep(400)
H.check('...and rolls back', my('select age from people where id = 1') == '31', my('select age from people where id = 1'))
H.done()
