/* Rollback 448: khôi phục 5 thủ tục từ MES.FVN_Backup448, xóa 4 lookup. Giữ phiếu đã tạo và MES.FVN_ComponentNgScrapKey.
   Phải triển khai lại bản ứng dụng cũ cùng lúc. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 70040,N'Chỉ chạy trong FVN_PCTP.',1;
BEGIN TRANSACTION;
DECLARE @n nvarchar(300), @d nvarchar(max), @p int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ObjectName, DefinitionBefore FROM MES.FVN_Backup448;
OPEN c; FETCH NEXT FROM c INTO @n, @d;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @p = CHARINDEX(N'CREATE PROC', @d);
    SET @d = STUFF(@d, @p, 6, N'ALTER');
    EXEC sys.sp_executesql @d;
    FETCH NEXT FROM c INTO @n, @d;
END
CLOSE c; DEALLOCATE c;
DROP PROCEDURE MES.usp_FVN_ComponentNgReturn_ResolveCarton, MES.usp_FVN_ComponentNgReturn_SlotLookup,
               MES.usp_FVN_ComponentNgReturn_ConsumeLookup, MES.usp_FVN_ComponentReplacement_Lookup;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '448';
COMMIT;
