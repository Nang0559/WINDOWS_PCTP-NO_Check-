/* Rollback 274: trả MES.vw_FVN_CustomerOrderPartRequestReconciliation về định nghĩa của migration 269 và xóa dòng ledger 274.
   Không mất dữ liệu (chỉ là view). Sau rollback, màn CORQ không còn cột "Tiến độ" nhưng vẫn chạy. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63310,N'Rollback 274 chỉ chạy trong FVN_PCTP.',1;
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
       ISNULL(t.ReturnedQty,0) AS ReturnedQty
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
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='274';
GO
