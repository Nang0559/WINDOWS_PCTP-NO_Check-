/* Rollback 355: gỡ hàm dữ liệu chữ in tem ghép. Không mất dữ liệu. Sau rollback phải dùng bản app trước (truy vấn nhãn không còn gọi hàm này). */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65610,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='355') THROW 65611,N'355 chưa được áp dụng.',1;
GO
IF OBJECT_ID(N'MES.ufn_FVN_HandlingUnitLabelMerge',N'IF') IS NOT NULL DROP FUNCTION MES.ufn_FVN_HandlingUnitLabelMerge;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='355';
PRINT N'355 đã gỡ.';
GO
