/*
    FVN_PCTP - DEV BUSINESS DATA RESET
    SQL Server 2016 compatible. No permanent DDL; no DROP/TRUNCATE; no CREATE OR ALTER.

    SAFETY CONTRACT:
      - Only tables in #ResetTables are deleted.
      - IFS, SEC, audit and the explicit master/config/governance allowlist are retained.
      - Unknown non-empty dbo/MES tables cause a hard stop.
      - Any protected child row referencing a reset parent causes a hard stop.
      - Triggers and FK enabled/disabled/trust states are restored exactly.
      - LOT code sequence state is retained to prevent re-issuing an old business LOT code.
      - Default is PREVIEW. Set @ExecuteReset = 1 only after reviewing the report.

    Run only after stopping MES application writers / background jobs.
*/
USE [FVN_PCTP];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON; SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON;
SET CONCAT_NULL_YIELDS_NULL ON; SET QUOTED_IDENTIFIER ON; SET NUMERIC_ROUNDABORT OFF;

DECLARE @ExecuteReset bit = 0; -- 0 = preview only; change to 1 to execute.
/* Both are required when @ExecuteReset = 1. */
DECLARE @ConfirmServer sysname = NULL;          -- type the value of @@SERVERNAME
DECLARE @NoTransactionAfterUtc datetime2(3) = NULL; -- last known test transaction time (UTC)
DECLARE @ExpectedDatabase sysname = N'FVN_PCTP';

IF DB_NAME() <> @ExpectedDatabase
BEGIN
    ;THROW 51000, N'Wrong database. This script is only for FVN_PCTP.', 1;
END;

IF @@TRANCOUNT <> 0
BEGIN
    ;THROW 51001, N'Run this script outside an existing transaction.', 1;
END;

IF OBJECT_ID('tempdb..#ResetTables') IS NOT NULL DROP TABLE #ResetTables;
IF OBJECT_ID('tempdb..#KeepTables') IS NOT NULL DROP TABLE #KeepTables;
IF OBJECT_ID('tempdb..#DeleteCounts') IS NOT NULL DROP TABLE #DeleteCounts;
IF OBJECT_ID('tempdb..#TriggerState') IS NOT NULL DROP TABLE #TriggerState;
IF OBJECT_ID('tempdb..#ForeignKeyState') IS NOT NULL DROP TABLE #ForeignKeyState;
IF OBJECT_ID('tempdb..#ProtectedFkBlockers') IS NOT NULL DROP TABLE #ProtectedFkBlockers;
IF OBJECT_ID('tempdb..#Unclassified') IS NOT NULL DROP TABLE #Unclassified;

CREATE TABLE #ResetTables
(
    SchemaName sysname NOT NULL,
    TableName sysname NOT NULL,
    ObjectId int NULL,
    PRIMARY KEY (SchemaName, TableName)
);

CREATE TABLE #KeepTables
(
    SchemaName sysname NOT NULL,
    TableName sysname NOT NULL,
    PRIMARY KEY (SchemaName, TableName)
);

CREATE TABLE #DeleteCounts
(
    SchemaName sysname NOT NULL,
    TableName sysname NOT NULL,
    RowsDeleted bigint NOT NULL DEFAULT(0),
    PRIMARY KEY (SchemaName, TableName)
);

CREATE TABLE #TriggerState
(
    TriggerObjectId int NOT NULL PRIMARY KEY,
    ParentObjectId int NOT NULL,
    SchemaName sysname NOT NULL,
    TableName sysname NOT NULL,
    TriggerName sysname NOT NULL,
    IsDisabled bit NOT NULL
);

CREATE TABLE #ForeignKeyState
(
    ForeignKeyObjectId int NOT NULL PRIMARY KEY,
    ParentObjectId int NOT NULL,
    ForeignKeyName sysname NOT NULL,
    SchemaName sysname NOT NULL,
    TableName sysname NOT NULL,
    IsDisabled bit NOT NULL,
    IsNotTrusted bit NOT NULL
);

CREATE TABLE #ProtectedFkBlockers
(
    ForeignKeyName sysname NOT NULL,
    ChildTable nvarchar(300) NOT NULL,
    ParentTable nvarchar(300) NOT NULL
);

CREATE TABLE #Unclassified
(
    SchemaName sysname NOT NULL,
    TableName sysname NOT NULL,
    ApproxRows bigint NOT NULL
);

