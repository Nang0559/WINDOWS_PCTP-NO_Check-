/*
 Rollback of migration 210: recreate dbo.FVN_STOCKTP (DDL of migration 015), reload rows from MES.FVN_LegacyArchive_StockTp,
 then recreate dbo.vFVN_STOCKTP, the 199 fence trigger, the synonyms and dbo.usp_FVN_MaterialLotId_Backfill from MES.FVN_LegacyObjectArchive.
 Order matters: data is restored BEFORE the 199 trigger exists, because the trigger rejects SLCONLAI <> 0.
 Requires the archive table + archive rows written by 210. Run in FVN_PCTP. NOT EXECUTED.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59790, 'Rollback 210 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '210') RETURN;
/* 210 phien ban rut gon KHONG archive du lieu: neu khong co MES.FVN_LegacyArchive_StockTp thi chi tao lai bang RONG + object. */
IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NOT NULL THROW 59792, 'dbo.FVN_STOCKTP already exists.', 1;
BEGIN TRY
    BEGIN TRANSACTION;

    CREATE TABLE dbo.FVN_STOCKTP
    (
        SiteCode nvarchar(30) NOT NULL,
        LOT nvarchar(100) NOT NULL,
        PART nvarchar(100) NULL,
        CASX smallint NULL,
        NGAYSX smalldatetime NULL,
        SLSX int NULL,
        NGAYNHAP smalldatetime NULL,
        SLNHAP int NULL,
        NGAYXUAT smalldatetime NULL,
        SLXUAT int NULL,
        SLCONLAI int NOT NULL CONSTRAINT DF_FVN_STOCKTP_SLCONLAI DEFAULT (0),
        SLCONLAITMP int NULL,
        SATUS smallint NULL,
        NGAYNHAP1 smalldatetime NULL, SLNHAP1 int NULL,
        NGAYNHAP2 smalldatetime NULL, SLNHAP2 int NULL,
        NGAYNHAP3 smalldatetime NULL, SLNHAP3 int NULL,
        NGAYNHAP4 smalldatetime NULL, SLNHAP4 int NULL,
        NGAYNHAP5 smalldatetime NULL, SLNHAP5 int NULL,
        STATUSNHAP nvarchar(100) NULL,
        SP nvarchar(200) NULL,
        LineCodes nvarchar(20) NULL,
        DeptCode nvarchar(20) NULL,
        MaterialLotId bigint NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_STOCKTP_Created DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_FVN_STOCKTP PRIMARY KEY (SiteCode, LOT),
        CONSTRAINT FK_FVN_STOCKTP_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite (SiteCode),
        CONSTRAINT FK_FVN_STOCKTP_IFSPart FOREIGN KEY (SiteCode, PART) REFERENCES IFS.FVN_InventoryPart (SiteCode, PartNo),
        CONSTRAINT FK_FVN_STOCKTP_MESLot FOREIGN KEY (SiteCode, PART, MaterialLotId) REFERENCES MES.FVN_MaterialLot (SiteCode, PartNo, MaterialLotId),
        CONSTRAINT CK_FVN_STOCKTP_Remaining CHECK (SLCONLAI >= 0)
    );
    CREATE INDEX IX_FVN_STOCKTP_PartLot ON dbo.FVN_STOCKTP (SiteCode, PART, LOT);
    CREATE INDEX IX_FVN_STOCKTP_MESLot ON dbo.FVN_STOCKTP (MaterialLotId) WHERE MaterialLotId IS NOT NULL;

    IF OBJECT_ID(N'MES.FVN_LegacyArchive_StockTp', N'U') IS NOT NULL
    BEGIN
        EXEC (N'
    INSERT dbo.FVN_STOCKTP
        (SiteCode, LOT, PART, CASX, NGAYSX, SLSX, NGAYNHAP, SLNHAP, NGAYXUAT, SLXUAT, SLCONLAI, SLCONLAITMP, SATUS,
         NGAYNHAP1, SLNHAP1, NGAYNHAP2, SLNHAP2, NGAYNHAP3, SLNHAP3, NGAYNHAP4, SLNHAP4, NGAYNHAP5, SLNHAP5,
         STATUSNHAP, SP, LineCodes, DeptCode, MaterialLotId, CreatedAtUtc)
    SELECT SiteCode, LOT, PART, CASX, NGAYSX, SLSX, NGAYNHAP, SLNHAP, NGAYXUAT, SLXUAT, SLCONLAI, SLCONLAITMP, SATUS,
           NGAYNHAP1, SLNHAP1, NGAYNHAP2, SLNHAP2, NGAYNHAP3, SLNHAP3, NGAYNHAP4, SLNHAP4, NGAYNHAP5, SLNHAP5,
           STATUSNHAP, SP, LineCodes, DeptCode, MaterialLotId, CreatedAtUtc
    FROM MES.FVN_LegacyArchive_StockTp;

    IF (SELECT COUNT_BIG(*) FROM dbo.FVN_STOCKTP) <> (SELECT COUNT_BIG(*) FROM MES.FVN_LegacyArchive_StockTp)
        THROW 59793, ''Restored row count does not match the archive. Rolled back.'', 1;

');
    END;

    /* Restore objects from the newest archive row per object written by 210; order: view, proc, trigger, synonyms. */
    DECLARE @name sysname, @type varchar(20), @def nvarchar(max);
    DECLARE obj_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT a.ObjectName, a.ObjectType, a.DefinitionText
        FROM MES.FVN_LegacyObjectArchive AS a
        WHERE a.MigrationVersion = '210' AND a.ObjectType IN ('VIEW', 'PROCEDURE', 'TRIGGER', 'SYNONYM') AND a.DefinitionText IS NOT NULL
        ORDER BY CASE a.ObjectType WHEN 'VIEW' THEN 1 WHEN 'PROCEDURE' THEN 2 WHEN 'TRIGGER' THEN 3 ELSE 4 END, a.ArchiveId;
    OPEN obj_cur;
    FETCH NEXT FROM obj_cur INTO @name, @type, @def;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC sys.sp_executesql @def;
        FETCH NEXT FROM obj_cur INTO @name, @type, @def;
    END;
    CLOSE obj_cur; DEALLOCATE obj_cur;

    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '210';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
/* Sau khi khoi phuc thanh cong va doi chieu xong, co the xoa thu cong MES.FVN_LegacyArchive_StockTp va cac dong archive '210'. */
