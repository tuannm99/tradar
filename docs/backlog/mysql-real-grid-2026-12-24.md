# Lưới kết quả trên MySQL thật (2026-12-24)

Tiếp `postgres-real-grid-2026-12-24.md`, cùng cách: `nvim/tests/mysql_spec.lua` (`make test-nvim-mysql`; `nvim/tests/mysql.sh` dựng MySQL 8.0 tạm) chạy plugin → `tradar-server` → MySQL, đối chiếu bằng client `mysql`.

## Lỗi đã sửa

- **Sửa/thêm/xoá dòng trong lưới chưa từng chạy được**, câu mẫu CRUD cũng vậy: tên viết trong `"…"`, mà MySQL coi đó là chuỗi. Giờ dùng backtick (`build_sql_edit_with`, `build_sql_insert_with`, `build_crud_snippet_with` nhận cách quote và cách viết giá trị).
- **Giá trị viết theo kiểu cột** (`literal`, kiểu lấy từ `list_schema`): `true`/`false` cho `TINYINT(1)`, `0x…` cho cột nhị phân (cả khi là khoá), số cho `BIT`, gấp đôi `\` trong chuỗi. Cột `varchar` chứa `0x…` vẫn là chuỗi.
- `BIT` hiện là số thay vì ký tự điều khiển.
- **`rA` với `= true`** trả về các dòng `false` (`1 = 'true'` sai, `0 = 'true'` đúng trong MySQL).
- `rA` sort tăng dần để NULL cuối như trên lưới (MySQL và SQLite).
- **Huỷ query** gửi `KILL QUERY`; trước đó câu lệnh vẫn chạy tiếp trong database. Huỷ trong transaction thì transaction vẫn dùng được.
- FK và câu mẫu tới database khác có kèm tên database; tên trần trùng với bảng ở database khác được hiểu là của database đang kết nối.

## Còn lại

- `gd` theo khoá ngoại kiểu nhị phân (giá trị `0x…` vẫn viết như chuỗi).
- Chưa chạy trên MariaDB; server bật `NO_BACKSLASH_ESCAPES` sẽ lưu `\` gấp đôi.
