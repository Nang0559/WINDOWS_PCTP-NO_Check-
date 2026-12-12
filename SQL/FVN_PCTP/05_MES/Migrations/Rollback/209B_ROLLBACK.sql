/*
 Rollback of 209B: dua 6 object ve dinh nghia cu (luu trong MES.FVN_LegacyObjectArchive, MigrationVersion='209B').
 KHONG xoa MES.FVN_FgLotReceiptRegister, view, proc moi (giu du lieu). Chay trong FVN_PCTP. NOT EXECUTED.
 Chi dung duoc khi dbo.FVN_STOCKTP / dbo.vFVN_STOCKTP con ton tai (chua chay 210).
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59650, 'Rollback 209B may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'dbo.FVN_STOCKTP', N'U') IS NULL THROW 59651, 'dbo.FVN_STOCKTP no longer exists (210 applied); roll back 210 first.', 1;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @def nvarchar(max), @sch sysname, @obj sysname, @pos int;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT a.SchemaName, a.ObjectName, a.DefinitionText
        FROM MES.FVN_LegacyObjectArchive a
        WHERE a.MigrationVersion = '209B'
          AND a.ArchiveId = (SELECT MIN(x.ArchiveId) FROM MES.FVN_LegacyObjectArchive x
                             WHERE x.MigrationVersion = '209B' AND x.SchemaName = a.SchemaName AND x.ObjectName = a.ObjectName);
    OPEN c; FETCH NEXT FROM c INTO @sch, @obj, @def;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @pos = PATINDEX(N'%[Cc][Rr][Ee][Aa][Tt][Ee]%', @def);
        IF @pos = 1 SET @def = STUFF(@def, 1, 6, N'ALTER');
        EXEC (@def);
        FETCH NEXT FROM c INTO @sch, @obj, @def;
    END;
    CLOSE c; DEALLOCATE c;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '209B';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
