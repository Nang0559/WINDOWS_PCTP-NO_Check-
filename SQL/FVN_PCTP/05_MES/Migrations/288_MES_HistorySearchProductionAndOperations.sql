/*
 Migration 288: tra cứu lịch sử gộp thêm SẢN XUẤT và CÔNG ĐOẠN, và thêm vị trí nguồn → đích vào dòng sổ cái.
  1. MES.usp_FVN_History_Search (ALTER, thay thân 287): thêm nguồn
       PRODUCTION = MES.FVN_ProductionLot (mốc ProducedAtUtc; EventType FINISHED/SEMI; Quantity = GoodQty),
       OPERATION  = MES.FVN_ProductionOperationExecution (mốc CompletedAtUtc; EventType OP_FINAL/OP_DONE; Quantity = GoodQty).
     Cả hai lọc theo Site / mã hàng / LOT / khoảng thời gian như các nguồn khác, mang LotNo của LOT thành phẩm nên Data hold theo LOT khớp.
     Dòng LEDGER có Detail = "FromLocation → ToLocation" (trước đây NULL).
  2. Hai lớp chính sách vòng đời PRODUCTION_LOT, PRODUCTION_OPERATION (mặc định 90 / 730 ngày, 20 năm, ArchiveMode NONE, PurgeAllowed 0)
     để Zone HOT/WARM/COLD của hai nguồn mới theo chính sách riêng thay vì dùng nhầm ngưỡng của sự kiện vật tư.
  3. Chỉ mục IX_FVN_ProductionLot_ProducedAt và IX_FVN_OperationExecution_Completed cho truy vấn theo khoảng thời gian (không có LOT).
     Tạo chỉ mục trên bảng sản xuất có thể mất thời gian: chạy ngoài giờ sản xuất.
 Schema kết quả giữ nguyên (không thêm cột). Cần 284..287. THROW 63745-63746. SQL Server 2016 RTM compatible.
 Chưa chạy thử trên SQL Server. Rollback: Rollback/288_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63745,N'Migration 288 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='287')
    THROW 63746,N'Cần áp dụng migration 287 trước migration 288.',1;
IF OBJECT_ID(N'MES.FVN_ProductionLot',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionOperationExecution',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionRoutingStep',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_DataRetentionPolicy',N'U') IS NULL
    THROW 63746,N'Thiếu bảng sản xuất / công đoạn / chính sách vòng đời.',1;
GO
INSERT MES.FVN_DataRetentionPolicy(DataClass,SchemaName,TableName,HotDays,WarmDays,MinRetentionYears,Note)
SELECT v.DataClass,v.SchemaName,v.TableName,v.HotDays,v.WarmDays,20,v.Note
FROM (VALUES
 ('PRODUCTION_LOT',      N'MES',N'FVN_ProductionLot',              90, 730,N'LOT sản xuất (ProducedAtUtc). Chưa archive/purge.'),
 ('PRODUCTION_OPERATION',N'MES',N'FVN_ProductionOperationExecution',90, 730,N'Thực hiện công đoạn (CompletedAtUtc). Chưa archive/purge.')
) v(DataClass,SchemaName,TableName,HotDays,WarmDays,Note)
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_DataRetentionPolicy p WHERE p.DataClass=v.DataClass);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionLot') AND name=N'IX_FVN_ProductionLot_ProducedAt')
    CREATE INDEX IX_FVN_ProductionLot_ProducedAt ON MES.FVN_ProductionLot(ProducedAtUtc,ProductionLotId);
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionOperationExecution') AND name=N'IX_FVN_OperationExecution_Completed')
    CREATE INDEX IX_FVN_OperationExecution_Completed ON MES.FVN_ProductionOperationExecution(CompletedAtUtc,OperationExecutionId);
GO
ALTER PROCEDURE MES.usp_FVN_History_Search
    @SiteCode nvarchar(30)=NULL,
    @PartNo nvarchar(60)=NULL,
    @LotNo nvarchar(120)=NULL,
    @QrPayload nvarchar(1000)=NULL,
    @FromUtc datetime2(3)=NULL,
    @ToUtc datetime2(3)=NULL,
    @MaxRows int=500
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=NULLIF(UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N'')))),N'');
    SET @PartNo=NULLIF(LTRIM(RTRIM(ISNULL(@PartNo,N''))),N'');
    SET @LotNo=NULLIF(LTRIM(RTRIM(ISNULL(@LotNo,N''))),N'');
    SET @QrPayload=NULLIF(LTRIM(RTRIM(ISNULL(@QrPayload,N''))),N'');
    IF @MaxRows IS NULL OR @MaxRows<1 SET @MaxRows=500;
    IF @MaxRows>5000 SET @MaxRows=5000;

    DECLARE @Now datetime2(3)=SYSUTCDATETIME();
    DECLARE @HasStrongKey bit=CASE WHEN @LotNo IS NOT NULL OR @QrPayload IS NOT NULL THEN 1 ELSE 0 END;
    DECLARE @Span int=CASE WHEN @FromUtc IS NULL OR @ToUtc IS NULL THEN NULL ELSE DATEDIFF(DAY,@FromUtc,@ToUtc) END;
    IF @HasStrongKey=0
    BEGIN
        IF @Span IS NULL THROW 63733,N'Cần LOT hoặc QR, hoặc nhập khoảng thời gian (Từ - Đến).',1;
        IF @Span<0 THROW 63734,N'Khoảng thời gian không hợp lệ (Đến < Từ).',1;
        IF @PartNo IS NOT NULL AND @Span>366 THROW 63735,N'Tra cứu theo mã hàng giới hạn 366 ngày; dùng LOT/QR cho khoảng dài hơn.',1;
        IF @PartNo IS NULL AND @Span>31 THROW 63736,N'Không có LOT/QR/mã hàng thì khoảng thời gian tối đa 31 ngày.',1;
    END;
    IF @FromUtc IS NULL SET @FromUtc='20000101';
    IF @ToUtc IS NULL SET @ToUtc=DATEADD(DAY,1,@Now);
    SET @ToUtc=DATEADD(MILLISECOND,1,@ToUtc);   /* khoảng nửa mở [From, To+1ms) để SARGable */

    DECLARE @HotL int=90,@WarmL int=730,@HotS int=90,@WarmS int=730,@HotE int=90,@WarmE int=730,
            @HotP int=90,@WarmP int=730,@HotO int=90,@WarmO int=730;
    SELECT @HotL=HotDays,@WarmL=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='INVENTORY_LEDGER';
    SELECT @HotS=HotDays,@WarmS=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='DELIVERY_SCAN';
    SELECT @HotE=HotDays,@WarmE=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='MATERIAL_EXEC_EVENT';
    SELECT @HotP=HotDays,@WarmP=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='PRODUCTION_LOT';
    SELECT @HotO=HotDays,@WarmO=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='PRODUCTION_OPERATION';

    CREATE TABLE #Lot(MaterialLotId bigint NOT NULL PRIMARY KEY,SiteCode nvarchar(30) NOT NULL,PartNo nvarchar(60) NOT NULL,LotNo nvarchar(120) NOT NULL);
    IF @LotNo IS NOT NULL
        INSERT #Lot(MaterialLotId,SiteCode,PartNo,LotNo)
        SELECT l.MaterialLotId,l.SiteCode,l.PartNo,l.LotNo
        FROM MES.FVN_MaterialLot l
        WHERE l.LotNo=@LotNo AND (@SiteCode IS NULL OR l.SiteCode=@SiteCode) AND (@PartNo IS NULL OR l.PartNo=@PartNo);

    DECLARE @QrHash binary(32)=CASE WHEN @QrPayload IS NULL THEN NULL
                                    ELSE HASHBYTES('SHA2_256',CONVERT(varbinary(max),@QrPayload)) END;

    IF @QrHash IS NOT NULL   /* QR quét giao → LOT tương ứng, để xem cả sổ cái của LOT đó */
        INSERT #Lot(MaterialLotId,SiteCode,PartNo,LotNo)
        SELECT DISTINCT l.MaterialLotId,l.SiteCode,l.PartNo,l.LotNo
        FROM MES.FVN_DeliveryScan s
        JOIN MES.FVN_MaterialLot l ON l.MaterialLotId=s.MaterialLotId
        WHERE s.QrHash=@QrHash AND (@SiteCode IS NULL OR l.SiteCode=@SiteCode)
          AND NOT EXISTS(SELECT 1 FROM #Lot x WHERE x.MaterialLotId=l.MaterialLotId);
    DECLARE @UseLot bit=CASE WHEN @LotNo IS NOT NULL OR @QrHash IS NOT NULL THEN 1 ELSE 0 END;

    CREATE TABLE #Res
    (
        SourceType varchar(16) NOT NULL,RecordId bigint NOT NULL,EventAtUtc datetime2(7) NOT NULL,
        SiteCode nvarchar(30) NULL,PartNo nvarchar(100) NULL,LotNo nvarchar(120) NULL,MaterialLotId bigint NULL,
        EventType varchar(20) NULL,Quantity decimal(19,6) NULL,Detail nvarchar(200) NULL,RelatedLotNo nvarchar(120) NULL
    );

    /* 1) Sổ cái tồn kho */
    IF @UseLot=0 OR EXISTS(SELECT 1 FROM #Lot)
    BEGIN
        INSERT #Res(SourceType,RecordId,EventAtUtc,SiteCode,PartNo,LotNo,MaterialLotId,EventType,Quantity,Detail)
        SELECT TOP(@MaxRows) 'LEDGER',t.InventoryTransactionId,t.TransactionAtUtc,t.SiteCode,t.PartNo,
               ml.LotNo,t.MaterialLotId,t.MovementType,t.Quantity,
               LEFT(CONCAT(ISNULL(t.FromLocationNo,N'-'),N' → ',ISNULL(t.ToLocationNo,N'-')),200)
        FROM MES.FVN_InventoryTransaction t
        LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=t.MaterialLotId
        WHERE t.TransactionAtUtc>=@FromUtc AND t.TransactionAtUtc<@ToUtc
          AND (@SiteCode IS NULL OR t.SiteCode=@SiteCode)
          AND (@PartNo IS NULL OR t.PartNo=@PartNo)
          AND (@UseLot=0 OR t.MaterialLotId IN(SELECT MaterialLotId FROM #Lot))
        ORDER BY t.TransactionAtUtc DESC,t.InventoryTransactionId DESC
        OPTION(RECOMPILE);
    END;

    /* 2) Quét giao hàng */
    INSERT #Res(SourceType,RecordId,EventAtUtc,SiteCode,PartNo,LotNo,MaterialLotId,EventType,Quantity,Detail)
    SELECT TOP(@MaxRows) 'DELIVERY_SCAN',s.DeliveryScanId,s.ScannedAtUtc,ses.SiteCode,s.FactoryPartNo,s.LotNo,s.MaterialLotId,
           s.ScanStatus,s.ScanQty,s.ScannedBy
    FROM MES.FVN_DeliveryScan s
    JOIN MES.FVN_DeliverySession ses ON ses.DeliverySessionId=s.DeliverySessionId
    WHERE s.ScannedAtUtc>=@FromUtc AND s.ScannedAtUtc<@ToUtc
      AND (@SiteCode IS NULL OR ses.SiteCode=@SiteCode)
      AND (@PartNo IS NULL OR s.FactoryPartNo=@PartNo)
      AND (@LotNo IS NULL OR s.MaterialLotId IN(SELECT MaterialLotId FROM #Lot) OR (s.MaterialLotId IS NULL AND s.LotNo=@LotNo))
      AND (@QrHash IS NULL OR s.QrHash=@QrHash)
    ORDER BY s.ScannedAtUtc DESC,s.DeliveryScanId DESC
    OPTION(RECOMPILE);

    /* 3) Sự kiện vật tư sản xuất (ISSUE / CONSUME / RETURN / SCRAP) — lấy site/mã/LOT/số lượng từ dòng sổ cái của sự kiện */
    IF @UseLot=0 OR EXISTS(SELECT 1 FROM #Lot)
    BEGIN
        INSERT #Res(SourceType,RecordId,EventAtUtc,SiteCode,PartNo,LotNo,MaterialLotId,EventType,Quantity,Detail,RelatedLotNo)
        SELECT TOP(@MaxRows) 'MATERIAL_EVENT',e.MaterialExecutionEventId,e.EventAtUtc,t.SiteCode,t.PartNo,ml.LotNo,t.MaterialLotId,
               e.EventType,t.Quantity,e.OperatorCode,NULL
        FROM MES.FVN_MaterialExecutionEvent e
        JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=e.InventoryTransactionId
        LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=t.MaterialLotId
        WHERE e.EventAtUtc>=@FromUtc AND e.EventAtUtc<@ToUtc
          AND (@SiteCode IS NULL OR t.SiteCode=@SiteCode)
          AND (@PartNo IS NULL OR t.PartNo=@PartNo)
          AND (@UseLot=0 OR t.MaterialLotId IN(SELECT MaterialLotId FROM #Lot))
        ORDER BY e.EventAtUtc DESC,e.MaterialExecutionEventId DESC
        OPTION(RECOMPILE);

        /* 4) Genealogy: thành phẩm LOT ← linh kiện LOT (một dòng cho mỗi liên kết tiêu thụ) */
        INSERT #Res(SourceType,RecordId,EventAtUtc,SiteCode,PartNo,LotNo,MaterialLotId,EventType,Quantity,Detail,RelatedLotNo)
        SELECT TOP(@MaxRows) 'GENEALOGY',g.FinishedLotGenealogyId,e.EventAtUtc,g.SiteCode,fl.PartNo,fl.LotNo,g.FinishedLotId,
               'CONSUMED_IN',g.ConsumedQty,
               LEFT(CONCAT(N'Linh kiện ',cl.PartNo,N' / LOT ',cl.LotNo,N' → Order #',g.ProductionOrderId),200),cl.LotNo
        FROM MES.FVN_FinishedLotGenealogy g
        JOIN MES.FVN_MaterialExecutionEvent e ON e.MaterialExecutionEventId=g.MaterialExecutionEventId
        JOIN MES.FVN_MaterialLot fl ON fl.MaterialLotId=g.FinishedLotId
        JOIN MES.FVN_MaterialLot cl ON cl.MaterialLotId=g.ComponentLotId
        WHERE e.EventAtUtc>=@FromUtc AND e.EventAtUtc<@ToUtc
          AND (@SiteCode IS NULL OR g.SiteCode=@SiteCode)
          AND (@PartNo IS NULL OR fl.PartNo=@PartNo OR cl.PartNo=@PartNo)
          AND (@UseLot=0 OR g.ComponentLotId IN(SELECT MaterialLotId FROM #Lot)
                         OR g.FinishedLotId  IN(SELECT MaterialLotId FROM #Lot))
        ORDER BY e.EventAtUtc DESC,g.FinishedLotGenealogyId DESC
        OPTION(RECOMPILE);
    END;

    /* 5) Sản xuất: LOT sản xuất được tạo (MES.FVN_ProductionLot, mốc ProducedAtUtc) */
    IF @UseLot=0 OR EXISTS(SELECT 1 FROM #Lot)
    BEGIN
        INSERT #Res(SourceType,RecordId,EventAtUtc,SiteCode,PartNo,LotNo,MaterialLotId,EventType,Quantity,Detail,RelatedLotNo)
        SELECT TOP(@MaxRows) 'PRODUCTION',pl.ProductionLotId,pl.ProducedAtUtc,pl.SiteCode,ml.PartNo,ml.LotNo,pl.MaterialLotId,
               CASE WHEN pl.IsFinishedProduct=1 THEN 'FINISHED' ELSE 'SEMI' END,pl.GoodQty,
               LEFT(CONCAT(N'Order #',pl.ProductionOrderId,N' | NG ',CONVERT(nvarchar(40),CONVERT(decimal(19,3),pl.NgQty)),N' | ',pl.CreatedBy),200),NULL
        FROM MES.FVN_ProductionLot pl
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=pl.MaterialLotId
        WHERE pl.ProducedAtUtc>=@FromUtc AND pl.ProducedAtUtc<@ToUtc
          AND (@SiteCode IS NULL OR pl.SiteCode=@SiteCode)
          AND (@PartNo IS NULL OR ml.PartNo=@PartNo)
          AND (@UseLot=0 OR pl.MaterialLotId IN(SELECT MaterialLotId FROM #Lot))
        ORDER BY pl.ProducedAtUtc DESC,pl.ProductionLotId DESC
        OPTION(RECOMPILE);

        /* 6) Công đoạn sản xuất (MES.FVN_ProductionOperationExecution, mốc CompletedAtUtc) */
        INSERT #Res(SourceType,RecordId,EventAtUtc,SiteCode,PartNo,LotNo,MaterialLotId,EventType,Quantity,Detail,RelatedLotNo)
        SELECT TOP(@MaxRows) 'OPERATION',e.OperationExecutionId,e.CompletedAtUtc,pl.SiteCode,ml.PartNo,ml.LotNo,pl.MaterialLotId,
               CASE WHEN s.IsFinalOutput=1 THEN 'OP_FINAL' ELSE 'OP_DONE' END,e.GoodQty,
               LEFT(CONCAT(s.SequenceNo,N'. ',s.OperationNo,N' ',s.OperationName,
                           N' | vào ',CONVERT(nvarchar(40),CONVERT(decimal(19,3),e.InputQty)),
                           N' NG ',CONVERT(nvarchar(40),CONVERT(decimal(19,3),e.NgQty)),N' | ',e.OperatorCode),200),NULL
        FROM MES.FVN_ProductionOperationExecution e
        JOIN MES.FVN_ProductionLot pl ON pl.ProductionLotId=e.ProductionLotId
        JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId=e.RoutingStepId
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=pl.MaterialLotId
        WHERE e.CompletedAtUtc>=@FromUtc AND e.CompletedAtUtc<@ToUtc
          AND (@SiteCode IS NULL OR pl.SiteCode=@SiteCode)
          AND (@PartNo IS NULL OR ml.PartNo=@PartNo)
          AND (@UseLot=0 OR pl.MaterialLotId IN(SELECT MaterialLotId FROM #Lot))
        ORDER BY e.CompletedAtUtc DESC,e.OperationExecutionId DESC
        OPTION(RECOMPILE);
    END;

    SELECT TOP(@MaxRows)
           r.SourceType,r.RecordId,r.EventAtUtc,r.SiteCode,r.PartNo,r.LotNo,r.MaterialLotId,r.EventType,r.Quantity,r.Detail,r.RelatedLotNo,
           CASE WHEN r.EventAtUtc>=DATEADD(DAY,-CASE r.SourceType WHEN 'LEDGER' THEN @HotL WHEN 'DELIVERY_SCAN' THEN @HotS WHEN 'PRODUCTION' THEN @HotP WHEN 'OPERATION' THEN @HotO ELSE @HotE END,@Now) THEN 'HOT'
                WHEN r.EventAtUtc>=DATEADD(DAY,-CASE r.SourceType WHEN 'LEDGER' THEN @WarmL WHEN 'DELIVERY_SCAN' THEN @WarmS WHEN 'PRODUCTION' THEN @WarmP WHEN 'OPERATION' THEN @WarmO ELSE @WarmE END,@Now) THEN 'WARM'
                ELSE 'COLD' END AS Zone,
           CAST(CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_DataHold h
                                  WHERE h.HoldStatus='ACTIVE'
                                    AND (h.SiteCode IS NULL OR h.SiteCode=r.SiteCode)
                                    AND (h.FromUtc IS NULL OR r.EventAtUtc>=h.FromUtc)
                                    AND (h.ToUtc IS NULL OR r.EventAtUtc<h.ToUtc)
                                    AND ((h.ScopeType='LOT' AND (h.ScopeValue=r.LotNo OR h.ScopeValue=r.RelatedLotNo))
                                      OR (h.ScopeType='PART' AND h.ScopeValue=r.PartNo)
                                      OR (h.ScopeType='SITE' AND h.ScopeValue=r.SiteCode)))
                     THEN 1 ELSE 0 END AS bit) AS OnHold
    FROM #Res r
    ORDER BY r.EventAtUtc DESC,r.RecordId DESC;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='288')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('288',N'History search: production lots and operation executions, ledger from/to location');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='288';
GO
