/* 429 - N-14: hai proc mới, không sửa đối tượng nào đang có.
   PostSplit: ghi sổ tách trong Finish và chuyển việc giữ sang thùng đầu ra trong CÙNG giao dịch.
   Finalize : ghi sổ mọi chứng từ ghép + AddResult + Link trong CÙNG giao dịch.
   CHƯA chạy trên SQL Server. Rollback: Rollback/429_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRY
IF DB_NAME()<>N'FVN_PCTP' THROW 66320,N'Migration 429 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='429' AND MigrationName<>N'Atomic LotPlan finish') THROW 66329,N'Số 429 đã dùng cho việc khác.',1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('365','382','426','428'))<>4 THROW 66330,N'Cần 365, 382, 426 và 428 trước 429.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_PostSplit',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_PostSplit AS RETURN 0;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_LotPlan_PostSplit @LotPlanId bigint,@OperationId bigint,@ActorCode nvarchar(128)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @Res nvarchar(255),@Rc int,@Status varchar(12),@OpStatus varchar(12),@Src bigint,@Seq int,@Qty decimal(19,6),@By nvarchar(128);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Res=N''LOTPLAN|''+SiteCode+N''|''+Kind+N''|''+PartNo FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
  IF @Res IS NULL THROW 65715,N''Không tìm thấy kế hoạch.'',1;
  EXEC @Rc=sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
  IF @Rc<0 THROW 65731,N''Mã hàng đang được người khác thao tác, thử lại.'',1;
  SELECT @Status=PlanStatus FROM MES.FVN_LotPlan WITH(UPDLOCK,HOLDLOCK) WHERE LotPlanId=@LotPlanId;
  IF @Status<>''COMPLETE'' THROW 66321,N''Kế hoạch không ở trạng thái COMPLETE.'',1;
  SELECT @OpStatus=OperationStatus FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
  WHERE OperationId=@OperationId AND OperationType=''SPLIT'' AND IdempotencyKey LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),@LotPlanId)+N''-SPLIT-%'';
  IF @OpStatus IS NULL THROW 66322,N''Chứng từ tách không thuộc kế hoạch này.'',1;
  SELECT @Src=HandlingUnitId FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''SOURCE'';
  SELECT @Seq=LineSeq,@Qty=Quantity,@By=ScannedBy FROM MES.FVN_LotPlanScan WITH(UPDLOCK,HOLDLOCK)
  WHERE LotPlanId=@LotPlanId AND HandlingUnitId=@Src;
  IF @Seq IS NULL
  BEGIN
   IF @OpStatus<>''POSTED'' THROW 66323,N''Thùng nguồn của chứng từ tách không nằm trong kế hoạch.'',1;
   COMMIT TRANSACTION; RETURN;   /* gọi lại sau khi đã chuyển giữ xong */
  END;
  EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@OperationId,@ActorCode=@ActorCode;
  IF ISNULL((SELECT SUM(Quantity) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole=''OUTPUT''),0)<>@Qty
   THROW 66324,N''Tổng đầu ra tách không bằng số lượng đã quét.'',1;
  DELETE MES.FVN_LotPlanScan WHERE LotPlanId=@LotPlanId AND HandlingUnitId=@Src;
  INSERT MES.FVN_LotPlanScan(LotPlanId,LineSeq,HandlingUnitId,QrPayload,Quantity,ScannedBy)
  SELECT @LotPlanId,@Seq,h.HandlingUnitId,h.QrPayload,x.Qty,@By
  FROM (SELECT HandlingUnitId,SUM(Quantity) AS Qty,MIN([LineNo]) AS FirstLine FROM MES.FVN_HandlingUnitOperationLine
        WHERE OperationId=@OperationId AND LineRole=''OUTPUT'' GROUP BY HandlingUnitId) x
  JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=x.HandlingUnitId
  ORDER BY x.FirstLine;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH;
