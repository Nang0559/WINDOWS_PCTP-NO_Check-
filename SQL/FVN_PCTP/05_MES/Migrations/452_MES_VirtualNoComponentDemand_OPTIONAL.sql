/*
 Migration 452 (TÙY CHỌN - chỉ áp khi đã xác nhận): VIRTUAL = không theo dõi và KHÔNG tạo yêu cầu linh kiện cho BTP đó.
 ĐỔI HÀNH VI so với 189-194 (hiện VIRTUAL bung BOM, linh kiện con vào nhu cầu và được ghi tiêu hao).
 Sau 452: nhu cầu MỚI không có dòng linh kiện con của BTP VIRTUAL, lệnh SX cũng không có vật tư đó. Không sửa dữ liệu cũ.
 Cần 451. THROW 64700-64799. CHƯA CHẠY trên SQL Server.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64700, N'Migration 452 chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '451') THROW 64701, N'Cần migration 451.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '452')
BEGIN PRINT N'Migration 452 đã áp dụng; bỏ qua.'; RETURN; END;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @def nvarchar(max), @a nvarchar(max), @p int;

    IF OBJECT_ID(N'MES.FVN_MigrationObjectBackup', N'U') IS NULL
        CREATE TABLE MES.FVN_MigrationObjectBackup
        (
            MigrationVersion varchar(20) NOT NULL, ObjectName nvarchar(256) NOT NULL, Definition nvarchar(max) NOT NULL,
            BackedUpAtUtc datetime2(3) NOT NULL DEFAULT(SYSUTCDATETIME()),
            CONSTRAINT PK_FVN_MigrationObjectBackup PRIMARY KEY (MigrationVersion, ObjectName)
        );
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '452' AND ObjectName = N'MES.usp_FVN_GenerateComponentDemand';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand')) IS NULL THROW 64702, N'Thiếu đối tượng MES.usp_FVN_GenerateComponentDemand.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('452', N'MES.usp_FVN_GenerateComponentDemand', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand')));
    DELETE MES.FVN_MigrationObjectBackup WHERE MigrationVersion = '452' AND ObjectName = N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy')) IS NULL THROW 64702, N'Thiếu đối tượng MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    INSERT MES.FVN_MigrationObjectBackup (MigrationVersion, ObjectName, Definition)
    VALUES ('452', N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy', OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy')));

    /* ---- vá MES.usp_FVN_GenerateComponentDemand theo điểm neo (mỗi điểm phải xuất hiện đúng 1 lần) ---- */
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand'));
    IF @def IS NULL THROW 64710, N'Không đọc được MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @a = N'WHERE n.BomLevel = @Level AND n.Disposition IN (''NO_TRACK_EXPLODED'',''VIRTUAL_EXPLODED'');';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64711, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #1 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE n.BomLevel = @Level AND n.Disposition = ''NO_TRACK_EXPLODED''; /* 452: VIRTUAL không bung */'));
    SET @a = N'WHERE n.BomLevel = @Level AND n.TrackingMode = ''VIRTUAL'' AND n.AltCount = 0 ORDER BY n.NodeNo;';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64711, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #2 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE 1 = 0; /* 452: VIRTUAL không cần BOM */'));
    SET @a = N'WHERE n.BomLevel = @Level AND n.TrackingMode = ''VIRTUAL'' AND n.AltCount > 1 ORDER BY n.NodeNo;';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64711, N'MES.usp_FVN_GenerateComponentDemand: điểm neo #3 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE 1 = 0; /* 452: VIRTUAL không cần chọn BOM */'));
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64712, N'Không nhận diện được header MES.usp_FVN_GenerateComponentDemand.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    /* ---- vá MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy theo điểm neo (mỗi điểm phải xuất hiện đúng 1 lần) ---- */
    SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy'));
    IF @def IS NULL THROW 64720, N'Không đọc được MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    SET @a = N'WHERE n.BomLevel = @Level AND n.Disposition IN (''NO_TRACK_EXPLODED'',''VIRTUAL_EXPLODED'');';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64721, N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy: điểm neo #1 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'WHERE n.BomLevel = @Level AND n.Disposition = ''NO_TRACK_EXPLODED''; /* 452 */'));
    SET @a = N'AND n.Disposition = ''VIRTUAL_EXPLODED'' AND n.AltCount = 0);';
    IF (DATALENGTH(@def) - DATALENGTH(REPLACE(@def, @a, N''))) / DATALENGTH(@a) <> 1
        THROW 64721, N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy: điểm neo #2 không khớp; dừng, không thay đổi gì.', 1;
    SET @def = REPLACE(@def, @a, CONVERT(nvarchar(max), N'AND 1 = 0); /* 452: VIRTUAL không cần BOM */'));
    SET @p = PATINDEX(N'%CREATE%PROC%', @def);
    IF @p = 0 THROW 64722, N'Không nhận diện được header MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy.', 1;
    SET @def = STUFF(@def, @p, 6, N'ALTER');
    EXEC (@def);

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('452', N'VIRTUAL sub-assembly creates no component demand');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '452';
GO
