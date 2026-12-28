/* Chỉ đọc. Chạy ngay TRƯỚC khi phát hành client mới, lúc đã ngừng thao tác tách/ghép. */
SET NOCOUNT ON; SET QUOTED_IDENTIFIER ON;
SELECT CONNECTIONPROPERTY('local_net_address') AS Ip, CONNECTIONPROPERTY('local_tcp_port') AS Port, DB_NAME() AS DbName;
/* A. Bản nháp client mới KHÔNG nhận lại được (khóa > 170), và mọi bản nháp của kế hoạch LOT */
SELECT o.OperationId,o.SiteCode,o.OperationType,o.CreatedBy,o.CreatedAtUtc,LEN(o.IdempotencyKey) AS KeyLen,LEFT(o.IdempotencyKey,60) AS KeyHead,
 (SELECT COUNT(DISTINCT l.HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine l WHERE l.OperationId=o.OperationId AND l.LineRole='OUTPUT') AS Outputs,
 (SELECT COUNT(DISTINCT l.HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine l
   CROSS APPLY (SELECT TOP(1) p.PrintStatus FROM MES.FVN_HandlingUnitLabelPrint p WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=l.HandlingUnitId ORDER BY p.LabelPrintId DESC) x
   WHERE l.OperationId=o.OperationId AND l.LineRole='OUTPUT' AND x.PrintStatus='PRINTED') AS Printed
FROM MES.FVN_HandlingUnitOperation o
WHERE o.OperationStatus='DRAFT' AND (LEN(o.IdempotencyKey)>170 OR o.IdempotencyKey LIKE N'LOTPLAN-%');
/* B. Kế hoạch dở dang do luồng cũ: đã ghi sổ tách/ghép nhưng chưa LINKED */
SELECT p.LotPlanId,p.PlanStatus,p.PartNo,o.OperationId,o.OperationType,
 CASE WHEN o.OperationType='MERGE' THEN (SELECT TOP(1) h.QrPayload FROM MES.FVN_HandlingUnitOperationLine l JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
      WHERE l.OperationId=o.OperationId AND l.LineRole='OUTPUT') END AS MergedQr
FROM MES.FVN_LotPlan p JOIN MES.FVN_HandlingUnitOperation o
  ON o.IdempotencyKey LIKE N'LOTPLAN-'+CONVERT(nvarchar(20),p.LotPlanId)+N'-%'
WHERE p.PlanStatus IN('PLANNED','COMPLETE') AND o.OperationStatus='POSTED'
  AND EXISTS(SELECT 1 FROM MES.FVN_LotPlanScan s JOIN MES.FVN_HandlingUnitOperationLine l ON l.HandlingUnitId=s.HandlingUnitId AND l.LineRole='SOURCE'
             WHERE s.LotPlanId=p.LotPlanId AND l.OperationId=o.OperationId)
ORDER BY p.LotPlanId,o.OperationId;
/* Xử lý bản nháp ở A, từng cái một, sau khi đối chiếu tem thực tế (bỏ chú thích và điền số):
   Tem mới đã dán lên thùng : EXEC MES.usp_FVN_HandlingUnitOperation_Post @OperationId=0,@ActorCode=N'...';
   Chưa dán                 : EXEC MES.usp_FVN_HandlingUnitOperation_Cancel @OperationId=0,@ActorCode=N'...',@CancelReason=N'Chuyển tiếp N-06';
*/
