/*
 Read-only postcheck for migrations 293-296. Run after 296 is applied.
 SELECT-only: no data, QR, inventory, print history or migration-ledger changes.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue,N'FVN_PCTP' AS ExpectedValue;
    RETURN;
END;

SELECT v.MigrationVersion,
       CASE WHEN m.MigrationVersion IS NULL THEN 0 ELSE 1 END AS IsApplied
FROM (VALUES('293'),('294'),('295'),('296')) v(MigrationVersion)
LEFT JOIN MES.FVN_SchemaMigration m ON m.MigrationVersion=v.MigrationVersion
ORDER BY v.MigrationVersion;

SELECT v.ObjectName,
       CASE WHEN OBJECT_ID(v.ObjectName,v.ObjectType) IS NULL THEN 0 ELSE 1 END AS IsPresent
FROM (VALUES
 (N'MES.usp_FVN_HandlingUnit_LabelPrintRequest',N'P'),
 (N'MES.usp_FVN_HandlingUnit_LabelPrintComplete',N'P'),
 (N'MES.usp_FVN_HandlingUnit_LabelPrintHistory',N'P'),
 (N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P'),
 (N'MES.usp_FVN_LabelPrint_Request',N'P'),
 (N'MES.usp_FVN_LabelPrint_History',N'P'),
 (N'MES.usp_FVN_LabelPrint_HistoryByQr',N'P'),
 (N'MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine',N'P'),
 (N'MES.usp_FVN_FgLotCombine_SetPrintQr',N'P'),
 (N'MES.usp_FVN_ComponentPO_PalletData',N'P'),
 (N'MES.usp_FVN_ProductionOrder_LabelData',N'P'),
 (N'MES.usp_FVN_ComponentLabel_Reserve',N'P')
) v(ObjectName,ObjectType)
ORDER BY v.ObjectName;

SELECT v.ColumnName,
       CASE WHEN COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',v.ColumnName) IS NULL THEN 0 ELSE 1 END AS IsPresent
FROM (VALUES
 (N'LabelSubjectType'),(N'LabelSubjectId'),(N'ReprintNote'),
 (N'LegacySourceType'),(N'LegacySourceId'),(N'QrPayloadHash')
) v(ColumnName)
UNION ALL
SELECT N'FVN_FgLotCombine.PrintQrPayload',
       CASE WHEN COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayload') IS NULL THEN 0 ELSE 1 END
UNION ALL
SELECT N'FVN_FgLotCombine.PrintQrPayloadHash',
       CASE WHEN COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrPayloadHash') IS NULL THEN 0 ELSE 1 END
ORDER BY ColumnName;

SELECT LabelSubjectType,PrintPurpose,PrintStatus,COUNT_BIG(*) AS Rows
FROM MES.FVN_HandlingUnitLabelPrint
GROUP BY LabelSubjectType,PrintPurpose,PrintStatus
ORDER BY LabelSubjectType,PrintPurpose,PrintStatus;

SELECT i.name AS IndexName,i.is_unique,i.is_disabled
FROM sys.indexes i
WHERE i.object_id=OBJECT_ID(N'MES.FVN_FgLotCombine')
  AND i.name=N'UX_FVN_FgLotCombine_PrintQrPayloadHash';

SELECT
    SUM(x.InvalidLegacyUnknownDisposition) AS InvalidLegacyUnknownDispositionRows,
    SUM(x.ReprintMissingPriorPrintLink) AS ReprintsMissingPriorPrintLink
FROM
(
    SELECT
        CASE
            WHEN p.PreviousLabelDisposition='LEGACY_UNKNOWN'
             AND p.LegacySourceType IS NULL THEN CONVERT(bigint,1)
            ELSE CONVERT(bigint,0)
        END AS InvalidLegacyUnknownDisposition,
        CASE
            WHEN p.PrintPurpose='REPRINT'
             AND p.ReplacesLabelPrintId IS NULL
             AND EXISTS
             (
                 SELECT 1
                 FROM MES.FVN_HandlingUnitLabelPrint prior
                 WHERE prior.LabelSubjectType=p.LabelSubjectType
                   AND prior.LabelSubjectId=p.LabelSubjectId
                   AND prior.QrPayloadSnapshot=p.QrPayloadSnapshot
                   AND prior.PrintStatus='PRINTED'
             ) THEN CONVERT(bigint,1)
            ELSE CONVERT(bigint,0)
        END AS ReprintMissingPriorPrintLink
    FROM MES.FVN_HandlingUnitLabelPrint p
) x;

SELECT
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotLabelHistory h
       JOIN MES.FVN_ComponentLot c ON c.ComponentLotId=h.ComponentLotId
       JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload) AS LegacyComponentLotRowsWithHu,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='COMPONENT_LOT_HISTORY') AS ImportedComponentLotRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentPalletLabelHistory) AS LegacyComponentPalletRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='COMPONENT_PALLET_HISTORY') AS ImportedComponentPalletRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOrderLabelHistory) AS LegacyProductionOrderRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='PRODUCTION_ORDER_LABEL_HISTORY') AS ImportedProductionOrderRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status='ISSUED') AS IssuedComponentCombines,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='COMPONENT_LOT_COMBINE_ISSUED') AS ImportedIssuedComponentCombines,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputPallet p
       JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
      WHERE v.PackageStatus='PRINTED') AS LegacyPrintedFgPallets,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='FG_OUTPUT_PALLET_STATUS') AS ImportedFgPallets,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputCarton ct
       JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
       JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
      WHERE v.PackageStatus='PRINTED') AS LegacyPrintedFgCartons,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='FG_OUTPUT_CARTON_STATUS') AS ImportedFgCartons,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='FG_LOT_COMBINE_LEGACY') AS ImportedFgLotCombineLegacyRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='OPERATOR_ATTESTED_COMPONENT_COMBINE') AS OperatorAttestedComponentCombines;

SELECT COUNT_BIG(*) AS ReceivedOrCancelledComponentLotsWithHistoryButNoHu
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentLotLabelHistory old ON old.ComponentLotId=c.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
WHERE hu.HandlingUnitId IS NULL
  AND (ISNULL(c.ReceivedQty,0)>0 OR c.Status='CANCELLED');

SELECT COUNT_BIG(*) AS PendingRequests
FROM MES.FVN_HandlingUnitLabelPrint
WHERE PrintStatus='REQUESTED';

SELECT
    LabelSubjectType,LabelSubjectId,COUNT_BIG(*) AS SuccessfulOriginalRows
FROM MES.FVN_HandlingUnitLabelPrint
WHERE PrintPurpose='ORIGINAL' AND PrintStatus='PRINTED'
GROUP BY LabelSubjectType,LabelSubjectId
HAVING COUNT_BIG(*)>1
ORDER BY LabelSubjectType,LabelSubjectId;

SELECT
    PrintQrPayload,COUNT_BIG(*) AS DuplicateFgCombineAliases
FROM MES.FVN_FgLotCombine
WHERE PrintQrPayload IS NOT NULL
GROUP BY PrintQrPayload
HAVING COUNT_BIG(*)>1;

SELECT
    p.LabelPrintId,p.LabelSubjectType,p.LabelSubjectId,p.PrintPurpose,p.PrintStatus,
    p.ReprintReason,p.PreviousLabelDisposition,p.LabelTemplateCode,p.LabelTemplateVersion,
    p.LegacySourceType,p.LegacySourceId,p.RequestedAtUtc,p.PrintedAtUtc
FROM MES.FVN_HandlingUnitLabelPrint p
WHERE p.LegacySourceType IS NOT NULL
ORDER BY p.RequestedAtUtc DESC,p.LabelPrintId DESC;
