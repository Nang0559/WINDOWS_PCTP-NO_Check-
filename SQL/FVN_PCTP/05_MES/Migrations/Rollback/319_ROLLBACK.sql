/*
 Migration 319 is intentionally forward-only.
 The new distribution handover timestamp is an auditable business event and the
 package-creation trigger is a safety boundary. Removing either would reopen
 pre-handover carton/HU creation. Use a forward repair migration instead.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61859,N'Chỉ chạy trong FVN_PCTP.',1;
THROW 61860,N'Không hỗ trợ rollback tự động migration 319 vì sẽ mở lại đường tạo thùng/tem trước bàn giao. Không có dữ liệu nào bị xóa.',1;
