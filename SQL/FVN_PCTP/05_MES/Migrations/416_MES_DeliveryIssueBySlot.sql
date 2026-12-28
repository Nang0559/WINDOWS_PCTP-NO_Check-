/* 416: C-01, H-01, H-02 (xuat theo Slot, trim SlotLot theo Slot). CHUA CHAY: thu tren ban sao FVN_PCTP. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68400,N'Migration 416 is restricted to FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='415')
    THROW 68401,N'Migration 415 is required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='416') RETURN;
IF COL_LENGTH(N'MES.FVN_DeliveryScan',N'QrPayload') IS NULL
    THROW 68402,N'FVN_DeliveryScan.QrPayload not found: set the real scanned-QR column name first.',1;
IF NOT EXISTS(SELECT 1 FROM sys.parameters WHERE object_id=OBJECT_ID(N'MES.usp_PostInventoryMovement') AND name=N'@FromSlotId')
    THROW 68403,N'usp_PostInventoryMovement has no @FromSlotId (migration 334).',1;

BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_Fix416Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_Fix416Backup(ObjectName sysname NOT NULL PRIMARY KEY,DefinitionBefore nvarchar(max) NOT NULL);
INSERT MES.FVN_Fix416Backup
SELECT v.n,OBJECT_DEFINITION(OBJECT_ID(v.n)) FROM (VALUES
 (N'dbo.usp_FVN_PCTP_PostStockMovementByLocation'),(N'MES.usp_FVN_Delivery_Preflight'),
 (N'MES.usp_FVN_Delivery_Confirm'),(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery')) v(n);

DECLARE @Def nvarchar(max),@A int,@B int,@P int,@Q int,@Name sysname,@End nvarchar(200);
DECLARE @Out TABLE(Seq int IDENTITY,Name sysname,Def nvarchar(max));

/* C-01a: adapter theo Location nhan va truyen @FromSlotId (140:47,80) */
SET @Def=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovementByLocation'));
IF CHARINDEX(N'@TransactionAtUtc datetime2(3)=NULL',@Def)=0 OR CHARINDEX(N'@ReferenceLineNo=@ReferenceLineNo;',@Def)=0
    THROW 68404,N'Adapter anchor not found.',1;
