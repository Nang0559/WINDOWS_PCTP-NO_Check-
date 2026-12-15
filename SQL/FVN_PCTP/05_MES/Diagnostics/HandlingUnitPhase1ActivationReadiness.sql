/*
  Diagnostics/HandlingUnitPhase1ActivationReadiness.sql  (READ-ONLY, SQL Server 2016 compatible, chạy trong FVN_PCTP)

  Sao chép từng điều kiện của MES.usp_FVN_HandlingUnit_Phase1Activate (migration 300) thành số đếm vi phạm, để thấy TRƯỚC khi kích hoạt
  Giai đoạn 1 cái gì còn chặn. Không đổi dữ liệu, không gọi Phase1Activate.
  Status: OK (0 vi phạm) · BLOCKER (>0) · ERROR (không đọc được: thường vì thiếu cột/bảng của 303; chạy 303 rồi chạy lại).
  Kết quả 2: tình trạng HU theo lifecycle và loại QR; kết quả 3: dòng nhận linh kiện. Dùng để quyết định dữ liệu thử nghiệm nào xóa.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60360,N'Chỉ chạy trong FVN_PCTP.',1;

DECLARE @C TABLE(Seq int IDENTITY(1,1) PRIMARY KEY, Code nvarchar(60) NOT NULL, Kind varchar(6) NOT NULL, Descr nvarchar(300) NOT NULL, Stmt nvarchar(max) NOT NULL);
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60081_HU_WITHOUT_LIFECYCLE','GATE',N'HU chưa có lifecycle row (60081)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnit h WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId);');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60082_LEGACY_UNCLASSIFIED','GATE',N'HU còn LEGACY_UNCLASSIFIED (60082)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState=''LEGACY_UNCLASSIFIED'';');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60083_HU_MULTI_LOT','GATE',N'HU có nhiều dòng content / nhiều LOT (60083)',N'SELECT @c=COUNT_BIG(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) d;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60084_OPERATION_DRAFT','GATE',N'Chứng từ HU còn DRAFT (60084)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus=''DRAFT'';');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60085_LABEL_REQUESTED','GATE',N'Yêu cầu in tem còn REQUESTED (60085)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus=''REQUESTED'';');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60086_OLD_DOCS_OPEN','GATE',N'Chứng từ tách/ghép kiểu cũ còn OPEN (SplitMerge + ComponentLotCombine + FgLotCombine) (60086)',N'SELECT @c=(SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitSplitMerge WHERE Status=''OPEN'')+(SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status=''OPEN'')+(SELECT COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status=''OPEN'');');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60087_TERMINAL_STILL_SEALED','GATE',N'HU terminal/HOLD nhưng physical status vẫn SEALED (60087)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId WHERE l.LifecycleState IN(''RETIRED'',''CONSUMED'',''SHIPPED'',''VOID'',''HOLD'') AND h.HandlingUnitStatus=''SEALED'';');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60088_PARTIAL_COMPONENT_LOT_SOURCE_HU','GATE',N'Component LOT nhận một phần nhưng HU nguồn AWAITING_RECEIPT không khớp số lượng còn lại (60088)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_ComponentLot cl WHERE cl.ReceivedQty>0 AND cl.ReceivedQty<cl.IssuedQty AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId WHERE h.SiteCode=cl.SiteCode AND h.QrPayload=cl.QrPayload AND l.LifecycleState=''AWAITING_RECEIPT'' AND c.MaterialLotId=cl.MaterialLotId AND c.PartNo=cl.PartNo AND c.PackedQty=cl.IssuedQty-cl.ReceivedQty);');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60091_RECEIPT_LINE_HU_MAPPING','GATE',N'Dòng nhận linh kiện đã ghi sổ nhưng mapping/audit HU nhận không khớp (60091) - cần cột/bảng của 303',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_ComponentReceiptLine r WHERE r.InventoryTransactionId IS NOT NULL AND (r.ReceivedHandlingUnitId IS NULL OR NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a WHERE a.ComponentReceiptLineId=r.ComponentReceiptLineId) OR NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId AND c.MaterialLotId=r.MaterialLotId AND c.PartNo=r.PartNo JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId WHERE h.HandlingUnitId=r.ReceivedHandlingUnitId AND h.SiteCode=r.SiteCode AND c.PackedQty=r.ReceivedQty AND l.LifecycleState=''IN_STOCK''));');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60096_PARTIAL_ALLOCATION_NOT_PRINTED','GATE',N'HU sinh từ nhận một phần chưa có tem in thành công (60096) - cần bảng của 303',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a WHERE a.SplitMode=''PARTIAL'' AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p WHERE p.LabelSubjectType=''HU'' AND p.LabelSubjectId=a.ReceivedHandlingUnitId AND p.PrintStatus=''PRINTED'');');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60092_FG_RECEIPT_QTY_MISMATCH','GATE',N'Phiếu nhập FG nhận lệch số lượng carton (60092)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_ProductionOutputReceipt r JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=r.CartonId JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=ct.HandlingUnitId WHERE r.ReceiptStatus=''POSTED'' AND r.Qty<>c.PackedQty;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60093_PARTIAL_WIP_NG_HISTORY','GATE',N'HU có lịch sử WIP/NG dùng một phần (60093)',N'SELECT @c=COUNT_BIG(*) FROM (SELECT e.HandlingUnitId,c.PackedQty FROM MES.FVN_HandlingUnitMaterialEvent e JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=e.HandlingUnitId GROUP BY e.HandlingUnitId,c.PackedQty HAVING SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''OPENING_WIP'') THEN e.Quantity ELSE 0 END)<>c.PackedQty OR SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty) OR SUM(CASE WHEN e.EventType=''NG_RETURN'' THEN e.Quantity ELSE 0 END) NOT IN(0,c.PackedQty)) q;');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60094_DELIVERY_POSTED_NOT_SHIPPED','GATE',N'Giao hàng POSTED nhưng lifecycle HU chưa SHIPPED (60094)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation a JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=s.HandlingUnitId WHERE a.AllocationStatus=''POSTED'' AND s.HandlingUnitId IS NOT NULL AND ISNULL(l.LifecycleState,'''')<>''SHIPPED'';');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60073_DELIVERY_NOT_WHOLE_HU','GATE',N'Giao hàng POSTED không xuất đủ toàn bộ số lượng HU (60073)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_DeliveryScan s JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId WHERE s.HandlingUnitId IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''POSTED'') AND (s.ScanQty<>c.PackedQty OR ISNULL((SELECT SUM(a.AllocatedQty) FROM MES.FVN_DeliveryAllocation a WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''POSTED''),0)<>c.PackedQty OR EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''ALLOCATED'') OR (EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''POSTED'') AND EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a WHERE a.DeliveryScanId=s.DeliveryScanId AND a.AllocationStatus=''CANCELLED'')));');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60075_ACTIVE_HU_LABEL_NOT_PRINTED','GATE',N'HU FVN-HU đang hoạt động có yêu cầu in mới nhất chưa PRINTED (60075)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId OUTER APPLY(SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p WHERE p.LabelSubjectType=''HU'' AND p.LabelSubjectId=h.HandlingUnitId ORDER BY p.LabelPrintId DESC) latest WHERE h.QrPayload LIKE N''FVN-HU:%'' AND l.LifecycleState IN(''CREATED'',''AWAITING_RECEIPT'',''IN_STOCK'',''RESERVED'',''HOLD'') AND ISNULL(latest.PrintStatus,'''')<>''PRINTED'';');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60099_POSTED_WITHOUT_LEDGER','GATE',N'Giao hàng / nhập FG POSTED nhưng thiếu InventoryTransactionId (60099)',N'SELECT @c=(SELECT COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation WHERE AllocationStatus=''POSTED'' AND InventoryTransactionId IS NULL)+(SELECT COUNT_BIG(*) FROM MES.FVN_ProductionOutputReceipt WHERE ReceiptStatus=''POSTED'' AND InventoryTransactionId IS NULL);');
INSERT @C(Code,Kind,Descr,Stmt) VALUES(N'A60089_DELIVERY_ALLOCATED_OPEN','GATE',N'Dòng phân bổ giao hàng HU còn ALLOCATED (60089)',N'SELECT @c=COUNT_BIG(*) FROM MES.FVN_DeliveryAllocation a JOIN MES.FVN_DeliveryScan s ON s.DeliveryScanId=a.DeliveryScanId WHERE s.HandlingUnitId IS NOT NULL AND a.AllocationStatus=''ALLOCATED'';');

DECLARE @R TABLE(Seq int PRIMARY KEY, Code nvarchar(60), Kind varchar(6), Descr nvarchar(300), Cnt bigint NULL, Status varchar(12) NOT NULL, Note nvarchar(500) NULL);
DECLARE @i int=1,@n int=(SELECT COUNT(*) FROM @C),@code nvarchar(60),@kind varchar(6),@descr nvarchar(300),@stmt nvarchar(max),@cnt bigint;
WHILE @i<=@n
BEGIN
    SELECT @code=Code,@kind=Kind,@descr=Descr,@stmt=Stmt FROM @C WHERE Seq=@i;
    SET @cnt=NULL;
    BEGIN TRY
        EXEC sys.sp_executesql @stmt,N'@c bigint OUTPUT',@c=@cnt OUTPUT;
        INSERT @R(Seq,Code,Kind,Descr,Cnt,Status)
        VALUES(@i,@code,@kind,@descr,@cnt,
               CASE WHEN @kind='GATE' THEN CASE WHEN ISNULL(@cnt,1)=0 THEN 'OK' ELSE 'BLOCKER' END
                    ELSE CASE WHEN ISNULL(@cnt,1)=0 THEN 'PRESENT' ELSE 'MISSING' END END);
    END TRY
    BEGIN CATCH
        INSERT @R(Seq,Code,Kind,Descr,Cnt,Status,Note)
        VALUES(@i,@code,@kind,@descr,NULL,'ERROR',LEFT(ERROR_MESSAGE(),500));
    END CATCH;
    SET @i=@i+1;
END;

SELECT Seq,Code,Status,Cnt AS ViolationCount,Descr,Note FROM @R ORDER BY CASE Status WHEN 'BLOCKER' THEN 0 WHEN 'ERROR' THEN 1 ELSE 2 END,Seq;

SELECT N'SUMMARY' AS Item,
       SUM(CASE WHEN Status='BLOCKER' THEN 1 ELSE 0 END) AS Blockers,
       SUM(CASE WHEN Status='ERROR' THEN 1 ELSE 0 END) AS UnreadableChecks,
       CASE WHEN SUM(CASE WHEN Status<>'OK' THEN 1 ELSE 0 END)=0 THEN 'READY_TO_ACTIVATE' ELSE 'NOT_READY' END AS Result
FROM @R;

/* HU theo lifecycle và loại QR (FVN-HU = tem mới, FVN1 = tem linh kiện cũ, OTHER = khác). */
SELECT ISNULL(l.LifecycleState,N'(no lifecycle row)') AS LifecycleState,
       CASE WHEN h.QrPayload LIKE N'FVN-HU:%' THEN N'FVN-HU' WHEN h.QrPayload LIKE N'FVN1|%' THEN N'FVN1' ELSE N'OTHER' END AS QrKind,
       h.HandlingUnitStatus,COUNT_BIG(*) AS HuCount
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
GROUP BY ISNULL(l.LifecycleState,N'(no lifecycle row)'),
         CASE WHEN h.QrPayload LIKE N'FVN-HU:%' THEN N'FVN-HU' WHEN h.QrPayload LIKE N'FVN1|%' THEN N'FVN1' ELSE N'OTHER' END,
         h.HandlingUnitStatus
ORDER BY 1,2,3;

SELECT COUNT_BIG(*) AS ReceiptLines,
       SUM(CASE WHEN InventoryTransactionId IS NOT NULL THEN 1 ELSE 0 END) AS PostedToLedger,
       SUM(CASE WHEN InventoryTransactionId IS NOT NULL AND COL_LENGTH(N'MES.FVN_ComponentReceiptLine',N'ReceivedHandlingUnitId') IS NULL THEN 1 ELSE 0 END) AS PostedBeforeReceiptHuColumnExisted
FROM MES.FVN_ComponentReceiptLine;
