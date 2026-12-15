/*
 Migration 320 is a forward-only safety guard.
 It blocks PO-level HU identity creation and legacy PO pallet build before receipt.
 Automatic rollback is intentionally not provided: restoring the old procedures
 would re-enable pre-receipt physical labels. Apply a reviewed forward correction instead.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 62290,N'Chỉ chạy trong FVN_PCTP.',1;
THROW 62291,N'Không hỗ trợ rollback tự động migration 320; guard bảo vệ quy tắc chỉ phát hành tem sau nhận hàng.',1;
