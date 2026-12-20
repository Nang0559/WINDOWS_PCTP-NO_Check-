/* Rollback 381: chỉ khi CHƯA phát hành tem nào qua usp_FVN_ComponentPO_IssueLabels (ComponentLot.LabelId còn NULL hết). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66560,N'Rollback 381 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='381') THROW 66561,N'Migration 381 chưa được ghi nhận.',1;
IF COL_LENGTH(N'MES.FVN_ComponentLot',N'LabelId') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE LabelId IS NOT NULL OR HandlingUnitId IS NOT NULL)
    THROW 66562,N'ROLLBACK BLOCKED: đã có tem PO phát hành theo kiến trúc mới (LabelId/HandlingUnitId). Dùng forward-fix.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_IssueLabels',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentPO_IssueLabels;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_PlanLabels',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentPO_PlanLabels;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentPoLine_LabelPlanCore',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentPoLine_LabelPlanCore;
    IF TYPE_ID(N'MES.tt_FVN_LabelQr') IS NOT NULL DROP TYPE MES.tt_FVN_LabelQr;
    IF OBJECT_ID(N'MES.ufn_FVN_QrV3Json',N'FN') IS NOT NULL DROP FUNCTION MES.ufn_FVN_QrV3Json;
    IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_ComponentLot_HandlingUnitId' AND object_id=OBJECT_ID(N'MES.FVN_ComponentLot')) DROP INDEX UX_FVN_ComponentLot_HandlingUnitId ON MES.FVN_ComponentLot;
    IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_ComponentLot_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_ComponentLot')) DROP INDEX UX_FVN_ComponentLot_LabelId ON MES.FVN_ComponentLot;
    IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentLot_LabelIdentity') ALTER TABLE MES.FVN_ComponentLot DROP CONSTRAINT FK_FVN_ComponentLot_LabelIdentity;
    IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_ComponentLot_HandlingUnit') ALTER TABLE MES.FVN_ComponentLot DROP CONSTRAINT FK_FVN_ComponentLot_HandlingUnit;
    IF COL_LENGTH(N'MES.FVN_ComponentLot',N'LabelId') IS NOT NULL ALTER TABLE MES.FVN_ComponentLot DROP COLUMN LabelId;
    IF COL_LENGTH(N'MES.FVN_ComponentLot',N'HandlingUnitId') IS NOT NULL ALTER TABLE MES.FVN_ComponentLot DROP COLUMN HandlingUnitId;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='381';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
