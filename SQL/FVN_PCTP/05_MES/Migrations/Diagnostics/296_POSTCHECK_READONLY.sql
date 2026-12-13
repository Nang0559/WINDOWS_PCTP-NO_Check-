/*
 Read-only postcheck for migrations 293-296. Run after all four migrations.
 SELECT-only: does not change HU, print history, inventory, labels or migration ledger.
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
SELECT N'FVN_FgLotCombine.PrintQrLegacyUnknown',
       CASE WHEN COL_LENGTH(N'MES.FVN_FgLotCombine',N'PrintQrLegacyUnknown') IS NULL THEN 0 ELSE 1 END
ORDER BY ColumnName;

SELECT LabelSubjectType,PrintPurpose,PrintStatus,COUNT_BIG(*) AS Rows
FROM MES.FVN_HandlingUnitLabelPrint
GROUP BY LabelSubjectType,PrintPurpose,PrintStatus
ORDER BY LabelSubjectType,PrintPurpose,PrintStatus;

SELECT
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotLabelHistory) AS LegacyComponentLotRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='COMPONENT_LOT_LABEL_HISTORY') AS ImportedComponentLotRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentPalletLabelHistory) AS LegacyComponentPalletRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='COMPONENT_PALLET_LABEL_HISTORY') AS ImportedComponentPalletRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOrderLabelHistory) AS LegacyProductionOrderRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='PRODUCTION_ORDER_LABEL_HISTORY') AS ImportedProductionOrderRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputPalletVoucher WHERE PackageStatus='PRINTED') AS LegacyPrintedOutputPackages,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='FG_OUTPUT_PACKAGE_CARTON') AS ImportedFgCartonRows,
    (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE LegacySourceType='FG_OUTPUT_PACKAGE_PALLET') AS ImportedFgPalletRows;

SELECT
    COUNT_BIG(*) AS ReceivedComponentLotsWithHistoryButNoHu
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentLotLabelHistory old ON old.ComponentLotId=c.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=c.QrPayload
WHERE c.ReceivedQty>0 AND hu.HandlingUnitId IS NULL;

SELECT
    COUNT_BIG(*) AS ActiveComponentCombineRows,
    SUM(CASE WHEN p.LabelPrintId IS NULL THEN 1 ELSE 0 END) AS MissingSharedHistory
FROM MES.FVN_ComponentLotCombine g
LEFT JOIN MES.FVN_HandlingUnitLabelPrint p
  ON p.LabelSubjectType='COMPONENT_LOT_COMBINE'
 AND p.LabelSubjectId=g.ComponentLotCombineId
WHERE g.Status<>'VOID';

SELECT
    COUNT_BIG(*) AS ActiveFgCombineRows,
    SUM(CASE WHEN g.PrintQrPayload IS NULL THEN 1 ELSE 0 END) AS MissingPrintQrAlias,
    SUM(CASE WHEN g.PrintQrLegacyUnknown=1 THEN 1 ELSE 0 END) AS LegacyUnknownNotYetReconciled,
    SUM(CASE WHEN p.LabelPrintId IS NULL AND g.PrintQrPayload IS NOT NULL THEN 1 ELSE 0 END) AS MissingSharedHistoryAfterAlias
FROM MES.FVN_FgLotCombine g
LEFT JOIN MES.FVN_HandlingUnitLabelPrint p
  ON p.LabelSubjectType='FG_LOT_COMBINE'
 AND p.LabelSubjectId=g.FgLotCombineId
WHERE g.Status<>'VOID';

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
    PrintQrPayload,COUNT_BIG(*) AS DuplicateAliases
FROM MES.FVN_FgLotCombine
WHERE PrintQrPayload IS NOT NULL
GROUP BY PrintQrPayload
HAVING COUNT_BIG(*)>1;
