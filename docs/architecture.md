# Architecture

Mô tả **kiến trúc hiện tại** của tradar — hình dạng thật của code hôm nay, không phải nhật ký quá trình đi tới đó. Lý do/đánh đổi cho từng quyết định, kèm bug phát hiện lúc làm và test đã chạy, nằm trong `docs/backlog/` (một file mỗi sub-project, mục lục ở `docs/backlog/README.md`) — file này chỉ trỏ sang khi cần.

## Kiến trúc

`tradar` là một server headless cộng một client:

- **`tradar-server`** — JSON-RPC server giữ mọi connection đã mở; nhiều session Neovim dùng chung một tiến trình. Xem "Server headless" bên dưới.
- **Neovim (`nvim/`)** — editor/điều hướng/vim-motion, nói chuyện với server qua unix socket.

TUI (`tradar-app`, `tradar-query-workbench`, `tradar-connector-spi`) **đã gỡ** (2026-12-23) — lịch sử ở `docs/backlog/`, còn trong git.

## Bố cục workspace

```
Cargo.toml                    [workspace], default-members = ["crates/tradar-server"]
crates/
  tradar-query/                — trait QueryDriver + kiểu kết quả/schema, tách statement, completion (CompletionSource), edit, CrudOp,
                                  with_connect_timeout, trait DriverOpener. Không UI, không phụ thuộc crate nào trong workspace
  tradar-core/                 — storage (`connections.toml`, queries, snippets, session)
  tradar-connector-{postgres,mysql,sqlite,mongo,elasticsearch,redis,cassandra,clickhouse}/
                                — implement QueryDriver; `opener()` cho server
  tradar-connector-{kafka,rabbitmq,http,socket}/
                                — không có ngôn ngữ query; chỉ phần dùng chung nhỏ (`tail`/`api`/`request`/`preview`),
                                  logic kết nối nằm ở module riêng trong `tradar-server`
  tradar-server/                — JSON-RPC server headless cho Neovim (xem "Server headless")
```

Hướng phụ thuộc, Cargo enforce (không chỉ quy ước):

- `tradar-query` và `tradar-core` không phụ thuộc gì trong workspace.
- 8 connector dạng query chỉ phụ thuộc `tradar-query`; 4 connector còn lại không phụ thuộc crate nào trong workspace.
- `tradar-server` là crate duy nhất phụ thuộc mọi connector crate (qua feature). Không connector nào phụ thuộc connector khác.

**Quy tắc cách ly**: connector crate chỉ implement `QueryDriver`, không `pub` ra struct cụ thể nào — chỉ `pub fn opener() -> Box<dyn DriverOpener>`. Thêm một database mới = một crate connector mới implement đúng trait này, một dòng dependency + feature trong `tradar-server/Cargo.toml`, một dòng trong `registry()`. Không bao giờ cần sửa `tradar-query`, `tradar-core`, hay connector crate khác.

## Registry + feature flags

`registry()` (`tradar-server/src/lib.rs`) là nơi duy nhất biết toàn bộ tập connector query: gọi `opener()` của mỗi crate đã compile vào, dựng `HashMap<String, Box<dyn DriverOpener>>` key theo `DriverOpener::id()`. `connect` của server: `opener.open(target)` rồi tải schema **một lần**. Mỗi connector nằm sau một Cargo feature cùng tên id (`postgres`, `kafka`, ...), `default` gộp tất cả. Một `connection.driver` không match trong registry là lỗi runtime (`"unknown connector '{id}': not compiled into this build"`), không phải lỗi compile-time.

## Server headless (`tradar-server`) + plugin Neovim

```
nvim (nvim/lua/tradar)  ──JSON-RPC, từng dòng, unix socket──>  tradar-server  ──>  QueryDriver  ──>  database
```

`tradar-server` phụ thuộc `tradar-query` + `tradar-core` (chỉ để đọc `connections.toml`) + các connector crate có `QueryDriver` qua feature. `gRPC`/`Kafka`/`Socket`/`RabbitMQ`/`HTTP` không đi qua `registry`/`QueryDriver` (không có ngôn ngữ query) — mỗi cái sống trong module riêng (`grpc.rs` + thư mục `grpc/`, `kafka.rs`/`socket.rs`/`rabbitmq.rs`/`http.rs`), tự nói thẳng với client library hoặc (RabbitMQ/HTTP) tự gọi `reqwest`; phần thuần dùng chung (kiểu Management API + `parse_target` + request có auth của RabbitMQ, `parse_headers`/`resolve_url` của HTTP, `hex_preview` của Socket, `ephemeral_group_id` của Kafka) lấy từ module không UI của connector crate tương ứng.