/* BUSINESS / TEST DATA TO DELETE. Explicit allowlist only. */
INSERT #ResetTables(SchemaName,TableName) VALUES
(N'MES',N'FVN_ComponentPoDeliverySchedule'),
(N'MES',N'FVN_ComponentPoDeliveryScheduleReceiptAllocation'),
(N'MES',N'FVN_ComponentPoDeliveryScheduleEvent'),
(N'MES',N'FVN_ComponentTagReissue'),
(N'MES',N'FVN_LotPlan'),
(N'MES',N'FVN_LotPlanLine'),
(N'MES',N'FVN_LotPlanScan'),
(N'MES',N'FVN_ManualComponentDemandHeader'),
(N'MES',N'FVN_ManualComponentDemandLine'),
(N'MES',N'FVN_ManualComponentDemandExpansion'),
(N'MES',N'FVN_ProductionOutputSupplement'),
(N'MES',N'FVN_MergedLot'),
(N'MES',N'FVN_ComponentDemandExpansion'),
(N'MES',N'FVN_ComponentDemandHeader'),
(N'MES',N'FVN_ComponentDemandLine'),
(N'MES',N'FVN_ComponentDemandReview'),
(N'MES',N'FVN_ComponentDemandReviewAudit'),
(N'MES',N'FVN_ComponentDemandReviewLine'),
(N'MES',N'FVN_ComponentIssue'),
(N'MES',N'FVN_ComponentIssueLine'),
(N'MES',N'FVN_ComponentLabelClaim'),
(N'MES',N'FVN_ComponentLot'),
(N'MES',N'FVN_ComponentLotCombine'),
(N'MES',N'FVN_ComponentLotCombineLine'),
(N'MES',N'FVN_ComponentLotLabelHistory'),
(N'MES',N'FVN_ComponentLotTransfer'),
(N'MES',N'FVN_ComponentNgReturn'),
(N'MES',N'FVN_ComponentNgReturnLine'),
(N'MES',N'FVN_ComponentPallet'),
(N'MES',N'FVN_ComponentPalletLabelHistory'),
(N'MES',N'FVN_ComponentPoWorkflowEvent'),
(N'MES',N'FVN_ComponentPurchaseOrder'),
(N'MES',N'FVN_ComponentPurchaseOrderLine'),
(N'MES',N'FVN_ComponentReceipt'),
(N'MES',N'FVN_ComponentReceiptHandlingUnitAllocation'),
(N'MES',N'FVN_ComponentReceiptLine'),
(N'MES',N'FVN_ComponentRequest'),
(N'MES',N'FVN_ComponentRequestLine'),
(N'MES',N'FVN_ComponentSupplierReplacementAllocation'),
(N'MES',N'FVN_ComponentSupplierReplacementBatch'),
(N'MES',N'FVN_ComponentSupplierReplacementReceipt'),
(N'MES',N'FVN_ComponentTemRepack'),
(N'MES',N'FVN_ComponentTemRepackLine'),
(N'MES',N'FVN_CustomerOrderImportCheck'),
(N'MES',N'FVN_CustomerOrderPartIfsMoveOutbox'),
(N'MES',N'FVN_CustomerOrderPartReceiveLine'),
(N'MES',N'FVN_CustomerOrderPartRequest'),
(N'MES',N'FVN_CustomerOrderPartRequestIssueLine'),
(N'MES',N'FVN_CustomerOrderPartReturnLine'),
(N'MES',N'FVN_DeliveryAllocation'),
(N'MES',N'FVN_DeliveryLineHuMerge'),
(N'MES',N'FVN_DeliveryScan'),
(N'MES',N'FVN_DeliveryScanRejection'),
(N'MES',N'FVN_DeliverySession'),
(N'MES',N'FVN_DeliverySessionLine'),
(N'MES',N'FVN_FgLotCombine'),
(N'MES',N'FVN_FgLotCombineLine'),
(N'MES',N'FVN_FgLotReceiptRegister'),
(N'MES',N'FVN_FinishedLotGenealogy'),
(N'MES',N'FVN_HandlingUnit'),
(N'MES',N'FVN_HandlingUnitContent'),
(N'MES',N'FVN_HandlingUnitDeliveryClaim'),
(N'MES',N'FVN_HandlingUnitLabelPrint'),
(N'MES',N'FVN_HandlingUnitLifecycle'),
(N'MES',N'FVN_HandlingUnitLifecycleEvent'),
(N'MES',N'FVN_HandlingUnitMaterialEvent'),
(N'MES',N'FVN_HandlingUnitMultiLotPosting'),
(N'MES',N'FVN_HandlingUnitMultiLotPostingLine'),
(N'MES',N'FVN_HandlingUnitOperation'),
(N'MES',N'FVN_HandlingUnitOperationLine'),
(N'MES',N'FVN_HandlingUnitSplitMerge'),
(N'MES',N'FVN_HandlingUnitSplitMergeLine'),
(N'MES',N'FVN_InventoryBalance'),
(N'MES',N'FVN_InventoryTransaction'),
(N'MES',N'FVN_LotCodeRegistration'),
(N'MES',N'FVN_MaterialExecutionEvent'),
(N'MES',N'FVN_MaterialLot'),
(N'MES',N'FVN_MaterialReceipt'),
(N'MES',N'FVN_MaterialReceiptLine'),
(N'MES',N'FVN_MaterialReservation'),
(N'MES',N'FVN_ProductionLabel'),
(N'MES',N'FVN_ProductionLabelEvent'),
(N'MES',N'FVN_ProductionLot'),
(N'MES',N'FVN_ProductionLotTraceIndex'),
(N'MES',N'FVN_ProductionOperationEvent'),
(N'MES',N'FVN_ProductionOperationExecution'),
(N'MES',N'FVN_ProductionOperationTransfer'),
(N'MES',N'FVN_ProductionOperationWorkflow'),
(N'MES',N'FVN_ProductionOrder'),
(N'MES',N'FVN_ProductionOrderLabel'),
(N'MES',N'FVN_ProductionOrderLabelHistory'),
(N'MES',N'FVN_ProductionOrderMaterial'),
(N'MES',N'FVN_ProductionOutputCarton'),
(N'MES',N'FVN_ProductionOutputDistribution'),
(N'MES',N'FVN_ProductionOutputDistributionLine'),
(N'MES',N'FVN_ProductionOutputIfsMoveOutbox'),
(N'MES',N'FVN_ProductionOutputLotConfirm'),
(N'MES',N'FVN_ProductionOutputPallet'),
(N'MES',N'FVN_ProductionOutputPalletVoucher'),
(N'MES',N'FVN_ProductionOutputReceipt'),
(N'MES',N'FVN_ProductionPlan'),
(N'MES',N'FVN_ProductionPlanLine'),
(N'MES',N'FVN_ProductionWorkflowEvent'),
(N'MES',N'FVN_PurchaseOrder'),
(N'MES',N'FVN_PurchaseOrderLine'),
(N'MES',N'FVN_StocktakeEvent'),
(N'MES',N'FVN_StocktakeFreeze'),
(N'MES',N'FVN_StocktakeHeader'),
(N'MES',N'FVN_StocktakeImportBatch'),
(N'MES',N'FVN_StocktakeLine'),
(N'MES',N'FVN_WhComponentVoucher'),
(N'MES',N'FVN_WhComponentVoucherLine'),
(N'MES',N'FVN_WhComponentVoucherPosting'),
(N'MES',N'FVN_YmvnLotTmp'),
(N'dbo',N'DOCQRCODE'),
(N'dbo',N'DOCQRCODE_100003'),
(N'dbo',N'DOCQRCODE_100004'),
(N'dbo',N'DOCQRCODE_DB'),
(N'dbo',N'DOCQRCODE_SP'),
(N'dbo',N'FVN_DeliveryCommandDeliveryRow'),
(N'dbo',N'FVN_DeliveryCommandLedger'),
(N'dbo',N'FVN_DeliveryCommandQr'),
(N'dbo',N'FVN_DeliveryGhepLotPrintTmp'),
(N'dbo',N'FVN_DeliveryQrArchive'),
(N'dbo',N'FVN_DeliveryStockPosting'),
(N'dbo',N'FVN_DeliveryTachLotLog'),
(N'dbo',N'FVN_DeliveryTachLotPrintTmp'),
(N'dbo',N'FVN_DeliveryTmpLine'),
(N'dbo',N'FVN_DocQrCode'),
(N'dbo',N'FVN_DocQrCodeDb'),
(N'dbo',N'FVN_HangChoGiao'),
(N'dbo',N'FVN_HangChoGiaoPickDetail'),
(N'dbo',N'FVN_IFSPHIEUGIAOHANG'),
(N'dbo',N'FVN_IFSPHIEUGIAOHANG_SP'),
(N'dbo',N'FVN_InspectionLog'),
(N'dbo',N'FVN_InternalReturn'),
(N'dbo',N'FVN_InternalTransfer'),
(N'dbo',N'FVN_LUUPHIEUGIAOHANG'),
(N'dbo',N'FVN_LUUPHIEUGIAOHANG_Lot'),
(N'dbo',N'FVN_PXLB_Compensation'),
(N'dbo',N'FVN_PXLB_CompensationMovement'),
(N'dbo',N'FVN_PXLB_Disposition'),
(N'dbo',N'FVN_PXLB_ReworkMovement'),
(N'dbo',N'FVN_PXLB_ReworkPlan'),
(N'dbo',N'FVN_PXLB_ReworkQC'),
(N'dbo',N'FVN_PXLB_WorkflowAudit'),
(N'dbo',N'FVN_PhieuTraHang'),
(N'dbo',N'FVN_PhieuTraHangCT'),
(N'dbo',N'FVN_PhieuXuLyBatThuong'),
(N'dbo',N'FVN_PhieuXuLyBatThuongAffectedLot'),
(N'dbo',N'FVN_PhieuXuLyBatThuongQCInitial'),
(N'dbo',N'FVN_Purchase_Order_DB_CT'),
(N'dbo',N'FVN_Purchase_Order_DB_HD'),
(N'dbo',N'FVN_Purchase_Order_HVNDB'),
(N'dbo',N'FVN_LegacyLotSiteMap'),
(N'dbo',N'FVN_PCTPQuarantineReleaseAudit'),
(N'dbo',N'FVN_QrReaderLock'),
(N'dbo',N'FVN_STOCKTP'),
(N'dbo',N'FVN_StockMovementGuard'),
(N'MES',N'FVN_HandlingUnitLegacyTransformAudit'),
(N'dbo',N'FVN_SlotLot'),
(N'dbo',N'FVN_StockHistory'),
(N'dbo',N'FVN_StockLotAdjustmentHistory'),
(N'dbo',N'FVN_TraHangQTChungGiao'),
(N'dbo',N'FVN_TraHangQTChungNhapNG'),
(N'dbo',N'FVN_TraHangQTChungQC'),
(N'dbo',N'FVN_TraHangQTChungXuat'),
(N'dbo',N'IFSPHIEUGIAOHANG_100002'),
(N'dbo',N'IFSPHIEUGIAOHANG_100003'),
(N'dbo',N'IFSPHIEUGIAOHANG_100004'),
(N'dbo',N'Purchase_Order_HTN'),
(N'dbo',N'Purchase_Order_YMVN'),
(N'dbo',N'SP_DOCQRCODE'),
(N'dbo',N'SP_TMPPHIEUGIAOHANG'),
(N'dbo',N'TMPPHIEUGIAOHANG'),
(N'dbo',N'TMPPHIEUGIAOHANGDB'),
(N'dbo',N'TMPPHIEUGIAOHANGDB_IFS'),
(N'dbo',N'TMPPHIEUGIAOHANGView_100002_LT_IT03'),
(N'dbo',N'TMPPHIEUGIAOHANGView_100003_FCCIT'),
(N'dbo',N'TMPPHIEUGIAOHANG_100002'),
(N'dbo',N'TMPPHIEUGIAOHANG_100003'),
(N'dbo',N'TMPPHIEUGIAOHANG_100004'),
(N'dbo',N'TMPPHIEUGIAOHANG_SP'),
(N'dbo',N'YMVN_DOCQRCODE');

