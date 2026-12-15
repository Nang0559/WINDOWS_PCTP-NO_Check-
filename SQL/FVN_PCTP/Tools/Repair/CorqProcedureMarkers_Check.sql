/* Read-only: which CORQ procedures/views still carry the patches of 270 / 273 / 274? Run in FVN_PCTP. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63400,N'Chạy trong FVN_PCTP.',1;
SELECT x.ObjectName,x.Migration,x.Marker,
       CASE WHEN o.object_id IS NULL THEN 'OBJECT MISSING'
            WHEN CHARINDEX(x.Marker COLLATE Latin1_General_100_BIN2,OBJECT_DEFINITION(o.object_id) COLLATE Latin1_General_100_BIN2)>0 THEN 'OK'
            ELSE 'MISSING (reverted)' END AS Result
FROM (VALUES
 (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',   '270',N'@ToSlotId=@FromSlotId'),
 (N'MES.usp_FVN_CustomerOrderPartRequest_Issue',   '273',N'ImportHoldCode'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Receive',   '270',N'MoveSlotProjection'),
 (N'MES.usp_FVN_CustomerOrderPartIssue_Return',    '270',N'@FromSlotId=@PartSlot,@ToSlotId=@PartSlot'),
 (N'MES.usp_FVN_CustomerOrderPartRequest_Queue',   '273',N'ImportHoldCode'),
 (N'MES.usp_FVN_CustomerOrderPartRequest_Import',  '272',N'FG_DIRECT'),
 (N'MES.usp_FVN_CustomerOrderPartRequest_Import',  '273',N'ImportHoldCode'),
 (N'MES.vw_FVN_CustomerOrderPartRequestReconciliation','274',N'FulfilmentStatus'),
 (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',        '270',N'fia.AreaCode'),
 (N'dbo.usp_FVN_Delivery_ConfirmStockPlan',        '242',N'ufn_FVN_FgLotFifoKey'),
 (N'MES.usp_FVN_Delivery_ScanAndAllocate',         '242',N'ufn_FVN_FgLotFifoKey'),
 (N'MES.usp_FVN_ComponentLot_IssueTem',            '271',N'SET @MaterialLotId = NULL; /* 271')
) x(ObjectName,Migration,Marker)
LEFT JOIN sys.objects o ON o.object_id=OBJECT_ID(x.ObjectName)
ORDER BY x.ObjectName,x.Migration;

/* Goods issued while the old (268) posting was live: FG Location holds BLOCKED stock for lines not yet received. */
SELECT COUNT(*) AS LinesWaitingAtFgBlocked
FROM MES.FVN_CustomerOrderPartRequestIssueLine l
WHERE l.Quantity-l.ReceivedQty-l.ReturnedQty>0 AND l.ReceiveStatus IN('PENDING','PARTIAL')
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryTransaction t WHERE t.IdempotencyKey=N'CORQ-REHOME|'+CONVERT(nvarchar(20),l.IssueLineId));

/* Lines already received (before the repair they were not projected into FVN_SlotLot): review after the repair. */
SELECT COUNT(*) AS LinesWithReceivedQty FROM MES.FVN_CustomerOrderPartRequestIssueLine WHERE ReceivedQty>0;

SELECT TOP (10) MigrationVersion,AppliedAtUtc FROM MES.FVN_SchemaMigration ORDER BY AppliedAtUtc DESC,MigrationVersion DESC;
