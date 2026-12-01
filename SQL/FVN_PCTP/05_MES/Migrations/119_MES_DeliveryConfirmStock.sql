/*
 Migration 119: dbo.usp_FVN_Delivery_ConfirmStock - the posting boundary of a delivery, keyed by (SiteCode, factory PartNo).
 Prerequisites: 019 (usp_FVN_Slot_SaveLots), 025 (usp_FVN_PCTP_PostStockMovement), 110, 112, 114, 115, 118.

 Also repairs migration 112: dbo.FVN_DeliveryTmpLine had no GIOGIAOFCC column although
 dbo.usp_FVN_Delivery_StageOrderDocQr (114) inserts it (dynamic SQL, so the defect only appears when an order is staged: Msg 207).

 One command = one transaction:
   1. plan  : INSERT-EXEC dbo.usp_FVN_Delivery_ConfirmStockPlan (118). Any problem status stops the command (nothing is written).
              FIFO_EXCEPTION also stops it unless @AllowFifoException = 1.
   2. ledger: dbo.usp_FVN_DeliveryCommandLedger_Insert (idempotent by @BusinessKey: a repeated call returns ALREADY_CONFIRMED).
   3. rows  : dbo.FVN_LUUPHIEUGIAOHANG - MAHANG = customer code, CustomerPartNo, CatalogNo, PartNo = ACTUAL factory part,
              plus dbo.FVN_LUUPHIEUGIAOHANG_Lot children written directly with the allocated MaterialLotId (the 095 resolver is not used:
              it derives PartNo from MAHANG, which is the customer code).
   4. MES   : one ISSUE per (line, slot, MaterialLot) through dbo.usp_FVN_PCTP_PostStockMovement (idempotent key per ledger/line/slot/lot);
              InventoryTransactionId is persisted in dbo.FVN_DeliveryStockPosting.
   5. slots : every touched slot projection is replaced through dbo.usp_FVN_Slot_SaveLots AFTER the movements (it reconciles against MES balance).
              FVN_STOCKTP.SLCONLAI / FVN_SlotLot.Quantity are never updated directly.
   6. QR    : claim (usp_FVN_DeliveryCommandQr_Claim), archive (FVN_DeliveryQrArchive), then delete the scans from the active stream.
   7. staging lines of the confirmed rows get STATUS = OK.
   8. wait-to-deliver (dbo.FVN_HangChoGiao): rows in 'ChoGiao' of the delivered (PartNo, LOT) are closed ('DaGiao') and one
      EXPORT_CONFIRMED_HVN history row each is written (parity with C# HoanTatSauKhiTruKho/DeliveryHangChoGiaoPostStep).
      Guard 52217: a 'ChoGiao' row of the same (PartNo, LOT) that already left its slot (InventoryTransactionId/NgayXuatKho set)
      stops the command - issuing it again from the slot would deduct twice. The pick-required flow (HTN 100003, BatBuocPickChoGiao)
      therefore stays on the legacy path until a dedicated reserve-issue mode exists.
   No virtual-slot (A0) deduction: this procedure only issues from physical FVN_SlotLot (the plan fails closed otherwise).
 Lines of the staging table without a LOT stay untouched (they are the pending lines).
 SQL Server 2016 RTM compatible (no CREATE OR ALTER). Re-runnable. NOT executed by the author: run 118 plan on real data first.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
BEGIN
    RAISERROR(N'Migration 119 must run in FVN_PCTP. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN ('112'))
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='114')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='115')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='118')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='019')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='025')
   OR OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement', N'P') IS NULL
   OR OBJECT_ID(N'dbo.usp_FVN_Slot_SaveLots', N'P') IS NULL
   OR OBJECT_ID(N'dbo.FVN_DeliveryCommandDeliveryRow', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_DeliveryQrArchive', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_HangChoGiao', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_StockHistory', N'U') IS NULL
BEGIN
    RAISERROR(N'Migration 119 needs migrations 019, 025, 112, 114, 115 and 118. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO

/* Repair of 112: column inserted by usp_FVN_Delivery_StageOrderDocQr (114). */
IF COL_LENGTH(N'dbo.FVN_DeliveryTmpLine', N'GIOGIAOFCC') IS NULL
    ALTER TABLE dbo.FVN_DeliveryTmpLine ADD GIOGIAOFCC nvarchar(50) NULL;