/* KNOWN MASTER / CONFIG / GOVERNANCE TABLES TO KEEP. */
INSERT #KeepTables(SchemaName,TableName) VALUES
(N'MES',N'FVN_ManualPart'),
(N'MES',N'FVN_ManualBomRevision'),
(N'MES',N'FVN_ManualBomComponent'),
(N'MES',N'FVN_MergedLotSeq'),
(N'MES',N'FVN_HandlingUnitMergeSourceGuardBackup'),
(N'MES',N'FVN_QrReaderSweepBackup'),
(N'MES',N'FVN_QrReader352Backup'),
(N'MES',N'FVN_QrWriter353Backup'),
(N'MES',N'FVN_QrWriter354Backup'),
(N'MES',N'FVN_Proc356Backup'),
(N'MES',N'FVN_AiForecast'),
(N'MES',N'FVN_AiUnansweredQuestion'),
(N'MES',N'FVN_AiRiskPrediction'),
(N'dbo',N'FVN_QrPrefix'),
(N'dbo',N'FVN_QrPrefixChangeLog'),
(N'MES',N'FVN_BomComponent'),
(N'MES',N'FVN_BomRevision'),
(N'MES',N'FVN_ComponentPackSpec'),
(N'MES',N'FVN_CustomerMap'),
(N'MES',N'FVN_CustomerMapAudit'),
(N'MES',N'FVN_CustomerOrderPartSourcePolicy'),
(N'MES',N'FVN_CustomerOrderPartSupplyRule'),
(N'MES',N'FVN_CustomerOrderSourceContractAudit'),
(N'MES',N'FVN_DataGrowthRun'),
(N'MES',N'FVN_DataGrowthTable'),
(N'MES',N'FVN_DataHold'),
(N'MES',N'FVN_DataLifecycleAudit'),
(N'MES',N'FVN_DataRetentionPolicy'),
(N'MES',N'FVN_DeliveryCustomerConfigAudit'),
(N'MES',N'FVN_DeliveryCustomerProfile'),
(N'MES',N'FVN_DeliveryCustomerProfileAudit'),
(N'MES',N'FVN_DeliveryMultiLotFifoBackup'),
(N'MES',N'FVN_DepartmentCodeCrossRef'),
(N'MES',N'FVN_DocumentCommand'),
(N'MES',N'FVN_DocumentConfigAudit'),
(N'MES',N'FVN_DocumentDefinition'),
(N'MES',N'FVN_DocumentField'),
(N'MES',N'FVN_DocumentLayout'),
(N'MES',N'FVN_DocumentMenu'),
(N'MES',N'FVN_HandlingUnitFeatureFlag'),
(N'MES',N'FVN_HandlingUnitLifecycleTransition'),
(N'MES',N'FVN_HandlingUnitMultiLotFgModeBackup'),
(N'MES',N'FVN_HandlingUnitMultiLotReader'),
(N'MES',N'FVN_HandlingUnitPhase1Control'),
(N'MES',N'FVN_IfsBomBucketStage'),
(N'MES',N'FVN_IfsInventoryLocation'),
(N'MES',N'FVN_IfsInventoryPart'),
(N'MES',N'FVN_IfsLocationGroup'),
(N'MES',N'FVN_IfsSyncBatch'),
(N'MES',N'FVN_IfsWarehouse'),
(N'MES',N'FVN_ItemIdentity'),
(N'MES',N'FVN_LegacyObjectArchive'),
(N'MES',N'FVN_LegacyRetireAck'),
(N'MES',N'FVN_LineCodeCrossRef'),
(N'MES',N'FVN_LineCodeSitePrefix'),
(N'MES',N'FVN_LotCodeRule'),
(N'MES',N'FVN_LotCodeRuleVersion'),
(N'MES',N'FVN_LotCodeSequence'),
(N'MES',N'FVN_LotNoLayout'),
(N'MES',N'FVN_LotNoLayoutAudit'),
(N'MES',N'FVN_LotNoLayoutSegment'),
(N'MES',N'FVN_PCTPSiteAudit'),
(N'MES',N'FVN_ProductionAccountingGroupConfig'),
(N'MES',N'FVN_ProductionBomTypeConfig'),
(N'MES',N'FVN_ProductionDepartmentRelation'),
(N'MES',N'FVN_ProductionFlowChangeVersion'),
(N'MES',N'FVN_ProductionGuardPolicy'),
(N'MES',N'FVN_ProductionLabelProfile'),
(N'MES',N'FVN_ProductionLinePartOverride'),
(N'MES',N'FVN_ProductionLinePartOverrideAudit'),
(N'MES',N'FVN_ProductionLotCodeMap'),
(N'MES',N'FVN_ProductionLotItemCodeMap'),
(N'MES',N'FVN_ProductionLotMachineCodeMap'),
(N'MES',N'FVN_ProductionOutputDestinationRule'),
(N'MES',N'FVN_ProductionPackSpec'),
(N'MES',N'FVN_ProductionPartPolicy'),
(N'MES',N'FVN_ProductionPartTrackingPolicy'),
(N'MES',N'FVN_ProductionPartTrackingPolicyAudit'),
(N'MES',N'FVN_ProductionRouting'),
(N'MES',N'FVN_ProductionRoutingStep'),
(N'MES',N'FVN_ProductionShift'),
(N'MES',N'FVN_SalesPartCrossRefOverride'),
(N'MES',N'FVN_SalesPartCrossRefOverrideAudit'),
(N'MES',N'FVN_SalesPartInventoryVariant'),
(N'MES',N'FVN_SalesPartOverride'),
(N'MES',N'FVN_SalesPartOverrideAudit'),
(N'MES',N'FVN_SchemaMigration'),
(N'MES',N'FVN_SiteDepartmentLineAudit'),
(N'MES',N'FVN_SitePlantCode'),
(N'MES',N'FVN_StocktakePolicy'),
(N'MES',N'FVN_SupplierIdentity'),
(N'MES',N'FVN_UiDataSource'),
(N'MES',N'FVN_UiMenuAudit'),
(N'MES',N'FVN_UiMenuNode'),
(N'MES',N'FVN_UiMenuNode_Legacy_202611260718'),
(N'MES',N'FVN_UiMenuProfile'),
(N'MES',N'FVN_UiMenuProfileRole'),
(N'MES',N'FVN_UiMenuProfileRole_Legacy_202611260718'),
(N'MES',N'FVN_UiMenuProfile_Legacy_202611260718'),
(N'MES',N'FVN_UiScreen'),
(N'MES',N'FVN_UiScreenAudit'),
(N'MES',N'FVN_UiScreenChild'),
(N'MES',N'FVN_UiScreenColumn'),
(N'MES',N'FVN_UiScreenFilter'),
(N'MES',N'FVN_UiScreenQuarantine'),
(N'dbo',N'FVN_Area'),
(N'dbo',N'FVN_DataSourceRegistry'),
(N'dbo',N'FVN_FifoPolicy'),
(N'dbo',N'FVN_FifoPolicy_History'),
(N'dbo',N'FVN_Gear'),
(N'dbo',N'FVN_InternalLocation'),
(N'dbo',N'FVN_InventoryAreaSlot'),
(N'dbo',N'FVN_ItemFifoConfig'),
(N'dbo',N'FVN_ItemFifoConfig_History'),
(N'dbo',N'FVN_LegacyDocumentSiteMap'),
(N'dbo',N'FVN_LegacyFactorySiteMap'),
(N'dbo',N'FVN_LegacyPartSiteMap'),
(N'dbo',N'FVN_LegacyWarehouseSiteMap'),
(N'dbo',N'FVN_ModuleRegistry'),
(N'dbo',N'FVN_PCTPSite'),
(N'dbo',N'FVN_QRCODE_CHANGETIME'),
(N'MES',N'FVN_DocumentDeclared'),
(N'MES',N'FVN_HandlingUnitMultiLotProcedureBackup'),
(N'MES',N'FVN_LotLayoutSiteReadiness'),
(N'dbo',N'FVN_PartCustomerRule'),
(N'dbo',N'FVN_PartIdentity'),
(N'dbo',N'FVN_PartOperationalProfile'),
(N'dbo',N'FVN_ProductionDepartment'),
(N'dbo',N'FVN_ProductionLine'),
(N'dbo',N'FVN_QrReaderMachine'),
(N'dbo',N'FVN_Rack'),
(N'dbo',N'FVN_SchemaMigrations'),
(N'dbo',N'FVN_Slot'),
(N'dbo',N'FVN_SlotMesLocation'),
(N'dbo',N'FVN_Warehouse'),
(N'dbo',N'FVN_sys_WorkflowKeyDefinition'),
(N'dbo',N'FVN_sys_WorkflowStatusLabels'),
(N'dbo',N'FVN_sys_WorkflowTransitions'),
(N'dbo',N'IFSPHIEUGIAOHANG'),
(N'dbo',N'IFSPHIEUGIAOHANG_SP');

