/*
 Rollback migration 372 only when all three live definitions are still exactly
 those installed by 372. Restores the captured 372 pre-image; does not reverse
 HU operations, inventory, labels, or lifecycle events.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65250,N'Rollback 372 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='372')
 THROW 65251,N'Migration 372 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMergeSourceGuard372Backup',N'U') IS NULL
 THROW 65252,N'Thiếu backup migration 372; không thể rollback an toàn.',1;

DECLARE @CurrentProc nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P')),
        @CurrentSource nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR')),
        @CurrentPost nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard',N'TR')),
        @AppliedProc nvarchar(max),@AppliedSource nvarchar(max),@AppliedPost nvarchar(max),
        @OriginalProc nvarchar(max),@OriginalSource nvarchar(max),@OriginalPost nvarchar(max);
SELECT @OriginalProc=Definition,@AppliedProc=AppliedDefinition
FROM MES.FVN_HandlingUnitMergeSourceGuard372Backup
WHERE ObjectName=N'MES.usp_FVN_HandlingUnitOperation_AddLine';
SELECT @OriginalSource=Definition,@AppliedSource=AppliedDefinition
FROM MES.FVN_HandlingUnitMergeSourceGuard372Backup
WHERE ObjectName=N'MES.tr_FVN_HUOperation_MergeSourceGuard';
SELECT @OriginalPost=Definition,@AppliedPost=AppliedDefinition
FROM MES.FVN_HandlingUnitMergeSourceGuard372Backup
WHERE ObjectName=N'MES.tr_FVN_HUOperation_MergePostGuard';

IF @CurrentProc IS NULL OR @CurrentSource IS NULL OR @CurrentPost IS NULL
 OR @OriginalProc IS NULL OR @OriginalSource IS NULL OR @OriginalPost IS NULL
 OR @AppliedProc IS NULL OR @AppliedSource IS NULL OR @AppliedPost IS NULL
 THROW 65253,N'Thiếu một trong các định nghĩa hiện tại / backup / applied; dừng rollback.',1;
IF HASHBYTES('SHA2_256',CONVERT(varbinary(max),@CurrentProc))<>HASHBYTES('SHA2_256',CONVERT(varbinary(max),@AppliedProc))
 OR HASHBYTES('SHA2_256',CONVERT(varbinary(max),@CurrentSource))<>HASHBYTES('SHA2_256',CONVERT(varbinary(max),@AppliedSource))
 OR HASHBYTES('SHA2_256',CONVERT(varbinary(max),@CurrentPost))<>HASHBYTES('SHA2_256',CONVERT(varbinary(max),@AppliedPost))
 THROW 65254,N'Có procedure/trigger đã được sửa sau migration 372; không ghi đè thay đổi mới.',1;

/* A DRAFT containing multiple source HUs for one LOT cannot be posted after restoring the old 315 guard. */
IF EXISTS
(
    SELECT l.OperationId,l.MaterialLotId
    FROM MES.FVN_HandlingUnitOperationLine l
    JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
    WHERE o.OperationType='MERGE' AND o.OperationStatus='DRAFT' AND l.LineRole='SOURCE'
    GROUP BY l.OperationId,l.MaterialLotId
    HAVING COUNT(DISTINCT l.HandlingUnitId)>1
)
 THROW 65255,N'Còn MERGE DRAFT có nhiều HU nguồn cùng LOT; hãy POST hoặc CANCEL trước rollback 372.',1;

BEGIN TRY
 BEGIN TRANSACTION;
 /* Backup lưu nguyên văn OBJECT_DEFINITION: proc còn tồn tại nên chạy bằng ALTER; trigger đã DROP nên chạy bằng CREATE. */
 IF CHARINDEX(N'CREATE PROCEDURE',@OriginalProc)>0
    SET @OriginalProc=STUFF(@OriginalProc,CHARINDEX(N'CREATE PROCEDURE',@OriginalProc),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@OriginalProc)=0
    THROW 65256,N'Không xác định được CREATE/ALTER AddLine trong backup 372.',1;
 IF CHARINDEX(N'CREATE TRIGGER',@OriginalSource)=0
 BEGIN
    IF CHARINDEX(N'ALTER TRIGGER',@OriginalSource)=0 THROW 65257,N'Không xác định được CREATE/ALTER trigger nguồn trong backup 372.',1;
    SET @OriginalSource=STUFF(@OriginalSource,CHARINDEX(N'ALTER TRIGGER',@OriginalSource),5,N'CREATE');
 END;
 IF CHARINDEX(N'CREATE TRIGGER',@OriginalPost)=0
 BEGIN
    IF CHARINDEX(N'ALTER TRIGGER',@OriginalPost)=0 THROW 65258,N'Không xác định được CREATE/ALTER trigger POST trong backup 372.',1;
    SET @OriginalPost=STUFF(@OriginalPost,CHARINDEX(N'ALTER TRIGGER',@OriginalPost),5,N'CREATE');
 END;
 DROP TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard;
 DROP TRIGGER MES.tr_FVN_HUOperation_MergePostGuard;
 EXEC sys.sp_executesql @OriginalProc;
 EXEC sys.sp_executesql @OriginalSource;
 EXEC sys.sp_executesql @OriginalPost;

 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='372';
 DROP TABLE MES.FVN_HandlingUnitMergeSourceGuard372Backup;
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='372';
GO
