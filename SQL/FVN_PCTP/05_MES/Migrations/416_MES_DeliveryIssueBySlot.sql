/* 416: C-01, H-01, H-02. Viet theo dinh nghia dang chay (modules.sql). CHUA CHAY: thu tren ban sao FVN_PCTP.
   Chay khi DUNG quet/xac nhan giao hang. Khong con allocation ALLOCATED (xac nhan hoac huy truoc). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68400,N'Migration 416 is restricted to FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='415')
    THROW 68401,N'Migration 415 is required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='416') RETURN;

BEGIN TRANSACTION;
IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation WITH(TABLOCKX,HOLDLOCK) WHERE AllocationStatus='ALLOCATED')
    THROW 68402,N'Open ALLOCATED rows exist: confirm or cancel those delivery sessions first.',1;
IF EXISTS(SELECT 1 FROM sys.indexes i JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id
          JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
          WHERE i.object_id=OBJECT_ID(N'MES.FVN_DeliveryAllocation') AND i.is_unique=1 AND c.name=N'MaterialLotId')
    THROW 68403,N'Unique index on DeliveryAllocation contains MaterialLotId: it must include SlotId first.',1;
IF COL_LENGTH(N'MES.FVN_DeliveryAllocation',N'SlotId') IS NULL
    EXEC(N'ALTER TABLE MES.FVN_DeliveryAllocation ADD SlotId int NULL;');
IF OBJECT_ID(N'MES.FVN_Fix416Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_Fix416Backup(ObjectName sysname NOT NULL PRIMARY KEY,DefinitionBefore nvarchar(max) NOT NULL);
INSERT MES.FVN_Fix416Backup
SELECT v.n,OBJECT_DEFINITION(OBJECT_ID(v.n)) FROM (VALUES
 (N'dbo.usp_FVN_PCTP_PostStockMovementByLocation'),(N'MES.usp_FVN_Delivery_ScanAndAllocate'),(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit'),(N'MES.usp_FVN_Delivery_Preflight'),(N'MES.usp_FVN_Delivery_CancelSession'),(N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim'),(N'MES.usp_FVN_Delivery_Confirm'),(N'dbo.usp_FVN_SlotLot_TrimAfterDelivery')) v(n);

/* moi dong: proc, doan cu, doan moi, so lan phai khop */
DECLARE @R TABLE(Seq int IDENTITY PRIMARY KEY,Name sysname,Old nvarchar(max),New nvarchar(max),N int);
INSERT @R(Name,Old,New,N) VALUES(N'dbo.usp_FVN_PCTP_PostStockMovementByLocation',N'@TransactionAtUtc datetime2(3)=NULL',N'@TransactionAtUtc datetime2(3)=NULL,@FromSlotId int=NULL',1);
INSERT @R(Name,Old,New,N) VALUES(N'dbo.usp_FVN_PCTP_PostStockMovementByLocation',N'@ReferenceLineNo=@ReferenceLineNo;',N'@ReferenceLineNo=@ReferenceLineNo,@FromSlotId=@FromSlotId;',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'@Available decimal(19,6),@FifoAtUtc datetime2(3),',N'@Available decimal(19,6),@SlotId int,@FifoAtUtc datetime2(3),',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'SELECT b.MaterialLotId,b.LocationNo,b.StockState,',N'SELECT b.MaterialLotId,b.LocationNo,b.StockState,b.SlotId,',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,b.LocationNo,b.StockState,b.MaterialLotId;',N'ORDER BY MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,CASE WHEN EXISTS(SELECT 1 FROM dbo.FVN_SlotLot q WHERE q.SiteCode=b.SiteCode AND q.SlotId=b.SlotId AND q.MaterialLotId=b.MaterialLotId AND q.PhieuStatus=0 AND q.QrData=@QrPayload) THEN 0 ELSE 1 END,b.LocationNo,b.StockState,b.MaterialLotId,b.SlotId;',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'FETCH NEXT FROM FifoCursor INTO @LotId,@LocationNo,@StockState,@FifoAtUtc,@LotNo;',N'FETCH NEXT FROM FifoCursor INTO @LotId,@LocationNo,@StockState,@SlotId,@FifoAtUtc,@LotNo;',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'AND MaterialLotId=@LotId AND LocationNo=@LocationNo AND StockState=@StockState',N'AND MaterialLotId=@LotId AND LocationNo=@LocationNo AND StockState=@StockState AND SlotId=@SlotId',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'MaterialLotId,LocationNo,StockState,AllocatedQty,AllocationStatus,CreatedBy)',N'MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus,CreatedBy)',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'@LotId,@LocationNo,@StockState,@Pick,''ALLOCATED'',@ScannedBy);',N'@LotId,@LocationNo,@StockState,@SlotId,@Pick,''ALLOCATED'',@ScannedBy);',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'@State varchar(16),@Avail decimal(19,6);',N'@State varchar(16),@Avail decimal(19,6),@SlotId int;',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'SELECT b.LocationNo,b.StockState FROM MES.FVN_InventoryBalance b',N'SELECT b.LocationNo,b.StockState,b.SlotId FROM MES.FVN_InventoryBalance b',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'ORDER BY b.LocationNo,b.StockState;',N'ORDER BY CASE WHEN EXISTS(SELECT 1 FROM dbo.FVN_SlotLot q WHERE q.SiteCode=b.SiteCode AND q.SlotId=b.SlotId AND q.MaterialLotId=b.MaterialLotId AND q.PhieuStatus=0 AND q.QrData=@QrPayload) THEN 0 ELSE 1 END,b.LocationNo,b.StockState,b.SlotId;',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'FETCH NEXT FROM balc INTO @Loc,@State;',N'FETCH NEXT FROM balc INTO @Loc,@State,@SlotId;',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'AND LocationNo=@Loc AND StockState=@State',N'AND LocationNo=@Loc AND StockState=@State AND SlotId=@SlotId',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'MaterialLotId,LocationNo,StockState,AllocatedQty,AllocationStatus,CreatedBy)',N'MaterialLotId,LocationNo,StockState,SlotId,AllocatedQty,AllocationStatus,CreatedBy)',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'@LotId,@Loc,@State,@Pick,''ALLOCATED'',@ScannedBy);',N'@LotId,@Loc,@State,@SlotId,@Pick,''ALLOCATED'',@ScannedBy);',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Preflight',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) Qty',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,SUM(AllocatedQty) Qty',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Preflight',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Preflight',N'AND b.LocationNo=a.LocationNo AND b.StockState=a.StockState',N'AND b.LocationNo=a.LocationNo AND b.StockState=a.StockState AND b.SlotId=a.SlotId',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_CancelSession',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) AS Qty',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,SUM(AllocatedQty) AS Qty',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_CancelSession',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_CancelSession',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState;',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState AND q.SlotId=b.SlotId;',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SUM(AllocatedQty) Qty',N'SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,SUM(AllocatedQty) Qty',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState',N'GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState;',N'AND q.LocationNo=b.LocationNo AND q.StockState=b.StockState AND q.SlotId=b.SlotId;',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Confirm',N'@Qty decimal(19,6),@TxnId bigint,',N'@Qty decimal(19,6),@TxnId bigint,@SlotId int,@FromSlot int,',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Confirm',N'MaterialLotId,LocationNo,StockState,AllocatedQty',N'MaterialLotId,LocationNo,StockState,AllocatedQty,SlotId',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Confirm',N'@AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty;',N'@AllocationId,@LineId,@SiteCode,@PartNo,@LotId,@LocationNo,@StockState,@Qty,@SlotId;',2);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Confirm',N'AND ReservedQty>=@Qty AND OnHandQty>=@Qty;',N'AND SlotId=@SlotId AND ReservedQty>=@Qty AND OnHandQty>=@Qty;',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Confirm',N'SET @TxnId=NULL;',N'SET @TxnId=NULL; SET @FromSlot=NULLIF(@SlotId,0);',1);
INSERT @R(Name,Old,New,N) VALUES(N'MES.usp_FVN_Delivery_Confirm',N'@ReferenceNo=@SessionReference,@ReferenceLineNo=NULL;',N'@ReferenceNo=@SessionReference,@ReferenceLineNo=NULL,@FromSlotId=@FromSlot;',1);