/* IFS, SEC and audit schemas are always protected, regardless of table names. */

/* 1) Fail closed if any requested reset table is missing. */
UPDATE r
SET ObjectId = OBJECT_ID(QUOTENAME(r.SchemaName) + N'.' + QUOTENAME(r.TableName), N'U')
FROM #ResetTables r;

/* Legacy / hand-created / retired tables may not exist on every database: report and skip them.
   Any other missing FVN_ table still stops the script and is named in the error. */
SELECT SchemaName,TableName AS MissingResetTable
FROM #ResetTables WHERE ObjectId IS NULL ORDER BY SchemaName,TableName;

DECLARE @MissingRequired nvarchar(max) = STUFF(
(
    SELECT N', ' + SchemaName + N'.' + TableName
    FROM #ResetTables
    WHERE ObjectId IS NULL
             AND TableName LIKE N'FVN[_]%'
             AND TableName NOT LIKE N'FVN[_]ComponentTemRepack%'
             AND TableName NOT IN(N'FVN_ComponentPoDeliverySchedule',N'FVN_ComponentPoDeliveryScheduleReceiptAllocation',N'FVN_ComponentPoDeliveryScheduleEvent',N'FVN_ComponentTagReissue',N'FVN_LotPlan',N'FVN_LotPlanLine',N'FVN_LotPlanScan',N'FVN_ManualComponentDemandHeader',N'FVN_ManualComponentDemandLine',N'FVN_ManualComponentDemandExpansion',N'FVN_ProductionOutputSupplement',N'FVN_MergedLot',
                 N'FVN_STOCKTP' /* dropped by migration 210 */)
    ORDER BY SchemaName,TableName
    FOR XML PATH(''),TYPE
).value('.','nvarchar(max)'),1,2,N'');

