-- needs: postgres
-- The results grid against a real Postgres: types, editing, <leader>rA,
-- diff, paging, foreign keys, transactions, cancel, errors.
local H = dofile('nvim/tests/helpers.lua')
H.psql([[
drop schema if exists public cascade; create schema public;
drop schema if exists other cascade; create schema other;
create type mood as enum ('sad', 'ok', 'happy');
create table people(id serial primary key, name text not null, age integer, mood mood default 'ok', vip boolean default false);
insert into people(name, age, mood, vip) values
  ('ann', 31, 'happy', true), ('bob', 25, 'sad', false), ('cid', 40, 'ok', false), ('dee', null, 'ok', true),
  ('eve', 9, 'happy', false), ('Fay', 52, 'sad', true), ('gus', 33, 'ok', false);
create table kinds(id uuid primary key, amount numeric(12,2), at timestamptz, doc jsonb, tags text[], raw bytea, span interval, ip inet, note text);
insert into kinds values ('00000000-0000-0000-0000-000000000001', 1234567.80, '2026-01-02 03:04:05+00', '{"a": [1, 2]}', '{x,"y z"}', '\xdeadbeef', '1 day 02:00', '10.0.0.1/8', null);
create table "Order Items"("Order Id" integer, "Line" integer, person_id integer references people(id), qty integer check (qty > 0), primary key ("Order Id", "Line"));
insert into "Order Items" values (1, 1, 2, 5), (1, 2, 4, 6), (2, 1, 2, 7);
create table shift(a integer, b integer, primary key (a, b)); insert into shift values (1, 2);
create table roster(id integer primary key, sa integer, sb integer, foreign key (sb, sa) references shift(b, a)); insert into roster values (1, 1, 2);
create table nokey(a integer); insert into nokey values (1), (1);
create table dup(id integer primary key, v text); insert into dup values (1, 'public');
create table other.dup(id integer primary key, v text); insert into other.dup values (1, 'other');
create table other.child(id integer primary key, dup_id integer references other.dup(id)); insert into other.child values (5, 1);
create view adults as select id, name from people where age >= 18;
]])
H.add_connection('pg', 'postgres', os.getenv('TRADAR_TEST_POSTGRES'))
local t = H.setup({ page_size = 20 })
local state = require('tradar.ctx').state
H.sql_buffer('pg.sql', { '' })
t.connect('pg')
H.check('connects', H.wait(10000, function() return t.is_connected('pg') end), vim.inspect(H.notes))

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
  vim.api.nvim_buf_set_lines(H.rbuf(), i - 1, i, false, { (l:gsub(vim.pesc(from), (to:gsub('%%', '%%%%')), 1)) })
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

-- ── types ──────────────────────────────────────────────────────────────
H.check('every type runs', run('select * from kinds'), vim.inspect(H.notes))
local cols, rows = require('tradar.ctx').tabular(state.result)
local got = {}
for i, c in ipairs(cols) do got[c] = rows[1][i] end
H.check('numeric keeps its scale', got.amount == '1234567.80', got.amount)
H.check('jsonb, array, enum-like, bytea, interval, inet read as psql prints them',
  got.doc == '{"a": [1, 2]}' and got.tags == '{x,"y z"}' and got.raw == '\\xdeadbeef' and got.span == '1 day 02:00:00' and got.ip == '10.0.0.1/8', vim.inspect(got))
H.check('a null is NULL', got.note == 'NULL')

