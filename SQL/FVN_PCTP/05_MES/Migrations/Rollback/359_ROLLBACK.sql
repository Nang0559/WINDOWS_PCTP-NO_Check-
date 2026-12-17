SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65766,N'Chỉ chạy trong FVN_PCTP.',1;
GO
IF OBJECT_ID(N'MES.trg_FVN_HUOperationLine_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_HUOperationLine_LotPlanHold;
IF OBJECT_ID(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_HUMaterialEvent_LotPlanHold;
IF OBJECT_ID(N'MES.trg_FVN_HUDeliveryClaim_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_HUDeliveryClaim_LotPlanHold;
IF OBJECT_ID(N'MES.trg_FVN_FgLotCombineLine_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_FgLotCombineLine_LotPlanHold;
IF OBJECT_ID(N'MES.vw_FVN_LotPlanHeldHu',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotPlanHeldHu;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='359';
GO
