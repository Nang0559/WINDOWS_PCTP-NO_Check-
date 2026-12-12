# PCTP.IfsOutboxWorker

Gửi sự kiện MOVE (PART → FG) từ `MES.FVN_CustomerOrderPartIfsMoveOutbox` sang IFS.

1. Áp dụng migration 264, 265, 266, 267 trong `FVN_PCTP`.
2. Sao chép `App.config.example` thành `App.config`, điền `FVN_PCTP` và `IFS_MOVE_URL` (+ token).
3. `dotnet sln "WINDOWS_PCTP(NO_Check).sln" add PCTP.IfsOutboxWorker/PCTP.IfsOutboxWorker.csproj`
4. Chạy `PCTP.IfsOutboxWorker.exe` (liên tục) hoặc `--once` (Task Scheduler).

Hợp đồng gửi: POST JSON (xem `IfsHttpMoveClient.BuildPayload`), header `Idempotency-Key = EventKey`.
Phía IFS/API gateway phải idempotent theo key này và trả mã giao dịch (trường `IFS_MOVE_ID_FIELD`).
2xx không có mã giao dịch ⇒ event bị đánh DEAD (không tự ack, không tự gửi lại). Gửi lại DEAD qua màn
"Yêu cầu xuất PART theo đơn khách (CORQ)" → tab Outbox IFS (quyền `MES.CORQ_IFS_OUTBOX`), sau khi kiểm tra IFS.