Mỗi module implement trait `Extension` (`extension.rs`): tự giữ state của mình, trả lời các method `<driver>.*`, báo `is_connected` cho `connections.list`, liệt kê/đóng connection của mình (`connected`/`close` — idle TTL và `disconnect` chung dùng), tự dọn khi client ngắt kết nối (`client_disconnected`) và tự nhận `cancel` cho call đang chạy. `server.rs` (cùng `server/connections|query|editing.rs`) chỉ route theo tiền tố method tới extension tương ứng — không có field, nhánh dispatch hay feature gate riêng cho từng connector; danh sách extension (và feature gate của chúng) nằm đúng một chỗ, `extension::all()`. Thêm một connector kiểu này = một module mới + một dòng trong `extension::all()`, không sửa `server.rs`.

**Transport.** Mỗi dòng là một JSON-RPC 2.0 request/response (không batch). Request trên cùng kết nối chạy đồng thời (mỗi cái một task), reply có thể tới không theo thứ tự gửi — client ghép theo `id`. Socket mặc định `$XDG_RUNTIME_DIR/tradar/server.sock`, thư mục `0700`, socket `0600`.

**Method cốt lõi** (connector có `QueryDriver`):

| Method | Params | Kết quả |
|---|---|---|
| `version` | — | `{major, minor, exe, stale}` — `exe` là binary đang chạy, `stale` = binary trên đĩa đã được build lại sau khi server khởi động (cần `:TradarRestart`); xem "Phiên bản hoá protocol" dưới |
| `connectors.list` / `connections.list` | — | id connector build vào server / connection đã lưu + `connected`/`supported` (file được đọc lại mỗi lần gọi) |
| `connections.path` | — | `{path}` của `connections.toml` server đang dùng (`null` nếu không có store) — để plugin mở đúng file |
| `connect` / `disconnect` | `connection` | trạng thái |
| `status` | `connection` | `alive`, `in_transaction` |
| `schema` | `connection` | các entry (`name`, `schema`, `object_kind`, `columns[]`) |
| `execute` | `connection`, `query`, `page_size?`, `query_id?` | `kind` = `table`/`documents`/`affected`, trang đầu `rows` |
| `fetch` | `cursor`, `offset?`, `limit?` | trang tiếp theo |
| `cancel` | `query_id` | huỷ (client ngừng chờ + `cancel_query` phía DB nếu có) |
| `edit.source` / `edit.sql` | tuỳ method | bảng nguồn + cột khoá / câu lệnh sửa dòng (chỉ sinh, không chạy); `edit.sql` nhận `insert: {cột: giá trị}` (không `key`/`change`) để sinh `INSERT` — `sql: null` nếu connector không thêm dòng được |
| `complete` / `snippet` / `snippet.options` / `cheatsheet` / `split` / `keywords` | tuỳ method | completion / CRUD snippet / tách statement / từ vựng |
| `shutdown` | — | server dừng sau khi reply (dùng để thay binary không cần `kill`) |

Lỗi: `-32601` method lạ, `-32602` params sai, `-32000` lỗi driver/server (kèm `data.line`/`data.column` nếu driver báo được vị trí), `-32700` JSON hỏng.

**Connector phi-`QueryDriver`**, mỗi cái một nhóm method riêng, không `ClientConnection`/push trừ khi ghi chú:

- **gRPC** (`grpc.*`) — unary qua `grpc.invoke`, server-/client-streaming và bidi qua `grpc.stream.start/send/close/stop` (kênh đẩy `grpc.stream.message` `{subscription, kind: headers|message|trailers|sent|end|error}`, cùng khuôn với Socket tail); `metadata` (ASCII) và `timeout_ms` (deadline) nhận ở `invoke`/`stream.start`, target `https://` bật TLS (root webpki; `?ca=`/`cert=`/`key=`/`domain=` trong query của target cho CA riêng, mTLS, đổi tên kiểm tra), response trả `headers` (và `trailers` cho stream); `grpc.methods` báo `client_streaming`/`server_streaming`; server reflection + fallback `.proto` (`protox`), invoke động qua `prost-reflect::DynamicMessage` (không codegen Rust type nào); `grpc.skeleton` sinh khung request từ descriptor của message đầu vào (mọi trường ở giá trị mặc định, đúng thứ tự khai báo, một nhánh `oneof`, message tự tham chiếu dừng ở tầng hai).
- **Kafka tail** (`kafka.*`) — **dùng push-channel** (xem dưới): `kafka.tail.start` trả `subscription` ngay, message thật tới sau qua notification `kafka.tail.message`.
- **Socket tail** (`socket.*`) — cũng push-channel; một "connection" Socket là chính phiên TCP, `socket.tail.start` dial + tail trong một lời gọi.
- **RabbitMQ** (`rabbitmq.*`) — không cần push (Management HTTP API không có endpoint stream), request/response thuần.
- **HTTP** (`http.*`) — không cần push, không liveness probe (`http.connect` không gọi gì ra ngoài).

**Push-channel (notification server→client).** Kafka tail/Socket cần server tự gửi dữ liệu mới bất cứ lúc nào, không đợi client hỏi. Cơ chế: mỗi connection có sẵn một channel riêng (`ClientConnection`, id + `outbox`); push là một JSON-RPC notification thường (có `method`/`params`, **không có** `id`) gửi qua cùng dòng chảy — không transport mới. Mỗi subscription một task nền riêng, không share/dedup giữa nhiều subscriber. Bounded cap 500, drop-oldest khi client đọc chậm. Dọn theo connection: client đóng socket thì mọi subscription nó chưa tự dừng bị abort theo (`client_disconnected`). Phía plugin, `rpc.lua`'s `on_line` phân biệt reply (có `id`) với notification (không `id`, route theo `method` qua `rpc.on(method, cb)`).

**Log.** Server ghi file log (mặc định `$XDG_STATE_HOME/tradar/server.log`, hoặc `~/.local/state/tradar/server.log`; `TRADAR_LOG_FILE` đổi đường dẫn, `TRADAR_LOG=off|error|warn|info|debug|trace`, mặc định `info`): khởi động/tắt, client vào/ra, mỗi request (`method [connection] ok|failed <ms>`; `status`/`complete`/`fetch`… chỉ ở `debug`). Không ghi câu lệnh hay mật khẩu; lỗi chỉ ghi dòng đầu (database có thể trích một đoạn câu lệnh). Quá 5 MB thì lúc khởi động đổi tên thành `server.log.1`. `:TradarLog` mở và bám theo file này.

**Connection nhàn rỗi.** Connection không có lệnh nào gọi tới trong `TRADAR_IDLE_TTL` (mặc định 30 phút; số giây hoặc `10m`/`2h`; `0`/`off` tắt) thì server đóng để trả RAM (pool, buffer của driver). Tính theo lần cuối có request nêu `connection` đó — `status` (poll nền của plugin) không tính. Không đóng khi đang trong transaction hoặc đang có query chạy. Áp cho cả connection truy vấn (`state.drivers`) lẫn connection của extension (Kafka/RabbitMQ/HTTP/gRPC, qua `Extension::connected`/`close`); Socket không bị đóng vì "connection" của nó chính là tail đang chạy. Lần gọi sau chỉ báo `is not connected`: plugin tự `connect` (hoặc `<driver>.connect`, trong `rpc.request`) rồi gửi lại một lần. gRPC nhớ các `.proto` đã `grpc.load_proto` theo connection và nạp lại khi connect lại. Ghi log `idle-disconnect [tên]`.

