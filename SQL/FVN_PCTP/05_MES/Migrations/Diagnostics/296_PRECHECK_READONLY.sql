/*
 Read-only precheck for migration 296.
 Run in FVN_PCTP after 293, 294, 295 and prerequisite business migrations.
 No writes, no object creation, no ledger mutation.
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
 ('224',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='224') THEN 1 ELSE 0 END),
 ('292',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='292') THEN 1 ELSE 0 END),
 ('251',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='251') THEN 1 ELSE 0 END),
 ('063',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='063') THEN 1 ELSE 0 END),
 ('065',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='065') THEN 1 ELSE 0 END),
 ('233',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='233') THEN 1 ELSE 0 END),
 ('290',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='290') THEN 1 ELSE 0 END),
 ('291',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='291') THEN 1 ELSE 0 END),
 ('293',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293') THEN 1 ELSE 0 END),
 ('294',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294') THEN 1 ELSE 0 END),
 ('295',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='295') THEN 1 ELSE 0 END),
 ('296',CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296') THEN 1 ELSE 0 END)
) x(RequiredMigration,IsApplied)
ORDER BY RequiredMigration;

/* Verify every table/procedure that migration 296 requires before any DDL or backfill. */
SELECT v.ObjectName,v.ObjectType,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN 0 ELSE 1 END AS IsPresent
FROM (VALUES
    (N'MES.FVN_SchemaMigration',N'U'),
    (N'MES.FVN_HandlingUnit',N'U'),
    (N'MES.FVN_HandlingUnitLabelPrint',N'U'),
    (N'MES.FVN_ComponentLot',N'U'),
    (N'MES.FVN_ComponentLotLabelHistory',N'U'),
    (N'MES.FVN_ComponentPallet',N'U'),
    (N'MES.FVN_ComponentPalletLabelHistory',N'U'),
    (N'MES.FVN_ComponentLabelClaim',N'U'),
    (N'MES.FVN_ProductionOrderLabel',N'U'),
    (N'MES.FVN_ProductionOrderLabelHistory',N'U'),
    (N'MES.FVN_ProductionOutputPallet',N'U'),
    (N'MES.FVN_ProductionOutputPalletVoucher',N'U'),
    (N'MES.FVN_ProductionOutputCarton',N'U'),
    (N'MES.FVN_ComponentLotCombine',N'U'),
    (N'MES.FVN_FgLotCombine',N'U'),
    (N'MES.usp_FVN_ComponentLabel_Reserve',N'P'),
    (N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P'),
    (N'MES.usp_FVN_ComponentPO_PalletBuild',N'P'),
    (N'MES.usp_FVN_ProductionOrder_LabelData',N'P')
) v(ObjectName,ObjectType)
ORDER BY v.ObjectType,v.ObjectName;

SELECT ObjectName,ObjectExists
FROM (VALUES
 (N'MES.FVN_HandlingUnit',OBJECT_ID(N'MES.FVN_HandlingUnit',N'U')),
 (N'MES.FVN_ComponentLot',OBJECT_ID(N'MES.FVN_ComponentLot',N'U')),
 (N'MES.FVN_ComponentLotLabelHistory',OBJECT_ID(N'MES.FVN_ComponentLotLabelHistory',N'U')),
 (N'MES.FVN_ComponentLabelClaim',OBJECT_ID(N'MES.FVN_ComponentLabelClaim',N'U')),
 (N'MES.FVN_HandlingUnitLabelPrint',OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U')),
 (N'MES.FVN_ComponentPallet',OBJECT_ID(N'MES.FVN_ComponentPallet',N'U')),
 (N'MES.FVN_ComponentPalletLabelHistory',OBJECT_ID(N'MES.FVN_ComponentPalletLabelHistory',N'U')),
 (N'MES.FVN_ProductionOrderLabel',OBJECT_ID(N'MES.FVN_ProductionOrderLabel',N'U')),
 (N'MES.FVN_ProductionOrderLabelHistory',OBJECT_ID(N'MES.FVN_ProductionOrderLabelHistory',N'U')),
 (N'MES.FVN_ProductionOutputPallet',OBJECT_ID(N'MES.FVN_ProductionOutputPallet',N'U')),
 (N'MES.FVN_ProductionOutputCarton',OBJECT_ID(N'MES.FVN_ProductionOutputCarton',N'U')),
 (N'MES.FVN_ProductionOutputPalletVoucher',OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U')),
 (N'MES.FVN_ComponentLotCombine',OBJECT_ID(N'MES.FVN_ComponentLotCombine',N'U')),
 (N'MES.FVN_FgLotCombine',OBJECT_ID(N'MES.FVN_FgLotCombine',N'U'))
) x(ObjectName,ObjectId)
CROSS APPLY(SELECT CASE WHEN ObjectId IS NULL THEN 0 ELSE 1 END AS ObjectExists) y
ORDER BY ObjectName;

SELECT
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint) AS ExistingSharedPrintRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotLabelHistory) AS LegacyComponentLotPrintRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentPalletLabelHistory) AS LegacyComponentPalletPrintRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOrderLabelHistory) AS LegacyProductionOrderPrintRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotLabelHistory h
       JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
       LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
      WHERE hu.HandlingUnitId IS NULL) AS ComponentHistoryWithoutHu,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotLabelHistory h
       JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
       LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
      WHERE hu.HandlingUnitId IS NULL
        AND (c.ReceivedQty>0 OR c.Status IN('PARTIALLY_RECEIVED','RECEIVED','CANCELLED') OR c.QrPayload IS NULL OR LEN(c.QrPayload)>120)) AS UnsafeComponentHistoryWithoutHu,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLot c
      WHERE LEN(c.QrPayload)>120) AS ComponentQrOver120,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLot c
      WHERE c.QrPayload IS NULL) AS ComponentQrMissing,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentPallet p
      WHERE LEN(p.QrPayload)>500) AS ComponentPalletQrOver500,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOrderLabel p
      WHERE LEN(p.QrPayload)>500) AS ProductionOrderQrOver500,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputPallet p
      WHERE p.QrPayload IS NULL OR LEN(p.QrPayload)>500) AS FgOutputPalletQrInvalid,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputCarton ct
      JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
      JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
      LEFT JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ct.HandlingUnitId
      WHERE v.PackageStatus='PRINTED' AND hu.HandlingUnitId IS NULL) AS PrintedFgCartonMissingHu,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputCarton ct
      JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ct.HandlingUnitId
      WHERE LEN(hu.QrPayload)>120) AS FgOutputCartonQrOver120,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputPalletVoucher v
      WHERE v.PackageStatus='PRINTED') AS LegacyPrintedOutputPackages,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine c
      WHERE c.Status='ISSUED') AS LegacyIssuedComponentCombines,
    (SELECT COUNT_BIG(*) FROM MES.FVN_FgLotCombine c
      WHERE c.PrintCount>0) AS LegacyPrintedFgCombines,
    (SELECT COUNT_BIG(*) FROM MES.FVN_FgLotCombine c
      WHERE c.PrintCount>0 AND c.PrintedAtUtc IS NULL) AS FgCombinesWithPrintCountButNoTimestamp;

