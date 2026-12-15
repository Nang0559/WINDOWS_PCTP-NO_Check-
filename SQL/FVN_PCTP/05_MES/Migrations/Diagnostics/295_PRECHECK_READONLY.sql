/*
 Read-only precheck for migration 295. Run in FVN_PCTP after 293 and 294.
 This script performs SELECT only; it does not create HU, alter objects or write the migration ledger.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue,N'FVN_PCTP' AS ExpectedValue;
    RETURN;
END;

SELECT RequiredMigration,IsApplied
FROM (VALUES
    ('222',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='222') THEN 1 ELSE 0 END),
    ('063',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='063') THEN 1 ELSE 0 END),
    ('224',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='224') THEN 1 ELSE 0 END),
    ('293',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293') THEN 1 ELSE 0 END),
    ('294',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294') THEN 1 ELSE 0 END),
    ('295',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295') THEN 1 ELSE 0 END)
) x(RequiredMigration,IsApplied)
ORDER BY RequiredMigration;

SELECT ObjectName,ObjectExists
FROM (VALUES
    (N'MES.FVN_ComponentLot',OBJECT_ID(N'MES.FVN_ComponentLot',N'U')),
    (N'MES.FVN_ComponentLotLabelHistory',OBJECT_ID(N'MES.FVN_ComponentLotLabelHistory',N'U')),
    (N'MES.FVN_HandlingUnit',OBJECT_ID(N'MES.FVN_HandlingUnit',N'U')),
    (N'MES.FVN_HandlingUnitContent',OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U')),
    (N'MES.FVN_HandlingUnitLifecycle',OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U')),
    (N'MES.FVN_HandlingUnitLifecycleEvent',OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U')),
    (N'MES.FVN_HandlingUnitLabelPrint',OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U')),
    (N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',OBJECT_ID(N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit',N'P')),
    (N'MES.usp_FVN_ComponentPO_LabelData',OBJECT_ID(N'MES.usp_FVN_ComponentPO_LabelData',N'P')),
    (N'MES.usp_FVN_ComponentLabel_Reserve',OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Reserve',N'P'))
) x(ObjectName,ObjectId)
CROSS APPLY(SELECT CASE WHEN ObjectId IS NULL THEN 0 ELSE 1 END AS ObjectExists) y
ORDER BY ObjectName;

SELECT
    COUNT_BIG(*) AS ComponentLotCount,
    SUM(CASE WHEN LEN(c.QrPayload)>120 THEN 1 ELSE 0 END) AS QrOver120,
    SUM(CASE WHEN hu.HandlingUnitId IS NULL THEN 1 ELSE 0 END) AS MissingHandlingUnit,
    SUM(CASE WHEN hu.HandlingUnitId IS NOT NULL AND hu.SiteCode<>c.SiteCode THEN 1 ELSE 0 END) AS SiteMismatch,
    SUM(CASE WHEN c.Status='CANCELLED' THEN 1 ELSE 0 END) AS CancelledLots,
    SUM(CASE WHEN c.MaterialLotId IS NULL THEN 1 ELSE 0 END) AS MissingMaterialLotLink
FROM MES.FVN_ComponentLot c
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload;

SELECT TOP (100)
    c.ComponentLotId,c.SiteCode,c.LotNo,c.TemNo,c.Status,c.QrPayload,c.MaterialLotId,
    hu.HandlingUnitId,hu.SiteCode AS HuSite,hu.HandlingUnitStatus,
    life.LifecycleState
FROM MES.FVN_ComponentLot c
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
LEFT JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=hu.HandlingUnitId
WHERE LEN(c.QrPayload)>120
   OR (hu.HandlingUnitId IS NOT NULL AND hu.SiteCode<>c.SiteCode)
   OR (hu.HandlingUnitId IS NULL AND c.Status<>'CANCELLED')
ORDER BY c.ComponentLotId;

/* A received tem must already have its HU/content from migration 224; migration 295 must not fabricate received stock. */
SELECT TOP (100)
    c.ComponentLotId,c.SiteCode,c.LotNo,c.Status,c.IssuedQty,c.ReceivedQty,
    hu.HandlingUnitId,hu.HandlingUnitStatus,content.MaterialLotId,content.PartNo,content.PackedQty
FROM MES.FVN_ComponentLot c
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
LEFT JOIN MES.FVN_HandlingUnitContent content ON content.HandlingUnitId=hu.HandlingUnitId
WHERE c.ReceivedQty>0
  AND (hu.HandlingUnitId IS NULL OR content.HandlingUnitContentId IS NULL)
ORDER BY c.ComponentLotId;

SELECT
    COUNT_BIG(*) AS LegacyInitialPrintRows,
    COUNT_BIG(DISTINCT h.ComponentLotId) AS LotsWithLegacyInitialPrint
FROM MES.FVN_ComponentLotLabelHistory h
WHERE h.ActionCode='INITIAL_PRINT';

SELECT TOP (100)
    h.LabelHistoryId,h.ComponentLotId,h.ActionCode,h.CopyCount,h.Reason,h.RequestedBy,h.RequestedAtUtc,
    c.QrPayload,c.SiteCode,c.Status
FROM MES.FVN_ComponentLotLabelHistory h
JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
ORDER BY h.RequestedAtUtc DESC,h.LabelHistoryId DESC;

SELECT
    COUNT_BIG(*) AS ExistingComponentHuPrintRows,
    SUM(CASE WHEN p.PrintStatus='REQUESTED' THEN 1 ELSE 0 END) AS PendingPrintRows,
    SUM(CASE WHEN p.PrintStatus='FAILED' THEN 1 ELSE 0 END) AS FailedPrintRows
FROM MES.FVN_HandlingUnitLabelPrint p
JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=p.HandlingUnitId
JOIN MES.FVN_ComponentLot c ON c.QrPayload=hu.QrPayload;
