/*
 088: quyen rieng cho tiep nhan / quarantine / xu ly linh kien NG tai kho PART.
 Tach khoi MES.COMPONENT_ISSUE (cap PART -> WIP) va MES.COMPONENT_DEMAND (yeu cau linh kien) de co the cap cho
 nhan vien kho/QC khac nhau. Actions dung catalog san co: CREATE (mo phieu NG), CONFIRM (nhan quarantine / scrap truy vet),
 APPROVE (tra NCC / scrap / nha dung lai). Gan quyen cho vai tro qua man hinh quan ly vai tro; khong tu cap cho ai.
 Ap dung sau 192 trong FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59890, 'Migration 192A may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '192')
    THROW 59891, 'Migration 192 must be applied before 192A.', 1;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NULL THROW 59892, 'SEC.FunctionCatalog is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '192A') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF NOT EXISTS (SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.COMPONENT_NG_RECEIVE')
        INSERT SEC.FunctionCatalog (FunctionCode, ModuleCode, FunctionName, SortOrder)
        VALUES ('MES.COMPONENT_NG_RECEIVE', 'MES', N'Tiếp nhận, quarantine và xử lý linh kiện NG tại PART', 85);
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('192A', N'RBAC function MES.COMPONENT_NG_RECEIVE for component NG quarantine/disposition');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT FunctionCode, FunctionName FROM SEC.FunctionCatalog WHERE FunctionCode = 'MES.COMPONENT_NG_RECEIVE';
GO
