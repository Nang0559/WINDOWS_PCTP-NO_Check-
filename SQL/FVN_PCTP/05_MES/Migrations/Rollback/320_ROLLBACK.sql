/*
 Migration 320 is forward-only.
 It repairs receipt-time label creation for FULL/FINAL receipts and tightens the
 receipt-line trigger. Rolling back would restore the state where a full receipt
 can be committed without an original HU label request.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 62090,N'Chỉ chạy trong FVN_PCTP.',1;
THROW 62091,N'Không hỗ trợ rollback tự động migration 320. Dùng migration tiến để sửa quy tắc tem nhận hàng.',1;
