/*
 Migration 267: support objects for the customer-order PART -> FG screens, the IFS outbox worker
 and the delivery link of the reconciliation view.
  1. RBAC codes MES.CORQ_RULE / MES.CORQ_QUEUE / MES.CORQ_ISSUE / MES.CORQ_IFS_OUTBOX (grants copied from the
     closest existing function so nobody gets a wider role than today; SYSTEM_ADMIN gets everything).
  2. MES.vw_FVN_CustomerOrderPartIssueDelivery: delivered quantity attributed to each CORQ issue line.
     The delivery flow (FVN_DeliveryAllocation, status POSTED) is keyed by LOT + FG location, not by CORQ request,
     so delivered qty is attributed to issue lines of the same (Site, Part, LOT, FG location) in issue order
     (oldest issue line first). This is an attribution, not a hard foreign key; see DeliveryLinkStatus.
  3. MES.vw_FVN_CustomerOrderPartRequestReconciliation now returns the real DeliveredQty (was constant 0).
  4. MES.vw_FVN_CustomerOrderPartRequestIfsStatus, usp_..._IfsOutbox_List and usp_..._IfsOutbox_Requeue (DEAD only).
 Requires 264 and 265. SQL Server 2016 compatible. No CREATE OR ALTER. Not executed on SQL Server by the author.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62700,N'Migration 267 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='264')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='265')
 THROW 62701,N'Cần áp dụng migration 264 và 265 trước migration 267.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_CustomerOrderPartIfsMoveOutbox',N'U') IS NULL
 THROW 62702,N'Thiếu MES.FVN_DeliveryAllocation hoặc bảng outbox CORQ.',1;
IF NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='MES.COMPONENT_ISSUE')
 OR NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode='SHIPPING.ORDER_MANAGE')
 THROW 62703,N'Thiếu function MES.COMPONENT_ISSUE hoặc SHIPPING.ORDER_MANAGE (cần migration 263).',1;
GO
BEGIN TRY
 BEGIN TRANSACTION;

 DECLARE @f TABLE(FunctionCode varchar(100) PRIMARY KEY,FunctionName nvarchar(200),SortOffset int,GrantFrom varchar(100) NULL);
 INSERT @f VALUES
  ('MES.CORQ_RULE',       N'Khai báo rule PART → FG theo khách hàng',      1,'SHIPPING.ORDER_MANAGE'),
  ('MES.CORQ_QUEUE',      N'Danh sách yêu cầu xuất PART theo đơn khách',    2,'MES.COMPONENT_ISSUE'),
  ('MES.CORQ_ISSUE',      N'Quét xuất PART → FG theo đơn khách',            3,'MES.COMPONENT_ISSUE'),
  ('MES.CORQ_IFS_OUTBOX', N'Giám sát / gửi lại outbox MOVE sang IFS',       4,NULL);

 INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,ParentFunctionCode,SortOrder,IsActive)
 SELECT f.FunctionCode,s.ModuleCode,f.FunctionName,s.ParentFunctionCode,s.SortOrder+f.SortOffset,1
 FROM @f f CROSS JOIN (SELECT ModuleCode,ParentFunctionCode,SortOrder FROM SEC.FunctionCatalog WHERE FunctionCode='MES.COMPONENT_ISSUE') s
 WHERE NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog c WHERE c.FunctionCode=f.FunctionCode);

 INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
 SELECT r.RoleId,f.FunctionCode,a.ActionCode,1
 FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a CROSS JOIN @f f
 WHERE r.RoleCode='SYSTEM_ADMIN'
   AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission p WHERE p.RoleId=r.RoleId AND p.FunctionCode=f.FunctionCode AND p.ActionCode=a.ActionCode);

 INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
 SELECT p.RoleId,f.FunctionCode,p.ActionCode,p.IsAllowed
 FROM @f f JOIN SEC.RoleFunctionPermission p ON p.FunctionCode=f.GrantFrom AND p.IsAllowed=1
 WHERE f.GrantFrom IS NOT NULL
   AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission x WHERE x.RoleId=p.RoleId AND x.FunctionCode=f.FunctionCode AND x.ActionCode=p.ActionCode);

 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO

IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestReconciliation',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation;
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartIssueDelivery',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartIssueDelivery;
GO
CREATE VIEW MES.vw_FVN_CustomerOrderPartIssueDelivery
AS
WITH deliv AS
(
 SELECT a.SiteCode,a.PartNo,a.MaterialLotId,a.LocationNo,SUM(a.AllocatedQty) AS LotLocationDeliveredQty
 FROM MES.FVN_DeliveryAllocation a
 WHERE a.AllocationStatus='POSTED'
 GROUP BY a.SiteCode,a.PartNo,a.MaterialLotId,a.LocationNo
),
iss AS
(
 SELECT l.IssueLineId,l.RequestId,l.SiteCode,l.PartNo,l.MaterialLotId,l.LotNo,l.Quantity,l.IssuedAtUtc,
        o.ToLocationNo AS FgLocationNo,
        SUM(l.Quantity) OVER(PARTITION BY l.SiteCode,l.PartNo,l.MaterialLotId,o.ToLocationNo
                             ORDER BY l.IssuedAtUtc,l.IssueLineId ROWS UNBOUNDED PRECEDING)-l.Quantity AS PriorIssuedQty
 FROM MES.FVN_CustomerOrderPartRequestIssueLine l
 JOIN MES.FVN_CustomerOrderPartIfsMoveOutbox o ON o.IssueLineId=l.IssueLineId
)
SELECT i.IssueLineId,i.RequestId,i.SiteCode,i.PartNo,i.MaterialLotId,i.LotNo,i.FgLocationNo,
       i.Quantity AS IssuedQty,i.IssuedAtUtc,
       ISNULL(d.LotLocationDeliveredQty,0) AS LotLocationDeliveredQty,
       CAST(CASE WHEN ISNULL(d.LotLocationDeliveredQty,0)-i.PriorIssuedQty<=0 THEN 0
                 WHEN ISNULL(d.LotLocationDeliveredQty,0)-i.PriorIssuedQty>=i.Quantity THEN i.Quantity
                 ELSE ISNULL(d.LotLocationDeliveredQty,0)-i.PriorIssuedQty END AS decimal(19,6)) AS DeliveredQty
FROM iss i
LEFT JOIN deliv d ON d.SiteCode=i.SiteCode AND d.PartNo=i.PartNo
 AND d.MaterialLotId=i.MaterialLotId AND d.LocationNo=i.FgLocationNo;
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
       ISNULL(i.IssuedPartQty,0)-ISNULL(i.DeliveredQty,0)-ISNULL(fg.FgOnHandQty,0) AS FgDifferenceQty,
       q.Status AS RequestStatus,q.DestinationSlotId,
       N'DeliveredQty = giao hàng POSTED cùng LOT + vị trí FG, phân bổ cho các dòng xuất CORQ theo thứ tự xuất (không phải khóa ngoại).' AS DeliveryLinkStatus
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
) fg;
GO
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartRequestIfsStatus',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_CustomerOrderPartRequestIfsStatus;
GO
CREATE VIEW MES.vw_FVN_CustomerOrderPartRequestIfsStatus
AS
SELECT l.RequestId,
       SUM(CASE WHEN o.Status IN('PENDING','PROCESSING','RETRY') THEN 1 ELSE 0 END) AS IfsOpenCount,
       SUM(CASE WHEN o.Status='DEAD' THEN 1 ELSE 0 END) AS IfsDeadCount,
       SUM(CASE WHEN o.Status='ACKNOWLEDGED' THEN 1 ELSE 0 END) AS IfsAckCount
FROM MES.FVN_CustomerOrderPartRequestIssueLine l
JOIN MES.FVN_CustomerOrderPartIfsMoveOutbox o ON o.IssueLineId=l.IssueLineId
GROUP BY l.RequestId;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIfsOutbox_List',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_List AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_List
 @SiteCode nvarchar(30),@Status varchar(16)=NULL,@Top int=500
AS
BEGIN
 SET NOCOUNT ON;
 IF @Top NOT BETWEEN 1 AND 5000 SET @Top=500;
 SELECT TOP(@Top) o.OutboxId,o.EventKey,o.SiteCode,o.PartNo,o.LotNo,o.Quantity,o.UomCode,
        o.FromLocationNo,o.ToLocationNo,o.Status,o.AttemptCount,o.NextAttemptAtUtc,
        o.ExternalTransactionId,o.LastError,o.CreatedAtUtc,o.AcknowledgedAtUtc,l.RequestId
 FROM MES.FVN_CustomerOrderPartIfsMoveOutbox o
 JOIN MES.FVN_CustomerOrderPartRequestIssueLine l ON l.IssueLineId=o.IssueLineId
 WHERE o.SiteCode=@SiteCode AND (@Status IS NULL OR o.Status=@Status)
 ORDER BY CASE o.Status WHEN 'DEAD' THEN 0 WHEN 'RETRY' THEN 1 WHEN 'PROCESSING' THEN 2 WHEN 'PENDING' THEN 3 ELSE 4 END,o.OutboxId DESC;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderPartIfsOutbox_Requeue',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Requeue AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_CustomerOrderPartIfsOutbox_Requeue
 @OutboxId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @OutboxId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
  THROW 62710,N'OutboxId và ActorCode là bắt buộc.',1;
 UPDATE MES.FVN_CustomerOrderPartIfsMoveOutbox
  SET Status='PENDING',AttemptCount=0,NextAttemptAtUtc=SYSUTCDATETIME(),LeaseToken=NULL,LeaseUntilUtc=NULL,
      LastError=LEFT(N'REQUEUED by '+@ActorCode+N' | previous: '+ISNULL(LastError,N''),2000)
 WHERE OutboxId=@OutboxId AND Status='DEAD';
 IF @@ROWCOUNT<>1 THROW 62711,N'Chỉ event DEAD mới được gửi lại; event đã ACKNOWLEDGED không bao giờ gửi lại.',1;
 SELECT OutboxId,EventKey,Status,NextAttemptAtUtc FROM MES.FVN_CustomerOrderPartIfsMoveOutbox WHERE OutboxId=@OutboxId;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='267')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('267',N'Customer-order PART screens RBAC, delivery link for reconciliation, IFS outbox admin');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='267';
GO
