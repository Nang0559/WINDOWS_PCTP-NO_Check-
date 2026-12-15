/*
 Read-only precheck for migration 313 (ALLOW_FG scoped gate).
 Does not alter schema, procedures, feature flags, reader statuses, or HU data.
 Run in FVN_PCTP before 313. SQL Server 2016.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61370,N'Precheck 313 chỉ chạy trong FVN_PCTP.',1;

SELECT 'PrerequisiteLedger' AS CheckName,
       CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
              AND EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308')
              AND EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='312')
            THEN 'PASS' ELSE 'BLOCK' END AS Result;

SELECT FlagCode,FlagValue,
       CASE WHEN FlagCode='MULTILOT_HU_MODE' AND FlagValue='BLOCK' THEN 'PASS'
            WHEN FlagCode='MULTILOT_HU_MODE' THEN 'BLOCK - return to BLOCK before 313'
            ELSE 'INFO' END AS Result
FROM MES.FVN_HandlingUnitFeatureFlag
WHERE FlagCode IN('MULTILOT_HU_MODE','LEGACY_HU_TRANSFORM_MODE');

SELECT ReaderName,ReaderGroup,Status,Evidence,
       CASE WHEN ReaderName IN
        (N'MES.vw_FVN_HandlingUnitLabel',
         N'MES.vw_FVN_ProductionOutputPackagePrint',
         N'MES.vw_FVN_FgCartonBalance',
         N'MES.vw_FVN_ProductionOutputReceiptStatus',
         N'MES.usp_FVN_ProductionOutput_ReceiptClaim',
         N'MES.usp_FVN_Delivery_Confirm',
         N'PCTP.Modules.MesPlanning.UI.FormHandlingUnitPacking (C#)',
         N'MES.tr_FVN_HUContent_Guard',
         N'MES.usp_FVN_HandlingUnitOperation_AddLine',
         N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',
         N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',
         N'MES.usp_FVN_HandlingUnitOperation_Post',
         N'MES.usp_FVN_HandlingUnitOperation_Cancel',
         N'MES.usp_FVN_HandlingUnit_Phase1Activate',
         N'MES.usp_FVN_HandlingUnit_Transition',
         N'MES.vw_FVN_HandlingUnitInventoryReconciliation',
         N'MES.vw_FVN_HandlingUnitLegacyEvidence')
       THEN 'FG (313 classification)' ELSE 'NON_FG (313 classification)' END AS ProposedScope
FROM MES.FVN_HandlingUnitMultiLotReader
ORDER BY ReaderGroup,ReaderName;

DECLARE @Trg nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUContent_Guard',N'TR')),
        @AddLine nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P')),
        @AddOutput nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',N'P')),
        @ReaderSet nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_MultiLotReaderSet',N'P'));
SELECT 'ModuleAnchors' AS CheckName,
       CASE WHEN @Trg IS NOT NULL
                 AND CHARINDEX(N'MULTILOT_HU_MODE',@Trg)>0
                 AND CHARINDEX(N'THROW 59714',@Trg)>0
                 AND @AddLine IS NOT NULL
                 AND CHARINDEX(N'Chỉ được thêm dòng khi chứng từ còn DRAFT.',@AddLine)>0
                 AND @AddOutput IS NOT NULL
                 AND CHARINDEX(N'MULTILOT_HU_MODE',@AddOutput)>0
                 AND CHARINDEX(N'@LotType=''FG'' AND @Registered IS NULL',@AddOutput)>0
                 AND @ReaderSet IS NOT NULL
                 AND CHARINDEX(N'@ReaderName nvarchar(200)',@ReaderSet)>0
            THEN 'PASS' ELSE 'BLOCK - review live module definitions' END AS Result,
       CASE WHEN @Trg IS NULL THEN 0 ELSE LEN(@Trg) END AS TriggerDefinitionLength,
       CASE WHEN @AddLine IS NULL THEN 0 ELSE LEN(@AddLine) END AS AddLineDefinitionLength,
       CASE WHEN @AddOutput IS NULL THEN 0 ELSE LEN(@AddOutput) END AS AddOutputLotDefinitionLength,
       CASE WHEN @ReaderSet IS NULL THEN 0 ELSE LEN(@ReaderSet) END AS ReaderSetDefinitionLength;

SELECT 'ReaderRegistryCounts' AS CheckName,ReaderGroup,Status,COUNT(*) AS ReaderCount
FROM MES.FVN_HandlingUnitMultiLotReader
GROUP BY ReaderGroup,Status
ORDER BY ReaderGroup,Status;

SELECT 'ExistingMultiLotHUs' AS CheckName,COUNT(*) AS HuCount
FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) x;

SELECT 'Phase1Status' AS CheckName,PhaseStatus,CutoverAtUtc,CutoverBy
FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
GO
