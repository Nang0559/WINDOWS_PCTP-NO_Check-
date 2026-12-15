/*
 Read-only verification for migration 319.
 Run after applying 319 in FVN_PCTP. No data is changed.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61990,N'Chỉ chạy trong FVN_PCTP.',1;

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='319';

SELECT
    COL_LENGTH(N'MES.FVN_ProductionOutputDistribution',N'HandedOverAtUtc') AS HandoverTimestampColumn,
    COL_LENGTH(N'MES.FVN_ProductionOutputDistribution',N'HandedOverBy') AS HandoverActorColumn,
    OBJECT_ID(N'MES.TR_FVN_OutputVoucher_RequireHandover',N'TR') AS HandoverInsertTrigger,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageState',N'P'))
                   LIKE N'%61841%' THEN 1 ELSE 0 END AS PrintRequiresHandover;

SELECT
    COUNT(*) AS RecordedDistributions,
    SUM(CASE WHEN d.HandedOverAtUtc IS NOT NULL THEN 1 ELSE 0 END) AS ConfirmedHandovers,
    SUM(CASE WHEN d.HandedOverAtUtc IS NULL THEN 1 ELSE 0 END) AS AwaitingHandover
FROM MES.FVN_ProductionOutputDistribution d
WHERE d.Status='RECORDED';

SELECT
    COUNT(*) AS PackagesWithoutDistributionHandover
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
WHERE d.Status='RECORDED' AND d.HandedOverAtUtc IS NULL;

SELECT
    COUNT(*) AS PackagesMissingVoucherHandover
FROM MES.FVN_ProductionOutputPalletVoucher v
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
WHERE d.Status='RECORDED' AND d.HandedOverAtUtc IS NOT NULL
  AND (v.HandedOverAtUtc IS NULL OR v.HandedOverBy IS NULL);
GO
