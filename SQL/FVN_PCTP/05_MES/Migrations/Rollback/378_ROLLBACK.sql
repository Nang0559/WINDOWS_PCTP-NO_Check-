/* Rollback 378: khôi phục định nghĩa hai writer từ MES.FVN_Writer378Backup. Chặn nếu đã có HU mang LabelId (writer cũ sẽ ghi QR cũ). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66420,N'Rollback 378 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='378') THROW 66421,N'Migration 378 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_Writer378Backup',N'U') IS NULL THROW 66422,N'Thiếu MES.FVN_Writer378Backup.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='379')
    THROW 66423,N'ROLLBACK BLOCKED: 379 đã xóa hạ tầng QR cũ mà writer cũ cần. Dùng forward-fix.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId IS NOT NULL AND LEFT(QrPayload,4) COLLATE Latin1_General_BIN2=N'FVN|')
    THROW 66424,N'ROLLBACK BLOCKED: đã có HU mang QR FVN v3; writer cũ không biết LabelId.',1;
GO
DECLARE @n sysname,@d nvarchar(max),@id int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ObjectName,DefinitionBefore FROM MES.FVN_Writer378Backup;
OPEN c; FETCH NEXT FROM c INTO @n,@d;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @id=OBJECT_ID(@n,N'P');
    IF @id IS NOT NULL EXEC(N'DROP PROCEDURE '+@n);
    EXEC sys.sp_executesql @d;
    FETCH NEXT FROM c INTO @n,@d;
END;
CLOSE c; DEALLOCATE c;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='378';
DROP TABLE MES.FVN_Writer378Backup;
GO