-- ── editing ────────────────────────────────────────────────────────────
H.check('a grid of odd types is editable', editable(), state.result.edit_reason)
edit_line('1234567.80', '1234567.80', '99.50')
edit_line('99.50', '{x,"y z"}', '{it\'s,"y z"}')
write(true)
H.check('numeric and text[] (with a quote) are written', H.psql('select amount, tags, doc, note from kinds') == [[99.50|{it's,"y z"}|{"a": [1, 2]}|NULL]], H.psql('select amount, tags, doc, note from kinds') .. vim.inspect(H.notes))

H.check('people', run('select * from people order by id') and editable(), H.text())
edit_line('ann', 'happy', 'sad')
edit_line('ann', 'true', 'false')
edit_line('bob', '25', 'NULL')
local i = line_of('cid')
vim.api.nvim_buf_set_lines(H.rbuf(), i - 1, i, false, {})
local text = write(true)
H.check('the preview counts them, in one transaction', text:find('2 update(s), 1 delete(s), 0 insert(s), all in one transaction', 1, true) ~= nil, text)
H.check('enum, boolean, NULL and a delete are committed', H.psql('select id, age, mood, vip from people where id < 4 order by id') == '1|31|sad|f\n2|NULL|sad|f', H.psql('select id, age, mood, vip from people where id < 4 order by id') .. vim.inspect(H.notes))
H.check('the grid shows the table again', not vim.bo[H.rbuf()].modified and line_of('cid') == nil, H.text())

-- a new row, the serial key left empty
in_results()
editable()
local n = line_of('dee')
vim.api.nvim_buf_set_lines(H.rbuf(), n, n, false, { ' │ hal │ 60 │  │ ' })
text = write(true)
H.check('an INSERT leaves out the empty cells: serial and defaults fill in', H.psql("select id, age, mood, vip from people where name = 'hal'") == '8|60|ok|f', text .. H.psql("select * from people") .. vim.inspect(H.notes))

-- a failing statement rolls the batch back
H.check('people again', run('select * from people order by id') and editable())
edit_line('ann', '31', '32')
edit_line('dee', 'ok', 'angry')
write(true)
H.check('a bad enum value rolls everything back', H.psql('select age from people where id = 1') == '31' and preview_text():find('rolled back, nothing was applied', 1, true) ~= nil, preview_text())
H.check('...saying which value', preview_text():find('angry', 1, true) ~= nil, preview_text())
if preview() then vim.api.nvim_win_close(vim.fn.bufwinid(preview()), true) end
H.check('...and no transaction is left open', H.psql("select count(*) from pg_stat_activity where state like 'idle in transaction%'") == '0')

-- composite key, names that need quotes
H.check('a quoted table', run('select * from "Order Items" order by 1, 2') and editable(), tostring(state.result.edit_reason) .. H.text())
local r1 = H.lines()[4]
vim.api.nvim_buf_set_lines(H.rbuf(), 3, 4, false, { (r1:gsub('6', '60')) })
write(true)
H.check('a composite key addresses one row', H.psql('select "Order Id", "Line", qty from "Order Items" order by 1, 2') == '1|1|5\n1|2|60\n2|1|7', H.psql('select * from "Order Items"') .. vim.inspect(H.notes))

-- a schema-qualified table whose name exists in another schema too
H.check('other.dup', run('select * from other.dup') and editable(), tostring(state.result.edit_reason))
edit_line('other', 'other', 'edited')
write(true)
H.check('the edit goes to the table of that schema', H.psql('select (select v from other.dup), (select v from public.dup)') == 'edited|public', H.psql('select (select v from other.dup), (select v from public.dup)') .. vim.inspect(H.notes))
H.check('bare dup', run('select * from dup') and editable(), tostring(state.result.edit_reason))
edit_line('public', 'public', 'mine')
write(true)
H.check('a bare name is the one of the search path', H.psql('select (select v from other.dup), (select v from public.dup)') == 'edited|mine', H.psql('select (select v from other.dup), (select v from public.dup)') .. vim.inspect(H.notes))

H.check('an unquoted name in capitals is the lower-case table', run('select * from People order by id') and editable(), tostring(state.result.edit_reason))
edit_line('gus', '33', '34')
write(true)
H.check('...and can be edited', H.psql("select age from people where name = 'gus'") == '34', vim.inspect(H.notes))
H.psql("update people set age = 33 where name = 'gus'")

-- `id` here is really sb: an edit would address another row
run('select sb as id, sa from roster'); H.sleep(300)
H.check('a renamed column makes the grid read-only', not vim.bo[H.rbuf()].modifiable and (state.result.edit_reason or ''):find('renamed', 1, true) ~= nil, state.result.edit_reason)
run('select * from nokey'); H.sleep(300)
H.check('no primary key: read-only, and says so', not vim.bo[H.rbuf()].modifiable and (state.result.edit_reason or ''):find('no primary key', 1, true) ~= nil, state.result.edit_reason)
run('select * from adults'); H.sleep(300)
H.check('a view is read-only', not vim.bo[H.rbuf()].modifiable, state.result.edit_reason)

-- ── foreign keys ───────────────────────────────────────────────────────
local function follow(sql, col)
  run(sql); H.sleep(200); in_results()
  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.cmd(('normal! %d|'):format(state.result.spans[col][1]))
  local before = state.result
  t.follow_fk()
  return H.wait(4000, function() return state.result ~= before and not state.running end)
end
H.check('gd on a foreign key', follow('select * from "Order Items" order by 1, 2', 3) and H.text():find('bob', 1, true) ~= nil, H.text() .. vim.inspect(H.notes))
H.check('gd into another schema', follow('select * from other.child', 2) and H.text():find('edited', 1, true) ~= nil, H.text() .. vim.inspect(H.notes))

H.check('gd on a composite foreign key pairs the right columns', follow('select * from roster', 2) and state.result.query:find('a = ', 1, true) ~= nil, tostring(state.result.query))
local snip
require('tradar.rpc').request('snippet', { connection = 'pg', name = 'child', schema = 'other', op = 'read' }, function(e, r) snip = e or r.text end)
H.wait(3000, function() return snip ~= nil end)
H.check('a table outside public is opened by its full name', snip:find('"other"."child"', 1, true) ~= nil, snip)

-- ── paging, <leader>rF / rA ────────────────────────────────────────────
H.psql("update people set age = 25 where name = 'bob'")
local base = 'select id, name, age, mood, vip from people order by id'
--- Filters / sorts on screen, then asks the server; returns the footer.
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
  H.wait(4000, function() return state.result.server_view ~= nil and not state.running end)
  return footer()
end
require('tradar.ctx').opts.page_size = 3
run(base); in_results()
H.check('first page', footer():find('3/7', 1, true) ~= nil, footer())
t.more()
H.check('the next page', H.wait(3000, function() return footer():find('6/7', 1, true) ~= nil end), footer())
H.check('rA: a number', server('age >= 33'):find('3/3', 1, true) ~= nil, footer() .. vim.inspect(H.notes))
H.check('rA: text contains, any case', server('name ~ F'):find('1/1', 1, true) ~= nil, footer() .. vim.inspect(H.notes))
H.check('rA: `~` on a number, as on the grid', server('age ~ 3'):find('2/2', 1, true) ~= nil, footer() .. vim.inspect(H.notes))
H.check('rA: `~` on an enum', server('mood ~ ap'):find('server filter', 1, true) ~= nil, footer() .. vim.inspect(H.notes))
H.check('rA: = on an enum', server('mood = sad'):find('3/3', 1, true) ~= nil, footer() .. vim.inspect(H.notes))
H.check('rA: = on a boolean', server('vip = true'):find('2/2', 1, true) ~= nil, footer() .. vim.inspect(H.notes))
H.check('rA: = NULL, as on the grid', server('age = NULL'):find('1/1', 1, true) ~= nil and line_of('dee') ~= nil, footer() .. vim.inspect(H.notes))
H.check('rA: != NULL', server('age != NULL'):find('/6', 1, true) ~= nil, footer() .. vim.inspect(H.notes))
server(nil, 3, true)
H.check('rA: descending keeps NULL last, as on the grid', (H.lines()[3] or ''):find('hal', 1, true) ~= nil, H.text() .. vim.inspect(H.notes))

-- ── diff ───────────────────────────────────────────────────────────────
run('select id, name, age from people order by id')
H.psql("update people set age = 26 where name = 'bob'; delete from people where name = 'eve'")
run('select id, name, age from people order by id limit 100')
-- both runs must hold every row for a fair comparison
t.diff_result()
local db = vim.fn.bufnr('tradar://diff')
local dt = db ~= -1 and table.concat(vim.api.nvim_buf_get_lines(db, 0, -1, false), '\n') or ''
H.check('diff between two runs', dt:find('~ id=2', 1, true) ~= nil and dt:find('age: 25 → 26', 1, true) ~= nil, dt)
vim.cmd('silent! bwipeout! tradar://diff')

-- ── transactions ───────────────────────────────────────────────────────
H.run('begin'); H.wait(3000, function() return not state.running end); H.sleep(200)
H.run("update people set age = 99 where id = 1"); H.sleep(500)
H.check('an open transaction is not visible outside', H.psql('select age from people where id = 1') == '31')
H.run('rollback'); H.sleep(500)
H.check('rolled back', H.psql('select age from people where id = 1') == '31')

-- ── errors, cancel ─────────────────────────────────────────────────────
H.notes = {}
H.run('select nope from people')
H.check('an error names the column', H.wait(4000, function() return #H.notes_with('nope') > 0 or H.text():find('"nope"', 1, true) ~= nil end), vim.inspect(H.notes))
H.run('select pg_sleep(30)')
H.sleep(500)
H.check('it is running in the database', H.psql("select count(*) from pg_stat_activity where query like 'select pg_sleep%' and state = 'active'") == '1')
t.cancel()
H.check('cancel stops it in the database', H.wait(3000, function() return H.psql("select count(*) from pg_stat_activity where query like 'select pg_sleep%' and state = 'active'") == '0' end))
H.check('and the next query runs', run('select 42 as answer') and H.text():find('42', 1, true) ~= nil, vim.inspect(H.notes))
H.done()
