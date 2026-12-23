# Kiểm chứng workbench gRPC trên server thật (2026-12-23)

Trước đó plugin chỉ được test với `rpc.request` giả lập (`restbench_spec`), còn phía server có test tonic thật (`tests/rpc_grpc.rs`). Khoảng trống: cả chuỗi plugin → `tradar-server` → server gRPC thật.

- `crates/tradar-server/examples/greeter_fixture.rs`: server gRPC thật (reflection bật) phục vụ `greeter.Greeter` của `tests/fixtures/greeter.proto`, in `PORT <n>`. Phần service dùng chung với `tests/rpc_grpc.rs` qua `tests/fixtures/greeter_svc.rs`. `make test-nvim` build ví dụ này.
- `nvim/tests/grpc_real_spec.lua` chạy workbench thật: chọn method (skeleton thật), unary + metadata + header phản hồi, lịch sử/tab, lỗi status, deadline, huỷ, server stream, client stream (`<leader>rc`), bidi, completion service/method từ reflection, `GRPC host:port service/Method` không cần connection, copy grpcurl, method không tồn tại.
- Lỗi tìm được: deadline hết hạn hiện `Timeout expired (grpc_code=1)` — tonic báo timeout phía client là `CANCELLED`. `GrpcError::from(Status)` đổi thành `DEADLINE_EXCEEDED` (4) với thông điệp nói rõ là deadline (test đơn vị `a_client_side_timeout_is_deadline_exceeded_not_cancelled`).
- Không thấy lỗi nào khác ở unary/stream/completion/direct target.
