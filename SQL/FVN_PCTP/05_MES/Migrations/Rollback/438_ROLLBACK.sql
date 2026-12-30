/* Rollback 438: khoi phuc 2 procedure tu MES.FVN_ModuleBackup_438. CHUA CHAY tren SQL Server. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() NOT IN (N'FVN_PCTP', N'FVN_PCTP_QA') THROW 64390, 'Sai database.', 1;
IF OBJECT_ID(N'MES.FVN_ModuleBackup_438', N'U') IS NULL THROW 64391, 'Khong co bang backup 438.', 1;
IF (SELECT COUNT(*) FROM MES.FVN_ModuleBackup_438) <> 2 THROW 64392, 'Backup khong du 2 procedure.', 1;
/* co migration sau sua de len thi khong duoc phuc hoi mu */
IF EXISTS (SELECT 1 FROM MES.FVN_ModuleBackup_438
           WHERE ISNULL(PatchedDefinition, N'') <> OBJECT_DEFINITION(OBJECT_ID(ObjectName)))
    THROW 64393, 'Procedure da thay doi sau 438 - phuc hoi thu cong.', 1;

BEGIN TRY
    BEGIN TRANSACTION;
    IF EXISTS (SELECT 1 FROM MES.FVN_ProductionOrder WITH (UPDLOCK, HOLDLOCK)
               WHERE LEN(ShiftCode) = 1 AND Status NOT IN ('COMPLETED', 'CANCELLED'))
        THROW 64394, 'Con lenh mo voi ShiftCode 1 ky tu - rollback se lam lenh do khong tao duoc LOT.', 1;

    DECLARE @Def nvarchar(max), @i int;
    DECLARE c CURSOR LOCAL STATIC FOR SELECT OriginalDefinition FROM MES.FVN_ModuleBackup_438;
    OPEN c; FETCH NEXT FROM c INTO @Def;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF CHARINDEX(N'CREATE OR ALTER', @Def) = 0
        BEGIN
            SET @i = CHARINDEX(N'CREATE', @Def);
            WHILE @i > 0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def, @i + 6, 30), NCHAR(13), N' '), NCHAR(10), N' '), NCHAR(9), N' ')) NOT LIKE N'PROC%'
                SET @i = CHARINDEX(N'CREATE', @Def, @i + 6);
            IF @i = 0 THROW 64395, 'Khong tim thay header CREATE PROCEDURE.', 1;
            SET @Def = STUFF(@Def, @i, 6, N'ALTER');
        END;
        EXEC sys.sp_executesql @Def;
        FETCH NEXT FROM c INTO @Def;
    END;
    CLOSE c; DEALLOCATE c;

    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '438';
    DROP TABLE MES.FVN_LotDefaultGear;
    DROP TABLE MES.FVN_ModuleBackup_438;
    COMMIT;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
