/*
 Migration 438: cho phep ShiftCode 1 ky tu khi Site co khai bao Gear mac dinh.
 - Du lieu ke hoach / lenh giu nguyen '0'. Chi builder LOT ghep them Gear khi render.
 - Layout V1 can SHIFT = ky tu 1, GEAR = ky tu 2, nen chi noi long 53414 la KHONG du (se loi 55655 khi tao LOT).
 - 53419 so khoa da chuan hoa, de '0' va '0'+Gear khong sinh trung LOT.
 - Va tren dinh nghia dang chay (giu nguyen ban va 337A), luu backup truoc. Re-runnable.
 Can: 164/166, 190. CHUA CHAY tren SQL Server: test tren FVN_PCTP_QA truoc.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

DECLARE @Site nvarchar(30) = N'VN2W';
DECLARE @Gear char(1)      = NULL;   -- BAT BUOC dien: Gear ma san xuat xac nhan cho ca 1 ky tu

IF DB_NAME() NOT IN (N'FVN_PCTP', N'FVN_PCTP_QA') THROW 64380, 'Sai database.', 1;
IF @@TRANCOUNT <> 0 THROW 64381, 'Session dang co transaction mo.', 1;
IF @Gear IS NULL OR @Gear NOT LIKE '[0-9A-Z]' THROW 64382, 'Dien @Gear (1 ky tu 0-9/A-Z) truoc khi chay.', 1;

DECLARE @Procs TABLE (Name sysname);
INSERT @Procs VALUES (N'MES.usp_FVN_ProductionOrder_CreateFromPlan'), (N'MES.usp_FVN_BuildProductionLotNo');
IF EXISTS (SELECT 1 FROM @Procs p LEFT JOIN sys.sql_modules m ON m.object_id = OBJECT_ID(p.Name)
           WHERE m.definition IS NULL OR m.uses_quoted_identifier = 0 OR m.uses_ansi_nulls = 0)
    THROW 64383, 'Thieu procedure, khong doc duoc dinh nghia, hoac SET option khac ON/ON.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_LotDefaultGear', N'U') IS NULL
        CREATE TABLE MES.FVN_LotDefaultGear
        (SiteCode nvarchar(30) NOT NULL PRIMARY KEY,
         DefaultGear char(1) NOT NULL CHECK (DefaultGear LIKE '[0-9A-Z]'));

    IF OBJECT_ID(N'MES.FVN_ModuleBackup_438', N'U') IS NULL
        CREATE TABLE MES.FVN_ModuleBackup_438
        (ObjectName sysname NOT NULL PRIMARY KEY,
         OriginalDefinition nvarchar(max) NOT NULL,
         PatchedDefinition nvarchar(max) NULL,
         BackupAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());

    IF EXISTS (SELECT 1 FROM MES.FVN_LotDefaultGear WHERE SiteCode = @Site AND DefaultGear <> @Gear)
        THROW 64384, 'Site da co Gear mac dinh khac - khong ghi de.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_LotDefaultGear WHERE SiteCode = @Site)
        INSERT MES.FVN_LotDefaultGear(SiteCode, DefaultGear) VALUES (@Site, @Gear);

    DECLARE @Patch TABLE (Id int IDENTITY, Name sysname, OldText nvarchar(1000), NewText nvarchar(2000));
    INSERT @Patch(Name, OldText, NewText) VALUES
    (N'MES.usp_FVN_ProductionOrder_CreateFromPlan',
     N'IF ISNULL(LEN(@Shift),0)<>2 THROW 53414,~Production ShiftCode must be exactly two characters for LOT creation.~,1;',
     N'DECLARE @G438 char(1)=(SELECT DefaultGear FROM MES.FVN_LotDefaultGear WHERE SiteCode=@Site); /*M438*/
   IF ISNULL(LEN(@Shift),0) NOT IN(1,2) OR (LEN(@Shift)=1 AND (@G438 IS NULL OR @Shift NOT LIKE ~[0-9A-Z]~))
    THROW 53414,~ShiftCode must be two characters, or one character with a default gear configured for the site.~,1;'),
    (N'MES.usp_FVN_ProductionOrder_CreateFromPlan',
     N'AND ShiftCode=@Shift AND ProductionLineCode=@PlanLine AND DepartmentCode=@Dept)',
     N'AND CASE WHEN LEN(ShiftCode)=1 THEN CONCAT(ShiftCode,@G438) ELSE ShiftCode END
         =CASE WHEN LEN(@Shift)=1 THEN CONCAT(@Shift,@G438) ELSE @Shift END
      AND ProductionLineCode=@PlanLine AND DepartmentCode=@Dept)'),
    (N'MES.usp_FVN_BuildProductionLotNo',
     N'SET @ShiftCode=LTRIM(RTRIM(ISNULL(@ShiftCode,N~~)));',
     N'SET @ShiftCode=LTRIM(RTRIM(ISNULL(@ShiftCode,N~~)));
    IF LEN(@ShiftCode)=1 /*M438*/
        SET @ShiftCode=@ShiftCode+ISNULL((SELECT DefaultGear FROM MES.FVN_LotDefaultGear WHERE SiteCode=@SiteCode),N~~);');
    UPDATE @Patch SET OldText = REPLACE(OldText, N'~', N''''), NewText = REPLACE(NewText, N'~', N'''');

    DECLARE @Name sysname, @Def nvarchar(max), @i int, @Msg nvarchar(400);
    DECLARE c CURSOR LOCAL STATIC FOR SELECT Name FROM @Procs;
    OPEN c; FETCH NEXT FROM c INTO @Name;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @Def = OBJECT_DEFINITION(OBJECT_ID(@Name));
        IF CHARINDEX(N'/*M438*/', @Def) = 0
        BEGIN
            /* moi anchor phai xuat hien dung 1 lan */
            IF EXISTS (SELECT 1 FROM @Patch WHERE Name = @Name
                       AND (DATALENGTH(@Def) - DATALENGTH(REPLACE(@Def, OldText, N''))) <> DATALENGTH(OldText))
            BEGIN
                SET @Msg = CONCAT(N'Anchor khong khop (hoac lap) trong ', @Name, N'. Khong sua gi.');
                THROW 64385, @Msg, 1;
            END;

            DELETE MES.FVN_ModuleBackup_438 WHERE ObjectName = @Name;
            INSERT MES.FVN_ModuleBackup_438(ObjectName, OriginalDefinition) VALUES (@Name, @Def);

            SELECT @Def = REPLACE(@Def, OldText, NewText) FROM @Patch WHERE Name = @Name AND Id = (SELECT MIN(Id) FROM @Patch WHERE Name = @Name);
            SELECT @Def = REPLACE(@Def, OldText, NewText) FROM @Patch WHERE Name = @Name AND Id > (SELECT MIN(Id) FROM @Patch WHERE Name = @Name);

            /* CREATE PROC -> ALTER PROC (CREATE OR ALTER thi giu nguyen) */
            IF CHARINDEX(N'CREATE OR ALTER', @Def) = 0
            BEGIN
                SET @i = CHARINDEX(N'CREATE', @Def);
                WHILE @i > 0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def, @i + 6, 30), NCHAR(13), N' '), NCHAR(10), N' '), NCHAR(9), N' ')) NOT LIKE N'PROC%'
                    SET @i = CHARINDEX(N'CREATE', @Def, @i + 6);
                IF @i = 0 THROW 64386, 'Khong tim thay header CREATE PROCEDURE.', 1;
                SET @Def = STUFF(@Def, @i, 6, N'ALTER');
            END;

            EXEC sys.sp_executesql @Def;

            UPDATE MES.FVN_ModuleBackup_438 SET PatchedDefinition = OBJECT_DEFINITION(OBJECT_ID(@Name))
            WHERE ObjectName = @Name;
        END;
        FETCH NEXT FROM c INTO @Name;
    END;
    CLOSE c; DEALLOCATE c;

    IF EXISTS (SELECT 1 FROM @Procs WHERE CHARINDEX(N'/*M438*/', OBJECT_DEFINITION(OBJECT_ID(Name))) = 0)
        THROW 64387, 'Post-check that bai.', 1;

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '438')
        INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
        VALUES ('438', N'Single-character ShiftCode with per-site default gear for production LOT');

    COMMIT;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;

