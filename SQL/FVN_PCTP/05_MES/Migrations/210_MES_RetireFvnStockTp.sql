/*
 Migration 210 (ban RUT GON, DB moi, KHONG archive du lieu): go bo kien truc ton kho cu
   DROP dbo.FVN_STOCKTP, dbo.vFVN_STOCKTP, trigger TR_FVN_STOCKTP_NoQuantityWrite, synonym tro toi bang/view cu,
   proc dbo.usp_FVN_MaterialLotId_Backfill.
 Du lieu trong dbo.FVN_STOCKTP BI BO (khong copy sang MES.FVN_LegacyArchive_StockTp). Dinh nghia view/trigger/proc/synonym
 van duoc luu vao MES.FVN_LegacyObjectArchive de rollback ra object (bang tro lai RONG).
 KHONG dong cham: dbo.FVN_SlotLot, FVN_StockHistory, MES.*.

 Dieu kien (THROW neu thieu):
   (a) 209, 209A, 209B da ap dung (209B chuyen 6 object sang MES.vw_FVN_FgLotRegister);
   (b) MES.usp_FVN_LegacyInventory_RetirementGate @IgnoreData = 1 khong con BLOCKER (G01 object phu thuoc, G03 khoa ngoai);
   (c) operator xac nhan ung dung C# da cutover bang MOT trong hai cach:
         - cung session:   EXEC sys.sp_set_session_context N'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER', N'1';
         - ben vung (neu session context bi mat do cong cu chay tung ket noi rieng):
                           EXEC MES.usp_FVN_LegacyRetire_Ack;     -- ghi 1 dong vao MES.FVN_LegacyRetireAck, hieu luc moi session
 SQL Server 2016 RTM. NOT EXECUTED: viet tu doc code. Rollback: Rollback/210_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59700, 'Migration 210 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59701, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209')  THROW 59702, 'Migration 209 must be applied before 210.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209A') THROW 59711, 'Migration 209A (gate fix) must be applied before 210.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209B') THROW 59712, 'Migration 209B (canonical register + object rewrite) must be applied before 210.', 1;
IF OBJECT_ID(N'MES.usp_FVN_LegacyInventory_RetirementGate', N'P') IS NULL THROW 59703, 'MES.usp_FVN_LegacyInventory_RetirementGate is missing (migration 209).', 1;
IF OBJECT_ID(N'MES.FVN_LegacyObjectArchive', N'U') IS NULL THROW 59704, 'MES.FVN_LegacyObjectArchive is missing (migration 209).', 1;
GO

/* Xac nhan ben vung (tuy chon). Tao o day de operator goi duoc truoc khi chay phan con lai. */
IF OBJECT_ID(N'MES.FVN_LegacyRetireAck', N'U') IS NULL
    CREATE TABLE MES.FVN_LegacyRetireAck
    (
        AckKey     varchar(60)  NOT NULL CONSTRAINT PK_MES_FVN_LegacyRetireAck PRIMARY KEY,
        AckedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_MES_FVN_LegacyRetireAck_At DEFAULT (SYSUTCDATETIME()),
        AckedBy    sysname      NOT NULL CONSTRAINT DF_MES_FVN_LegacyRetireAck_By DEFAULT (SUSER_SNAME())
    );
GO
/* Khoa ack KHONG chua chuoi 'FVN_STOCKTP' de G02 (quet chuoi trong module) khong bao dong gia.
   DROP + CREATE de ghi de ban cu (neu da tao truoc do voi khoa cu). Hai khoa deu duoc chap nhan khi kiem tra ack. */
IF OBJECT_ID(N'MES.usp_FVN_LegacyRetire_Ack', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_LegacyRetire_Ack;
GO
CREATE PROCEDURE MES.usp_FVN_LegacyRetire_Ack AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_LegacyRetireAck WHERE AckKey = 'LEGACY_STOCK_APP_CUTOVER')
        INSERT MES.FVN_LegacyRetireAck (AckKey) VALUES ('LEGACY_STOCK_APP_CUTOVER');
END;
GO

IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210') RETURN;
IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NULL THROW 59705, 'dbo.FVN_STOCKTP does not exist; nothing to retire. Record 210 manually only after verifying.', 1;

DECLARE @ack bit = CASE WHEN ISNULL(CONVERT(nvarchar(10), SESSION_CONTEXT(N'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER')), N'') = N'1'
                          OR EXISTS (SELECT 1 FROM MES.FVN_LegacyRetireAck WHERE AckKey IN ('LEGACY_STOCK_APP_CUTOVER', 'FVN_STOCKTP_APP_CUTOVER'))
                        THEN 1 ELSE 0 END;
IF @ack = 0
    THROW 59707, 'Application cutover is not acknowledged. Run EXEC MES.usp_FVN_LegacyRetire_Ack; (persistent) or EXEC sys.sp_set_session_context N''FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER'', N''1''; in the SAME session, then rerun.', 1;

DECLARE @Blockers int;
EXEC MES.usp_FVN_LegacyInventory_RetirementGate @BlockerCount = @Blockers OUTPUT, @Quiet = 0, @IgnoreData = 1;
IF @Blockers > 0
    THROW 59708, 'Retirement gate has BLOCKER rows (see the result set above). Fix them, then rerun. Nothing was changed.', 1;
GO

IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210') RETURN;
IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NULL RETURN;
IF NOT (ISNULL(CONVERT(nvarchar(10), SESSION_CONTEXT(N'FVN_STOCKTP_RETIRE_ACK_APP_CUTOVER')), N'') = N'1'
        OR EXISTS (SELECT 1 FROM MES.FVN_LegacyRetireAck WHERE AckKey IN ('LEGACY_STOCK_APP_CUTOVER', 'FVN_STOCKTP_APP_CUTOVER')))
    THROW 59707, 'Application cutover is not acknowledged (second batch).', 1;
DECLARE @Blockers2 int;
EXEC MES.usp_FVN_LegacyInventory_RetirementGate @BlockerCount = @Blockers2 OUTPUT, @Quiet = 1, @IgnoreData = 1;
IF @Blockers2 > 0 THROW 59708, 'Retirement gate has BLOCKER rows. Nothing was changed.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    /* 1. Luu dinh nghia (khong luu du lieu). */
    INSERT MES.FVN_LegacyObjectArchive (MigrationVersion, SchemaName, ObjectName, ObjectType, DefinitionText)
    VALUES ('210', N'dbo', N'FVN_STOCKTP', 'TABLE',
            N'DDL: SQL/FVN_PCTP/05_MES/Migrations/015_PCTP_TpLotSlotAndHistory.sql. Data discarded by design (new database, 210 slim).');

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

    /* 2. Go bo theo thu tu phu thuoc. */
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
    VALUES ('210', N'Retire legacy dbo.FVN_STOCKTP / vFVN_STOCKTP / fence trigger / STOCKTP synonym / MaterialLotId backfill proc (slim: data discarded)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210';
GO
