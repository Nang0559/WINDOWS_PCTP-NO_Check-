/* Rollback 427. Chạy trước Rollback 425. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRY
IF DB_NAME()<>N'FVN_PCTP' THROW 66280,N'Migration 427 chỉ chạy trong FVN_PCTP.',1;
BEGIN TRANSACTION;
DECLARE @d nvarchar(max),@h int,@a int,@b int;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_ApplyCounts'));
SET @d=REPLACE(@d,N'WHEN PrevPass>=2 AND PrevQty=Qty THEN PrevPass',N'WHEN PrevPass>=2 THEN PrevPass');
SET @h=PATINDEX(N'%CREATE%PROC%',@d); SET @d=STUFF(@d,@h,6,N'ALTER'); EXEC sys.sp_executesql @d;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_Cancel'));
SET @a=CHARINDEX(N'/*427*/',@d); SET @b=CHARINDEX(N'/*427end*/',@d);
IF @a>0 AND @b>@a SET @d=STUFF(@d,@a,@b+LEN(N'/*427end*/')-@a,N'');
SET @h=PATINDEX(N'%CREATE%PROC%',@d); SET @d=STUFF(@d,@h,6,N'ALTER'); EXEC sys.sp_executesql @d;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_ApproveAndPost'));
SET @a=CHARINDEX(N'/*427*/',@d); SET @b=CHARINDEX(N'/*427end*/',@d);
IF @a>0 AND @b>@a SET @d=STUFF(@d,@a,@b+LEN(N'/*427end*/')-@a,N'');
SET @h=PATINDEX(N'%CREATE%PROC%',@d); SET @d=STUFF(@d,@h,6,N'ALTER'); EXEC sys.sp_executesql @d;
SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Stocktake_Reject'));
SET @a=CHARINDEX(N'/*427*/',@d); SET @b=CHARINDEX(N'/*427end*/',@d);
IF @a>0 AND @b>@a SET @d=STUFF(@d,@a,@b+LEN(N'/*427end*/')-@a,N'');
SET @h=PATINDEX(N'%CREATE%PROC%',@d); SET @d=STUFF(@d,@h,6,N'ALTER'); EXEC sys.sp_executesql @d;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='427' AND MigrationName=N'Stocktake recount reset and cancel separation';
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
