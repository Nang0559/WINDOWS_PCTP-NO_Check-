/* Rollback 447. Giữ bảng FVN_HandlingUnitRelabel để audit; thùng đã dán lại tem vẫn dùng QR mới.
   Sau rollback, ResolveQr không còn chặn QR cũ: chỉ chạy khi client bản mới đã gỡ. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 69800,N'Chỉ chạy trong FVN_PCTP.',1;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max),@p int,@n sysname;
DECLARE c CURSOR LOCAL STATIC FOR SELECT ObjectName,OriginalDefinition FROM MES.FVN_ModuleBackup_447;
OPEN c; FETCH NEXT FROM c INTO @n,@d;
WHILE @@FETCH_STATUS=0
BEGIN
 SET @p=CHARINDEX(N'CREATE',@d); SET @d=STUFF(@d,@p,6,N'ALTER'); EXEC sys.sp_executesql @d;
 FETCH NEXT FROM c INTO @n,@d;
END;
CLOSE c; DEALLOCATE c;
DROP TRIGGER MES.tr_FVN_HandlingUnit_RetiredQr;
DROP PROCEDURE MES.usp_FVN_HandlingUnit_Relabel_Plan,MES.usp_FVN_HandlingUnit_Relabel_List,MES.usp_FVN_HandlingUnit_Relabel_Apply;
DROP TABLE MES.FVN_ModuleBackup_447;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='447';
COMMIT;
GO
