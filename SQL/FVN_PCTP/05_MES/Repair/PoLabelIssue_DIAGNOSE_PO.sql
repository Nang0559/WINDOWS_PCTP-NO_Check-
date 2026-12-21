/* Chẩn đoán vì sao PO đã RELEASED nhưng không phát hành được tem HU (tab 4). Đổi @Po nếu cần (Mã PO nội bộ trên form: 14).
   Các bước 1-5 chỉ đọc. Bước 6 chạy thử MES.usp_FVN_ComponentPO_PlanLabels rồi ROLLBACK để lấy ĐÚNG thông báo lỗi mà nút PHÁT HÀNH TEM HU gặp. */
SET NOCOUNT ON;
DECLARE @Po bigint=14;

PRINT N'1) PO';
SELECT PurchaseOrderId,Status,SupplierCode,SiteCode FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId=@Po;

PRINT N'2) Dòng PO + số lượng còn phải phát hành tem (Remaining<=0 => proc thoát im lặng, "đã đủ tem")';
SELECT l.PurchaseOrderLineId,l.[LineNo],l.PartNo,l.OrderQty,l.ShortClosedQty,
       Issued=ISNULL((SELECT SUM(IssuedQty) FROM MES.FVN_ComponentLot x WHERE x.PurchaseOrderLineId=l.PurchaseOrderLineId AND x.Status<>'CANCELLED'),0),
       Remaining=l.OrderQty-ISNULL(l.ShortClosedQty,0)-ISNULL((SELECT SUM(IssuedQty) FROM MES.FVN_ComponentLot x WHERE x.PurchaseOrderLineId=l.PurchaseOrderLineId AND x.Status<>'CANCELLED'),0)
FROM MES.FVN_ComponentPurchaseOrderLine l WHERE l.PurchaseOrderId=@Po ORDER BY l.[LineNo];

PRINT N'3) Nhà cung cấp có trong IFS.FVN_Supplier không? (usp_FVN_AllocateSupplierId5 THROW 52921 nếu không có; form đang hiện "100060 -" tức tên NCC rỗng)';
SELECT po.SupplierCode,s.SupplierName,InIfsSupplier=CASE WHEN s.SupplierCode IS NULL THEN 'KHÔNG CÓ -> lỗi 52921' ELSE 'có' END,
       si.SupplierId5
FROM MES.FVN_ComponentPurchaseOrder po
LEFT JOIN IFS.FVN_Supplier s ON s.SupplierCode=po.SupplierCode
LEFT JOIN MES.FVN_SupplierIdentity si ON si.SupplierCode=po.SupplierCode
WHERE po.PurchaseOrderId=@Po;

PRINT N'4) Quy cách đóng gói đang hiệu lực từng dòng (không có => lỗi 66511)';
SELECT l.PartNo,PackQty=(SELECT TOP(1) s.PackQty FROM MES.FVN_ComponentPackSpec s
                         WHERE s.SiteCode=l.SiteCode AND s.PartNo=l.PartNo AND s.IsActive=1 AND s.SupplierCode IN(po.SupplierCode,N'')
                         ORDER BY CASE WHEN s.SupplierCode=N'' THEN 1 ELSE 0 END)
FROM MES.FVN_ComponentPurchaseOrderLine l JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
WHERE l.PurchaseOrderId=@Po;

PRINT N'5) Tem/LOT đã phát hành';
SELECT COUNT(*) AS LotDaPhatHanh FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId IN(SELECT PurchaseOrderLineId FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId=@Po);

PRINT N'6) Chạy thử PlanLabels (ROLLBACK) - thông báo lỗi thật:';
BEGIN TRY
    BEGIN TRANSACTION;
    EXEC MES.usp_FVN_ComponentPO_PlanLabels @PurchaseOrderId=@Po,@ActorCode=N'DIAG';
    ROLLBACK TRANSACTION;
    PRINT N'PlanLabels chạy được (kết quả ở result set trên): lỗi nằm ở C# dựng QR v3 / IssueLabels, không phải ở kế hoạch tem.';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
    SELECT ErrorNumber=ERROR_NUMBER(),ErrorMessage=ERROR_MESSAGE(),ErrorProcedure=ERROR_PROCEDURE();
END CATCH;
