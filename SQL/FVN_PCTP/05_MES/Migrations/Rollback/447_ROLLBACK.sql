/* Rollback 447. An toàn cả khi 447 chưa chạy hoặc chạy dở.
   Bảng FVN_HandlingUnitRelabel chỉ bị xóa khi RỖNG; đã có dữ liệu thì giữ để audit (thùng đã dán lại vẫn dùng QR mới).
   Sau rollback, ResolveQr không còn chặn QR cũ: chỉ chạy khi client bản mới đã gỡ. */
IF @@TRANCOUNT>0 ROLLBACK; /* phiên SSMS còn giao dịch treo từ lần chạy lỗi */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 69800,N'Chỉ chạy trong FVN_PCTP.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_ModuleBackup_447',N'U') IS NOT NULL
BEGIN
 DECLARE @d nvarchar(max),@p int,@n sysname;
 DECLARE c CURSOR LOCAL STATIC FOR SELECT ObjectName,OriginalDefinition FROM MES.FVN_ModuleBackup_447;
 OPEN c; FETCH NEXT FROM c INTO @n,@d;
 WHILE @@FETCH_STATUS=0
 BEGIN
  SET @p=CHARINDEX(N'CREATE',@d); SET @d=STUFF(@d,@p,6,N'ALTER'); EXEC sys.sp_executesql @d;
  FETCH NEXT FROM c INTO @n,@d;
 END;
 CLOSE c; DEALLOCATE c;
 DROP TABLE MES.FVN_ModuleBackup_447;
END;
IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_RetiredQr',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_HandlingUnit_RetiredQr;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Relabel_Plan',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_Relabel_Plan;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Relabel_List',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_Relabel_List;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Relabel_Apply',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_Relabel_Apply;
IF OBJECT_ID(N'MES.FVN_HandlingUnitRelabel',N'U') IS NOT NULL
BEGIN
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitRelabel) DROP TABLE MES.FVN_HandlingUnitRelabel;
END;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='447';
COMMIT;
GO
