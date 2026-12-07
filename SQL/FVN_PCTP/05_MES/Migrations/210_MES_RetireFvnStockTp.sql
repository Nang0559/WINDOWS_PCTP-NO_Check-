/*
 Migration 210: GO BO kien truc ton kho cu - archive roi DROP dbo.FVN_STOCKTP, dbo.vFVN_STOCKTP, trigger 199, synonym dbo.STOCKTP,
 va proc mot lan dbo.usp_FVN_MaterialLotId_Backfill.   *** PHA HUY - CO CHU Y DE KHONG CHAY SOM ***

 Migration nay TU CHOI chay (THROW) cho toi khi ca ba dieu kien deu dung:
   (a) migration 209 da ap dung;
   (b) MES.usp_FVN_LegacyInventory_RetirementGate khong con BLOCKER nao (object SQL / FK / MaterialLotId NULL / SLCONLAITMP);
   (c) operator xac nhan phia ung dung da cutover, trong CHINH session chay migration:
         EXEC sys.sp_set_session_context N'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER', N'1';
       (CI canonical-stock-legacy-growth: 0 tham chieu van hanh toi FVN_STOCKTP/vFVN_STOCKTP trong C#; build + QC + SQL integration xanh;
        da chay thu tren ban sao co du lieu that.)

 Hanh dong (1 transaction):
   1. SELECT * INTO MES.FVN_LegacyArchive_StockTp tu dbo.FVN_STOCKTP va doi chieu so dong.
   2. Luu dinh nghia trigger / view / proc / synonym vao MES.FVN_LegacyObjectArchive (migration 209).
   3. DROP TRIGGER dbo.TR_FVN_STOCKTP_NoQuantityWrite, DROP SYNONYM tro toi bang/view cu, DROP VIEW dbo.vFVN_STOCKTP,
      DROP PROCEDURE dbo.usp_FVN_MaterialLotId_Backfill, DROP TABLE dbo.FVN_STOCKTP.
 KHONG dong cham: dbo.FVN_SlotLot (con la ban chieu vi tri vat ly - quyet dinh rieng), FVN_StockHistory, MES.* , bang archive.
 Bang archive MES.FVN_LegacyArchive_StockTp KHONG tu xoa: giu toi khi nghiem thu xong, sau do xoa thu cong.

 SQL Server 2016 RTM. NOT EXECUTED: viet tu doc code, chua co SQL Server de chay. Rollback: Rollback/210_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59700, 'Migration 210 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59701, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209') THROW 59702, 'Migration 209 must be applied before 210.', 1;
IF OBJECT_ID(N'MES.usp_FVN_LegacyInventory_RetirementGate', N'P') IS NULL THROW 59703, 'MES.usp_FVN_LegacyInventory_RetirementGate is missing (migration 209).', 1;
IF OBJECT_ID(N'MES.FVN_LegacyObjectArchive', N'U') IS NULL THROW 59704, 'MES.FVN_LegacyObjectArchive is missing (migration 209).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210') RETURN;
IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NULL THROW 59705, 'dbo.FVN_STOCKTP does not exist; nothing to retire. Record 210 manually only after verifying the archive.', 1;
IF OBJECT_ID(N'MES.FVN_LegacyArchive_StockTp', N'U') IS NOT NULL THROW 59706, 'MES.FVN_LegacyArchive_StockTp already exists; resolve the previous attempt before retrying.', 1;

IF ISNULL(CONVERT(nvarchar(10), SESSION_CONTEXT(N'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER')), N'') <> N'1'
    THROW 59707, 'Application cutover is not acknowledged. Run: EXEC sys.sp_set_session_context N''FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER'', N''1''; in the SAME session after the C# cutover is verified.', 1;

DECLARE @Blockers int;
EXEC MES.usp_FVN_LegacyInventory_RetirementGate @BlockerCount = @Blockers OUTPUT, @Quiet = 0;   -- in danh sach cho operator
IF @Blockers > 0
    THROW 59708, 'Retirement gate has BLOCKER rows (see the result set above). Fix them, then rerun. Nothing was changed.', 1;
GO

/* Chay trong cung session/ket noi voi batch tren (SESSION_CONTEXT la theo session, khong theo batch). */
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210') RETURN;
IF ISNULL(CONVERT(nvarchar(10), SESSION_CONTEXT(N'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER')), N'') <> N'1'
    THROW 59707, 'Application cutover is not acknowledged in this session.', 1;