SET @Def=REPLACE(@Def,N'@TransactionAtUtc datetime2(3)=NULL',N'@TransactionAtUtc datetime2(3)=NULL,
    @FromSlotId int=NULL');
SET @Def=REPLACE(@Def,N'@ReferenceLineNo=@ReferenceLineNo;',N'@ReferenceLineNo=@ReferenceLineNo,@FromSlotId=@FromSlotId;');
INSERT @Out VALUES(N'adapter',@Def);

/* C-01b: Preflight cong don ReservedQty cac Slot (140:152) */
SET @Def=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Preflight'));
IF CHARINDEX(N'LEFT JOIN MES.FVN_InventoryBalance b',@Def)=0 THROW 68405,N'Preflight anchor not found.',1;
SET @Def=REPLACE(@Def,N'LEFT JOIN MES.FVN_InventoryBalance b',
 N'LEFT JOIN (SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(ReservedQty) AS ReservedQty
          FROM MES.FVN_InventoryBalance GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState) b');
INSERT @Out VALUES(N'preflight',@Def);

/* C-01c: thay khoi release + ISSUE trong Confirm (141:86-109), giu cac va sau do (ke ca 415) */
SET @Def=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_Confirm'));
SET @End=N'THROW 58444,N''Canonical ISSUE did not return InventoryTransactionId.'',1;';
SET @A=CHARINDEX(N'/* Release this session',@Def); SET @B=CHARINDEX(@End,@Def);
IF @A=0 OR @B<=@A OR CHARINDEX(N'usp_FVN_SlotLot_TrimAfterDelivery',@Def)=0
    THROW 68406,N'Delivery_Confirm anchor not found.',1;
SET @Def=STUFF(@Def,@A,@B+LEN(@End)-@A,N'/* C-01: phan bo ISSUE theo tung SlotId; ca phien van la 1 transaction */
            DECLARE @Left decimal(19,6),@Take decimal(19,6),@Slot int,@FromSlot int,@FirstTxn bigint;
            SELECT @Left=@Qty,@FirstTxn=NULL;
            WHILE @Left>0
            BEGIN
                SET @Slot=NULL;
                SELECT TOP(1) @Slot=b.SlotId,
                       @Take=(SELECT MIN(v) FROM (VALUES(@Left),(b.ReservedQty),(b.OnHandQty)) m(v))
                FROM MES.FVN_InventoryBalance b WITH(UPDLOCK,HOLDLOCK)
                WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo AND b.MaterialLotId=@LotId
                  AND b.LocationNo=@LocationNo AND b.StockState=@StockState
                  AND b.ReservedQty>0 AND b.OnHandQty>0
                ORDER BY CASE WHEN b.SlotId>0 THEN 0 ELSE 1 END,
                  CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                        JOIN MES.FVN_DeliveryScan c ON c.DeliveryScanId=a.DeliveryScanId
                        JOIN dbo.FVN_SlotLot q ON q.QrData=c.QrPayload
                        WHERE a.DeliveryAllocationId=@AllocationId AND q.SiteCode=b.SiteCode AND q.SlotId=b.SlotId
                          AND q.MaterialLotId=b.MaterialLotId AND q.PhieuStatus=0) THEN 0 ELSE 1 END,
                  /* Slot da bi pick tren SlotLot (thieu so voi ledger) truoc */
                  b.OnHandQty-ISNULL((SELECT SUM(x.Quantity) FROM dbo.FVN_SlotLot x
                        WHERE x.SiteCode=b.SiteCode AND x.SlotId=b.SlotId AND x.ItemCode=b.PartNo
                          AND x.MaterialLotId=b.MaterialLotId AND x.PhieuStatus=0),0) DESC,
                  b.SlotId;
                IF @Slot IS NULL
                    THROW 58443,N''Allocation reservation is missing or insufficient at confirmation.'',1;

                UPDATE MES.FVN_InventoryBalance
                   SET ReservedQty=ReservedQty-@Take,UpdatedAtUtc=SYSUTCDATETIME()
                WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId
                  AND LocationNo=@LocationNo AND StockState=@StockState AND SlotId=@Slot;
                IF @@ROWCOUNT<>1
                    THROW 58443,N''Allocation reservation is missing or insufficient at confirmation.'',1;

                SET @IdempotencyKey=N''DELIVERY:''+CONVERT(nvarchar(36),@DeliverySessionId)
                    +N'':ALLOC:''+CONVERT(nvarchar(20),@AllocationId)+N'':S''+CONVERT(nvarchar(12),@Slot);
                SELECT @TxnId=NULL,@FromSlot=NULLIF(@Slot,0);
                EXEC dbo.usp_FVN_PCTP_PostStockMovementByLocation
                    @SiteCode=@SiteCode,@PartNo=@PartNo,@MaterialLotId=@LotId,
                    @MovementType=''ISSUE'',@Quantity=@Take,
                    @ReferenceType=''DELIVERY'',@IdempotencyKey=@IdempotencyKey,
                    @ActorCode=@ConfirmedBy,@InventoryTransactionId=@TxnId OUTPUT,
                    @FromLocationNo=@LocationNo,@FromStockState=@StockState,
                    @ReferenceNo=@SessionReference,@ReferenceLineNo=NULL,@FromSlotId=@FromSlot;
                IF @TxnId IS NULL
                    THROW 58444,N''Canonical ISSUE did not return InventoryTransactionId.'',1;
                SELECT @FirstTxn=ISNULL(@FirstTxn,@TxnId),@Left=@Left-@Take;
            END;
            SET @TxnId=@FirstTxn;');
INSERT @Out VALUES(N'confirm',@Def);

/* CREATE -> ALTER roi ap dung */
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Def FROM @Out ORDER BY Seq;
OPEN c; FETCH NEXT FROM c INTO @Def;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P=0 THROW 68407,N'CREATE PROCEDURE header not found.',1;
    SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
    FETCH NEXT FROM c INTO @Def;
END;
CLOSE c; DEALLOCATE c;

/* H-01 + H-02: thay 415:13-45 */
EXEC sys.sp_executesql N'ALTER PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 68302,N''Must run inside the confirm transaction.'',1;
    DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6),Cum decimal(19,6),Excess decimal(19,6));
    ;WITH k AS
    (   /* H-01: chi cac Slot that su bi phien nay ISSUE */
        SELECT SiteCode,PartNo,MaterialLotId,FromSlotId AS SlotId,SUM(CONVERT(decimal(19,6),Quantity)) AS Issued
        FROM MES.FVN_InventoryTransaction
        WHERE ReferenceType=''DELIVERY'' AND ReferenceNo=CONVERT(nvarchar(36),@DeliverySessionId)
          AND MovementType=''ISSUE'' AND FromSlotId>0
        GROUP BY SiteCode,PartNo,MaterialLotId,FromSlotId
    ), r AS
    (
        SELECT sl.SlotLotId,sl.SiteCode,sl.SlotId,sl.ItemCode,sl.MaterialLotId,sl.ImportDate,
               CONVERT(decimal(19,6),sl.Quantity) AS Qty,k.Issued,
               CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                JOIN MES.FVN_DeliveryScan c ON c.DeliveryScanId=a.DeliveryScanId
                                WHERE a.DeliverySessionId=@DeliverySessionId AND a.MaterialLotId=sl.MaterialLotId
                                  AND c.QrPayload=sl.QrData) THEN 0 ELSE 1 END AS ScanRank /* H-02 */
        FROM k
        JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId
             AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
        WHERE sl.PhieuStatus=0 AND sl.Quantity>0 /* H-02 */
    ), s AS
    (
        SELECT r.SlotLotId,r.Qty,r.Issued,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId
                   ORDER BY r.ScanRank,r.ImportDate,r.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId)
               -ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b
                        WHERE b.SiteCode=r.SiteCode AND b.PartNo=r.ItemCode AND b.MaterialLotId=r.MaterialLotId
                          AND b.SlotId=r.SlotId AND b.StockState<>''QUARANTINE''),0) AS Diff
        FROM r
    ), e AS
    (   /* khong tru qua so phien nay da xuat khoi Slot; C# da pick truoc thi Diff<=0 */
        SELECT SlotLotId,Qty,Cum,CASE WHEN Diff<Issued THEN Diff ELSE Issued END AS Excess FROM s
    )
    INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM e WHERE Excess>0 AND Cum-Qty<Excess;

    IF EXISTS(SELECT 1 FROM @T WHERE Excess<>FLOOR(Excess))
        THROW 68303,N''QTY_MISMATCH: fractional quantity cannot be projected to FVN_SlotLot.'',1;

    DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=t.Excess;
    UPDATE sl SET Quantity=t.Cum-t.Excess FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
    WHERE t.Cum>t.Excess;
END;
';

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('416',N'Delivery issue and SlotLot trim per slot');
COMMIT TRANSACTION;
GO
