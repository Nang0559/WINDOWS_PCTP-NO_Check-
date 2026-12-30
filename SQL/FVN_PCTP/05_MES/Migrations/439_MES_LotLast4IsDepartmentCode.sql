/*
 Migration 439: 4 ky tu cuoi cua LOT = DepartmentCode.
 - Builder khong con phu thuoc MES.FVN_ProductionLotMachineCodeMap. Ten noi bo MACHINE / MACHINE_CODE4 giu de tuong thich
   (layout V1 da publish la bat bien).
 - Dong bo bang map cho cac noi con doc no (rule ma LOT, 254): MachineCode4 = DepartmentCode.
 - LOT da sinh giu nguyen. Rollback: 439_ROLLBACK.sql. CHUA CHAY tren SQL Server: test FVN_PCTP_QA truoc.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME() NOT IN (N'FVN_PCTP', N'FVN_PCTP_QA') THROW 64400, 'Sai database.', 1;
IF @@TRANCOUNT <> 0 THROW 64401, 'Session dang co transaction mo.', 1;

/* Mapping cu co ma khac bo phan (tru ma test QA01): dung lai de xac nhan, khong ghi de */
IF EXISTS (SELECT 1 FROM MES.FVN_ProductionLotMachineCodeMap
           WHERE MachineCode4 <> DepartmentCode AND MachineCode4 <> 'QA01')
BEGIN
    SELECT * FROM MES.FVN_ProductionLotMachineCodeMap WHERE MachineCode4 <> DepartmentCode;
    THROW 64402, 'Co mapping may khac DepartmentCode - kiem tra truoc khi ap quy dinh moi.', 1;
END;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_ModuleBackup_439', N'U') IS NULL
        CREATE TABLE MES.FVN_ModuleBackup_439
        (ObjectName sysname NOT NULL PRIMARY KEY,
         OriginalDefinition nvarchar(max) NOT NULL,
         PatchedDefinition nvarchar(max) NULL);

    DECLARE @Name sysname = N'MES.usp_FVN_BuildProductionLotNo', @Def nvarchar(max), @i int,
            @Old nvarchar(200) = N'IF @MachineCode4 IS NULL';
    SET @Def = OBJECT_DEFINITION(OBJECT_ID(@Name));
    IF @Def IS NULL THROW 64403, 'Khong doc duoc builder LOT.', 1;

    IF CHARINDEX(N'/*M439*/', @Def) = 0
    BEGIN
        IF (DATALENGTH(@Def) - DATALENGTH(REPLACE(@Def, @Old, N''))) <> DATALENGTH(@Old)
            THROW 64404, 'Anchor builder khong khop. Khong sua gi.', 1;

        DELETE MES.FVN_ModuleBackup_439 WHERE ObjectName = @Name;
        INSERT MES.FVN_ModuleBackup_439(ObjectName, OriginalDefinition) VALUES (@Name, @Def);

        SET @Def = REPLACE(@Def, @Old, N'SET @MachineCode4=@DepartmentCode; /*M439*/
        ' + @Old);

        IF CHARINDEX(N'CREATE OR ALTER', @Def) = 0
        BEGIN
            SET @i = CHARINDEX(N'CREATE', @Def);
            WHILE @i > 0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def, @i + 6, 30), NCHAR(13), N' '), NCHAR(10), N' '), NCHAR(9), N' ')) NOT LIKE N'PROC%'
                SET @i = CHARINDEX(N'CREATE', @Def, @i + 6);
            IF @i = 0 THROW 64405, 'Khong tim thay header CREATE PROCEDURE.', 1;
            SET @Def = STUFF(@Def, @i, 6, N'ALTER');
        END;
        EXEC sys.sp_executesql @Def;

        UPDATE MES.FVN_ModuleBackup_439 SET PatchedDefinition = OBJECT_DEFINITION(OBJECT_ID(@Name))
        WHERE ObjectName = @Name;
    END;

    UPDATE MES.FVN_ProductionLotMachineCodeMap
       SET MachineCode4 = DepartmentCode, Reason = N'439: 4 ky tu cuoi LOT = DepartmentCode',
           ModifiedBy = N'MIGRATION-439', ModifiedAtUtc = SYSUTCDATETIME()
     WHERE MachineCode4 = 'QA01';

    INSERT MES.FVN_ProductionLotMachineCodeMap
        (SiteCode, LotLineCode, DepartmentCode, MachineCode4, IsActive, Reason, CreatedBy)
    SELECT DISTINCT l.SiteCode, l.LotLineCode, l.DepartmentCode, l.DepartmentCode, 1,
           N'439: 4 ky tu cuoi LOT = DepartmentCode', N'MIGRATION-439'
    FROM MES.FVN_ProductionLotCodeMap l
    WHERE l.IsActive = 1 AND LEN(l.DepartmentCode) = 4
      AND NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionLotMachineCodeMap m
                      WHERE m.SiteCode = l.SiteCode AND m.LotLineCode = l.LotLineCode
                        AND m.DepartmentCode = l.DepartmentCode);

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '439')
        INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
        VALUES ('439', N'LOT last 4 characters are the DepartmentCode');

    COMMIT;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;

SELECT SiteCode, LotLineCode, DepartmentCode, MachineCode4, IsActive FROM MES.FVN_ProductionLotMachineCodeMap;