DECLARE @Blockers2 int;
EXEC MES.usp_FVN_LegacyInventory_RetirementGate @BlockerCount = @Blockers2 OUTPUT, @Quiet = 1;
IF @Blockers2 > 0 THROW 59708, 'Retirement gate has BLOCKER rows. Nothing was changed.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    /* 1. Archive du lieu va doi chieu. */
    EXEC (N'SELECT * INTO MES.FVN_LegacyArchive_StockTp FROM dbo.FVN_STOCKTP;');
    DECLARE @src bigint, @arc bigint;
    SELECT @src = COUNT_BIG(*) FROM dbo.FVN_STOCKTP;
    SELECT @arc = COUNT_BIG(*) FROM MES.FVN_LegacyArchive_StockTp;
    IF @src <> @arc THROW 59710, 'Archive row count does not match dbo.FVN_STOCKTP. Rolled back.', 1;

    /* 2. Archive dinh nghia. Bang: DDL goc nam o migration 015; du lieu o MES.FVN_LegacyArchive_StockTp. */
    INSERT MES.FVN_LegacyObjectArchive (MigrationVersion, SchemaName, ObjectName, ObjectType, DefinitionText)
    VALUES ('210', N'dbo', N'FVN_STOCKTP', 'TABLE',
            N'DDL: SQL/FVN_PCTP/05_MES/Migrations/015_PCTP_TpLotSlotAndHistory.sql. Data: MES.FVN_LegacyArchive_StockTp (' + CONVERT(nvarchar(20), @src) + N' rows).');

    INSERT MES.FVN_LegacyObjectArchive (MigrationVersion, SchemaName, ObjectName, ObjectType, DefinitionText)
    SELECT '210', N'dbo', N'vFVN_STOCKTP', 'VIEW', OBJECT_DEFINITION(OBJECT_ID(N'dbo.vFVN_STOCKTP', N'V'))
    WHERE OBJECT_ID(N'dbo.vFVN_STOCKTP', N'V') IS NOT NULL;

    INSERT MES.FVN_LegacyObjectArchive (MigrationVersion, SchemaName, ObjectName, ObjectType, DefinitionText)
    SELECT '210', N'dbo', N'TR_FVN_STOCKTP_NoQuantityWrite', 'TRIGGER', OBJECT_DEFINITION(OBJECT_ID(N'dbo.TR_FVN_STOCKTP_NoQuantityWrite', N'TR'))
    WHERE OBJECT_ID(N'dbo.TR_FVN_STOCKTP_NoQuantityWrite', N'TR') IS NOT NULL;

    INSERT MES.FVN_LegacyObjectArchive (MigrationVersion, SchemaName, ObjectName, ObjectType, DefinitionText)
    SELECT '210', N'dbo', N'usp_FVN_MaterialLotId_Backfill', 'PROCEDURE', OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_MaterialLotId_Backfill', N'P'))
    WHERE OBJECT_ID(N'dbo.usp_FVN_MaterialLotId_Backfill', N'P') IS NOT NULL;

    INSERT MES.FVN_LegacyObjectArchive (MigrationVersion, SchemaName, ObjectName, ObjectType, DefinitionText)
    SELECT '210', SCHEMA_NAME(s.schema_id), s.name, 'SYNONYM',
           N'CREATE SYNONYM ' + QUOTENAME(SCHEMA_NAME(s.schema_id)) + N'.' + QUOTENAME(s.name) + N' FOR ' + s.base_object_name + N';'
    FROM sys.synonyms AS s
    WHERE REPLACE(REPLACE(s.base_object_name, N'[', N''), N']', N'') IN (N'dbo.FVN_STOCKTP', N'dbo.vFVN_STOCKTP');

    /* 3. Go bo theo thu tu phu thuoc. */
    IF OBJECT_ID(N'dbo.TR_FVN_STOCKTP_NoQuantityWrite', N'TR') IS NOT NULL DROP TRIGGER dbo.TR_FVN_STOCKTP_NoQuantityWrite;

    DECLARE @syn nvarchar(400), @sql nvarchar(600);
    DECLARE syn_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT QUOTENAME(SCHEMA_NAME(s.schema_id)) + N'.' + QUOTENAME(s.name)
        FROM sys.synonyms AS s
        WHERE REPLACE(REPLACE(s.base_object_name, N'[', N''), N']', N'') IN (N'dbo.FVN_STOCKTP', N'dbo.vFVN_STOCKTP');
    OPEN syn_cur;
    FETCH NEXT FROM syn_cur INTO @syn;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = N'DROP SYNONYM ' + @syn + N';';
        EXEC sys.sp_executesql @sql;
        FETCH NEXT FROM syn_cur INTO @syn;
    END;
    CLOSE syn_cur; DEALLOCATE syn_cur;

    IF OBJECT_ID(N'dbo.vFVN_STOCKTP', N'V') IS NOT NULL DROP VIEW dbo.vFVN_STOCKTP;
    IF OBJECT_ID(N'dbo.usp_FVN_MaterialLotId_Backfill', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_MaterialLotId_Backfill;
    DROP TABLE dbo.FVN_STOCKTP;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('210', N'Retire legacy dbo.FVN_STOCKTP / vFVN_STOCKTP / fence trigger / STOCKTP synonym / MaterialLotId backfill proc (archived in MES.FVN_LegacyArchive_StockTp + MES.FVN_LegacyObjectArchive)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210';
GO