SELECT
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status<>'VOID') AS ExistingComponentLotCombineLabels,
    (SELECT COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status<>'VOID') AS ExistingFgLotCombineLabels,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputPalletVoucher WHERE PackageStatus='PRINTED') AS PrintedFgOutputPackages;

SELECT SubjectType,SubjectRows
FROM
(
    SELECT N'HU' AS SubjectType,COUNT_BIG(*) AS SubjectRows FROM MES.FVN_HandlingUnit
    UNION ALL SELECT N'COMPONENT_PALLET',COUNT_BIG(*) FROM MES.FVN_ComponentPallet
    UNION ALL SELECT N'PRODUCTION_ORDER_LABEL',COUNT_BIG(*) FROM MES.FVN_ProductionOrderLabel
    UNION ALL SELECT N'FG_OUTPUT_PALLET',COUNT_BIG(*) FROM MES.FVN_ProductionOutputPallet
    UNION ALL SELECT N'COMPONENT_LOT_COMBINE',COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine
    UNION ALL SELECT N'FG_LOT_COMBINE',COUNT_BIG(*) FROM MES.FVN_FgLotCombine
) x;

SELECT
    SUM(CASE WHEN PrintStatus='REQUESTED' THEN 1 ELSE 0 END) AS PendingRequests,
    SUM(CASE WHEN PrintStatus='PRINTED' THEN 1 ELSE 0 END) AS PrintedRows,
    SUM(CASE WHEN PrintStatus='FAILED' THEN 1 ELSE 0 END) AS FailedRows,
    SUM(CASE WHEN PrintStatus='CANCELLED' THEN 1 ELSE 0 END) AS CancelledRows
