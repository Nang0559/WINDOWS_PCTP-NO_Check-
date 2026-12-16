/*
 Migration 327: close the PO-release HU pre-issue gap and expose per-HU genealogy.
 - ComponentLot may be prepared while PO is VALIDATED. HU identity must be created only when PO is RELEASED.
 - The ComponentLot trigger handles lots created/linked after release.
 - This PO-header trigger handles lots that already existed before the release status transition.
 - A read-only query returns one HU register and one chronological lifecycle/audit stream per PO.
 SQL Server 2016 compatible. No stock writes and no QR generation in this migration.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62700,N'Migration 327 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='228')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='325')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='326')
    THROW 62701,N'Cần migrations 228, 325 và 326 trước migration 327.',1;
IF OBJECT_ID(N'MES.FVN_ComponentPurchaseOrder',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_ComponentSupplierReplacementLink',N'V') IS NULL
    THROW 62702,N'Thiếu bảng nền HU/PO/receipt/operation; không thể cài migration 327.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='327')
    THROW 62703,N'Migration 327 đã được ghi nhận; không chạy lại.',1;
GO

/* Do not allocate supplier HU labels at VALIDATED. Release is the business boundary. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentLot_PreIssueHU',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentLot_PreIssueHU;
GO
CREATE TRIGGER MES.tr_FVN_ComponentLot_PreIssueHU
ON MES.FVN_ComponentLot
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM deleted) AND NOT UPDATE(MaterialLotId)
        RETURN;
    DECLARE @Id bigint,@Actor nvarchar(128);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.ComponentLotId,
               COALESCE(NULLIF(LTRIM(RTRIM(po.ReleasedBy)),N''),
                        NULLIF(LTRIM(RTRIM(po.UpdatedBy)),N''),N'MES-PO-RELEASE')
        FROM inserted i
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=i.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
        WHERE po.Status IN('RELEASED','PARTIALLY_RECEIVED')
          AND i.Status IN('ISSUED','PARTIALLY_RECEIVED')
          AND i.IssuedQty>i.ReceivedQty
          AND i.MaterialLotId IS NOT NULL
          AND NOT EXISTS
          (
              SELECT 1 FROM MES.FVN_ComponentReceiptLine rl
              WHERE rl.ComponentLotId=i.ComponentLotId AND rl.InventoryTransactionId IS NOT NULL
          );
    OPEN c;
    FETCH NEXT FROM c INTO @Id,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_ComponentLot_EnsurePreIssueHU @ComponentLotId=@Id,@ActorCode=@Actor;
        FETCH NEXT FROM c INTO @Id,@Actor;
    END;
    CLOSE c;
    DEALLOCATE c;
END;
GO

/* If ComponentLot already existed before PO release, its own trigger has already fired.
   This header trigger closes that gap inside the same PO status transaction. */
