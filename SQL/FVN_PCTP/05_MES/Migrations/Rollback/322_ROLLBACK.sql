/*
 Migration 322 is forward-only. The procedure is read-only and can be left in place.
 No automatic rollback is provided to avoid dropping a procedure that may be in use.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 62190,N'Chỉ chạy trong FVN_PCTP.',1;
THROW 62191,N'Không hỗ trợ rollback tự động migration 322; procedure timeline chỉ đọc và không thay đổi dữ liệu.',1;