IF @MissingRequired IS NOT NULL
BEGIN
    DECLARE @MissingMessage nvarchar(2048) =
        LEFT(N'Required FVN_ reset table(s) missing: ' + @MissingRequired + N'. No data was changed.', 2048);
    PRINT @MissingMessage;
    ;THROW 51002, @MissingMessage, 1;
END;

DELETE FROM #ResetTables WHERE ObjectId IS NULL;

IF EXISTS (SELECT 1 FROM MES.FVN_DataHold WHERE HoldStatus = 'ACTIVE')
BEGIN
    ;THROW 51005, N'An ACTIVE data hold exists. Release it before any reset. No data was changed.', 1;
END;

/* 2) Fail closed on non-empty tables not classified as RESET or KEEP. */
INSERT #Unclassified(SchemaName,TableName,ApproxRows)
SELECT s.name,t.name,SUM(CONVERT(bigint,p.rows))
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id=t.schema_id
JOIN sys.partitions p ON p.object_id=t.object_id AND p.index_id IN(0,1)
WHERE s.name NOT IN(N'IFS',N'SEC',N'audit')
  AND NOT EXISTS(SELECT 1 FROM #ResetTables r WHERE r.ObjectId=t.object_id)
  AND NOT EXISTS(SELECT 1 FROM #KeepTables k WHERE k.SchemaName=s.name AND k.TableName=t.name)
GROUP BY s.name,t.name
HAVING SUM(CONVERT(bigint,p.rows)) > 0;

IF EXISTS(SELECT 1 FROM #Unclassified)
BEGIN
    SELECT SchemaName,TableName,ApproxRows
    FROM #Unclassified ORDER BY SchemaName,TableName;
    ;THROW 51003, N'Found non-empty tables not classified as RESET or KEEP. Review them before running; no data was changed.', 1;
END;

/* 3) Detect protected child rows that reference a parent scheduled for deletion.
      The script stops rather than deleting protected rows. */
DECLARE
    @FkId int,
    @FkName sysname,
    @ChildSchema sysname,
    @ChildTable sysname,
    @ParentSchema sysname,
    @ParentTable sysname,
    @ChildFullName nvarchar(300),
    @ParentFullName nvarchar(300),
    @IsNotTrusted bit,
    @JoinPredicate nvarchar(max),
    @Sql nvarchar(max);

DECLARE ProtectedFkCursor CURSOR LOCAL FAST_FORWARD FOR
SELECT fk.object_id,fk.name,
       OBJECT_SCHEMA_NAME(fk.parent_object_id),OBJECT_NAME(fk.parent_object_id),
       OBJECT_SCHEMA_NAME(fk.referenced_object_id),OBJECT_NAME(fk.referenced_object_id)
FROM sys.foreign_keys fk
JOIN #ResetTables rp ON rp.ObjectId=fk.referenced_object_id
WHERE NOT EXISTS(SELECT 1 FROM #ResetTables rc WHERE rc.ObjectId=fk.parent_object_id);

OPEN ProtectedFkCursor;
FETCH NEXT FROM ProtectedFkCursor INTO @FkId,@FkName,@ChildSchema,@ChildTable,@ParentSchema,@ParentTable;
WHILE @@FETCH_STATUS=0
BEGIN
    SELECT @JoinPredicate = STUFF
    (
        (
            SELECT N' AND c.'+QUOTENAME(cc.name)+N' = p.'+QUOTENAME(pc.name)
            FROM sys.foreign_key_columns fkc
            JOIN sys.columns cc ON cc.object_id=fkc.parent_object_id AND cc.column_id=fkc.parent_column_id
            JOIN sys.columns pc ON pc.object_id=fkc.referenced_object_id AND pc.column_id=fkc.referenced_column_id
            WHERE fkc.constraint_object_id=@FkId
            ORDER BY fkc.constraint_column_id
            FOR XML PATH(''),TYPE
        ).value('.','nvarchar(max)'),1,5,N''
    );

    SET @ChildFullName=QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable);
    SET @ParentFullName=QUOTENAME(@ParentSchema)+N'.'+QUOTENAME(@ParentTable);
    SET @Sql = N'IF EXISTS (SELECT 1 FROM '+@ChildFullName+N' AS c JOIN '+@ParentFullName+N' AS p ON '+@JoinPredicate+N') '
             +N'INSERT #ProtectedFkBlockers(ForeignKeyName,ChildTable,ParentTable) VALUES('
             +N'@pFk,@pChild,@pParent);';

    EXEC sys.sp_executesql @Sql,
        N'@pFk sysname,@pChild nvarchar(300),@pParent nvarchar(300)',
        @pFk=@FkName,@pChild=@ChildFullName,@pParent=@ParentFullName;

    FETCH NEXT FROM ProtectedFkCursor INTO @FkId,@FkName,@ChildSchema,@ChildTable,@ParentSchema,@ParentTable;
END;
CLOSE ProtectedFkCursor;
DEALLOCATE ProtectedFkCursor;

IF EXISTS(SELECT 1 FROM #ProtectedFkBlockers)
BEGIN
    SELECT ForeignKeyName,ChildTable,ParentTable FROM #ProtectedFkBlockers ORDER BY ChildTable,ForeignKeyName;
    ;THROW 51004, N'Protected rows still reference reset data. Resolve explicitly; no data was changed.', 1;
END;

/* 4) Preview exact table list and current row estimates. */
INSERT #DeleteCounts(SchemaName,TableName,RowsDeleted)
SELECT r.SchemaName,r.TableName,SUM(CONVERT(bigint,p.rows))
FROM #ResetTables r
JOIN sys.partitions p ON p.object_id=r.ObjectId AND p.index_id IN(0,1)
GROUP BY r.SchemaName,r.TableName;

SELECT SchemaName,TableName,RowsDeleted AS RowsBeforeReset
FROM #DeleteCounts ORDER BY SchemaName,TableName;
SELECT SUM(RowsDeleted) AS TotalRowsPlannedForDelete,
       COUNT(*) AS ResetTableCount
FROM #DeleteCounts;

SELECT COUNT(*) AS SlotsHoldingStockState
FROM dbo.FVN_Slot
WHERE IsOccupied=1 OR ISNULL(Quantity,0)<>0 OR ItemCode IS NOT NULL OR LotNo IS NOT NULL
   OR ImportDate IS NOT NULL OR TemCode IS NOT NULL OR QrData IS NOT NULL;

IF @ExecuteReset=0
BEGIN
    PRINT N'PREVIEW ONLY: no rows changed. Set @ExecuteReset = 1 after reviewing the table list and blocker checks.';
    RETURN;
END;

IF @ConfirmServer IS NULL OR @ConfirmServer <> CONVERT(sysname,@@SERVERNAME)
BEGIN
    ;THROW 51006, N'@ConfirmServer does not match @@SERVERNAME. No data was changed.', 1;
END;

IF @NoTransactionAfterUtc IS NULL
   OR EXISTS (SELECT 1 FROM MES.FVN_InventoryTransaction WHERE TransactionAtUtc > @NoTransactionAfterUtc)
BEGIN
    ;THROW 51007, N'Set @NoTransactionAfterUtc; newer inventory transactions may be real data. No data was changed.', 1;
END;

/* 5) Execute atomically. Stop application writers/jobs before this step. */
BEGIN TRY
    BEGIN TRANSACTION;

    /* Lock all target tables for the duration, preventing concurrent inserts. */
    DECLARE @LockRows bigint;
    DECLARE LockCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName,TableName FROM #ResetTables ORDER BY SchemaName,TableName;
    OPEN LockCursor;
    FETCH NEXT FROM LockCursor INTO @ChildSchema,@ChildTable;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Sql=N'SELECT @n=COUNT_BIG(*) FROM '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N' WITH (TABLOCKX,HOLDLOCK);';
        EXEC sys.sp_executesql @Sql,N'@n bigint OUTPUT',@n=@LockRows OUTPUT;
        FETCH NEXT FROM LockCursor INTO @ChildSchema,@ChildTable;
    END;
    CLOSE LockCursor;
    DEALLOCATE LockCursor;

    /* Capture exact trigger states on target tables, then disable only enabled triggers. */
    INSERT #TriggerState(TriggerObjectId,ParentObjectId,SchemaName,TableName,TriggerName,IsDisabled)
    SELECT tr.object_id,tr.parent_id,OBJECT_SCHEMA_NAME(tr.parent_id),OBJECT_NAME(tr.parent_id),tr.name,tr.is_disabled
    FROM sys.triggers tr
    JOIN #ResetTables r ON r.ObjectId=tr.parent_id
    WHERE tr.parent_class=1;

    DECLARE TriggerCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName,TableName,TriggerName FROM #TriggerState WHERE IsDisabled=0;
    OPEN TriggerCursor;
    FETCH NEXT FROM TriggerCursor INTO @ChildSchema,@ChildTable,@FkName;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Sql=N'DISABLE TRIGGER '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@FkName)
                +N' ON '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N';';
        EXEC sys.sp_executesql @Sql;
        FETCH NEXT FROM TriggerCursor INTO @ChildSchema,@ChildTable,@FkName;
    END;
    CLOSE TriggerCursor;
    DEALLOCATE TriggerCursor;

    /* Capture and disable only enabled FK constraints whose CHILD table is in the reset allowlist.
       This safely handles cycles and self-referencing MaterialLot relationships. */
    INSERT #ForeignKeyState(ForeignKeyObjectId,ParentObjectId,ForeignKeyName,SchemaName,TableName,IsDisabled,IsNotTrusted)
    SELECT fk.object_id,fk.parent_object_id,fk.name,
           OBJECT_SCHEMA_NAME(fk.parent_object_id),OBJECT_NAME(fk.parent_object_id),
           fk.is_disabled,fk.is_not_trusted
    FROM sys.foreign_keys fk
    JOIN #ResetTables r ON r.ObjectId=fk.parent_object_id;

    DECLARE FkDisableCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName,TableName,ForeignKeyName FROM #ForeignKeyState WHERE IsDisabled=0;
    OPEN FkDisableCursor;
    FETCH NEXT FROM FkDisableCursor INTO @ChildSchema,@ChildTable,@FkName;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Sql=N'ALTER TABLE '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)
                +N' NOCHECK CONSTRAINT '+QUOTENAME(@FkName)+N';';
        EXEC sys.sp_executesql @Sql;
        FETCH NEXT FROM FkDisableCursor INTO @ChildSchema,@ChildTable,@FkName;
    END;
    CLOSE FkDisableCursor;
    DEALLOCATE FkDisableCursor;

    /* Delete every allowlisted business/test table. FK constraints on target child tables are disabled,
       so order is immaterial; protected children were checked above. */
    DECLARE DeleteCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName,TableName FROM #ResetTables ORDER BY SchemaName,TableName;
    OPEN DeleteCursor;
    FETCH NEXT FROM DeleteCursor INTO @ChildSchema,@ChildTable;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Sql=N'DELETE FROM '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N'; SET @n=@@ROWCOUNT;';
        DECLARE @Deleted bigint;
        EXEC sys.sp_executesql @Sql,N'@n bigint OUTPUT',@n=@Deleted OUTPUT;
        UPDATE #DeleteCounts SET RowsDeleted=@Deleted WHERE SchemaName=@ChildSchema AND TableName=@ChildTable;
        FETCH NEXT FROM DeleteCursor INTO @ChildSchema,@ChildTable;
    END;
    CLOSE DeleteCursor;
    DEALLOCATE DeleteCursor;

    /* Slot is master layout, but it also carries current stock state. */
    UPDATE dbo.FVN_Slot
    SET IsOccupied=0, Quantity=0, ItemCode=NULL, LotNo=NULL,
        ImportDate=NULL, TemCode=NULL, QrData=NULL
    WHERE IsOccupied=1 OR ISNULL(Quantity,0)<>0 OR ItemCode IS NOT NULL OR LotNo IS NOT NULL
       OR ImportDate IS NOT NULL OR TemCode IS NOT NULL OR QrData IS NOT NULL;

    /* Post-check: every reset table must now be empty. */
    DECLARE VerifyCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName,TableName FROM #ResetTables;
    OPEN VerifyCursor;
    FETCH NEXT FROM VerifyCursor INTO @ChildSchema,@ChildTable;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Sql=N'SELECT @n=COUNT_BIG(*) FROM '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N';';
        EXEC sys.sp_executesql @Sql,N'@n bigint OUTPUT',@n=@LockRows OUTPUT;
        IF @LockRows<>0
        BEGIN
            ;THROW 51008, N'A reset table is not empty after delete. Rolling back.', 1;
        END;
        FETCH NEXT FROM VerifyCursor INTO @ChildSchema,@ChildTable;
    END;
    CLOSE VerifyCursor;
    DEALLOCATE VerifyCursor;

    /* Restore FK states exactly: enabled+trusted, enabled+untrusted, or originally disabled. */
    DECLARE FkRestoreCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName,TableName,ForeignKeyName,IsNotTrusted
        FROM #ForeignKeyState WHERE IsDisabled=0;
    OPEN FkRestoreCursor;
    FETCH NEXT FROM FkRestoreCursor INTO @ChildSchema,@ChildTable,@FkName,@IsNotTrusted;
    WHILE @@FETCH_STATUS=0
    BEGIN
        IF @IsNotTrusted=0
            SET @Sql=N'ALTER TABLE '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N' WITH CHECK CHECK CONSTRAINT '+QUOTENAME(@FkName)+N';';
        ELSE
            SET @Sql=N'ALTER TABLE '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N' WITH NOCHECK CHECK CONSTRAINT '+QUOTENAME(@FkName)+N';';
        EXEC sys.sp_executesql @Sql;
        FETCH NEXT FROM FkRestoreCursor INTO @ChildSchema,@ChildTable,@FkName,@IsNotTrusted;
    END;
    CLOSE FkRestoreCursor;
    DEALLOCATE FkRestoreCursor;

    /* Restore only triggers that were enabled before reset. Originally disabled triggers stay disabled. */
    DECLARE TriggerRestoreCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT SchemaName,TableName,TriggerName FROM #TriggerState WHERE IsDisabled=0;
    OPEN TriggerRestoreCursor;
    FETCH NEXT FROM TriggerRestoreCursor INTO @ChildSchema,@ChildTable,@FkName;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @Sql=N'ENABLE TRIGGER '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@FkName)
                +N' ON '+QUOTENAME(@ChildSchema)+N'.'+QUOTENAME(@ChildTable)+N';';
        EXEC sys.sp_executesql @Sql;
        FETCH NEXT FROM TriggerRestoreCursor INTO @ChildSchema,@ChildTable,@FkName;
    END;
    CLOSE TriggerRestoreCursor;
    DEALLOCATE TriggerRestoreCursor;

    COMMIT TRANSACTION;

    SELECT SchemaName,TableName,RowsDeleted
    FROM #DeleteCounts ORDER BY SchemaName,TableName;
    SELECT SUM(RowsDeleted) AS TotalRowsDeleted,
           COUNT(*) AS ResetTableCount
    FROM #DeleteCounts;
    PRINT N'RESET COMPLETED. All captured FK and trigger states were restored.';
END TRY
BEGIN CATCH
    IF CURSOR_STATUS('local','LockCursor') >= -1 BEGIN TRY CLOSE LockCursor; DEALLOCATE LockCursor; END TRY BEGIN CATCH END CATCH;
    IF CURSOR_STATUS('local','TriggerCursor') >= -1 BEGIN TRY CLOSE TriggerCursor; DEALLOCATE TriggerCursor; END TRY BEGIN CATCH END CATCH;
    IF CURSOR_STATUS('local','FkDisableCursor') >= -1 BEGIN TRY CLOSE FkDisableCursor; DEALLOCATE FkDisableCursor; END TRY BEGIN CATCH END CATCH;
    IF CURSOR_STATUS('local','DeleteCursor') >= -1 BEGIN TRY CLOSE DeleteCursor; DEALLOCATE DeleteCursor; END TRY BEGIN CATCH END CATCH;
    IF CURSOR_STATUS('local','FkRestoreCursor') >= -1 BEGIN TRY CLOSE FkRestoreCursor; DEALLOCATE FkRestoreCursor; END TRY BEGIN CATCH END CATCH;
    IF CURSOR_STATUS('local','TriggerRestoreCursor') >= -1 BEGIN TRY CLOSE TriggerRestoreCursor; DEALLOCATE TriggerRestoreCursor; END TRY BEGIN CATCH END CATCH;
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    DECLARE @Err nvarchar(4000)=ERROR_MESSAGE(), @ErrNo int=ERROR_NUMBER(), @ErrLine int=ERROR_LINE();
    RAISERROR(N'RESET FAILED; transaction rolled back. Error %d at line %d: %s',16,1,@ErrNo,@ErrLine,@Err);
END CATCH;