/* VERIFY (chi doc): '0' va '0'+Gear phai ra cung mot LOT */
BEGIN TRY
    DECLARE @d date = CONVERT(date, GETDATE()), @two nvarchar(2) = CONCAT(N'0', @Gear),
            @A nvarchar(120), @B nvarchar(120), @Item char(5);
    EXEC MES.usp_FVN_BuildProductionLotNo @RequestDate=@d, @SiteCode=@Site, @PartNo=N'2210A-K0S-V003',
         @ShiftCode=N'0', @LineCode='005', @DepartmentCode='1700', @LotNo=@A OUTPUT, @ItemId5=@Item OUTPUT, @LotType='FG';
    EXEC MES.usp_FVN_BuildProductionLotNo @RequestDate=@d, @SiteCode=@Site, @PartNo=N'2210A-K0S-V003',
         @ShiftCode=@two, @LineCode='005', @DepartmentCode='1700', @LotNo=@B OUTPUT, @ItemId5=@Item OUTPUT, @LotType='FG';
    SELECT @A AS Lot_Shift1, @B AS Lot_Shift2, LEN(@A) AS LotLength,
           CASE WHEN @A = @B THEN 'OK' ELSE 'FAIL' END AS Result;
END TRY
BEGIN CATCH
    SELECT 'BUILDER_CHUA_SAN_SANG' AS Result, ERROR_NUMBER() AS ErrorNumber, ERROR_MESSAGE() AS ErrorMessage;
END CATCH;
