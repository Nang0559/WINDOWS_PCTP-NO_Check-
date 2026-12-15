/*
 Rollback 315 - restore the exact AddLine definition and remove only migration-315 guards.
 Refuses to overwrite any later edit to AddLine.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63170,N'Rollback 315 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='315')
 THROW 63171,N'Migration 315 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMergeSourceGuardBackup',N'U') IS NULL
 THROW 63172,N'Thiếu backup AddLine của migration 315.',1;
DECLARE @Original nvarchar(max),@Applied nvarchar(max),@Current nvarchar(max);
SELECT @Original=Definition,@Applied=AppliedDefinition
FROM MES.FVN_HandlingUnitMergeSourceGuardBackup
WHERE ObjectName=N'MES.usp_FVN_HandlingUnitOperation_AddLine';
SET @Current=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P'));
IF @Original IS NULL OR @Applied IS NULL OR @Current IS NULL
 THROW 63173,N'Không đọc được đầy đủ định nghĩa AddLine để rollback.',1;
IF HASHBYTES('SHA2_256',CONVERT(varbinary(max),@Current))<>HASHBYTES('SHA2_256',CONVERT(varbinary(max),@Applied))
 THROW 63174,N'AddLine đã được sửa sau migration 315; không ghi đè. Cần đối chiếu thủ công.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 IF CHARINDEX(N'CREATE PROCEDURE',@Original)>0
    SET @Original=STUFF(@Original,CHARINDEX(N'CREATE PROCEDURE',@Original),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@Original)=0
    THROW 63175,N'Không xác định được CREATE/ALTER AddLine trong backup.',1;
 EXEC sys.sp_executesql @Original;
 IF OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard;
 IF OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HUOperation_MergePostGuard;
 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='315';
 DROP TABLE MES.FVN_HandlingUnitMergeSourceGuardBackup;
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
