/*
 Migration 265: operational contracts for customer-order PART request queue and IFS outbox.
 Adds lease/ack/retry procedures for the 264 outbox and guarded cancellation for requests
 that have not issued stock. No external IFS API is called by SQL.
 SQL Server 2016 compatible. No CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62500,N'Migration 265 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='264')
 THROW 62501,N'Cần áp dụng migration 264 trước migration 265.',1;
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartIfsMoveOutbox',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'U') IS NULL
 THROW 62502,N'Thiếu bảng PART issue/outbox của migration 264.',1;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIfsOutbox_Claim',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Claim AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Claim
 @BatchSize int=20,@LeaseToken uniqueidentifier
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @BatchSize NOT BETWEEN 1 AND 200 OR @LeaseToken IS NULL
  THROW 62510,N'BatchSize (1..200) và LeaseToken là bắt buộc.',1;
 DECLARE @Now datetime2(3)=SYSUTCDATETIME();
 ;WITH C AS
 (
  SELECT TOP(@BatchSize) *
  FROM MES.FVN_CustomerOrderPartIfsMoveOutbox WITH(UPDLOCK,READPAST,ROWLOCK)
  WHERE (Status IN('PENDING','RETRY') AND NextAttemptAtUtc<=@Now)
     OR (Status='PROCESSING' AND LeaseUntilUtc<@Now)
  ORDER BY NextAttemptAtUtc,OutboxId
 )
 UPDATE C SET Status='PROCESSING',LeaseToken=@LeaseToken,
  LeaseUntilUtc=DATEADD(minute,5,@Now),AttemptCount=AttemptCount+1,LastError=NULL
 OUTPUT inserted.OutboxId,inserted.EventUid,inserted.EventKey,inserted.InventoryTransactionId,
  inserted.IssueLineId,inserted.SiteCode,inserted.PartNo,inserted.MaterialLotId,inserted.LotNo,
  inserted.Quantity,inserted.UomCode,inserted.FromLocationNo,inserted.ToLocationNo,
  inserted.MovementType,inserted.AttemptCount,inserted.LeaseToken,inserted.LeaseUntilUtc;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIfsOutbox_Acknowledge',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Acknowledge AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Acknowledge
 @OutboxId bigint,@LeaseToken uniqueidentifier,@ExternalTransactionId nvarchar(120)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @OutboxId<=0 OR @LeaseToken IS NULL OR NULLIF(LTRIM(RTRIM(@ExternalTransactionId)),N'') IS NULL
  THROW 62511,N'OutboxId, LeaseToken và ExternalTransactionId là bắt buộc.',1;
 UPDATE MES.FVN_CustomerOrderPartIfsMoveOutbox
  SET Status='ACKNOWLEDGED',ExternalTransactionId=@ExternalTransactionId,
      AcknowledgedAtUtc=SYSUTCDATETIME(),LeaseToken=NULL,LeaseUntilUtc=NULL,LastError=NULL
 WHERE OutboxId=@OutboxId AND Status='PROCESSING' AND LeaseToken=@LeaseToken;
 IF @@ROWCOUNT<>1
 BEGIN
  IF EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartIfsMoveOutbox
    WHERE OutboxId=@OutboxId AND Status='ACKNOWLEDGED' AND ExternalTransactionId=@ExternalTransactionId)
   RETURN;
  THROW 62512,N'Outbox lease hết hạn hoặc event không còn PROCESSING.',1;
 END;
 SELECT OutboxId,EventKey,Status,ExternalTransactionId,AcknowledgedAtUtc
 FROM MES.FVN_CustomerOrderPartIfsMoveOutbox WHERE OutboxId=@OutboxId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIfsOutbox_Fail',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Fail AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Fail
 @OutboxId bigint,@LeaseToken uniqueidentifier,@ErrorMessage nvarchar(2000),
 @Retryable bit=1,@MaxAttempts int=12
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @OutboxId<=0 OR @LeaseToken IS NULL OR @MaxAttempts NOT BETWEEN 1 AND 50
  THROW 62513,N'OutboxId, LeaseToken hoặc MaxAttempts không hợp lệ.',1;
 UPDATE MES.FVN_CustomerOrderPartIfsMoveOutbox
  SET Status=CASE WHEN @Retryable=1 AND AttemptCount<@MaxAttempts THEN 'RETRY' ELSE 'DEAD' END,
      NextAttemptAtUtc=DATEADD(minute,
       CASE WHEN AttemptCount>10 THEN 1440 ELSE POWER(CONVERT(int,2),CASE WHEN AttemptCount>10 THEN 10 ELSE AttemptCount END) END,
       SYSUTCDATETIME()),
      LastError=LEFT(ISNULL(@ErrorMessage,N'IFS integration failed'),2000),
      LeaseToken=NULL,LeaseUntilUtc=NULL
 WHERE OutboxId=@OutboxId AND Status='PROCESSING' AND LeaseToken=@LeaseToken;
 IF @@ROWCOUNT<>1 THROW 62514,N'Outbox lease hết hạn hoặc event không còn PROCESSING.',1;
 SELECT OutboxId,EventKey,Status,AttemptCount,NextAttemptAtUtc,LastError
 FROM MES.FVN_CustomerOrderPartIfsMoveOutbox WHERE OutboxId=@OutboxId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Cancel',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Cancel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Cancel
 @RequestId bigint,@ActorCode nvarchar(100),@Reason nvarchar(400)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @RequestId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
    OR NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL
  THROW 62515,N'RequestId, ActorCode và lý do hủy là bắt buộc.',1;
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @Status varchar(20),@Issued decimal(19,6);
  SELECT @Status=Status FROM MES.FVN_CustomerOrderPartRequest WITH(UPDLOCK,HOLDLOCK)
  WHERE RequestId=@RequestId;
  IF @Status IS NULL THROW 62516,N'Không tìm thấy request.',1;
  SELECT @Issued=ISNULL(SUM(Quantity),0)
  FROM MES.FVN_CustomerOrderPartRequestIssueLine WITH(UPDLOCK,HOLDLOCK)
  WHERE RequestId=@RequestId;
  IF @Issued>0 OR @Status IN('PARTIAL','ISSUED')
   THROW 62517,N'Đã xuất PART; không được hủy trực tiếp. Cần nghiệp vụ hoàn/trả kho có ledger riêng.',1;
  IF @Status<>'REQUESTED' THROW 62518,N'Chỉ request REQUESTED chưa xuất mới được hủy.',1;
  UPDATE MES.FVN_CustomerOrderPartRequest
   SET Status='CANCELLED',ClosedAtUtc=SYSUTCDATETIME(),
       UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
  WHERE RequestId=@RequestId AND Status='REQUESTED';
  IF @@ROWCOUNT<>1 THROW 62519,N'Trạng thái request đã thay đổi; tải lại danh sách.',1;
  COMMIT;
  SELECT RequestId,RequestNo,Status,@Reason AS CancelReason
  FROM MES.FVN_CustomerOrderPartRequest WHERE RequestId=@RequestId;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK;
  THROW;
 END CATCH
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartRequest_Queue',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Queue AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartRequest_Queue
 @SiteCode nvarchar(30),@Status varchar(20)=NULL,@CustomerNo nvarchar(30)=NULL,
 @PartNo nvarchar(100)=NULL,@DestinationSlotId int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 SELECT q.RequestId,q.RequestNo,q.SiteCode,q.CustomerNo,q.OrderNo,q.CustomerPartNo,
        q.PartNo,q.RequestedQty,q.DestinationSlotId,q.Status,q.CreatedAtUtc,
        ISNULL(x.IssuedQty,0) AS IssuedQty,q.RequestedQty-ISNULL(x.IssuedQty,0) AS RemainingQty,
        x.LastIssuedAtUtc
 FROM MES.FVN_CustomerOrderPartRequest q
 OUTER APPLY
 (
  SELECT SUM(l.Quantity) AS IssuedQty,MAX(l.IssuedAtUtc) AS LastIssuedAtUtc
  FROM MES.FVN_CustomerOrderPartRequestIssueLine l WHERE l.RequestId=q.RequestId
 ) x
 WHERE q.SiteCode=@SiteCode
  AND (@Status IS NULL OR q.Status=@Status)
  AND (@CustomerNo IS NULL OR q.CustomerNo=@CustomerNo)
  AND (@PartNo IS NULL OR q.PartNo=@PartNo)
  AND (@DestinationSlotId IS NULL OR q.DestinationSlotId=@DestinationSlotId)
 ORDER BY CASE q.Status WHEN 'REQUESTED' THEN 0 WHEN 'PARTIAL' THEN 1 WHEN 'ISSUED' THEN 2 ELSE 3 END,
          q.CreatedAtUtc,q.RequestId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartSupplyRule_List',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartSupplyRule_List AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartSupplyRule_List
 @SiteCode nvarchar(30),@CustomerNo nvarchar(30)=NULL,@PartNo nvarchar(100)=NULL
AS
BEGIN
 SET NOCOUNT ON;
 SELECT r.RuleId,r.SiteCode,r.CustomerNo,c.ShortName AS CustomerName,r.PartNo,
        ip.Description AS PartDescription,r.SourceAreaCode,r.DestinationSlotId,
        s.SlotNumber,r.IsActive,r.EffectiveFrom,r.EffectiveTo,r.UpdatedAtUtc,r.UpdatedBy
 FROM MES.FVN_CustomerOrderPartSupplyRule r
 LEFT JOIN MES.FVN_CustomerMap c ON c.SiteCode=r.SiteCode AND c.CustomerNo=r.CustomerNo
 LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=r.SiteCode AND ip.PartNo=r.PartNo
 LEFT JOIN dbo.FVN_Slot s ON s.SiteCode=r.SiteCode AND s.SlotId=r.DestinationSlotId
 WHERE r.SiteCode=@SiteCode
  AND (@CustomerNo IS NULL OR r.CustomerNo=@CustomerNo)
  AND (@PartNo IS NULL OR r.PartNo=@PartNo)
 ORDER BY r.CustomerNo,r.PartNo;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='265')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('265',N'Customer-order PART queue, guarded cancellation and IFS outbox operations');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='265';
GO