END;');
IF OBJECT_ID(N'MES.usp_FVN_LotPlan_Finalize',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_LotPlan_Finalize AS RETURN 0;');
EXEC(N'ALTER PROCEDURE MES.usp_FVN_LotPlan_Finalize @LotPlanId bigint,@Boxes xml,@ActorCode nvarchar(128)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @Res nvarchar(255),@Rc int,@Status varchar(12),@Site nvarchar(30),@Op bigint,@First nvarchar(850);
 DECLARE @B TABLE(BoxNo int NOT NULL PRIMARY KEY,OperationId bigint NULL,Qr nvarchar(850) NULL);
 DECLARE @C TABLE(HandlingUnitId bigint NOT NULL);
 INSERT @B(BoxNo,OperationId,Qr)
 SELECT x.value(''@no'',''int''),x.value(''@op'',''bigint''),x.value(''@qr'',''nvarchar(850)'') FROM @Boxes.nodes(''/boxes/b'') t(x);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Res=N''LOTPLAN|''+SiteCode+N''|''+Kind+N''|''+PartNo,@Site=SiteCode FROM MES.FVN_LotPlan WHERE LotPlanId=@LotPlanId;
  IF @Res IS NULL THROW 65715,N''Không tìm thấy kế hoạch.'',1;
  EXEC @Rc=sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
  IF @Rc<0 THROW 65731,N''Mã hàng đang được người khác thao tác, thử lại.'',1;
  SELECT @Status=PlanStatus FROM MES.FVN_LotPlan WITH(UPDLOCK,HOLDLOCK) WHERE LotPlanId=@LotPlanId;
  IF @Status=''LINKED''   /* mất kết nối sau COMMIT rồi gọi lại */
  BEGIN
   SELECT BoxNo,ResultQr FROM MES.FVN_LotPlanResult WHERE LotPlanId=@LotPlanId ORDER BY BoxNo;
   COMMIT TRANSACTION; RETURN;
  END;
  IF @Status<>''COMPLETE'' THROW 66321,N''Kế hoạch không ở trạng thái COMPLETE.'',1;
  IF NOT EXISTS(SELECT 1 FROM @B) OR (SELECT MIN(BoxNo) FROM @B)<>1 OR (SELECT MAX(BoxNo) FROM @B)<>(SELECT COUNT(*) FROM @B)
     OR EXISTS(SELECT 1 FROM @B WHERE (OperationId IS NULL AND NULLIF(Qr,N'''') IS NULL) OR (OperationId IS NOT NULL AND Qr IS NOT NULL))
   THROW 66325,N''Danh sách thùng kết quả không hợp lệ.'',1;
  IF EXISTS(SELECT 1 FROM @B b WHERE b.OperationId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation o WITH(UPDLOCK,HOLDLOCK)
       WHERE o.OperationId=b.OperationId AND o.OperationType=''MERGE'' AND o.OperationStatus IN(''DRAFT'',''POSTED'')
         AND o.IdempotencyKey LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),@LotPlanId)+N''-MERGE-%''))
   THROW 66326,N''Có chứng từ ghép không thuộc kế hoạch hoặc đã hủy.'',1;
  IF EXISTS(SELECT 1 FROM @B b WHERE b.OperationId IS NOT NULL
       AND (SELECT COUNT(DISTINCT l.HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine l WHERE l.OperationId=b.OperationId AND l.LineRole=''OUTPUT'')<>1)
   THROW 66327,N''Mỗi chứng từ ghép phải có đúng 1 thùng đầu ra.'',1;
  /* Mọi thùng đang quét phải được dùng đúng một lần, không thừa không thiếu */
  INSERT @C(HandlingUnitId)
  SELECT s.HandlingUnitId FROM @B b CROSS APPLY (SELECT DISTINCT l.HandlingUnitId FROM MES.FVN_HandlingUnitOperationLine l
        WHERE l.OperationId=b.OperationId AND l.LineRole=''SOURCE'') s;
  INSERT @C(HandlingUnitId)
  SELECT h.HandlingUnitId FROM @B b JOIN MES.FVN_HandlingUnit h ON h.QrPayload=b.Qr AND h.SiteCode=@Site WHERE b.OperationId IS NULL;
  IF EXISTS(SELECT HandlingUnitId FROM @C GROUP BY HandlingUnitId HAVING COUNT(*)>1)
     OR EXISTS(SELECT HandlingUnitId FROM @C EXCEPT SELECT HandlingUnitId FROM MES.FVN_LotPlanScan WHERE LotPlanId=@LotPlanId)
     OR EXISTS(SELECT HandlingUnitId FROM MES.FVN_LotPlanScan WHERE LotPlanId=@LotPlanId EXCEPT SELECT HandlingUnitId FROM @C)
   THROW 66328,N''Thùng kết quả không khớp các thùng đã quét của kế hoạch.'',1;

  DECLARE ops CURSOR LOCAL STATIC FOR SELECT OperationId FROM @B WHERE OperationId IS NOT NULL ORDER BY BoxNo;
  OPEN ops; FETCH NEXT FROM ops INTO @Op;
  WHILE @@FETCH_STATUS=0
  BEGIN
   EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=@Op,@ActorCode=@ActorCode;
   FETCH NEXT FROM ops INTO @Op;
  END;
  CLOSE ops; DEALLOCATE ops;

  UPDATE b SET Qr=h.QrPayload FROM @B b
  CROSS APPLY (SELECT TOP(1) l.HandlingUnitId FROM MES.FVN_HandlingUnitOperationLine l WHERE l.OperationId=b.OperationId AND l.LineRole=''OUTPUT'') o
  JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=o.HandlingUnitId;
  DELETE MES.FVN_LotPlanResult WHERE LotPlanId=@LotPlanId;
  INSERT MES.FVN_LotPlanResult(LotPlanId,BoxNo,ResultQr) SELECT @LotPlanId,BoxNo,LTRIM(RTRIM(Qr)) FROM @B;
  SELECT @First=Qr FROM @B WHERE BoxNo=1;
  EXEC MES.usp_FVN_LotPlan_Link @LotPlanId=@LotPlanId,@ResultQr=@First;
  SELECT BoxNo,ResultQr FROM MES.FVN_LotPlanResult WHERE LotPlanId=@LotPlanId ORDER BY BoxNo;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH;
END;');
/* Cấp quyền EXECUTE giống hệt proc Link đang chạy */
DECLARE @g nvarchar(max)=N'';
SELECT @g=@g+CASE WHEN p.state='D' THEN N'DENY' ELSE N'GRANT' END+N' EXECUTE ON OBJECT::MES.'+v.n+N' TO '+QUOTENAME(USER_NAME(p.grantee_principal_id))+N';'
FROM sys.database_permissions p CROSS JOIN (VALUES(N'usp_FVN_LotPlan_PostSplit'),(N'usp_FVN_LotPlan_Finalize')) v(n)
WHERE p.class=1 AND p.major_id=OBJECT_ID(N'MES.usp_FVN_LotPlan_Link') AND p.permission_name='EXECUTE';
IF @g<>N'' EXEC sys.sp_executesql @g;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='429')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('429',N'Atomic LotPlan finish');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