GO

/* Audit of every MES movement a delivery command posted. */
IF OBJECT_ID(N'dbo.FVN_DeliveryStockPosting', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_DeliveryStockPosting
    (
        PostingId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryStockPosting PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        LedgerId int NOT NULL,
        DeliveryRowId bigint NOT NULL,
        STT int NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        SlotId int NOT NULL,
        MaterialLotId bigint NOT NULL,
        Quantity int NOT NULL,
        InventoryTransactionId bigint NOT NULL,
        PostedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryStockPosting_Posted DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT CK_FVN_DeliveryStockPosting_Qty CHECK (Quantity>0),
        CONSTRAINT FK_FVN_DeliveryStockPosting_Ledger FOREIGN KEY (SiteCode,LedgerId)
            REFERENCES dbo.FVN_DeliveryCommandLedger (SiteCode,Id),
        CONSTRAINT FK_FVN_DeliveryStockPosting_Delivery FOREIGN KEY (SiteCode,DeliveryRowId)
            REFERENCES dbo.FVN_LUUPHIEUGIAOHANG (SiteCode,DeliveryRowId),
        CONSTRAINT FK_FVN_DeliveryStockPosting_Lot FOREIGN KEY (SiteCode,PartNo,MaterialLotId)
            REFERENCES MES.FVN_MaterialLot (SiteCode,PartNo,MaterialLotId),
        CONSTRAINT UQ_FVN_DeliveryStockPosting UNIQUE (SiteCode,LedgerId,DeliveryRowId,SlotId,MaterialLotId)
    );
    CREATE INDEX IX_FVN_DeliveryStockPosting_Txn ON dbo.FVN_DeliveryStockPosting (InventoryTransactionId);
END;
GO

IF OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStock', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_ConfirmStock AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_ConfirmStock
    @SiteCode           nvarchar(30),
    @DeliveryKind       varchar(20),
    @CustomerNo         nvarchar(30),
    @BusinessKey        nvarchar(200),
    @DeliveryReference  nvarchar(100),
    @PerformedBy        nvarchar(100),
    @QrStream           varchar(10) = 'MAIN',
    @AllowFifoException bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @QrStream NOT IN ('MAIN','DB') THROW 52200, N'QrStream không hợp lệ (MAIN/DB).', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52201, N'Site không hoạt động.', 1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@BusinessKey)),N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@DeliveryReference)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@PerformedBy)),N'') IS NULL
        THROW 52202, N'Thiếu CustomerNo, BusinessKey, DeliveryReference hoặc PerformedBy.', 1;

    DECLARE @OwnTran bit=0, @Savepoint bit=0, @LedgerId int, @Total int, @Now datetime2(0)=SYSDATETIME(),
            @lock int, @res nvarchar(255)=N'PCTP_DLV_CONFIRM:'+@SiteCode+N':'+LEFT(@BusinessKey,120),
            @msg nvarchar(2048), @pending nvarchar(max), @n int;

    BEGIN TRY
        IF @@TRANCOUNT=0 BEGIN BEGIN TRANSACTION; SET @OwnTran=1; END
        ELSE BEGIN SAVE TRANSACTION FvnDeliveryConfirmStock; SET @Savepoint=1; END;

        EXEC @lock=sys.sp_getapplock @Resource=@res,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
        IF @lock<0 THROW 52203, N'Không lấy được khóa lệnh giao hàng.', 1;

        /* Idempotent replay of a command that already completed. */
        SELECT @LedgerId=Id, @Total=TotalQuantity
        FROM dbo.FVN_DeliveryCommandLedger WITH (UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@SiteCode AND BusinessKey=@BusinessKey;
        IF @LedgerId IS NOT NULL
        BEGIN
            SELECT CAST('ALREADY_CONFIRMED' AS varchar(20)) AS CommandStatus, @LedgerId AS LedgerId, @Total AS TotalQuantity,
                   CAST(NULL AS int) AS STT, CAST(NULL AS nvarchar(100)) AS CustomerPartNo, CAST(NULL AS nvarchar(100)) AS FactoryPartNo,
                   CAST(NULL AS bigint) AS DeliveryRowId, CAST(NULL AS int) AS Quantity, CAST(NULL AS nvarchar(500)) AS LOT;
            IF @OwnTran=1 COMMIT TRANSACTION;
            RETURN;
        END;

        /* 1. Plan (read-only) -> temp table. Any problem stops the command before anything is written. */
        CREATE TABLE #Plan
        (
            STT int NULL, CustomerPartNo nvarchar(100) NULL, FactoryPartNo nvarchar(100) NULL, LotNo nvarchar(500) NULL,
            NeedQty int NULL, SlotId int NULL, SlotLotId int NULL, MaterialLotId bigint NULL, TakeQty int NULL,
            SlotQtyBefore int NULL, PlanStatus varchar(20) NOT NULL, Detail nvarchar(300) NULL
        );
        INSERT #Plan EXEC dbo.usp_FVN_Delivery_ConfirmStockPlan @SiteCode=@SiteCode,@DeliveryKind=@DeliveryKind,@CustomerNo=@CustomerNo;

        IF EXISTS (SELECT 1 FROM #Plan WHERE PlanStatus NOT IN ('OK','FIFO_EXCEPTION'))
        BEGIN
            SELECT @msg=N'Không thể xác nhận giao hàng; kế hoạch trừ tồn có lỗi: '
                +STUFF((SELECT TOP 5 N'; STT '+ISNULL(CONVERT(nvarchar(20),STT),N'?')+N' '+PlanStatus+N' '+ISNULL(LotNo,N'')
                        FROM #Plan WHERE PlanStatus NOT IN ('OK','FIFO_EXCEPTION') ORDER BY STT
                        FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(max)'),1,2,N'');
            THROW 52204, @msg, 1;
        END;
        IF @AllowFifoException=0 AND EXISTS (SELECT 1 FROM #Plan WHERE PlanStatus='FIFO_EXCEPTION')
            THROW 52205, N'Còn LOT cũ hơn của cùng mã nhà máy chưa nằm trên dòng giao (FIFO_EXCEPTION); cần người có quyền xác nhận.', 1;
        IF NOT EXISTS (SELECT 1 FROM #Plan WHERE PlanStatus='OK')
            THROW 52206, N'Không có dòng nào có LOT để xác nhận.', 1;
        IF EXISTS (SELECT 1 FROM #Plan WHERE PlanStatus='OK' AND (LEN(LotNo)>200))
            THROW 52207, N'LotNo dài hơn 200 ký tự không ghi được vào bảng chiếu slot (FVN_SlotLotTableType).', 1;
        IF EXISTS (SELECT 1 FROM #Plan WHERE PlanStatus='OK' GROUP BY STT,LotNo HAVING MIN(MaterialLotId)<>MAX(MaterialLotId))
            THROW 52208, N'Một LOT của dòng giao ứng với nhiều MaterialLotId; dừng, không đoán.', 1;

        IF EXISTS (SELECT 1 FROM #Plan p JOIN dbo.FVN_HangChoGiao h ON h.SiteCode=@SiteCode AND h.TrangThai=N'ChoGiao'
                   AND h.PartNo=p.FactoryPartNo
                   AND (h.MaterialLotId=p.MaterialLotId
                        OR (h.MaterialLotId IS NULL AND LEFT(h.LotGoc,CASE WHEN LEN(p.LotNo)>=20 THEN 20 ELSE 13 END)=LEFT(p.LotNo,CASE WHEN LEN(p.LotNo)>=20 THEN 20 ELSE 13 END)))
                   WHERE p.PlanStatus='OK' AND (h.InventoryTransactionId IS NOT NULL OR h.NgayXuatKho IS NOT NULL))
            THROW 52217, N'LOT đang nằm trong hàng chờ giao đã xuất khỏi slot lúc pick; xuất lần nữa từ slot sẽ trừ tồn hai lần. Dùng luồng chờ giao bắt buộc pick.', 1;

        SELECT @Total=SUM(TakeQty) FROM #Plan WHERE PlanStatus='OK';
        SELECT @pending=STUFF((SELECT N','+CONVERT(nvarchar(20),l.STT)
                               FROM dbo.FVN_DeliveryTmpLine l
                               WHERE l.SiteCode=@SiteCode AND l.DeliveryKind=@DeliveryKind AND l.CustomerNo=@CustomerNo
                                 AND ISNULL(l.STATUS,N'NG')<>N'OK'
                                 AND l.STT NOT IN (SELECT STT FROM #Plan WHERE PlanStatus='OK')
                               ORDER BY l.STT FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(max)'),1,1,N'');
        SET @pending=ISNULL(@pending,N'');
        IF LEN(@pending)>1000 THROW 52209, N'Danh sách STT chưa giao vượt 1000 ký tự của sổ lệnh; không ghi cắt cụt.', 1;

        /* 2. Ledger row. */
        CREATE TABLE #Led(Id int NOT NULL);
        INSERT #Led EXEC dbo.usp_FVN_DeliveryCommandLedger_Insert @SiteCode=@SiteCode,@BusinessKey=@BusinessKey,@CustomerCode=@CustomerNo,
            @DeliveryReference=@DeliveryReference,@PerformedBy=@PerformedBy,@OccurredAt=@Now,@TotalQuantity=@Total,@PendingSttCsv=@pending;
        SELECT @LedgerId=Id FROM #Led;
        IF @LedgerId IS NULL THROW 52210, N'Không tạo được sổ lệnh giao hàng.', 1;

        /* 3. Delivery rows (header per staged line) and LOT children. */
        CREATE TABLE #Conf(STT int NOT NULL PRIMARY KEY, TmpLineId bigint NOT NULL, PartNo nvarchar(100) NOT NULL, DeliveryRowId bigint NULL);
        INSERT #Conf(STT,TmpLineId,PartNo)
        SELECT l.STT,l.TmpLineId,MIN(p.FactoryPartNo)
        FROM #Plan p
        JOIN dbo.FVN_DeliveryTmpLine l ON l.SiteCode=@SiteCode AND l.DeliveryKind=@DeliveryKind AND l.CustomerNo=@CustomerNo AND l.STT=p.STT
        WHERE p.PlanStatus='OK'
        GROUP BY l.STT,l.TmpLineId
        HAVING MIN(p.FactoryPartNo)=MAX(p.FactoryPartNo);
        IF (SELECT COUNT(DISTINCT STT) FROM #Plan WHERE PlanStatus='OK')<>(SELECT COUNT(*) FROM #Conf)
            THROW 52211, N'Một dòng giao ứng với nhiều mã nhà máy hoặc không có dòng staging; dừng.', 1;

        CREATE TABLE #RowMap(TmpLineId bigint NOT NULL PRIMARY KEY, DeliveryRowId bigint NOT NULL);
        MERGE dbo.FVN_LUUPHIEUGIAOHANG AS t
        USING
        (
            SELECT l.TmpLineId,l.STT,l.CUA,l.TRUYEN,l.MAHANG,l.CatalogNo,l.TENHANG,l.LOT,l.DV,l.SOLUONG,l.NGAYGIAO,l.GIOGIAO,
                   l.NHAMAY,l.GIOGIAOFCC,l.GEAR,l.HOP,l.Note,l.PO_NO,l.PO_ITEM,c.PartNo,
                   x.OneLot
            FROM #Conf c
            JOIN dbo.FVN_DeliveryTmpLine l ON l.TmpLineId=c.TmpLineId
            OUTER APPLY (SELECT CASE WHEN COUNT(DISTINCT p.LotNo)=1 THEN MIN(p.MaterialLotId) END AS OneLot
                         FROM #Plan p WHERE p.PlanStatus='OK' AND p.STT=c.STT) x
        ) AS s ON 1=0
        WHEN NOT MATCHED THEN
            INSERT (SiteCode,STT,CUA,TRUYEN,MAHANG,CustomerPartNo,CatalogNo,TENHANG,LOT,DV,SOLUONG,NGAYGIAO,GIOGIAO,[STATUS],TTPHIEU,
                    NHAMAY,GIOGIAOFCC,GearYMVN,HOP,STATUSDOC,Note,PO_NO,PO_ITEM,PartNo,MaterialLotId,CustomerCode,SourceDocumentNo)
            VALUES (@SiteCode,s.STT,s.CUA,s.TRUYEN,s.MAHANG,s.MAHANG,s.CatalogNo,s.TENHANG,s.LOT,s.DV,s.SOLUONG,s.NGAYGIAO,s.GIOGIAO,N'OK',N'Đã giao',
                    s.NHAMAY,s.GIOGIAOFCC,s.GEAR,s.HOP,N'OK',s.Note,s.PO_NO,s.PO_ITEM,s.PartNo,s.OneLot,@CustomerNo,@DeliveryReference)
        OUTPUT s.TmpLineId, inserted.DeliveryRowId INTO #RowMap(TmpLineId,DeliveryRowId);
        UPDATE c SET DeliveryRowId=m.DeliveryRowId FROM #Conf c JOIN #RowMap m ON m.TmpLineId=c.TmpLineId;
        IF EXISTS (SELECT 1 FROM #Conf WHERE DeliveryRowId IS NULL) THROW 52212, N'Không tạo được dòng phiếu giao.', 1;

        INSERT dbo.FVN_LUUPHIEUGIAOHANG_Lot(SiteCode,DeliveryRowId,LotSeq,RawToken,LotNo,Quantity,PartNo,MaterialLotId,ResolveStatus)
        SELECT @SiteCode,c.DeliveryRowId,
               ROW_NUMBER() OVER (PARTITION BY c.DeliveryRowId ORDER BY a.LotNo),
               LEFT(a.LotNo+N'-'+CONVERT(nvarchar(20),a.Qty),500),LEFT(a.LotNo,500),a.Qty,c.PartNo,a.MaterialLotId,'RESOLVED'
        FROM #Conf c
        JOIN (SELECT STT,LotNo,SUM(TakeQty) AS Qty,MIN(MaterialLotId) AS MaterialLotId
              FROM #Plan WHERE PlanStatus='OK' GROUP BY STT,LotNo) a ON a.STT=c.STT;

        /* 4. MES ledger: one ISSUE per (line, slot, MaterialLot). */
        DECLARE @stt int,@part nvarchar(100),@slot int,@mlot bigint,@qty int,@txn bigint,@row bigint,@key nvarchar(180);
        DECLARE IssueCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT p.STT,p.FactoryPartNo,p.SlotId,p.MaterialLotId,SUM(p.TakeQty)
            FROM #Plan p WHERE p.PlanStatus='OK'
            GROUP BY p.STT,p.FactoryPartNo,p.SlotId,p.MaterialLotId
            ORDER BY p.STT,p.SlotId,p.MaterialLotId;
        OPEN IssueCursor;
        FETCH NEXT FROM IssueCursor INTO @stt,@part,@slot,@mlot,@qty;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SELECT @row=DeliveryRowId FROM #Conf WHERE STT=@stt;
            SET @key=N'DLV|'+@SiteCode+N'|'+CONVERT(nvarchar(20),@LedgerId)+N'|'+CONVERT(nvarchar(20),@stt)+N'|'
                     +CONVERT(nvarchar(20),@slot)+N'|'+CONVERT(nvarchar(20),@mlot);
            SET @txn=NULL;
            EXEC dbo.usp_FVN_PCTP_PostStockMovement
                 @SiteCode=@SiteCode,@PartNo=@part,@MaterialLotId=@mlot,@MovementType='ISSUE',@Quantity=@qty,
                 @ReferenceType='DELIVERY',@IdempotencyKey=@key,@ActorCode=@PerformedBy,@InventoryTransactionId=@txn OUTPUT,
                 @FromSlotId=@slot,@ReferenceNo=@DeliveryReference,@ReferenceLineNo=@stt;
            IF @txn IS NULL THROW 52213, N'usp_FVN_PCTP_PostStockMovement không trả InventoryTransactionId.', 1;
            INSERT dbo.FVN_DeliveryStockPosting(SiteCode,LedgerId,DeliveryRowId,STT,PartNo,SlotId,MaterialLotId,Quantity,InventoryTransactionId)
            VALUES(@SiteCode,@LedgerId,@row,@stt,@part,@slot,@mlot,@qty,@txn);
            FETCH NEXT FROM IssueCursor INTO @stt,@part,@slot,@mlot,@qty;
        END;
        CLOSE IssueCursor; DEALLOCATE IssueCursor;

        /* 5. Slot projections: replace each touched slot AFTER its movements (usp_FVN_Slot_SaveLots reconciles with MES balance). */
        DECLARE @Lots dbo.FVN_SlotLotTableType;
        DECLARE SlotCursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT SlotId FROM #Plan WHERE PlanStatus='OK' ORDER BY SlotId;
        OPEN SlotCursor;
        FETCH NEXT FROM SlotCursor INTO @slot;
        WHILE @@FETCH_STATUS=0
        BEGIN
            DELETE FROM @Lots;
            INSERT @Lots(ItemCode,LotNo,Quantity,TemCode,QrData,ImportDate,NgaySX,SoPhieuTong,MaPhieu)
            SELECT sl.ItemCode,sl.LotNo,sl.Quantity-ISNULL(t.Taken,0),sl.TemCode,sl.QrData,sl.ImportDate,sl.NgaySX,sl.SoPhieuTong,sl.MaPhieu
            FROM dbo.FVN_SlotLot sl
            OUTER APPLY (SELECT SUM(p.TakeQty) AS Taken FROM #Plan p WHERE p.PlanStatus='OK' AND p.SlotLotId=sl.SlotLotId) t
            WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@slot AND sl.Quantity-ISNULL(t.Taken,0)>0;
            EXEC dbo.usp_FVN_Slot_SaveLots @SiteCode=@SiteCode,@SlotId=@slot,@Lots=@Lots;
            FETCH NEXT FROM SlotCursor INTO @slot;
        END;
        CLOSE SlotCursor; DEALLOCATE SlotCursor;

        /* 6. QR scans: claim, archive with the delivery row, then remove from the active stream. */
        CREATE TABLE #Qr(QrRowId bigint NOT NULL PRIMARY KEY, DeliveryRowId bigint NOT NULL, PartNo nvarchar(100) NOT NULL);
        IF @QrStream='MAIN'
            INSERT #Qr(QrRowId,DeliveryRowId,PartNo)
            SELECT q.QrRowId,c.DeliveryRowId,c.PartNo
            FROM dbo.FVN_DocQrCode q WITH (UPDLOCK,HOLDLOCK)
            JOIN #Conf c ON c.STT=q.STTBAN AND c.PartNo=q.PartNoFcc
            JOIN dbo.FVN_DeliveryTmpLine l ON l.TmpLineId=c.TmpLineId AND l.MAHANG=q.MAHANGHVN
            WHERE q.SiteCode=@SiteCode AND q.KETQUA=N'DG';
        ELSE
            INSERT #Qr(QrRowId,DeliveryRowId,PartNo)
            SELECT q.QrRowId,c.DeliveryRowId,c.PartNo
            FROM dbo.FVN_DocQrCodeDb q WITH (UPDLOCK,HOLDLOCK)
            JOIN #Conf c ON c.STT=q.STTBAN AND c.PartNo=q.PartNoFcc
            JOIN dbo.FVN_DeliveryTmpLine l ON l.TmpLineId=c.TmpLineId AND l.MAHANG=q.MAHANGHVN
            WHERE q.SiteCode=@SiteCode AND q.KETQUA=N'DG';
        IF EXISTS (SELECT 1 FROM #Conf c WHERE NOT EXISTS (SELECT 1 FROM #Qr q WHERE q.DeliveryRowId=c.DeliveryRowId))
            THROW 52214, N'Có dòng giao không còn QR đã quét (DG) để lưu trữ; dừng.', 1;

        CREATE TABLE #Claim(Claimed bit NOT NULL);
        DECLARE @qr bigint,@qpart nvarchar(100),@qkey nvarchar(450);
        DECLARE QrCursor CURSOR LOCAL FAST_FORWARD FOR SELECT QrRowId,PartNo FROM #Qr ORDER BY QrRowId;
        OPEN QrCursor;
        FETCH NEXT FROM QrCursor INTO @qr,@qpart;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @qkey=@QrStream+N':'+CONVERT(nvarchar(20),@qr);
            DELETE FROM #Claim;
            INSERT #Claim EXEC dbo.usp_FVN_DeliveryCommandQr_Claim @SiteCode=@SiteCode,@LedgerId=@LedgerId,@PartNo=@qpart,@QrKey=@qkey;
            IF NOT EXISTS (SELECT 1 FROM #Claim WHERE Claimed=1)
            BEGIN
                SET @msg=N'QR '+@qkey+N' đã được lệnh giao hàng khác nhận.';
                THROW 52215, @msg, 1;
            END;
            FETCH NEXT FROM QrCursor INTO @qr,@qpart;
        END;
        CLOSE QrCursor; DEALLOCATE QrCursor;

        IF @QrStream='MAIN'
        BEGIN
            INSERT dbo.FVN_DeliveryQrArchive(SiteCode,QrStream,QrRowId,DeliveryRowId,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,[STATUS],
                   MAFCC,STT,KETQUA,CUA,TRUYEN,GIO,STTBAN,SUALOTHVN,SourceTgluu,FindTem,SOPHIEU,PartNoFcc,PartNoHvn,SourceCreatedAtUtc)
            SELECT q.SiteCode,'MAIN',q.QrRowId,x.DeliveryRowId,q.LOTFCC,q.MAHANGFCC,q.SLTEMFCC,q.LOTHVN,q.MAHANGHVN,q.SLTEMHVN,q.[STATUS],
                   q.MAFCC,q.STT,q.KETQUA,q.CUA,q.TRUYEN,q.GIO,q.STTBAN,q.SUALOTHVN,q.TGLUU,q.FindTem,q.SOPHIEU,q.PartNoFcc,q.PartNoHvn,q.CreatedAtUtc
            FROM dbo.FVN_DocQrCode q JOIN #Qr x ON x.QrRowId=q.QrRowId WHERE q.SiteCode=@SiteCode;
            SET @n=@@ROWCOUNT;
            DELETE q FROM dbo.FVN_DocQrCode q JOIN #Qr x ON x.QrRowId=q.QrRowId WHERE q.SiteCode=@SiteCode;
        END
        ELSE
        BEGIN
            INSERT dbo.FVN_DeliveryQrArchive(SiteCode,QrStream,QrRowId,DeliveryRowId,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,[STATUS],
                   MAFCC,STT,KETQUA,CUA,TRUYEN,GIO,STTBAN,SUALOTHVN,SourceTgluu,FindTem,SOPHIEU,PartNoFcc,PartNoHvn,SourceCreatedAtUtc)
            SELECT q.SiteCode,'DB',q.QrRowId,x.DeliveryRowId,q.LOTFCC,q.MAHANGFCC,q.SLTEMFCC,q.LOTHVN,q.MAHANGHVN,q.SLTEMHVN,q.[STATUS],
                   q.MAFCC,q.STT,q.KETQUA,q.CUA,q.TRUYEN,q.GIO,q.STTBAN,q.SUALOTHVN,q.TGLUU,q.FindTem,q.SOPHIEU,q.PartNoFcc,q.PartNoHvn,q.CreatedAtUtc
            FROM dbo.FVN_DocQrCodeDb q JOIN #Qr x ON x.QrRowId=q.QrRowId WHERE q.SiteCode=@SiteCode;
            SET @n=@@ROWCOUNT;
            DELETE q FROM dbo.FVN_DocQrCodeDb q JOIN #Qr x ON x.QrRowId=q.QrRowId WHERE q.SiteCode=@SiteCode;
        END;
        IF @n<>(SELECT COUNT(*) FROM #Qr) THROW 52216, N'Số QR lưu trữ khác số QR đã nhận; hủy lệnh.', 1;

        /* 7. Link, close staging lines. */
        INSERT dbo.FVN_DeliveryCommandDeliveryRow(SiteCode,LedgerId,DeliveryRowId)
        SELECT @SiteCode,@LedgerId,DeliveryRowId FROM #Conf;

        UPDATE l SET [STATUS]=N'OK', TTPHIEU=N'Đã giao', STATUSDOC=N'OK'
        FROM dbo.FVN_DeliveryTmpLine l JOIN #Conf c ON c.TmpLineId=l.TmpLineId;

        /* 8. Wait-to-deliver: close ChoGiao rows of the delivered (PartNo, LOT) and write EXPORT_CONFIRMED_HVN history. */
        CREATE TABLE #Closed(Id int NOT NULL, MaHang nvarchar(100) NULL, LotThung nvarchar(50) NULL, LotGoc nvarchar(50) NULL,
                             SoLuong int NOT NULL, SlotIdNguon int NULL);
        UPDATE h SET TrangThai=N'DaGiao', NgayGiao=GETDATE(), NguoiGiao=LEFT(@PerformedBy,50)
        OUTPUT inserted.Id,inserted.MaHang,inserted.LotThung,inserted.LotGoc,inserted.SoLuong,inserted.SlotIdNguon INTO #Closed
        FROM dbo.FVN_HangChoGiao h
        WHERE h.SiteCode=@SiteCode AND h.TrangThai=N'ChoGiao'
          AND EXISTS (SELECT 1 FROM #Plan p
                      WHERE p.PlanStatus='OK' AND p.FactoryPartNo=h.PartNo
                        AND (h.MaterialLotId=p.MaterialLotId
                             OR (h.MaterialLotId IS NULL AND LEFT(h.LotGoc,CASE WHEN LEN(p.LotNo)>=20 THEN 20 ELSE 13 END)=LEFT(p.LotNo,CASE WHEN LEN(p.LotNo)>=20 THEN 20 ELSE 13 END))));
        INSERT dbo.FVN_StockHistory(SiteCode,ActionType,ItemCode,TemCode,LotNo,Quantity,[Date],FromSlotId,ToSlotId,QrData,MaPhieu,PerformedBy)
        SELECT @SiteCode,N'EXPORT_CONFIRMED_HVN',c.MaHang,c.LotThung,c.LotGoc,c.SoLuong,GETDATE(),c.SlotIdNguon,NULL,NULL,NULL,@PerformedBy
        FROM #Closed c;

        SELECT CAST('CONFIRMED' AS varchar(20)) AS CommandStatus, @LedgerId AS LedgerId, @Total AS TotalQuantity,
               c.STT, l.MAHANG AS CustomerPartNo, c.PartNo AS FactoryPartNo, c.DeliveryRowId, l.SOLUONG AS Quantity, l.LOT
        FROM #Conf c JOIN dbo.FVN_DeliveryTmpLine l ON l.TmpLineId=c.TmpLineId
        ORDER BY c.STT;

        IF @OwnTran=1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','IssueCursor')>=0 BEGIN CLOSE IssueCursor; DEALLOCATE IssueCursor; END;
        IF CURSOR_STATUS('local','SlotCursor')>=0 BEGIN CLOSE SlotCursor; DEALLOCATE SlotCursor; END;
        IF CURSOR_STATUS('local','QrCursor')>=0 BEGIN CLOSE QrCursor; DEALLOCATE QrCursor; END;
        IF @OwnTran=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        ELSE IF @Savepoint=1 AND XACT_STATE()=1 ROLLBACK TRANSACTION FvnDeliveryConfirmStock;
        THROW;
    END CATCH;
END;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='119')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('119',N'usp_FVN_Delivery_ConfirmStock: factory-part MES ISSUE, slot projection, QR archive, wait-to-deliver close; repairs FVN_DeliveryTmpLine.GIOGIAOFCC');
GO
SET NOEXEC OFF;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='119';
GO
