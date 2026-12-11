/*
 Migration 253: transactional outbox for IFS MOVE acknowledgement.
 The outbox is NOT a direct write to IFS tables. An authorized integration worker must
 claim the event, call the supported IFS API, then acknowledge/retry it.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58500,N'Migration 253 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='252')
    THROW 58501,N'Cần chạy migration 252 trước migration 253.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputDistribution',N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NULL
    THROW 58502,N'Thiếu bảng nhận kho, phân chia hoặc IFS InventoryPart mirror.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.FVN_ProductionOutputIfsMoveOutbox',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputIfsMoveOutbox
        (
            OutboxId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_OutputIfsMoveOutbox PRIMARY KEY,
            EventUid uniqueidentifier NOT NULL CONSTRAINT DF_FVN_OutputIfsOutbox_Uid DEFAULT NEWSEQUENTIALID(),
            EventKey nvarchar(180) NOT NULL,
            InventoryTransactionId bigint NOT NULL,
            ReceiptId bigint NOT NULL,
            SiteCode nvarchar(30) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            MaterialLotId bigint NOT NULL,
            LotNo nvarchar(120) NOT NULL,
            Quantity decimal(19,6) NOT NULL,
            UomCode nvarchar(30) NOT NULL,
            FromLocationNo nvarchar(100) NOT NULL,
            ToLocationNo nvarchar(100) NOT NULL,
            MovementType varchar(20) NOT NULL CONSTRAINT DF_FVN_OutputIfsOutbox_Move DEFAULT('MOVE'),
            Status varchar(16) NOT NULL CONSTRAINT DF_FVN_OutputIfsOutbox_Status DEFAULT('PENDING'),
            AttemptCount int NOT NULL CONSTRAINT DF_FVN_OutputIfsOutbox_Attempt DEFAULT(0),
            NextAttemptAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputIfsOutbox_Next DEFAULT SYSUTCDATETIME(),
            LeaseToken uniqueidentifier NULL,
            LeaseUntilUtc datetime2(3) NULL,
            ExternalTransactionId nvarchar(120) NULL,
            AckPayload nvarchar(max) NULL,
            LastError nvarchar(2000) NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputIfsOutbox_Created DEFAULT SYSUTCDATETIME(),
            AcknowledgedAtUtc datetime2(3) NULL,
            CONSTRAINT UQ_FVN_OutputIfsOutbox_EventUid UNIQUE(EventUid),
            CONSTRAINT UQ_FVN_OutputIfsOutbox_EventKey UNIQUE(EventKey),
            CONSTRAINT UQ_FVN_OutputIfsOutbox_InventoryTxn UNIQUE(InventoryTransactionId),
            CONSTRAINT FK_FVN_OutputIfsOutbox_Receipt FOREIGN KEY(ReceiptId)
                REFERENCES MES.FVN_ProductionOutputReceipt(ReceiptId),
            CONSTRAINT CK_FVN_OutputIfsOutbox_Qty CHECK(Quantity>0 AND AttemptCount>=0),
            CONSTRAINT CK_FVN_OutputIfsOutbox_Status CHECK(Status IN('PENDING','PROCESSING','RETRY','ACKNOWLEDGED','DEAD'))
        );
        CREATE INDEX IX_FVN_OutputIfsOutbox_Claim
            ON MES.FVN_ProductionOutputIfsMoveOutbox(Status,NextAttemptAtUtc,OutboxId)
            INCLUDE(LeaseUntilUtc,AttemptCount);
    END;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF OBJECT_ID(N'MES.TR_FVN_ProductionOutputReceipt_IfsOutbox',N'TR') IS NOT NULL
    DROP TRIGGER MES.TR_FVN_ProductionOutputReceipt_IfsOutbox;
GO
CREATE TRIGGER MES.TR_FVN_ProductionOutputReceipt_IfsOutbox
ON MES.FVN_ProductionOutputReceipt
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM inserted i JOIN deleted d ON d.ReceiptId=i.ReceiptId
                  WHERE i.ReceiptStatus='POSTED' AND d.ReceiptStatus<>'POSTED')
        RETURN;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN deleted d ON d.ReceiptId=i.ReceiptId
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=i.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistribution od ON od.DistributionId=l.DistributionId
        JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=od.MaterialLotId
        LEFT JOIN MES.FVN_SlotMesLocation smf ON smf.SiteCode=od.SiteCode AND smf.SlotId=od.SourceSlotId AND smf.IsPrimary=1 AND smf.IsActive=1
        LEFT JOIN MES.FVN_SlotMesLocation smt ON smt.SiteCode=v.SiteCode AND smt.SlotId=v.DestinationSlotId AND smt.IsPrimary=1 AND smt.IsActive=1
        LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=od.SiteCode AND ip.PartNo=od.PartNo AND ip.IsPresentInIfs=1
        WHERE i.ReceiptStatus='POSTED' AND d.ReceiptStatus<>'POSTED'
          AND (i.InventoryTransactionId IS NULL OR smf.LocationNo IS NULL OR smt.LocationNo IS NULL OR ip.UnitMeas IS NULL)
    )
        THROW 58503,N'Không tạo được IFS outbox: thiếu InventoryTransactionId, Location hoặc IFS UOM.',1;

    INSERT MES.FVN_ProductionOutputIfsMoveOutbox
        (EventKey,InventoryTransactionId,ReceiptId,SiteCode,PartNo,MaterialLotId,LotNo,
         Quantity,UomCode,FromLocationNo,ToLocationNo,MovementType,Status)
    SELECT N'FVN-MOVE-'+CONVERT(nvarchar(30),i.InventoryTransactionId),
           i.InventoryTransactionId,i.ReceiptId,od.SiteCode,od.PartNo,od.MaterialLotId,ml.LotNo,
           i.Qty,ip.UnitMeas,smf.LocationNo,smt.LocationNo,'MOVE','PENDING'
    FROM inserted i
    JOIN deleted d ON d.ReceiptId=i.ReceiptId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=i.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution od ON od.DistributionId=l.DistributionId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=od.MaterialLotId
    JOIN MES.FVN_SlotMesLocation smf ON smf.SiteCode=od.SiteCode AND smf.SlotId=od.SourceSlotId AND smf.IsPrimary=1 AND smf.IsActive=1
    JOIN MES.FVN_SlotMesLocation smt ON smt.SiteCode=v.SiteCode AND smt.SlotId=v.DestinationSlotId AND smt.IsPrimary=1 AND smt.IsActive=1
    JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=od.SiteCode AND ip.PartNo=od.PartNo AND ip.IsPresentInIfs=1
    WHERE i.ReceiptStatus='POSTED' AND d.ReceiptStatus<>'POSTED'
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputIfsMoveOutbox x
                     WHERE x.InventoryTransactionId=i.InventoryTransactionId);
END;
GO

/* Fail closed instead of silently skipping already-posted receipts with missing IFS mapping/UOM. */
IF EXISTS
(
    SELECT 1
    FROM MES.FVN_ProductionOutputReceipt r
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=r.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
    LEFT JOIN MES.FVN_SlotMesLocation smf ON smf.SiteCode=d.SiteCode AND smf.SlotId=d.SourceSlotId AND smf.IsPrimary=1 AND smf.IsActive=1
    LEFT JOIN MES.FVN_SlotMesLocation smt ON smt.SiteCode=v.SiteCode AND smt.SlotId=v.DestinationSlotId AND smt.IsPrimary=1 AND smt.IsActive=1
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=d.SiteCode AND ip.PartNo=d.PartNo AND ip.IsPresentInIfs=1
    WHERE r.ReceiptStatus='POSTED' AND r.InventoryTransactionId IS NOT NULL
      AND (smf.LocationNo IS NULL OR smt.LocationNo IS NULL OR ip.UnitMeas IS NULL)
)
    THROW 58510,N'Không thể tạo IFS outbox cho receipt cũ: thiếu Location mapping hoặc IFS UOM. Cần sửa master trước.',1;