FROM MES.FVN_HandlingUnitLabelPrint;

SELECT
    x.SiteCode,x.ProposedContainerCode,COUNT_BIG(*) AS LotCount,
    MIN(x.ComponentLotId) AS FirstComponentLotId,MAX(x.ComponentLotId) AS LastComponentLotId
FROM
(
    SELECT DISTINCT c.ComponentLotId,c.SiteCode,
           LEFT(N'TEM-'+c.LotNo+N'-'+CONVERT(nvarchar(10),ISNULL(c.TemNo,0)),80) AS ProposedContainerCode
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentLotLabelHistory h ON h.ComponentLotId=c.ComponentLotId
    WHERE c.Status<>'CANCELLED'
) x
GROUP BY x.SiteCode,x.ProposedContainerCode
HAVING COUNT_BIG(*)>1
ORDER BY x.SiteCode,x.ProposedContainerCode;

SELECT TOP (100)
    c.ComponentLotId,c.SiteCode,c.LotNo,c.TemNo,c.QrPayload,
    LEFT(N'TEM-'+c.LotNo+N'-'+CONVERT(nvarchar(10),ISNULL(c.TemNo,0)),80) AS ProposedContainerCode,
    hu.HandlingUnitId,hu.SiteCode AS HuSite,hu.ContainerCode AS ExistingContainerCode
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentLotLabelHistory old ON old.ComponentLotId=c.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
WHERE c.Status<>'CANCELLED'
  AND hu.HandlingUnitId IS NULL
  AND EXISTS
  (
      SELECT 1 FROM MES.FVN_HandlingUnit h
      WHERE h.SiteCode=c.SiteCode
        AND h.ContainerCode=LEFT(N'TEM-'+c.LotNo+N'-'+CONVERT(nvarchar(10),ISNULL(c.TemNo,0)),80)
        AND h.QrPayload<>c.QrPayload
  )
ORDER BY c.ComponentLotId;

SELECT TOP (100)
    c.ComponentLotId,c.SiteCode,c.LotNo,c.TemNo,c.Status,c.ReceivedQty,c.QrPayload,
    h.LabelHistoryId,h.ActionCode,h.RequestedAtUtc,hu.HandlingUnitId
FROM MES.FVN_ComponentLotLabelHistory h
JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
WHERE hu.HandlingUnitId IS NULL
   OR c.QrPayload IS NULL OR LEN(c.QrPayload)>120
ORDER BY h.RequestedAtUtc DESC,h.LabelHistoryId DESC;

SELECT TOP (100)
    p.ComponentPalletId,p.SiteCode,p.PalletNo,p.QrPayload,
    h.PalletLabelHistoryId,h.ActionCode,h.RequestedAtUtc
FROM MES.FVN_ComponentPalletLabelHistory h
JOIN MES.FVN_ComponentPallet p ON p.ComponentPalletId=h.ComponentPalletId
ORDER BY h.RequestedAtUtc DESC,h.PalletLabelHistoryId DESC;

SELECT TOP (100)
    l.ProductionOrderLabelId,l.ProductionOrderId,l.LabelKind,l.LabelNo,l.QrPayload,
    h.LabelHistoryId,h.ActionCode,h.RequestedAtUtc
FROM MES.FVN_ProductionOrderLabelHistory h
JOIN MES.FVN_ProductionOrderLabel l ON l.ProductionOrderLabelId=h.ProductionOrderLabelId
ORDER BY h.RequestedAtUtc DESC,h.LabelHistoryId DESC;

SELECT
    LabelSubjectType,COUNT_BIG(*) AS PrintRows,
    SUM(CASE WHEN PrintStatus='REQUESTED' THEN 1 ELSE 0 END) AS PendingRows,
    SUM(CASE WHEN PrintStatus='PRINTED' THEN 1 ELSE 0 END) AS PrintedRows
FROM MES.FVN_HandlingUnitLabelPrint
GROUP BY LabelSubjectType
ORDER BY LabelSubjectType;
