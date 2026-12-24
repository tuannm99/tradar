# Gỡ hẳn TUI (2026-12-23)

TUI đã deprecated từ 2026-10-31 (không phát triển thêm) nhưng vẫn phải build/test qua, chiếm ~26k dòng Rust và thời gian CI. Chủ dự án quyết định gỡ.

- Xoá crate `tradar-app`, `tradar-query-workbench`, `tradar-connector-spi`.
- Connector: xoá `tui.rs` (query) / `session.rs` + `screen.rs` (kafka, rabbitmq, http, socket), feature `tui` và các dependency ratatui/crossterm/core/spi/workbench. `kafka`/`rabbitmq`/`http`/`socket` chỉ còn phần dùng chung nhỏ mà server dùng; `tradar-connector-kafka` không còn dependency nào (không cần `cmake` để build).
- `tradar-core` chỉ còn `storage` (bỏ `ui`, `action`, `keymap`, `theme`, `config`, `vim_list`, `capability` — không ai dùng).
- `default-members = ["crates/tradar-server"]`; `make build-slim` build `tradar-server`; `make test-unit` không còn loại trừ gì ngoài các connector cần Docker.
- Test gắn với TUI bị bỏ: `QueryEngine`/`Session`/`Screen`, `DESCRIPTOR`, docker test của `KafkaSession`/`RabbitSession`/`HttpSession` (server đã có `tests/rpc_*.rs`; test SQLite giao dịch viết lại ở mức driver). CI docker matrix còn 8 job (bỏ `test-rabbitmq`, `test-kafka`, `test-http`).
- Docs: `docs/wiki/TUI.md` xoá, `CLAUDE.md`/`README.md`/`docs/architecture.md` viết lại phần workspace.

## Tách file Lua lớn (cùng đợt)

- `nvim/lua/tradar/results.lua` (1111 → 946 dòng): so sánh hai result sang `resultsdiff.lua`, yank/export cả result sang `resultsexport.lua`.
- `nvim/lua/tradar/restbench.lua` (882 → 752 dòng): completion của workbench sang `restcomplete.lua` (cài vào `M` của workbench bằng `require('tradar.restcomplete')(M, context)`).
- Không đổi hành vi; spec hiện có bao phủ.

## Dọn tiếp (2026-12-24)

Phần TUI để lại mà không còn ai gọi: `tradar-core` chỉ giữ `connections.toml` (bỏ `queries`/`snippets`/`session`/`http_requests`); `QueryDriver` bỏ `browse_entry`, `browse_command`, `export_curl`, `supports_migrations`; dependency thừa ở crate `http`/`socket`/`rabbitmq`; comment nhắc TUI. `:checkhealth` không còn khuyên thêm connection bằng TUI.
