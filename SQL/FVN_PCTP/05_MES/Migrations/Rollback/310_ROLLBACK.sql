/*
 Rollback 310 only.
 Refuses rollback after any COMPONENT_ISSUE parent ledger rows exist.
 Keeps migration 309 ledger tables and MULTILOT_HU_MODE unchanged.
 Retains the repaired full-contract, per-LOT WIP view installed by migration 310; do not restore 309's truncated view.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO

IF DB_NAME()<>N'FVN_PCTP' THROW 61050,N'Rollback 310 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310')
    THROW 61051,N'Migration 310 chưa được ghi nhận.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotPosting WHERE OperationCode='COMPONENT_ISSUE')
    THROW 61052,N'Đã có yêu cầu cấp linh kiện lưu trong ledger 310; không rollback để tránh mất khả năng retry/audit.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotProcedureBackup',N'U') IS NULL
    THROW 61053,N'Thiếu backup định nghĩa thủ tục; không thể rollback an toàn.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotProcedureBackup
              WHERE ProcedureName=N'MES.usp_FVN_ComponentIssue_PostHandlingUnit')
    THROW 61054,N'Thiếu backup ComponentIssue; không thể rollback an toàn.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Definition nvarchar(max),@p int;
    SELECT @Definition=OriginalDefinition
    FROM MES.FVN_HandlingUnitMultiLotProcedureBackup WITH(UPDLOCK,HOLDLOCK)
    WHERE ProcedureName=N'MES.usp_FVN_ComponentIssue_PostHandlingUnit';
    IF @Definition IS NULL THROW 61055,N'Không đọc được backup định nghĩa ComponentIssue.',1;

    SET @p=CHARINDEX(N'CREATE PROCEDURE',@Definition);
    IF @p=0 THROW 61056,N'Backup không có CREATE PROCEDURE hợp lệ.',1;
    SET @Definition=STUFF(@Definition,@p,LEN(N'CREATE PROCEDURE'),N'ALTER PROCEDURE');
    EXEC sys.sp_executesql @Definition;

    IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot;
    DELETE MES.FVN_HandlingUnitMultiLotProcedureBackup
    WHERE ProcedureName=N'MES.usp_FVN_ComponentIssue_PostHandlingUnit';
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotProcedureBackup)
        DROP TABLE MES.FVN_HandlingUnitMultiLotProcedureBackup;

    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='310';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310';
SELECT OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') AS SingleLotWorkerAfterRollback;
SELECT FlagValue AS MultiLotMode FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE';
SELECT COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'EffectivePackedQty') AS EffectivePackedQtyColumnLength,
       COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'SplitOutQty') AS SplitOutQtyColumnLength;
GO
