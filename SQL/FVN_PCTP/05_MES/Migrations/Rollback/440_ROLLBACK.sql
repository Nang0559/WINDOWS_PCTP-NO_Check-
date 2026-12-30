/* Rollback C# ve ban cu TRUOC khi chay. CHUA CHAY. */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64550,'Sai database.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.vw_FVN_ProductionLotDepartmentScope',N'V') IS NOT NULL
 DROP VIEW MES.vw_FVN_ProductionLotDepartmentScope;
IF OBJECT_ID(N'MES.CK_FVN_ProductionLotMachineCodeMap_IsDept',N'C') IS NOT NULL
 ALTER TABLE MES.FVN_ProductionLotMachineCodeMap DROP CONSTRAINT CK_FVN_ProductionLotMachineCodeMap_IsDept;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='440' AND MigrationName=N'LOT DepartmentCode4 phase 1';
COMMIT;