/* Backfill receipt events posted before this outbox migration. */
INSERT MES.FVN_ProductionOutputIfsMoveOutbox
    (EventKey,InventoryTransactionId,ReceiptId,SiteCode,PartNo,MaterialLotId,LotNo,
     Quantity,UomCode,FromLocationNo,ToLocationNo,MovementType,Status)
SELECT N'FVN-MOVE-'+CONVERT(nvarchar(30),r.InventoryTransactionId),
       r.InventoryTransactionId,r.ReceiptId,d.SiteCode,d.PartNo,d.MaterialLotId,ml.LotNo,
       r.Qty,ip.UnitMeas,smf.LocationNo,smt.LocationNo,'MOVE','PENDING'
FROM MES.FVN_ProductionOutputReceipt r
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=r.DistributionLineId
JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=d.MaterialLotId
JOIN MES.FVN_SlotMesLocation smf ON smf.SiteCode=d.SiteCode AND smf.SlotId=d.SourceSlotId AND smf.IsPrimary=1 AND smf.IsActive=1
JOIN MES.FVN_SlotMesLocation smt ON smt.SiteCode=v.SiteCode AND smt.SlotId=v.DestinationSlotId AND smt.IsPrimary=1 AND smt.IsActive=1
JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=d.SiteCode AND ip.PartNo=d.PartNo AND ip.IsPresentInIfs=1
WHERE r.ReceiptStatus='POSTED' AND r.InventoryTransactionId IS NOT NULL
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputIfsMoveOutbox x
                 WHERE x.InventoryTransactionId=r.InventoryTransactionId);
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_IfsOutboxClaim',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxClaim AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxClaim
    @BatchSize int=20,
    @LeaseToken uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @BatchSize NOT BETWEEN 1 AND 200 OR @LeaseToken IS NULL
        THROW 58504,N'BatchSize (1..200) và LeaseToken là bắt buộc.',1;
    DECLARE @Now datetime2(3)=SYSUTCDATETIME();
    ;WITH ClaimRows AS
    (
        SELECT TOP(@BatchSize) *
        FROM MES.FVN_ProductionOutputIfsMoveOutbox WITH(UPDLOCK,READPAST,ROWLOCK)
        WHERE (Status IN('PENDING','RETRY') AND NextAttemptAtUtc<=@Now)
           OR (Status='PROCESSING' AND LeaseUntilUtc<@Now)
        ORDER BY NextAttemptAtUtc,OutboxId
    )
    UPDATE ClaimRows
       SET Status='PROCESSING',LeaseToken=@LeaseToken,
           LeaseUntilUtc=DATEADD(minute,5,@Now),AttemptCount=AttemptCount+1,LastError=NULL
    OUTPUT inserted.OutboxId,inserted.EventUid,inserted.EventKey,inserted.InventoryTransactionId,
           inserted.ReceiptId,inserted.SiteCode,inserted.PartNo,inserted.MaterialLotId,inserted.LotNo,
           inserted.Quantity,inserted.UomCode,inserted.FromLocationNo,inserted.ToLocationNo,
           inserted.MovementType,inserted.AttemptCount,inserted.LeaseToken,inserted.LeaseUntilUtc;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_IfsOutboxAcknowledge',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxAcknowledge AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxAcknowledge
    @OutboxId bigint,
    @LeaseToken uniqueidentifier,
    @ExternalTransactionId nvarchar(120),
    @AckPayload nvarchar(max)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @OutboxId<=0 OR @LeaseToken IS NULL OR NULLIF(LTRIM(RTRIM(@ExternalTransactionId)),N'') IS NULL
        THROW 58505,N'OutboxId, LeaseToken và ExternalTransactionId là bắt buộc.',1;
    IF @AckPayload IS NOT NULL AND ISJSON(@AckPayload)<>1
        THROW 58506,N'AckPayload phải là JSON hợp lệ.',1;
    UPDATE MES.FVN_ProductionOutputIfsMoveOutbox
       SET Status='ACKNOWLEDGED',ExternalTransactionId=@ExternalTransactionId,
           AckPayload=@AckPayload,AcknowledgedAtUtc=SYSUTCDATETIME(),
           LeaseToken=NULL,LeaseUntilUtc=NULL,LastError=NULL
     WHERE OutboxId=@OutboxId AND Status='PROCESSING' AND LeaseToken=@LeaseToken;
    IF @@ROWCOUNT<>1
    BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputIfsMoveOutbox
                  WHERE OutboxId=@OutboxId AND Status='ACKNOWLEDGED'
                    AND ExternalTransactionId=@ExternalTransactionId)
            RETURN;
        THROW 58507,N'Outbox lease hết hạn hoặc event không còn PROCESSING.',1;
    END;
    SELECT OutboxId,EventKey,Status,ExternalTransactionId,AcknowledgedAtUtc
    FROM MES.FVN_ProductionOutputIfsMoveOutbox WHERE OutboxId=@OutboxId;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_IfsOutboxFail',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxFail AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_IfsOutboxFail
    @OutboxId bigint,
    @LeaseToken uniqueidentifier,
    @ErrorMessage nvarchar(2000),
    @Retryable bit=1,
    @MaxAttempts int=12
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @OutboxId<=0 OR @LeaseToken IS NULL OR @MaxAttempts NOT BETWEEN 1 AND 50
        THROW 58508,N'OutboxId, LeaseToken hoặc MaxAttempts không hợp lệ.',1;
    UPDATE MES.FVN_ProductionOutputIfsMoveOutbox
       SET Status=CASE WHEN @Retryable=1 AND AttemptCount<@MaxAttempts THEN 'RETRY' ELSE 'DEAD' END,
           NextAttemptAtUtc=DATEADD(minute,CASE WHEN AttemptCount>10 THEN 1440 ELSE POWER(CONVERT(int,2),CASE WHEN AttemptCount>10 THEN 10 ELSE AttemptCount END) END,SYSUTCDATETIME()),
           LastError=LEFT(ISNULL(@ErrorMessage,N'IFS integration failed'),2000),
           LeaseToken=NULL,LeaseUntilUtc=NULL
     WHERE OutboxId=@OutboxId AND Status='PROCESSING' AND LeaseToken=@LeaseToken;
    IF @@ROWCOUNT<>1
        THROW 58509,N'Outbox lease hết hạn hoặc event không còn PROCESSING.',1;
    SELECT OutboxId,EventKey,Status,AttemptCount,NextAttemptAtUtc,LastError
    FROM MES.FVN_ProductionOutputIfsMoveOutbox WHERE OutboxId=@OutboxId;
END;
GO

IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputIfsReconciliation',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionOutputIfsReconciliation;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputIfsReconciliation
AS
SELECT o.OutboxId,o.EventKey,o.InventoryTransactionId,o.ReceiptId,o.SiteCode,o.PartNo,
       o.MaterialLotId,o.LotNo,o.Quantity,o.UomCode,o.FromLocationNo,o.ToLocationNo,
       o.Status AS IfsSyncStatus,o.AttemptCount,o.ExternalTransactionId,o.LastError,
       o.CreatedAtUtc,o.AcknowledgedAtUtc
FROM MES.FVN_ProductionOutputIfsMoveOutbox o;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='253')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('253',N'Production output MOVE IFS transactional outbox and reconciliation');
GO