DECLARE @Name sysname,@Def nvarchar(max),@Old nvarchar(max),@New nvarchar(max),@N int,@Seq int,@P int,@Q int,@Msg nvarchar(2048);
DECLARE m CURSOR LOCAL STATIC FOR SELECT Name FROM @R GROUP BY Name ORDER BY MIN(Seq);
OPEN m; FETCH NEXT FROM m INTO @Name;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name));
    SET @Seq=0;
    WHILE 1=1
    BEGIN
        SELECT TOP(1) @Seq=Seq,@Old=Old,@New=New,@N=N FROM @R WHERE Name=@Name AND Seq>@Seq ORDER BY Seq;
        IF @@ROWCOUNT=0 BREAK;
        IF @Def IS NULL OR (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>@N
        BEGIN
            SET @Msg=LEFT(CONCAT(N'Anchor mismatch in ',@Name,N': ',@Old),2000);
            THROW 68404,@Msg,1;
        END;
        SET @Def=REPLACE(@Def,@Old,@New);
    END;
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P=0 THROW 68405,N'CREATE PROCEDURE header not found.',1;
    SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
    FETCH NEXT FROM m INTO @Name;
END;
CLOSE m; DEALLOCATE m;

/* H-01 + H-02 */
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

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('416',N'Delivery reserve/issue and SlotLot trim per slot');
COMMIT TRANSACTION;

/* Khong con phien nao dang giu: ReservedQty con lai co the la giu cho ma (loi cu) hoac giu cho vat tu. Doi soat tay. */
SELECT SiteCode,PartNo,MaterialLotId,LocationNo,StockState,SlotId,OnHandQty,ReservedQty
FROM MES.FVN_InventoryBalance WHERE ReservedQty>0 ORDER BY SiteCode,PartNo,MaterialLotId,SlotId;
GO
