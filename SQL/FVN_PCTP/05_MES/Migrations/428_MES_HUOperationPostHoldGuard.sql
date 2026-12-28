/* 428 - N-13: proc Post ghi sự kiện *_SOURCE_RETIRED nên guard chờ SPLIT_OUT/MERGE_OUT không chạy. Chặn tại lúc chứng từ chuyển POSTED.
   CHƯA chạy trên SQL Server. Rollback: Rollback/428_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
BEGIN TRY
IF DB_NAME()<>N'FVN_PCTP' THROW 66300,N'Migration 428 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='428' AND MigrationName<>N'Hold and CORQ guard at HU operation posting') THROW 66301,N'Số 428 đã dùng cho việc khác.',1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('411','426'))<>2 THROW 66302,N'Cần 411 và 426 trước 428.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.trg_FVN_HUOperation_PostHoldGuard',N'TR') IS NULL
 EXEC(N'CREATE TRIGGER MES.trg_FVN_HUOperation_PostHoldGuard ON MES.FVN_HandlingUnitOperation AFTER UPDATE AS RETURN;');
EXEC(N'ALTER TRIGGER MES.trg_FVN_HUOperation_PostHoldGuard ON MES.FVN_HandlingUnitOperation AFTER UPDATE
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT UPDATE(OperationStatus) RETURN;
 DECLARE @Plan bigint,@m nvarchar(300),@Res nvarchar(255),@Rc int;
 /* Xếp hàng với LotPlan_Create / RecordScan để không lọt lượt quét xen giữa lúc kiểm và lúc RETIRED */
 SELECT TOP(1) @Res=N''LOTPLAN|''+i.SiteCode+N''|''+CASE WHEN ml.LotType=''FG'' THEN N''FG'' ELSE N''COMPONENT'' END+N''|''+l.PartNo
 FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
 JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=i.OperationId AND l.LineRole=''SOURCE''
 JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=l.MaterialLotId
 WHERE i.OperationStatus=''POSTED'' AND d.OperationStatus<>''POSTED'';
 IF @Res IS NULL RETURN;
 EXEC @Rc=sp_getapplock @Resource=@Res,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
 IF @Rc<0 THROW 65731,N''Mã hàng đang được người khác thao tác, thử lại.'',1;
 SELECT TOP(1) @Plan=k.LotPlanId
 FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
 JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=i.OperationId AND l.LineRole=''SOURCE''
 JOIN MES.vw_FVN_LotPlanHeldHu k ON k.HandlingUnitId=l.HandlingUnitId
 WHERE i.OperationStatus=''POSTED'' AND d.OperationStatus<>''POSTED''
   AND i.IdempotencyKey NOT LIKE N''LOTPLAN-''+CONVERT(nvarchar(20),k.LotPlanId)+N''-%'';
 IF @Plan IS NOT NULL
 BEGIN
  SET @m=N''Thùng đang được kế hoạch LOT #''+CONVERT(nvarchar(20),@Plan)+N'' giữ, không ghi sổ tách/ghép được.'';
  THROW 65763,@m,1;
 END;
 IF EXISTS(SELECT 1 FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
   JOIN MES.FVN_HandlingUnitOperationLine x ON x.OperationId=i.OperationId AND x.LineRole=''SOURCE''
   JOIN MES.FVN_CustomerOrderPartHuIssue c ON c.HandlingUnitId=x.HandlingUnitId
   JOIN MES.FVN_CustomerOrderPartRequestIssueLine q ON q.IssueLineId=c.IssueLineId
   WHERE i.OperationStatus=''POSTED'' AND d.OperationStatus<>''POSTED'' AND q.Quantity>q.ReturnedQty)
  THROW 68423,N''HU đã xuất theo CORQ (chưa trả hết), không được ghi sổ tách/ghép.'',1;
END;');
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='428')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('428',N'Hold and CORQ guard at HU operation posting');
COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
