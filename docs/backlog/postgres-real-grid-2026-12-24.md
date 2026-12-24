# Lưới kết quả trên Postgres thật (2026-12-24)

Spec plugin trước đó chỉ chạy trên SQLite; test Docker chỉ kiểm từng driver. `nvim/tests/postgres_spec.lua` chạy plugin → `tradar-server` → Postgres thật (`make test-nvim-postgres`; `nvim/tests/postgres.sh` dựng cluster tạm), seed và đối chiếu bằng `psql`: kiểu dữ liệu, sửa/thêm/xoá dòng, rollback, khoá ghép, nhiều schema, FK, phân trang, `rA`, diff, transaction, huỷ, lỗi.

## Lỗi đã sửa

- **Bảng viết trong ngoặc kép (hoặc backtick) luôn chỉ đọc**, kể cả câu do `:TradarCrud read` sinh ra. `single_table_source` giờ đọc được tên có quote.
- **`FROM People`** (không quote): câu sửa sinh ra `"People"`, không tồn tại. Postgres/Cassandra gộp về chữ thường (`single_table_source_folded`).
- **Cột đổi tên** (`person_id AS id`): lưới tìm khoá theo tên cột nên có thể UPDATE/DELETE nhầm dòng. Select list có alias → chỉ đọc.
- **Bảng trùng tên ở hai schema**: khoá chính lấy theo phần cuối của tên, có thể là của bảng kia. Giờ khớp theo schema; tên trần mà các bảng trùng tên có khoá khác nhau → chỉ đọc, bảo viết `schema.bảng`.
- **FK của Postgres** đọc từ `pg_constraint` thay vì `information_schema` (ghép sai cột của khoá ghép, lẫn constraint trùng tên, ẩn với người không phải owner); bảng đích ngoài `search_path` có kèm schema, nên `gd` không mở nhầm bảng.
- Snippet CRUD / mở bảng ngoài `public` dùng tên đầy đủ.
- **`<leader>rA`**: `~` trên cột số/enum/ngày lỗi kiểu trên Postgres → so trên text; `= NULL`/`!= NULL` → `IS [NOT] NULL`; `!=` giữ dòng NULL như trên lưới; sort giảm dần trên Postgres để NULL cuối.

## Còn lại

- Completion chèn tên trần cho bảng ngoài `search_path`.
- `rA` `=` phân biệt hoa thường (lưới thì không); `~` trên cột số của ClickHouse chưa kiểm chứng.

Ngoài lề: `blink_spec` chập chờn (~1/8) do không chờ `disconnect` xong; đã sửa trong spec.