**Phiên bản hoá protocol.** `protocol::PROTOCOL_VERSION: (u32, u32)` (bắt đầu `1.0`, hiện `1.19`: `connections.path`, `edit.sql` với `insert`, `version.exe`/`version.stale`, `grpc.skeleton` (1.4), `edit.sql` nhận `change.set` là danh sách `{column, value}` — nhiều ô của một dòng trong một câu (1.5), `grpc.stream.*` + `metadata`/`headers` + cờ streaming ở `grpc.methods` (1.6), `grpc.skeleton` nhận `comments` — dòng `//` gợi ý từ comment `.proto`/enum/oneof (1.7), `edit.sql` nhận `insert_columns` — thứ tự cột của `INSERT` (1.8), `execute` trả `elapsed_ms` — thời gian database chạy câu lệnh (1.9), `execute` nhận `max_rows` — số dòng tối đa đọc từ database, mặc định 1000 (1.10), `version` trả thêm `log_path` — file log của server (1.11), `version` trả thêm `idle_ttl_secs` — số giây không dùng thì server đóng connection, `null` = tắt (1.12), `disconnect` đóng được cả connection của extension (1.13), `snippet.options` liệt kê các câu lệnh `snippet` sinh được cho connection và `snippet` nhận `op` là một id trong đó — Mongo có thêm find theo `_id`, count, aggregate… (1.14), `cheatsheet` trả các query mẫu của driver cộng query của người dùng trong `cheatsheet.toml` cạnh `connections.toml` — `{entries: [{category, title, text, user}], warnings, path}` (1.15), tên connection `@đích` của `http.*`/`grpc.*` là connection tạm tới đích đó, không cần có trong `connections.toml` — `@` cho HTTP chỉ nhận URL đầy đủ, `@host:port` cho gRPC (1.16), kết quả `http.connect`/`grpc.connect` có thêm `insecure` — target có `?insecure=1` (không kiểm tra chứng chỉ TLS) (1.17), tên connection `@driver:target` (ví dụ `@elasticsearch:http://localhost:9201`) mở thẳng `target` bằng connector `driver` mà không cần có trong `connections.toml` — dùng ở mọi method nhận `connection` của connector truy vấn (1.18), `keywords` nhận `driver` (id connector) thay cho `connection` — từ vựng của ngôn ngữ truy vấn mà không cần kết nối (1.19)) — bump major khi một client cũ có thể hiểu sai (method xoá, param bắt buộc đổi, field kết quả đổi kiểu); bump minor khi thêm thuần tuý, an toàn bỏ qua. Method `version` không sau feature gate nào. Chỉ cảnh báo (`vim.notify`/`:checkhealth`), không chặn lời gọi — công cụ một người dùng cục bộ, server/plugin thường cùng commit.

**Plugin (`nvim/`).** Mã Lua chia theo việc: `init.lua` (nối các phần + `setup`/`attach`), `ctx.lua` (bảng `M`, `opts`, `state` dùng chung), `conn` (kết nối, statusline), `results`/`resultskeys` (buffer kết quả), `running` (chạy câu lệnh), `rowedit` (sửa dòng, preview, EXPLAIN), `nav` (schema, hover, `gd`), `complete`, `history`, `connfile`; mỗi module gắn hàm vào cùng bảng `M` và gọi hàm của module khác qua `ctx.<tên>`. Còn lại: Cài qua `lazy.nvim`. Gắn connection theo file (dòng `-- tradar: <tên>`, file `.tradar`, hoặc `:TradarConnect`). `<leader>rr`/`<leader>ra`/`<leader>rx` chạy/chạy hết/huỷ — async hoàn toàn. Kết quả trong buffer thường; trang kế tải bằng `<leader>rm` (mặc định server đọc tối đa `max_rows` = 1000 dòng). Completion qua `blink.cmp`/omnifunc. `<leader>rt`/`<leader>rh`/`<leader>rs`/`<leader>rc` điều hướng bảng/lịch sử/schema/connection. Lưới kết quả sửa trực tiếp bằng lệnh vim; `:w` mở xem trước các câu `UPDATE`/`DELETE`/`INSERT` rồi commit một transaction. Bảo vệ: `UPDATE`/`DELETE` thiếu `WHERE`, `DROP`, `TRUNCATE`, connection `protected` luôn hỏi. Định dạng `.tdb` gộp nhiều dialect/connection trong một file (block fenced-code kiểu Markdown). Mỗi connector phi-`QueryDriver` có module Lua riêng (`kafka.lua`/`socket.lua`/`rabbitmq.lua`) và command riêng; HTTP và gRPC dùng chung một workbench request (`restbench.lua`: mỗi connection một buffer, các block `###`; `reqparse.lua`: cú pháp, biến `{{x}}`; `jsonfmt.lua`) và trả response vào result tabs dưới dạng kind `text` (`results.lua`), còn `http.lua`/`grpc.lua` chỉ giữ connect/picker/`.proto` — xem `nvim/README.md` để biết chi tiết dùng.

## Non-goals

- Dynamic plugin loading (`.so`/`.wasm`, hệ sinh thái plugin bên thứ ba) — connector là Rust crate compile tĩnh vào binary.
- Kubernetes/SSH/Docker connector — chưa có kế hoạch cụ thể.
