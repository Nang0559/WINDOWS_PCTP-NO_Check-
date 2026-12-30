/* Phase 1 (khong pha vo): khoa MachineCode4 = DepartmentCode va them view ten moi.
   Yeu cau 439 da ap. Kiem tra so 440 chua bi dung. CHUA CHAY. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64540,'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 64541,'Session dang co transaction mo.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='439') THROW 64542,'Ap 439 truoc.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='440' AND MigrationName<>N'LOT DepartmentCode4 phase 1')
 THROW 64543,'So 440 da duoc dung.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionLotMachineCodeMap WHERE MachineCode4<>DepartmentCode)
 THROW 64544,'Con mapping khac DepartmentCode.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 IF OBJECT_ID(N'MES.CK_FVN_ProductionLotMachineCodeMap_IsDept',N'C') IS NULL
  ALTER TABLE MES.FVN_ProductionLotMachineCodeMap WITH CHECK
   ADD CONSTRAINT CK_FVN_ProductionLotMachineCodeMap_IsDept CHECK(MachineCode4=DepartmentCode);
 IF OBJECT_ID(N'MES.vw_FVN_ProductionLotDepartmentScope',N'V') IS NULL
  EXEC(N'CREATE VIEW MES.vw_FVN_ProductionLotDepartmentScope AS
   SELECT SiteCode,LotLineCode,DepartmentCode,MachineCode4 AS DepartmentCode4,IsActive
   FROM MES.FVN_ProductionLotMachineCodeMap;');
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='440')
  INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('440',N'LOT DepartmentCode4 phase 1');
 COMMIT;
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
