/*
  FG receipt and delivery E2E deployed-contract verifier.
  READ ONLY: reads catalog metadata only; does not execute business procedures,
  create objects, or read/write business rows. Run on the isolated UAT database.
*/
SET NOCOUNT ON;

WITH ExpectedObjects AS
(
    SELECT * FROM (VALUES
      (N'MES',N'FVN_ProductionOutput',N'TABLE'),
      (N'MES',N'FVN_FgLot',N'TABLE'),
      (N'MES',N'FVN_HandlingUnit',N'TABLE'),
      (N'MES',N'FVN_InventoryBalance',N'TABLE'),
      (N'MES',N'FVN_InventoryTransaction',N'TABLE'),
      (N'MES',N'FVN_Slot',N'TABLE'),
      (N'MES',N'FVN_DeliverySession',N'TABLE'),
      (N'MES',N'FVN_DeliverySessionLine',N'TABLE'),
      (N'MES',N'FVN_DeliveryScan',N'TABLE'),
      (N'MES',N'FVN_DeliveryAllocation',N'TABLE'),
      (N'MES',N'usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'PROCEDURE'),
      (N'MES',N'usp_FVN_ProductionOutput_ReceivingSlots',N'PROCEDURE'),
      (N'MES',N'usp_FVN_ProductionOutput_ReceiptClaim',N'PROCEDURE'),
      (N'MES',N'usp_FVN_ProductionOutput_ReceiptClaimCartonOnly',N'PROCEDURE'),
      (N'MES',N'usp_FVN_ProductionOutput_ReceiptComplete',N'PROCEDURE'),
      (N'MES',N'usp_FVN_DeliverySession_Create',N'PROCEDURE'),
      (N'MES',N'usp_FVN_DeliverySession_ReplaceLines',N'PROCEDURE'),
      (N'MES',N'usp_FVN_Delivery_ScanAndAllocate',N'PROCEDURE'),
      (N'MES',N'usp_FVN_Delivery_Preflight',N'PROCEDURE'),
      (N'MES',N'usp_FVN_Delivery_Confirm',N'PROCEDURE'),
      (N'MES',N'usp_FVN_Delivery_CancelSession',N'PROCEDURE'),
      (N'MES',N'usp_FVN_DeliverySession_Timeline',N'PROCEDURE')
    ) v(SchemaName,ObjectName,ObjectType)
), Resolved AS
(
    SELECT e.*,
           o.object_id,
           o.type_desc,
           m.definition
    FROM ExpectedObjects e
    LEFT JOIN sys.schemas s ON s.name=e.SchemaName
    LEFT JOIN sys.objects o ON o.schema_id=s.schema_id AND o.name=e.ObjectName
    LEFT JOIN sys.sql_modules m ON m.object_id=o.object_id
)
SELECT CASE WHEN object_id IS NULL THEN N'FAIL' ELSE N'PASS' END AS Result,
       SchemaName,ObjectName,ObjectType,type_desc AS DeployedType,
       CASE WHEN object_id IS NULL THEN N'Not found' ELSE N'Present' END AS Detail
FROM Resolved
ORDER BY SchemaName,ObjectType,ObjectName;

/* Caller-facing SQL parameter compatibility; absence is a review failure. */
WITH ExpectedParameters AS
(
    SELECT * FROM (VALUES
      (N'usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'@SiteCode'),
      (N'usp_FVN_ProductionOutput_PalletCartonsForReceipt',N'@PalletQr'),
      (N'usp_FVN_ProductionOutput_ReceivingSlots',N'@SiteCode'),
      (N'usp_FVN_ProductionOutput_ReceivingSlots',N'@PalletQr'),
      (N'usp_FVN_ProductionOutput_ReceiptClaim',N'@SiteCode'),
      (N'usp_FVN_ProductionOutput_ReceiptClaim',N'@VoucherOrPalletQr'),
      (N'usp_FVN_ProductionOutput_ReceiptClaim',N'@CartonQr'),
      (N'usp_FVN_ProductionOutput_ReceiptClaim',N'@TargetSlotId'),
      (N'usp_FVN_ProductionOutput_ReceiptClaimCartonOnly',N'@SiteCode'),
      (N'usp_FVN_ProductionOutput_ReceiptClaimCartonOnly',N'@CartonQr'),
      (N'usp_FVN_ProductionOutput_ReceiptClaimCartonOnly',N'@TargetSlotId'),
      (N'usp_FVN_ProductionOutput_ReceiptComplete',N'@ReceiptId'),
      (N'usp_FVN_ProductionOutput_ReceiptComplete',N'@InventoryTransactionId'),
      (N'usp_FVN_ProductionOutput_ReceiptComplete',N'@ActorCode'),
      (N'usp_FVN_Delivery_ScanAndAllocate',N'@DeliverySessionId'),
      (N'usp_FVN_Delivery_ScanAndAllocate',N'@DeliverySessionLineId'),
      (N'usp_FVN_Delivery_ScanAndAllocate',N'@QrPayload'),
      (N'usp_FVN_Delivery_Preflight',N'@DeliverySessionId'),
      (N'usp_FVN_Delivery_Confirm',N'@DeliverySessionId'),
      (N'usp_FVN_Delivery_CancelSession',N'@DeliverySessionId'),
      (N'usp_FVN_Delivery_CancelSession',N'@CancelledBy'),
      (N'usp_FVN_DeliverySession_Timeline',N'@DeliverySessionId')
    ) v(ProcedureName,ParameterName)
)
SELECT CASE WHEN o.object_id IS NOT NULL AND p.parameter_id IS NOT NULL THEN N'PASS' ELSE N'FAIL' END AS Result,
       N'MES' AS SchemaName,e.ProcedureName,e.ParameterName,
       TYPE_NAME(p.user_type_id) AS SqlType,p.max_length,p.is_output,
       CASE WHEN o.object_id IS NULL THEN N'Procedure missing'
            WHEN p.parameter_id IS NULL THEN N'Parameter missing'
            ELSE N'Present' END AS Detail
FROM ExpectedParameters e
LEFT JOIN sys.schemas s ON s.name=N'MES'
LEFT JOIN sys.objects o ON o.schema_id=s.schema_id AND o.name=e.ProcedureName AND o.type='P'
LEFT JOIN sys.parameters p ON p.object_id=o.object_id AND p.name=e.ParameterName
ORDER BY e.ProcedureName,e.ParameterName;

/* Relevant deployed module definitions for DBA inspection (no execution). */
SELECT s.name AS SchemaName,o.name AS ObjectName,o.type_desc,
       OBJECT_DEFINITION(o.object_id) AS SqlDefinition
FROM sys.objects o
JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE s.name=N'MES'
  AND o.name IN
  (
    N'usp_FVN_ProductionOutput_PalletCartonsForReceipt',
    N'usp_FVN_ProductionOutput_ReceivingSlots',
    N'usp_FVN_ProductionOutput_ReceiptClaim',
    N'usp_FVN_ProductionOutput_ReceiptClaimCartonOnly',
    N'usp_FVN_ProductionOutput_ReceiptComplete',
    N'usp_FVN_Delivery_ScanAndAllocate',
    N'usp_FVN_Delivery_Preflight',
    N'usp_FVN_Delivery_Confirm',
    N'usp_FVN_Delivery_CancelSession',
    N'usp_FVN_DeliverySession_Timeline'
  )
ORDER BY o.name;
