/* Trả SP Complete về bản trước 446 (giữ 442, 445). Muốn rollback cả 445 thì chạy file này TRƯỚC 445_ROLLBACK. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64980,'Sai database.',1;
DECLARE @Def nvarchar(max),@i int;
SELECT @Def=OriginalDefinition FROM MES.FVN_ModuleBackup_446 WHERE ObjectName=N'MES.usp_FVN_ProductionOperation_Complete';
IF @Def IS NULL THROW 64981,'Khong co backup.',1;
IF CHARINDEX(N'CREATE OR ALTER',@Def)=0
BEGIN
 SET @i=CHARINDEX(N'CREATE',@Def);
 WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
  SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
 SET @Def=STUFF(@Def,@i,6,N'ALTER');
END;
BEGIN TRANSACTION;
EXEC sys.sp_executesql @Def;
DROP PROCEDURE MES.usp_FVN_ConsumeScan_Assert;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='446' AND MigrationName=N'ConsumeScan enforce';
COMMIT;
