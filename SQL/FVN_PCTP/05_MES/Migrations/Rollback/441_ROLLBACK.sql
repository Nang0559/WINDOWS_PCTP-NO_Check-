/* Rollback 441: chỉ gỡ khối M441 trên định nghĩa ĐANG CHẠY (không nạp lại bản backup, tránh mất bản vá sau như 450).
   Không sửa dữ liệu; giữ unique index và các lệnh đã tạo. Chạy lại an toàn. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64810,'Sai database.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_CreateFromPlan'));
 DECLARE @a int, @b int, @i int;
 IF @Def IS NULL THROW 64811,'Khong doc duoc SP.',1;
 SET @a=CHARINDEX(N'/*M441*/',@Def);
 IF @a>0
 BEGIN
  SET @b=CHARINDEX(N'IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder WHERE SiteCode=@Site AND OrderNo=@OrderNo)',@Def,@a);
  IF @b=0 THROW 64812,'Anchor khong khop. Khong sua gi.',1;
  SET @Def=STUFF(@Def,@a,@b-@a,N'IF NULLIF(LTRIM(RTRIM(@OrderNo)),N'''') IS NULL THROW 53410,''OrderNo is required.'',1;
   ');
  IF CHARINDEX(N'CREATE OR ALTER',@Def)=0
  BEGIN
   SET @i=CHARINDEX(N'CREATE',@Def);
   WHILE @i>0 AND LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@Def,@i+6,30),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' ')) NOT LIKE N'PROC%'
    SET @i=CHARINDEX(N'CREATE',@Def,@i+6);
   IF @i=0 THROW 64813,'Khong tim thay header.',1;
   SET @Def=STUFF(@Def,@i,6,N'ALTER');
  END;
  EXEC sys.sp_executesql @Def;
 END;
 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='441' AND MigrationName=N'ProductionOrder auto OrderNo';
 COMMIT;
 PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