IF OBJECT_ID(N'MES.tr_FVN_ComponentPO_PreIssueHU',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_ComponentPO_PreIssueHU;
GO
CREATE TRIGGER MES.tr_FVN_ComponentPO_PreIssueHU
ON MES.FVN_ComponentPurchaseOrder
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(Status) RETURN;
    DECLARE @Id bigint,@LotId bigint,@Actor nvarchar(128);
    DECLARE po_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.PurchaseOrderId,
               COALESCE(NULLIF(LTRIM(RTRIM(i.ReleasedBy)),N''),
                        NULLIF(LTRIM(RTRIM(i.UpdatedBy)),N''),N'MES-PO-RELEASE')
        FROM inserted i
        JOIN deleted d ON d.PurchaseOrderId=i.PurchaseOrderId
        WHERE i.Status='RELEASED'
          AND ISNULL(d.Status,N'')<>i.Status;
    OPEN po_cursor;
    FETCH NEXT FROM po_cursor INTO @Id,@Actor;
    WHILE @@FETCH_STATUS=0
    BEGIN
        DECLARE lot_cursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT c.ComponentLotId
            FROM MES.FVN_ComponentLot c
            JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
            WHERE l.PurchaseOrderId=@Id
              AND c.Status IN('ISSUED','PARTIALLY_RECEIVED')
              AND c.IssuedQty>c.ReceivedQty
              AND c.MaterialLotId IS NOT NULL
            ORDER BY c.ComponentLotId;
        OPEN lot_cursor;
        FETCH NEXT FROM lot_cursor INTO @LotId;
        WHILE @@FETCH_STATUS=0
        BEGIN
            EXEC MES.usp_FVN_ComponentLot_EnsurePreIssueHU @ComponentLotId=@LotId,@ActorCode=@Actor;
            FETCH NEXT FROM lot_cursor INTO @LotId;
        END;
        CLOSE lot_cursor;
        DEALLOCATE lot_cursor;
        FETCH NEXT FROM po_cursor INTO @Id,@Actor;
    END;
    CLOSE po_cursor;
    DEALLOCATE po_cursor;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentPO_HuLifecycle',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ComponentPO_HuLifecycle AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_HuLifecycle
    @PurchaseOrderId bigint,
    @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(NULLIF(LTRIM(RTRIM(@SiteCode)),N''));
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 OR @SiteCode IS NULL
        THROW 62710,N'PurchaseOrderId và SiteCode là bắt buộc.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentPurchaseOrder
                  WHERE PurchaseOrderId=@PurchaseOrderId AND SiteCode=@SiteCode)
        THROW 62711,N'PO không tồn tại trong Site được yêu cầu.',1;

    CREATE TABLE #Root
    (
        HandlingUnitId bigint NOT NULL PRIMARY KEY,
        ComponentLotId bigint NOT NULL,
        RootQr nvarchar(500) NOT NULL
    );
    INSERT #Root(HandlingUnitId,ComponentLotId,RootQr)
    SELECT DISTINCT h.HandlingUnitId,c.ComponentLotId,c.QrPayload
    FROM MES.FVN_ComponentLot c
    JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
    JOIN MES.FVN_HandlingUnit h ON h.QrPayload=c.QrPayload AND h.SiteCode=@SiteCode
    WHERE l.PurchaseOrderId=@PurchaseOrderId;

    CREATE TABLE #Edge
    (
        FromHandlingUnitId bigint NOT NULL,
        ToHandlingUnitId bigint NOT NULL,
        EdgeType varchar(24) NOT NULL,
        ReferenceId bigint NOT NULL,
        Quantity decimal(19,6) NULL
    );
    INSERT #Edge(FromHandlingUnitId,ToHandlingUnitId,EdgeType,ReferenceId,Quantity)
    SELECT a.SourceHandlingUnitId,a.ReceivedHandlingUnitId,'RECEIPT_SPLIT',a.AllocationId,a.ReceivedQty
    FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
    JOIN #Root r ON r.HandlingUnitId=a.SourceHandlingUnitId
    WHERE a.SourceHandlingUnitId<>a.ReceivedHandlingUnitId;

    INSERT #Edge(FromHandlingUnitId,ToHandlingUnitId,EdgeType,ReferenceId,Quantity)
    SELECT DISTINCT src.HandlingUnitId,dst.HandlingUnitId,
           CASE WHEN op.OperationType='SPLIT' THEN 'HU_SPLIT' ELSE 'HU_MERGE' END,
           op.OperationId,dst.Quantity
    FROM MES.FVN_HandlingUnitOperation op
    JOIN MES.FVN_HandlingUnitOperationLine src
      ON src.OperationId=op.OperationId AND src.LineRole='SOURCE'
    JOIN MES.FVN_HandlingUnitOperationLine dst
      ON dst.OperationId=op.OperationId AND dst.LineRole='OUTPUT'
     AND dst.MaterialLotId=src.MaterialLotId AND dst.PartNo=src.PartNo
    WHERE op.OperationType IN('SPLIT','MERGE')
      AND src.HandlingUnitId<>dst.HandlingUnitId;

    /* Expand descendants: original supplier HU -> receipt child -> later split/merge outputs. */
    CREATE TABLE #Hu(HandlingUnitId bigint NOT NULL PRIMARY KEY);
    ;WITH Reach AS
    (
        SELECT r.HandlingUnitId,CAST(0 AS int) AS Depth,
               CAST(N'/'+CONVERT(nvarchar(30),r.HandlingUnitId)+N'/' AS nvarchar(max)) AS Path
        FROM #Root r
        UNION ALL
        SELECT e.ToHandlingUnitId,x.Depth+1,
               CAST(x.Path+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/' AS nvarchar(max))
        FROM Reach x
        JOIN #Edge e ON e.FromHandlingUnitId=x.HandlingUnitId
        WHERE x.Depth<32
          AND CHARINDEX(N'/'+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/',x.Path)=0
    )
    INSERT #Hu(HandlingUnitId)
    SELECT DISTINCT HandlingUnitId FROM Reach
    OPTION(MAXRECURSION 100);

    CREATE TABLE #HuOrigin
    (
        HandlingUnitId bigint NOT NULL,
        ComponentLotId bigint NOT NULL,
        RootQr nvarchar(500) NOT NULL
    );
    ;WITH OriginReach AS
    (
        SELECT r.HandlingUnitId,r.ComponentLotId,r.RootQr,CAST(0 AS int) AS Depth,
               CAST(N'/'+CONVERT(nvarchar(30),r.HandlingUnitId)+N'/' AS nvarchar(max)) AS Path
        FROM #Root r
        UNION ALL
        SELECT e.ToHandlingUnitId,o.ComponentLotId,o.RootQr,o.Depth+1,
               CAST(o.Path+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/' AS nvarchar(max))
        FROM OriginReach o
        JOIN #Edge e ON e.FromHandlingUnitId=o.HandlingUnitId
        WHERE o.Depth<32
          AND CHARINDEX(N'/'+CONVERT(nvarchar(30),e.ToHandlingUnitId)+N'/',o.Path)=0
    )
    INSERT #HuOrigin(HandlingUnitId,ComponentLotId,RootQr)
    SELECT DISTINCT HandlingUnitId,ComponentLotId,RootQr FROM OriginReach
    OPTION(MAXRECURSION 100);

    /* Result set 1: one row per physical HU, preserving source QR and parent lineage. */
    SELECT h.HandlingUnitId,h.ContainerCode,h.QrPayload,
           CASE WHEN r.RootQr=h.QrPayload THEN N'HU GỐC - TEM GỬI NHÀ CUNG CẤP'
                WHEN EXISTS(SELECT 1 FROM #Edge e WHERE e.ToHandlingUnitId=h.HandlingUnitId AND e.EdgeType='RECEIPT_SPLIT')
                     THEN N'HU NHẬN MỘT PHẦN'
                WHEN EXISTS(SELECT 1 FROM #Edge e WHERE e.ToHandlingUnitId=h.HandlingUnitId AND e.EdgeType='HU_SPLIT')
                     THEN N'HU ĐẦU RA TÁCH'
                WHEN EXISTS(SELECT 1 FROM #Edge e WHERE e.ToHandlingUnitId=h.HandlingUnitId AND e.EdgeType='HU_MERGE')
                     THEN N'HU ĐẦU RA GHÉP'
                ELSE N'HU LIÊN QUAN' END AS HuRole,
           r.RootQr AS SupplierOriginalQr,rootCount.RootCount AS SupplierOriginalQrCount,
           rootList.RootQrList AS SupplierOriginalQrList,
           parent.QrPayload AS ParentQr,
           c.PartNo,c.InternalLotNo,
           qty.PackedQty,
           h.HandlingUnitStatus,life.LifecycleState,life.StateChangedAtUtc,
           lastPrint.PrintPurpose AS LastPrintPurpose,lastPrint.PrintStatus AS LastPrintStatus,
           lastPrint.ReprintReason,lastPrint.PreviousLabelDisposition,
           lastPrint.RequestedAtUtc AS LastPrintRequestedAtUtc,
           lastReceipt.ReceiptNo,lastReceipt.ReceivedAtUtc,lastReceipt.SplitMode,
           lastReceipt.ReceivedQty,lastReceipt.RemainingAfterQty,
           lastReceipt.InventoryTransactionId,lastReceipt.TargetSlotId,
           lastReceipt.LocationDisplay,
           h.CreatedBy,h.CreatedAtUtc
    FROM #Hu x
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=x.HandlingUnitId
    OUTER APPLY(SELECT TOP(1) o.HandlingUnitId,o.RootQr
                FROM #HuOrigin o
                WHERE o.HandlingUnitId=h.HandlingUnitId
                ORDER BY CASE WHEN o.HandlingUnitId=h.HandlingUnitId AND o.RootQr=h.QrPayload THEN 0 ELSE 1 END,
                         o.ComponentLotId) r
    OUTER APPLY
    (
        SELECT COUNT(*) AS RootCount FROM #HuOrigin o
        WHERE o.HandlingUnitId=h.HandlingUnitId
    ) rootCount
    OUTER APPLY
    (
        SELECT STUFF
        (
            (
                SELECT N'; '+roots.RootQr
                FROM (SELECT DISTINCT o.RootQr FROM #HuOrigin o WHERE o.HandlingUnitId=h.HandlingUnitId) roots
                ORDER BY roots.RootQr
                FOR XML PATH(''),TYPE
            ).value('.','nvarchar(max)'),1,2,N''
        ) AS RootQrList
    ) rootList
    OUTER APPLY
    (
        SELECT TOP(1) ph.QrPayload
        FROM #Edge e JOIN MES.FVN_HandlingUnit ph ON ph.HandlingUnitId=e.FromHandlingUnitId
        WHERE e.ToHandlingUnitId=h.HandlingUnitId
        ORDER BY e.ReferenceId DESC
    ) parent
    OUTER APPLY
    (
        SELECT TOP(1) hc.PartNo,hc.InternalLotNo
        FROM MES.FVN_HandlingUnitContent hc
        WHERE hc.HandlingUnitId=h.HandlingUnitId
        ORDER BY hc.HandlingUnitContentId
    ) c
    OUTER APPLY(SELECT SUM(hc.PackedQty) AS PackedQty
                FROM MES.FVN_HandlingUnitContent hc WHERE hc.HandlingUnitId=h.HandlingUnitId) qty
    LEFT JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=h.HandlingUnitId
    OUTER APPLY
    (
        SELECT TOP(1) p.PrintPurpose,p.PrintStatus,p.ReprintReason,p.PreviousLabelDisposition,p.RequestedAtUtc
        FROM MES.FVN_HandlingUnitLabelPrint p
        WHERE p.HandlingUnitId=h.HandlingUnitId
        ORDER BY p.LabelPrintId DESC
    ) lastPrint
    OUTER APPLY
    (
        SELECT TOP(1) r.ReceiptNo,rl.ReceivedAtUtc,a.SplitMode,a.ReceivedQty,a.RemainingAfterQty,
               rl.InventoryTransactionId,rl.TargetSlotId,
               COALESCE(CONCAT(w.Name,N' / ',rk.RackName,N' / Slot ',sl.SlotNumber,N' / ',sm.LocationNo),N'CHƯA MAP VỊ TRÍ') AS LocationDisplay
        FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentReceiptLineId=a.ComponentReceiptLineId
        JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
        LEFT JOIN dbo.FVN_Slot sl ON sl.SiteCode=r.SiteCode AND sl.SlotId=rl.TargetSlotId
        LEFT JOIN dbo.FVN_Rack rk ON rk.SiteCode=sl.SiteCode AND rk.RackId=sl.RackId
        LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=rk.SiteCode AND w.WarehouseId=rk.WarehouseId
        LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=sl.SiteCode AND sm.SlotId=sl.SlotId
             AND sm.IsPrimary=1 AND sm.IsActive=1
        WHERE a.SourceHandlingUnitId=h.HandlingUnitId
           OR a.ReceivedHandlingUnitId=h.HandlingUnitId
        ORDER BY rl.ReceivedAtUtc DESC,rl.ComponentReceiptLineId DESC
    ) lastReceipt
    ORDER BY CASE WHEN r.RootQr IS NULL THEN 1 ELSE 0 END,h.HandlingUnitId;

    /* Result set 2: immutable lifecycle, label-print, receipt-allocation and split/merge evidence. */
    SELECT e.EventAtUtc,e.EventType,e.QrPayload,e.RelatedQrPayload,
           e.FromState,e.ToState,e.QuantityBefore,e.QuantityAfter,
           e.DocumentNo,e.ActorCode,e.Reason,e.PrintStatus,e.PrinterName,
           e.WorkstationName,e.InventoryTransactionId,e.LocationDisplay
    FROM
    (
        SELECT ev.OccurredAtUtc AS EventAtUtc,ev.EventType,
               hu.QrPayload,NULL AS RelatedQrPayload,ev.FromState,ev.ToState,
               ev.QuantityBefore,ev.QuantityAfter,
               CONCAT(COALESCE(ev.SourceDocumentType,N'HU'),N'#',COALESCE(CONVERT(nvarchar(30),ev.SourceDocumentId),N'')) AS DocumentNo,
               ev.ActorCode,CAST(NULL AS nvarchar(500)) AS Reason,
               CAST(NULL AS varchar(12)) AS PrintStatus,CAST(NULL AS nvarchar(128)) AS PrinterName,
               CAST(NULL AS nvarchar(128)) AS WorkstationName,CAST(NULL AS bigint) AS InventoryTransactionId,
               CAST(NULL AS nvarchar(500)) AS LocationDisplay
        FROM MES.FVN_HandlingUnitLifecycleEvent ev
        JOIN #Hu x ON x.HandlingUnitId=ev.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ev.HandlingUnitId

        UNION ALL

        SELECT COALESCE(p.PrintedAtUtc,p.RequestedAtUtc),
               CASE WHEN p.PrintPurpose='ORIGINAL' THEN N'IN TEM ORIGINAL' ELSE N'IN LẠI TEM' END,
               hu.QrPayload,NULL,NULL,NULL,NULL,NULL,
               CONCAT(N'LABEL_PRINT#',p.LabelPrintId),p.RequestedBy,
               CONCAT(N'Lý do=',COALESCE(p.ReprintReason,N'∅'),N'; xử lý tem cũ=',COALESCE(p.PreviousLabelDisposition,N'∅'),
                      CASE WHEN p.FailureReason IS NULL THEN N'' ELSE CONCAT(N'; lỗi=',p.FailureReason) END),
               p.PrintStatus,p.PrinterName,p.WorkstationName,NULL,NULL
        FROM MES.FVN_HandlingUnitLabelPrint p
        JOIN #Hu x ON x.HandlingUnitId=p.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=p.HandlingUnitId

        UNION ALL

        SELECT a.CreatedAtUtc,
               CASE a.SplitMode WHEN 'FULL' THEN N'NHẬN ĐỦ HU GỐC'
                    WHEN 'FINAL' THEN N'NHẬN PHẦN CUỐI HU GỐC'
                    ELSE N'NHẬN MỘT PHẦN - TẠO HU CON' END,
               received.QrPayload,source.QrPayload,NULL,N'IN_STOCK',
               a.RemainingBeforeQty,a.RemainingAfterQty,r.ReceiptNo,a.CreatedBy,
               CONCAT(N'SL nhận=',CONVERT(nvarchar(40),a.ReceivedQty),N'; chế độ=',a.SplitMode,
                      N'; LabelPrintId=',COALESCE(CONVERT(nvarchar(30),a.LabelPrintId),N'∅'),
                      N'; lịch giao=',COALESCE(CONVERT(nvarchar(20),ds.ScheduleNo),N'NGOÀI LỊCH')),
               CAST(NULL AS varchar(12)),CAST(NULL AS nvarchar(128)),CAST(NULL AS nvarchar(128)),
               rl.InventoryTransactionId,
               COALESCE(CONCAT(w.Name,N' / ',rk.RackName,N' / Slot ',sl.SlotNumber,N' / ',sm.LocationNo),N'CHƯA MAP VỊ TRÍ')
        FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
        JOIN #Hu x ON x.HandlingUnitId=a.ReceivedHandlingUnitId
        JOIN MES.FVN_HandlingUnit source ON source.HandlingUnitId=a.SourceHandlingUnitId
        JOIN MES.FVN_HandlingUnit received ON received.HandlingUnitId=a.ReceivedHandlingUnitId
        JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentReceiptLineId=a.ComponentReceiptLineId
        JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
        LEFT JOIN MES.FVN_ComponentPoDeliverySchedule ds ON ds.DeliveryScheduleId=rl.DeliveryScheduleId
        LEFT JOIN dbo.FVN_Slot sl ON sl.SiteCode=r.SiteCode AND sl.SlotId=rl.TargetSlotId
        LEFT JOIN dbo.FVN_Rack rk ON rk.SiteCode=sl.SiteCode AND rk.RackId=sl.RackId
        LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=rk.SiteCode AND w.WarehouseId=rk.WarehouseId
        LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=sl.SiteCode AND sm.SlotId=sl.SlotId
             AND sm.IsPrimary=1 AND sm.IsActive=1

        UNION ALL

        SELECT op.PostedAtUtc,
               CONCAT(N'HU ',op.OperationType,N' / ',ln.LineRole),
               hu.QrPayload,peer.QrPayload,NULL,
               CASE WHEN ln.LineRole='SOURCE' THEN N'RETIRED' ELSE N'IN_STOCK' END,
               ln.Quantity,CASE WHEN ln.LineRole='SOURCE' THEN 0 ELSE ln.Quantity END,
               CONCAT(N'HU_OPERATION#',op.OperationId),COALESCE(op.PostedBy,op.CreatedBy),
               CONCAT(COALESCE(op.Reason,N''),N'; trạng thái chứng từ=',op.OperationStatus),
               CAST(NULL AS varchar(12)),CAST(NULL AS nvarchar(128)),CAST(NULL AS nvarchar(128)),
               NULL,NULL
        FROM MES.FVN_HandlingUnitOperation op
        JOIN MES.FVN_HandlingUnitOperationLine ln ON ln.OperationId=op.OperationId
        JOIN #Hu x ON x.HandlingUnitId=ln.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ln.HandlingUnitId
        OUTER APPLY
        (
            SELECT TOP(1) otherHu.QrPayload
            FROM MES.FVN_HandlingUnitOperationLine otherLine
            JOIN MES.FVN_HandlingUnit otherHu ON otherHu.HandlingUnitId=otherLine.HandlingUnitId
            WHERE otherLine.OperationId=op.OperationId AND otherLine.HandlingUnitId<>ln.HandlingUnitId
            ORDER BY otherLine.[LineNo]
        ) peer
        WHERE op.OperationStatus IN('POSTED','CANCELLED')

        UNION ALL

        /* Supplier return/replacement is linked at MaterialLot level, not directly to a physical HU.
           Keep that distinction explicit in the event text; never present the lot quantity as an HU transaction. */
        SELECT v.EventAtUtc,
               CASE v.LinkRole WHEN 'ORIGINAL' THEN N'LOT-LEVEL - TRẢ LOT CHO NHÀ CUNG CẤP'
                    WHEN 'REPLACEMENT' THEN N'LOT-LEVEL - LOT GIAO BÙ'
                    ELSE N'LOT-LEVEL - LOT GIAO BÙ CHƯA PHÂN BỔ' END,
               hu.QrPayload,NULL,NULL,NULL,v.Quantity,v.Quantity,
               CONCAT(N'NG_RETURN#',COALESCE(CONVERT(nvarchar(30),v.NgReturnId),N'∅'),
                      N'/LINE#',COALESCE(CONVERT(nvarchar(30),v.NgReturnLineId),N'∅'),
                      N'/ALLOC#',COALESCE(CONVERT(nvarchar(30),v.AllocationId),N'∅')),
               NULL,
               CONCAT(N'Thông tin cấp LOT, chưa có phân bổ vật lý theo HU; vai trò=',v.LinkRole,
                      N'; độ tin cậy liên kết LOT=',v.LinkConfidence,
                      N'; LOT=',v.LotNo,N'; NCC=',COALESCE(v.SupplierCode,N''),
                      N'; phiếu giao bù=',COALESCE(v.DeliveryNoteNo,N'')),
               CAST(NULL AS varchar(12)),CAST(NULL AS nvarchar(128)),CAST(NULL AS nvarchar(128)),
               CAST(NULL AS bigint),CAST(NULL AS nvarchar(500))
        FROM MES.vw_FVN_ComponentSupplierReplacementLink v
        JOIN MES.FVN_HandlingUnitContent hc
          ON hc.MaterialLotId=v.MaterialLotId AND hc.PartNo=v.PartNo
        JOIN #Hu x ON x.HandlingUnitId=hc.HandlingUnitId
        JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=hc.HandlingUnitId
    ) e
    ORDER BY e.EventAtUtc DESC,e.EventType,e.QrPayload;

    /* Result set 3: many-to-many mapping for merge outputs with more than one supplier-label root. */
    SELECT o.HandlingUnitId,hu.QrPayload AS CurrentQrPayload,
           o.ComponentLotId,o.RootQr AS SupplierOriginalQr
    FROM #HuOrigin o
    JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=o.HandlingUnitId
    ORDER BY o.RootQr,o.HandlingUnitId,o.ComponentLotId;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_HuLifecycle TO MES_Operator;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('327',N'PO release HU pre-issue trigger and per-HU lifecycle genealogy read model');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='327';
GO
