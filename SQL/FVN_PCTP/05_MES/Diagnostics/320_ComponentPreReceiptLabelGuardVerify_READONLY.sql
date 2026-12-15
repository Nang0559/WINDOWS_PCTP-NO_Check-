/*
 Read-only verification for migration 320.
 Run after applying 320 in FVN_PCTP. Does not mutate data.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61890,N'Chỉ chạy trong FVN_PCTP.',1;

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='320';

SELECT
    OBJECT_ID(N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P') AS EnsureLabelIdentityObjectId,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P'))
                   LIKE N'%61812%' THEN 1 ELSE 0 END AS BlocksUnreceivedComponentLot,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_EnsureLabelIdentity',N'P'))
                   LIKE N'%INSERT MES.FVN_HandlingUnit%' THEN 0 ELSE 1 END AS DoesNotCreateHuAtPrint,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentPO_PalletBuild',N'P'))
                   LIKE N'%61822%' THEN 1 ELSE 0 END AS BlocksLegacyPreReceiptPalletBuild;

SELECT
    COUNT(*) AS ExistingComponentPalletRowsPreserved,
    SUM(CASE WHEN p.CreatedAtUtc IS NOT NULL THEN 1 ELSE 0 END) AS RowsWithCreationEvidence
FROM MES.FVN_ComponentPallet p;

SELECT
    COUNT(*) AS ExistingHuLabelPrintRowsPreserved
FROM MES.FVN_HandlingUnitLabelPrint;
GO
