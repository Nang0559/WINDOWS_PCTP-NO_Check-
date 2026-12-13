/* Read-only precheck for migration 298. No writes. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' BEGIN SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue; RETURN; END;
SELECT N'297_APPLIED' AS CheckName,CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297') THEN N'OK' ELSE N'MISSING' END AS Result;
SELECT N'LIFECYCLE_STATE_COUNT' AS CheckName,LifecycleState,COUNT_BIG(*) AS HuCount FROM MES.FVN_HandlingUnitLifecycle GROUP BY LifecycleState;
SELECT N'LEGACY_FG_CARTON_RECEIPT_PICTURE' AS CheckName,v.PackageStatus,d.Status AS DistributionStatus,h.HandlingUnitStatus,COUNT_BIG(*) AS CartonCount
FROM MES.FVN_ProductionOutputCarton ct
JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=ct.HandlingUnitId
GROUP BY v.PackageStatus,d.Status,h.HandlingUnitStatus ORDER BY v.PackageStatus,d.Status,h.HandlingUnitStatus;
SELECT N'HU_BY_PHYSICAL_STATUS' AS CheckName,HandlingUnitStatus,COUNT_BIG(*) AS HuCount FROM MES.FVN_HandlingUnit GROUP BY HandlingUnitStatus;
SELECT N'LEGACY_OPEN_COMBINE_DOCS' AS CheckName,N'FVN_ComponentLotCombine' AS SourceTable,COUNT_BIG(*) AS OpenCount FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN'
UNION ALL SELECT N'LEGACY_OPEN_COMBINE_DOCS',N'FVN_FgLotCombine',COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status='OPEN'
UNION ALL SELECT N'LEGACY_OPEN_COMBINE_DOCS',N'FVN_HandlingUnitSplitMerge',COUNT_BIG(*) FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN';
