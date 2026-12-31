/* CHỈ ĐỌC. Dán nguyên chuỗi QR của thùng đang test. */
DECLARE @Qr nvarchar(850)=N'FVN3C|...';
SELECT h.HandlingUnitId,h.SiteCode,h.HandlingUnitStatus,lc.LifecycleState,b.PartNo,b.LotNo,b.PackedQty,
       b.ConsumedQty,b.WipRemainingQty,b.PartNotIssuedQty
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId
WHERE h.QrPayload=@Qr;

SELECT e.HandlingUnitMaterialEventId,e.EventType,e.Quantity,e.ToSlotId,e.EventAtUtc,e.ActorCode,
       r.ComponentRequestId,r.ProductionPlanLineId AS IssuePlanLine,
       e.ProductionLotId,o.ProductionOrderId,o.ProductionPlanLineId AS ConsumePlanLine
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitMaterialEvent e ON e.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_ComponentRequestLine rl ON rl.ComponentRequestLineId=e.ComponentRequestLineId
LEFT JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId=rl.ComponentRequestId
LEFT JOIN MES.FVN_ProductionLot l ON l.ProductionLotId=e.ProductionLotId
LEFT JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
WHERE h.QrPayload=@Qr
ORDER BY e.HandlingUnitMaterialEventId;

/* Đối tượng nào đang phát ra thông báo chặn, và toàn văn của nó. */
SELECT OBJECT_SCHEMA_NAME(object_id) AS SchemaName,OBJECT_NAME(object_id) AS ObjectName,definition
FROM sys.sql_modules WHERE definition LIKE N'%không thể tiêu hao ở lệnh này%';
