/* Rollback 439: khoi phuc builder LOT. Dong mapping da them/doi duoc giu lai. Chay truoc khi rollback 438. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() NOT IN (N'FVN_PCTP', N'FVN_PCTP_QA') THROW 64410, 'Sai database.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_ModuleBackup_439
               WHERE PatchedDefinition = OBJECT_DEFINITION(OBJECT_ID(ObjectName)))
    THROW 64411, 'Khong co backup hoac builder da thay doi sau 439 - phuc hoi thu cong.', 1;

BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Def nvarchar(max) = (SELECT OriginalDefinition FROM MES.FVN_ModuleBackup_439), @i int;
    IF CHARINDEX(N'CREATE OR ALTER', @Def) = 0
    BEGIN
        SET @i = CHARINDEX(N'CREATE', @Def);
        WHILE @i > 0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def, @i + 6, 30), NCHAR(13), N' '), NCHAR(10), N' '), NCHAR(9), N' ')) NOT LIKE N'PROC%'
            SET @i = CHARINDEX(N'CREATE', @Def, @i + 6);
        IF @i = 0 THROW 64412, 'Khong tim thay header CREATE PROCEDURE.', 1;
        SET @Def = STUFF(@Def, @i, 6, N'ALTER');
    END;
    EXEC sys.sp_executesql @Def;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '439';
    DROP TABLE MES.FVN_ModuleBackup_439;
    COMMIT;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
