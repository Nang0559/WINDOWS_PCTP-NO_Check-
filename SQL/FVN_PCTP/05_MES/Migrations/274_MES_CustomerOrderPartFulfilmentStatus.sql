/*
 Migration 274: "đã giao hết" cho request CORQ, tính từ view đối soát (không thêm cột lưu, không đổi bảng).
 MES.vw_FVN_CustomerOrderPartRequestReconciliation (định nghĩa của 269) có thêm cột cuối FulfilmentStatus:
   CANCELLED         request đã hủy
   NOT_ISSUED        chưa có số lượng xuất thực (đã trừ phần trả về PART)
   IN_TRANSIT        đã xuất, kho FG chưa nhận gì (hàng BLOCKED)
   PARTLY_RECEIVED   kho FG nhận một phần, còn hàng đang chuyển
   AT_FG             đã nhận đủ vào FG, chưa giao
   PARTLY_DELIVERED  đã giao một phần (DeliveredQty > 0 và < RequestedQty)
   DELIVERED         DeliveredQty >= RequestedQty
 DeliveredQty vẫn là số PHÂN BỔ theo (Site, mã, LOT, vị trí FG) từ phiếu giao POSTED, không phải khóa liên kết request - giới hạn
 này ghi trong cột DeliveryLinkStatus. Trạng thái REQUESTED / PARTIAL / ISSUED / CANCELLED của request KHÔNG đổi.
 Tất cả cột cũ giữ nguyên tên và thứ tự; chỉ thêm cột cuối. Requires 269 (cột InTransitQty / ReceivedQty / ReturnedQty). Re-runnable.
 THROW 63300-63302. SQL Server 2016 RTM. Rollback: Rollback/274_ROLLBACK.sql (trả view về định nghĩa của 269).
 Chưa chạy trên SQL Server; viết từ đọc code.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63300,N'Migration 274 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='269')
 THROW 63301,N'Cần áp dụng migration 269 trước migration 274.',1;
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartIssueDelivery',N'V') IS NULL
 OR COL_LENGTH(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'ReceivedQty') IS NULL
 THROW 63302,N'Thiếu view đối soát / giao hàng hoặc cột ReceivedQty của migration 269.',1;
GO
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation;
GO
CREATE VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation
AS
SELECT q.RequestId,q.RequestNo,q.SiteCode,q.CustomerNo,q.OrderNo,
       q.CustomerPartNo,q.PartNo AS StockPartNo,q.RequestedQty,
       ISNULL(i.IssuedPartQty,0) AS IssuedPartQty,
       ISNULL(i.DeliveredQty,0) AS DeliveredQty,
       ISNULL(fg.FgOnHandQty,0) AS CurrentFgQty,
       q.RequestedQty-ISNULL(i.IssuedPartQty,0) AS NotIssuedQty,
       ISNULL(i.IssuedPartQty,0)-ISNULL(i.DeliveredQty,0) AS AwaitingDeliveryQty,
       ISNULL(i.IssuedPartQty,0)-ISNULL(fg.FgOnHandQty,0) AS IssuedMinusCurrentFgQty,
       ISNULL(i.IssuedPartQty,0)-ISNULL(t.InTransitQty,0)-ISNULL(i.DeliveredQty,0)-ISNULL(fg.FgOnHandQty,0) AS FgDifferenceQty,
       q.Status AS RequestStatus,q.DestinationSlotId,
       N'DeliveredQty = giao hàng POSTED cùng LOT + vị trí FG, phân bổ cho các dòng xuất CORQ theo thứ tự xuất (không phải khóa ngoại).' AS DeliveryLinkStatus,
       ISNULL(t.InTransitQty,0) AS InTransitQty,
       ISNULL(t.ReceivedQty,0) AS ReceivedQty,
       ISNULL(t.ReturnedQty,0) AS ReturnedQty,
       CAST(CASE
             WHEN q.Status='CANCELLED' THEN 'CANCELLED'
             WHEN ISNULL(i.IssuedPartQty,0)<=0 THEN 'NOT_ISSUED'
             WHEN q.RequestedQty>0 AND ISNULL(i.DeliveredQty,0)>=q.RequestedQty THEN 'DELIVERED'
             WHEN ISNULL(i.DeliveredQty,0)>0 THEN 'PARTLY_DELIVERED'
             WHEN ISNULL(t.ReceivedQty,0)<=0 THEN 'IN_TRANSIT'
             WHEN ISNULL(t.InTransitQty,0)>0 THEN 'PARTLY_RECEIVED'
             ELSE 'AT_FG'
            END AS varchar(20)) AS FulfilmentStatus
FROM MES.FVN_CustomerOrderPartRequest q
OUTER APPLY
(
 SELECT SUM(x.IssuedQty) AS IssuedPartQty,SUM(x.DeliveredQty) AS DeliveredQty
 FROM MES.vw_FVN_CustomerOrderPartIssueDelivery x WHERE x.RequestId=q.RequestId
) i
OUTER APPLY
(
 SELECT SUM(b.OnHandQty-b.ReservedQty) AS FgOnHandQty
 FROM MES.FVN_InventoryBalance b
 JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=b.SiteCode AND sm.LocationNo=b.LocationNo
  AND sm.SlotId=q.DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
 WHERE b.SiteCode=q.SiteCode AND b.PartNo=q.PartNo AND b.StockState='AVAILABLE'
) fg
OUTER APPLY
(
 SELECT SUM(l.Quantity-l.ReturnedQty-l.ReceivedQty) AS InTransitQty,SUM(l.ReceivedQty) AS ReceivedQty,SUM(l.ReturnedQty) AS ReturnedQty
 FROM MES.FVN_CustomerOrderPartRequestIssueLine l WHERE l.RequestId=q.RequestId
) t;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='274')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('274',N'Customer order PART: FulfilmentStatus (incl. delivered-in-full) on the reconciliation view');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='274';
-- Phân bố tiến độ theo Site (đọc nhanh).
SELECT SiteCode,FulfilmentStatus,COUNT(*) AS Requests FROM MES.vw_FVN_CustomerOrderPartRequestReconciliation GROUP BY SiteCode,FulfilmentStatus ORDER BY SiteCode,FulfilmentStatus;
GO
