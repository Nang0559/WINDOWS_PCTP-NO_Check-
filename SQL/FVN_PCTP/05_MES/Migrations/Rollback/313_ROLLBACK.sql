/*
 Rollback 313 only. Restores exact module definitions captured before migration 313.
 Refuses rollback if ALLOW_FG/ALLOW is active or any multi-LOT HU exists.
 Does not delete HU, operation, inventory, print, or delivery data.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61350,N'Rollback 313 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313')
 THROW 61351,N'Migration 313 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotFgModeBackup',N'U') IS NULL
 THROW 61352,N'Thiếu backup module của migration 313; không thể rollback an toàn.',1;
IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitMultiLotFgModeBackup)<>5
 THROW 61357,N'Bảng backup 313 không đủ 5 module; không rollback tự động.',1;
IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE'),'BLOCK')<>'BLOCK'
 THROW 61353,N'Đưa MULTILOT_HU_MODE về BLOCK trước khi rollback 313.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1)
 THROW 61354,N'Đang tồn tại HU nhiều LOT; không rollback migration 313 để tránh thay đổi quy tắc đang sử dụng.',1;
GO
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Name sysname,@Type char(2),@Def nvarchar(max),@At int;
 DECLARE c CURSOR LOCAL FAST_FORWARD FOR
   SELECT ObjectName,ObjectType,Definition
   FROM MES.FVN_HandlingUnitMultiLotFgModeBackup
   ORDER BY CASE ObjectType WHEN 'TR' THEN 1 ELSE 2 END,ObjectName;
 OPEN c;
 FETCH NEXT FROM c INTO @Name,@Type,@Def;
 WHILE @@FETCH_STATUS=0
 BEGIN
   SET @At=CASE WHEN @Type='TR' THEN CHARINDEX(N'CREATE TRIGGER',@Def) ELSE CHARINDEX(N'CREATE PROCEDURE',@Def) END;
   IF @At>0 SET @Def=STUFF(@Def,@At,6,N'ALTER');
   IF @Type='TR' AND CHARINDEX(N'ALTER TRIGGER',@Def)=0
      THROW 61355,N'Định nghĩa backup trigger không hợp lệ.',1;
   IF @Type='P' AND CHARINDEX(N'ALTER PROCEDURE',@Def)=0
      THROW 61356,N'Định nghĩa backup procedure không hợp lệ.',1;
   EXEC sys.sp_executesql @Def;
   FETCH NEXT FROM c INTO @Name,@Type,@Def;
 END;
 CLOSE c; DEALLOCATE c;

 IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag') AND name=N'CK_FVN_HUFeatureFlag_Value')
   ALTER TABLE MES.FVN_HandlingUnitFeatureFlag DROP CONSTRAINT CK_FVN_HUFeatureFlag_Value;
 IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag') AND name=N'CK_FVN_HUFeatureFlag_Value')
   ALTER TABLE MES.FVN_HandlingUnitFeatureFlag ADD CONSTRAINT CK_FVN_HUFeatureFlag_Value CHECK
    ((FlagCode='LEGACY_HU_TRANSFORM_MODE' AND FlagValue IN('OFF','WARN','BLOCK'))
     OR (FlagCode='MULTILOT_HU_MODE' AND FlagValue IN('BLOCK','ALLOW'))
     OR FlagCode NOT IN('LEGACY_HU_TRANSFORM_MODE','MULTILOT_HU_MODE'));

 IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotReader') AND name=N'CK_FVN_HUMultiLotReader_Scope')
   ALTER TABLE MES.FVN_HandlingUnitMultiLotReader DROP CONSTRAINT CK_FVN_HUMultiLotReader_Scope;
 IF COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotReader',N'ReaderScope') IS NOT NULL
 BEGIN
   DECLARE @Df sysname;
   SELECT @Df=dc.name FROM sys.default_constraints dc
   JOIN sys.columns c ON c.object_id=dc.parent_object_id AND c.column_id=dc.parent_column_id
   WHERE dc.parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotReader') AND c.name=N'ReaderScope';
   IF @Df IS NOT NULL EXEC(N'ALTER TABLE MES.FVN_HandlingUnitMultiLotReader DROP CONSTRAINT '+QUOTENAME(@Df)+N';');
   ALTER TABLE MES.FVN_HandlingUnitMultiLotReader DROP COLUMN ReaderScope;
 END;

 DROP TABLE MES.FVN_HandlingUnitMultiLotFgModeBackup;
 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='313';
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF CURSOR_STATUS('local','c')>=0 CLOSE c;
 IF CURSOR_STATUS('local','c')>-3 DEALLOCATE c;
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
SELECT FlagCode,FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE';
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313';
GO
