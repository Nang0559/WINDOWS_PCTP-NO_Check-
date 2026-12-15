/*
 Migration 287: sửa MES.usp_FVN_History_Search cho nguồn DELIVERY_SCAN.
  Lỗi trước đây (285/286): dòng quét giao hàng trả SiteCode = NULL và KHÔNG lọc theo @SiteCode, nên
    (a) tra cứu theo Site vẫn trộn quét giao của Site khác;
    (b) Data hold phạm vi SITE / hold có SiteCode không bao giờ khớp dòng quét giao (OnHold luôn 0) -> dữ liệu đang bị giữ không được tô đỏ.
  Sửa: lấy SiteCode từ MES.FVN_DeliverySession (FK FVN_DeliveryScan.DeliverySessionId, khóa PK -> không làm chậm truy vấn)
       và lọc theo @SiteCode. Schema kết quả giữ nguyên nên UI cũ không đổi.
 Cần 286. THROW 63743-63744. SQL Server 2016 RTM compatible. Chưa chạy thử trên SQL Server. Rollback: Rollback/287_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63743,N'Migration 287 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='286')
    THROW 63744,N'Cần áp dụng migration 286 trước migration 287.',1;
IF OBJECT_ID(N'MES.FVN_DeliverySession',N'U') IS NULL OR COL_LENGTH(N'MES.FVN_DeliverySession',N'SiteCode') IS NULL
    THROW 63744,N'Thiếu MES.FVN_DeliverySession.SiteCode.',1;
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

    DECLARE @HotL int=90,@WarmL int=730,@HotS int=90,@WarmS int=730,@HotE int=90,@WarmE int=730;
    SELECT @HotL=HotDays,@WarmL=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='INVENTORY_LEDGER';
    SELECT @HotS=HotDays,@WarmS=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='DELIVERY_SCAN';
    SELECT @HotE=HotDays,@WarmE=WarmDays FROM MES.FVN_DataRetentionPolicy WHERE DataClass='MATERIAL_EXEC_EVENT';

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
               ml.LotNo,t.MaterialLotId,t.MovementType,t.Quantity,NULL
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

    SELECT TOP(@MaxRows)
           r.SourceType,r.RecordId,r.EventAtUtc,r.SiteCode,r.PartNo,r.LotNo,r.MaterialLotId,r.EventType,r.Quantity,r.Detail,r.RelatedLotNo,
           CASE WHEN r.EventAtUtc>=DATEADD(DAY,-CASE r.SourceType WHEN 'LEDGER' THEN @HotL WHEN 'DELIVERY_SCAN' THEN @HotS ELSE @HotE END,@Now) THEN 'HOT'
                WHEN r.EventAtUtc>=DATEADD(DAY,-CASE r.SourceType WHEN 'LEDGER' THEN @WarmL WHEN 'DELIVERY_SCAN' THEN @WarmS ELSE @WarmE END,@Now) THEN 'WARM'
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

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='287')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('287',N'History search: delivery scan carries SiteCode and honours Site filter / site-scoped Data hold');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='287';
GO
