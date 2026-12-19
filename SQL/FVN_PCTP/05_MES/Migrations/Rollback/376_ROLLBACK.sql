/* Rollback 376: gỡ cổng cutover QR v3. Chặn khi cưỡng chế đang BẬT (tắt bằng usp_FVN_QrCutover_SetEnforcement @Enforce=0 trước). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66330,N'Rollback 376 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='376')
    THROW 66331,N'Migration 376 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_QrCutoverState',N'U') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_QrCutoverState WHERE EnforceV3Only=1)
    THROW 66332,N'ROLLBACK BLOCKED: cưỡng chế QR v3 đang BẬT. Tắt trước bằng MES.usp_FVN_QrCutover_SetEnforcement @Enforce=0.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_QrV3Only',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_HandlingUnit_QrV3Only;
    IF OBJECT_ID(N'MES.usp_FVN_QrCutover_SetEnforcement',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_QrCutover_SetEnforcement;
    IF OBJECT_ID(N'MES.usp_FVN_QrCutover_Readiness',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_QrCutover_Readiness;
    IF OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_QrV3Check;
    IF OBJECT_ID(N'MES.FVN_QrCutoverState',N'U') IS NOT NULL DROP TABLE MES.FVN_QrCutoverState;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='376';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
