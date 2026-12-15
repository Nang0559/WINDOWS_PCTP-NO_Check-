/*
 Migration 209: ha tang go bo kien truc ton kho cu (dbo.FVN_STOCKTP) - CHI THEM, KHONG PHA HUY.

 Boi canh (commit a246100 nhanh fix/customer-label-scan-routing): ton kho da nam o MES.FVN_InventoryBalance + MES.FVN_InventoryTransaction.
 dbo.FVN_STOCKTP chi con la "so dang ky LOT" (SLNHAP, SLSX, SATUS, ...) va dbo.vFVN_STOCKTP doc SLCONLAI tu so cai MES.
 Nhung van con object SQL va code C# tham chieu bang nay, nen KHONG the DROP ngay. Migration nay chuan bi cho viec go bo:

   1. MES.FVN_LegacyObjectArchive : noi luu dinh nghia (view/proc/trigger/synonym) truoc khi migration 210 go bo -> co the khoi phuc.
   2. MES.usp_FVN_LegacyInventory_RetirementGate : thu tuc CHI DOC, liet ke moi "blocker" o phia SQL
        G01 BLOCKER : object SQL con phu thuoc dbo.FVN_STOCKTP / dbo.vFVN_STOCKTP (sys.sql_expression_dependencies)
        G02 WARNING : module co chua chuoi FVN_STOCKTP nhung khong co dependency theo doi (dynamic SQL / comment)
        G03 BLOCKER : khoa ngoai tro toi FVN_STOCKTP
        G04 INFO    : synonym tro toi FVN_STOCKTP / vFVN_STOCKTP (se bi 210 go)
        G05 BLOCKER : dong FVN_STOCKTP chua co MaterialLotId (vFVN_STOCKTP.SLCONLAI = NULL)
        G06 INFO    : dong FVN_STOCKTP co SLCONLAI <> 0 (khong phai nguon ton; se duoc archive)
        G07 BLOCKER : dong con SLCONLAITMP <> 0 (ton tam YMVN chua chuyen sang reservation tren so cai)
        G08 WARNING : dong da nhap (SLNHAP > 0) nhung khong co PROD_RECEIPT/NHAP_TP tren so cai -> lich su chi con o bang
        G09 INFO    : tong so dong se duoc archive
        G10 INFO    : proc legacy con duoc goi gan day (sys.dm_exec_procedure_stats, reset khi restart)
        G90 MANUAL  : dieu kien phia C# khong the kiem tra tu SQL (xem 210)
   3. Khong sua object nao dang chay. Khong sua du lieu.

 Doc lap voi 199-208 ngoai yeu cau 135 + 202. SQL Server 2016 RTM (khong dung CREATE OR ALTER / STRING_AGG).
 NOT EXECUTED: viet tu doc code, chua co SQL Server de chay. Chay tren ban sao truoc.
 Rollback: Rollback/209_ROLLBACK.sql
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59600, 'Migration 209 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59601, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '135') THROW 59602, 'Migration 135 must be applied before 209.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '202') THROW 59603, 'Migration 202 must be applied before 209.', 1;
IF OBJECT_ID(N'MES.FVN_InventoryTransaction', N'U') IS NULL THROW 59604, 'MES.FVN_InventoryTransaction is missing.', 1;
GO

/* 1. Kho luu dinh nghia object bi go bo (dung de khoi phuc). */
IF OBJECT_ID(N'MES.FVN_LegacyObjectArchive', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_LegacyObjectArchive
    (
        ArchiveId        bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_MES_FVN_LegacyObjectArchive PRIMARY KEY,
        MigrationVersion varchar(20)  NOT NULL,
        SchemaName       sysname      NOT NULL,
        ObjectName       sysname      NOT NULL,
        ObjectType       varchar(20)  NOT NULL,   -- TABLE | VIEW | PROCEDURE | TRIGGER | SYNONYM
        DefinitionText   nvarchar(max) NULL,
        ArchivedAtUtc    datetime2(3) NOT NULL CONSTRAINT DF_MES_FVN_LegacyObjectArchive_At DEFAULT (SYSUTCDATETIME()),
        ArchivedBy       sysname      NOT NULL CONSTRAINT DF_MES_FVN_LegacyObjectArchive_By DEFAULT (SUSER_SNAME()),
        CONSTRAINT CK_MES_FVN_LegacyObjectArchive_Type CHECK (ObjectType IN ('TABLE','VIEW','PROCEDURE','TRIGGER','SYNONYM','FUNCTION'))
    );
    CREATE INDEX IX_MES_FVN_LegacyObjectArchive_Object
        ON MES.FVN_LegacyObjectArchive (SchemaName, ObjectName, ArchivedAtUtc);
END;
GO

/* 2. Cong kiem tra phia SQL (chi doc). Bang/view cu duoc tham chieu qua dynamic SQL de proc van compile sau khi 210 go bang. */
IF OBJECT_ID(N'MES.usp_FVN_LegacyInventory_RetirementGate', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_LegacyInventory_RetirementGate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_LegacyInventory_RetirementGate
    @BlockerCount int = NULL OUTPUT,
    @Quiet        bit = 0,
    @IgnoreData   bit = 0      -- 1 = bo qua G05-G09 (kiem tra du lieu cu): dung khi DB moi, du lieu FVN_STOCKTP se bi bo
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #g
    (
        Seq        int IDENTITY(1,1) NOT NULL PRIMARY KEY,
        GateCode   varchar(8)     NOT NULL,
        Severity   varchar(8)     NOT NULL,      -- BLOCKER | WARNING | MANUAL | INFO
        ObjectName nvarchar(300)  NULL,
        Detail     nvarchar(1000) NOT NULL
    );

    DECLARE @Targets TABLE (ObjId int NOT NULL PRIMARY KEY, FullName nvarchar(300) NOT NULL);
    INSERT @Targets (ObjId, FullName)
    SELECT OBJECT_ID(v.n), v.n
    FROM (VALUES (N'dbo.FVN_STOCKTP'), (N'dbo.vFVN_STOCKTP')) AS v(n)
    WHERE OBJECT_ID(v.n) IS NOT NULL;

    /* Object se bi 210 go cung bang -> khong tinh la blocker. */
    DECLARE @DroppedWith TABLE (ObjName sysname NOT NULL PRIMARY KEY);
    INSERT @DroppedWith (ObjName)
    VALUES (N'TR_FVN_STOCKTP_NoQuantityWrite'), (N'vFVN_STOCKTP'), (N'usp_FVN_MaterialLotId_Backfill');

    /* G01: phu thuoc SQL duoc theo doi. */
    INSERT #g (GateCode, Severity, ObjectName, Detail)
    SELECT 'G01', 'BLOCKER',
           QUOTENAME(OBJECT_SCHEMA_NAME(d.referencing_id)) + N'.' + QUOTENAME(OBJECT_NAME(d.referencing_id)),
           N'Con tham chieu ' + t.FullName + N' (' + o.type_desc + N'). Chuyen sang MES.vw_FVN_InventoryLotBalance / MES.FVN_MaterialLot / MES.FVN_ProductionLot truoc.'
    FROM sys.sql_expression_dependencies AS d
    JOIN @Targets AS t ON t.ObjId = d.referenced_id
    JOIN sys.objects AS o ON o.object_id = d.referencing_id
    WHERE d.referencing_id <> t.ObjId
      AND o.name NOT IN (SELECT ObjName FROM @DroppedWith)
      AND ISNULL(o.parent_object_id, 0) <> t.ObjId   -- CHECK/DEFAULT/trigger nam tren chinh bang: mat cung bang, khong phai blocker
    GROUP BY d.referencing_id, t.FullName, o.type_desc;

    /* G02: module co chuoi nhung khong co dependency theo doi. */
    INSERT #g (GateCode, Severity, ObjectName, Detail)
    SELECT 'G02', 'WARNING',
           QUOTENAME(OBJECT_SCHEMA_NAME(m.object_id)) + N'.' + QUOTENAME(OBJECT_NAME(m.object_id)),
           N'Dinh nghia chua chuoi FVN_STOCKTP nhung khong co dependency theo doi (dynamic SQL hoac comment). Kiem tra tay.'
    FROM sys.sql_modules AS m
    WHERE m.definition LIKE N'%FVN[_]STOCKTP%'
      AND OBJECT_NAME(m.object_id) NOT IN (SELECT ObjName FROM @DroppedWith)
      AND OBJECT_NAME(m.object_id) <> N'usp_FVN_LegacyInventory_RetirementGate'
      AND NOT EXISTS (SELECT 1
                      FROM sys.sql_expression_dependencies AS d
                      JOIN @Targets AS t ON t.ObjId = d.referenced_id
                      WHERE d.referencing_id = m.object_id);

    /* G03: khoa ngoai tro toi bang. */
    INSERT #g (GateCode, Severity, ObjectName, Detail)
    SELECT 'G03', 'BLOCKER', fk.name,
           N'Khoa ngoai tu ' + OBJECT_SCHEMA_NAME(fk.parent_object_id) + N'.' + OBJECT_NAME(fk.parent_object_id) + N' tro toi ' + t.FullName
    FROM sys.foreign_keys AS fk
    JOIN @Targets AS t ON t.ObjId = fk.referenced_object_id;

    /* G04: synonym tro toi bang/view cu. */
    INSERT #g (GateCode, Severity, ObjectName, Detail)
    SELECT 'G04', 'INFO', QUOTENAME(SCHEMA_NAME(s.schema_id)) + N'.' + QUOTENAME(s.name),
           N'Synonym tro toi ' + s.base_object_name + N' (se duoc archive va go boi 210).'
    FROM sys.synonyms AS s
    WHERE REPLACE(REPLACE(s.base_object_name, N'[', N''), N']', N'') IN (N'dbo.FVN_STOCKTP', N'dbo.vFVN_STOCKTP');

    /* G05-G09: kiem tra du lieu (chi khi bang con ton tai). */
    IF @IgnoreData = 0 AND OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NOT NULL
    BEGIN
        DECLARE @n int;

        SET @n = NULL;
        EXEC sys.sp_executesql N'SELECT @n = COUNT(*) FROM dbo.FVN_STOCKTP WHERE MaterialLotId IS NULL', N'@n int OUTPUT', @n = @n OUTPUT;
        IF @n > 0
            INSERT #g (GateCode, Severity, ObjectName, Detail)
            VALUES ('G05', 'BLOCKER', N'dbo.FVN_STOCKTP',
                    CONVERT(nvarchar(20), @n) + N' dong chua co MaterialLotId (vFVN_STOCKTP.SLCONLAI = NULL). Backfill bang dbo.usp_FVN_MaterialLotId_Backfill hoac chap nhan mat truoc khi go.');

        SET @n = NULL;
        EXEC sys.sp_executesql N'SELECT @n = COUNT(*) FROM dbo.FVN_STOCKTP WHERE ISNULL(SLCONLAI, 0) <> 0', N'@n int OUTPUT', @n = @n OUTPUT;
        IF @n > 0
            INSERT #g (GateCode, Severity, ObjectName, Detail)
            VALUES ('G06', 'INFO', N'dbo.FVN_STOCKTP',
                    CONVERT(nvarchar(20), @n) + N' dong co SLCONLAI <> 0. Day khong phai nguon ton (nguon la MES.FVN_InventoryBalance); gia tri chi duoc luu trong archive.');

        SET @n = NULL;
        EXEC sys.sp_executesql N'SELECT @n = COUNT(*) FROM dbo.FVN_STOCKTP WHERE ISNULL(SLCONLAITMP, 0) <> 0', N'@n int OUTPUT', @n = @n OUTPUT;
        IF @n > 0
            INSERT #g (GateCode, Severity, ObjectName, Detail)
            VALUES ('G07', 'BLOCKER', N'dbo.FVN_STOCKTP',
                    CONVERT(nvarchar(20), @n) + N' dong con SLCONLAITMP <> 0 (ton tam luong YMVN). Chuyen sang reservation tren so cai hoac xoa ton tam truoc.');

        SET @n = NULL;
        EXEC sys.sp_executesql
            N'SELECT @n = COUNT(*)
              FROM dbo.FVN_STOCKTP AS s
              WHERE ISNULL(s.SLNHAP, 0) > 0
                AND NOT EXISTS (SELECT 1 FROM MES.FVN_InventoryTransaction AS t
                                WHERE t.SiteCode = s.SiteCode AND t.MaterialLotId = s.MaterialLotId
                                  AND t.MovementType = ''PROD_RECEIPT'' AND t.ReferenceType = ''NHAP_TP'')',
            N'@n int OUTPUT', @n = @n OUTPUT;
        IF @n > 0
            INSERT #g (GateCode, Severity, ObjectName, Detail)
            VALUES ('G08', 'WARNING', N'dbo.FVN_STOCKTP',
                    CONVERT(nvarchar(20), @n) + N' dong da nhap (SLNHAP > 0) nhung khong co PROD_RECEIPT/NHAP_TP tren so cai; lich su nhap chi con trong bang (se duoc archive).');

        SET @n = NULL;
        EXEC sys.sp_executesql N'SELECT @n = COUNT(*) FROM dbo.FVN_STOCKTP', N'@n int OUTPUT', @n = @n OUTPUT;
        INSERT #g (GateCode, Severity, ObjectName, Detail)
        VALUES ('G09', 'INFO', N'dbo.FVN_STOCKTP', CONVERT(nvarchar(20), ISNULL(@n, 0)) + N' dong se duoc copy sang MES.FVN_LegacyArchive_StockTp truoc khi DROP.');
    END;

    /* G10: bang chung su dung gan day cua proc legacy (can VIEW SERVER STATE; DMV reset khi restart SQL Server). */
    BEGIN TRY
        INSERT #g (GateCode, Severity, ObjectName, Detail)
        SELECT 'G10', 'INFO',
               QUOTENAME(OBJECT_SCHEMA_NAME(ps.object_id, ps.database_id)) + N'.' + QUOTENAME(OBJECT_NAME(ps.object_id, ps.database_id)),
               N'Chay gan nhat ' + CONVERT(nvarchar(30), ps.last_execution_time, 120) + N', execution_count=' + CONVERT(nvarchar(20), ps.execution_count)
        FROM sys.dm_exec_procedure_stats AS ps
        WHERE ps.database_id = DB_ID()
          AND OBJECT_NAME(ps.object_id, ps.database_id) IN
              (N'Usp_Qrcode_Update_Stock2405', N'Usp_Qrcode_Update_Stock_SP', N'Usp_Qrcode_gheplot', N'Usp_Qrcode_gheplotYMVN',
               N'Usp_Qrcode_Take_Lot2405', N'Usp_Qrcode_Take_LotYMVN2405', N'sp_GetCurrentStockStatus', N'usp_FVN_Report_CurrentStock');
    END TRY
    BEGIN CATCH
        INSERT #g (GateCode, Severity, ObjectName, Detail)
        VALUES ('G10', 'INFO', NULL, N'Khong doc duoc sys.dm_exec_procedure_stats (thieu VIEW SERVER STATE).');
    END CATCH;

    /* G90: dieu kien phia ung dung - SQL khong the tu kiem tra. 210 yeu cau operator xac nhan bang session context. */
    INSERT #g (GateCode, Severity, ObjectName, Detail)
    VALUES
    ('G90', 'MANUAL', N'C# static scan',
     N'Tat ca tham chieu van hanh toi FVN_STOCKTP / vFVN_STOCKTP trong C# phai = 0 (tru Diagnostics/rollback). Xem .github/scripts/check-canonical-stock-legacy-growth.ps1.'),
    ('G90', 'MANUAL', N'Receiving register',
     N'SATUS, SLSX, NGAYSX, CASX, LineCodes, DeptCode, NGAYNHAP, SP phai co noi luu canonical (MES.FVN_ProductionLot / ledger) va readers da chuyen.'),
    ('G90', 'MANUAL', N'Ban sao co du lieu',
     N'210 phai chay thu tren ban sao DB co du lieu that, kem build WinForms + QC/SQL integration xanh.');

    SELECT @BlockerCount = COUNT(*) FROM #g WHERE Severity = 'BLOCKER';

    IF @Quiet = 0
        SELECT GateCode, Severity, ObjectName, Detail
        FROM #g
        ORDER BY CASE Severity WHEN 'BLOCKER' THEN 0 WHEN 'WARNING' THEN 1 WHEN 'MANUAL' THEN 2 ELSE 3 END, GateCode, ObjectName, Seq;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('209', N'Legacy inventory retirement: archive table + SQL-side retirement gate for dbo.FVN_STOCKTP (additive, no destructive change)');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209';
GO
/* Su dung:  EXEC MES.usp_FVN_LegacyInventory_RetirementGate;   -- xem danh sach blocker truoc khi nghi toi 210. */
