/* Rollback of migration 215: restores LabelLog / PalletLabelLog without @ClaimToken, drops the claim objects. Grants made to MES_Operator on the 211 objects are kept. Run in FVN_PCTP. NOT EXECUTED. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 59765,N'Rollback 215 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='215') THROW 59766,N'Migration 215 chưa được áp dụng.',1;
GO
/* Re-run the ALTER PROCEDURE blocks of 062 (usp_FVN_ComponentPO_LabelLog) and 063 (usp_FVN_ComponentPO_PalletLabelLog) here to drop @ClaimToken. */
IF OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Reserve',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLabel_Reserve;
IF OBJECT_ID(N'MES.usp_FVN_ComponentLabel_Release',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLabel_Release;
IF OBJECT_ID(N'MES.FVN_ComponentLabelClaim',N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentLabelClaim;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='215';
GO
