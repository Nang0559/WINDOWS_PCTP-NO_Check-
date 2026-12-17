/* Rollback 357: gỡ kế hoạch cấp phát theo LOT. DỪNG nếu đã có kế hoạch thật (tránh mất dữ liệu): đổi PlanStatus rồi tự xóa tay nếu chắc chắn. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65740,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='357') THROW 65741,N'357 chưa được áp dụng.',1;
IF OBJECT_ID(N'MES.FVN_LotPlan',N'U') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_LotPlan) THROW 65742,N'Đã có dữ liệu kế hoạch; không tự xóa.',1;
GO
DROP VIEW IF EXISTS MES.vw_FVN_LotTemLedger;
DROP VIEW IF EXISTS MES.vw_FVN_LotPlanFreeHu;
DROP PROCEDURE IF EXISTS MES.usp_FVN_LotPlan_Cancel;
DROP PROCEDURE IF EXISTS MES.usp_FVN_LotPlan_Link;
DROP PROCEDURE IF EXISTS MES.usp_FVN_LotPlan_Complete;
DROP PROCEDURE IF EXISTS MES.usp_FVN_LotPlan_RecordScan;
DROP PROCEDURE IF EXISTS MES.usp_FVN_LotPlan_CheckScan;
DROP PROCEDURE IF EXISTS MES.usp_FVN_LotPlan_Create;
DROP TABLE IF EXISTS MES.FVN_LotPlanScan;
DROP TABLE IF EXISTS MES.FVN_LotPlanLine;
DROP TABLE IF EXISTS MES.FVN_LotPlan;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='357';
PRINT N'357 đã gỡ.';
GO
