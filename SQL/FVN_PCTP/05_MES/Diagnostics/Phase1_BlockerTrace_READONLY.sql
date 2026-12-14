/*
  Phase 1 blocker trace - READ ONLY
  SQL Server 2016 compatible.
  Purpose:
    1) Identify every LEGACY_UNCLASSIFIED HU and its visible LOT/content/lifecycle/print evidence.
    2) Identify posted component receipt lines missing ReceivedHandlingUnitId.
    3) Show the linked ComponentLot QR and whether a HU with that QR currently exists.
    4) Show exact candidate HU content/lifecycle match without updating or classifying anything.

  SAFETY:
    - SELECT only. No DDL, DML, transaction, flag change, Phase1Activate, or cleanup.
    - Candidate QR/content matches are evidence for manual review, NOT automatic repair instructions.
    - Do not populate receipt mappings or change legacy lifecycle from this report alone.
*/
SET NOCOUNT ON;

IF DB_NAME() <> N'FVN_PCTP'
    THROW 60450, N'Script chỉ chạy trong FVN_PCTP.', 1;

IF OBJECT_ID(N'MES.FVN_HandlingUnit', N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitContent', N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle', N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentReceiptLine', N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentLot', N'U') IS NULL
    THROW 60451, N'Thiếu bảng nền; không thể truy nguyên an toàn.', 1;

PRINT N'1. LEGACY_UNCLASSIFIED: danh sách HU, content, lifecycle và số lịch sử in tem';

SELECT
    h.HandlingUnitId,
    h.SiteCode,
    h.ContainerCode,
    h.QrPayload,
    h.HandlingUnitType,
    h.HandlingUnitStatus,
    l.LifecycleState,
    c.HandlingUnitContentId,
    c.MaterialLotId,
    c.PartNo,
    c.InternalLotNo,
    c.ProductionLotCode,
    c.PackedQty,
    ISNULL(p.PrintCount, 0) AS LabelPrintCount
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitLifecycle l
    ON l.HandlingUnitId = h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitContent c
    ON c.HandlingUnitId = h.HandlingUnitId
OUTER APPLY
(
    SELECT COUNT_BIG(*) AS PrintCount
    FROM MES.FVN_HandlingUnitLabelPrint x
    WHERE x.LabelSubjectType = N'HU'
      AND x.LabelSubjectId = h.HandlingUnitId
) p
WHERE l.LifecycleState = 'LEGACY_UNCLASSIFIED'
ORDER BY h.SiteCode, h.HandlingUnitId, c.HandlingUnitContentId;

PRINT N'2. LEGACY_UNCLASSIFIED: tổng hợp theo Site, QR kind, physical status và số dòng content';

SELECT
    h.SiteCode,
    CASE WHEN h.QrPayload LIKE N'FVN-HU:%' THEN N'FVN-HU'
         WHEN h.QrPayload LIKE N'FVN1%' THEN N'FVN1'
         ELSE N'OTHER' END AS QrKind,
    h.HandlingUnitStatus,
    COUNT_BIG(DISTINCT h.HandlingUnitId) AS HuCount,
    COUNT_BIG(c.HandlingUnitContentId) AS ContentRowCount
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitLifecycle l
    ON l.HandlingUnitId = h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitContent c
    ON c.HandlingUnitId = h.HandlingUnitId
WHERE l.LifecycleState = 'LEGACY_UNCLASSIFIED'
GROUP BY h.SiteCode,
    CASE WHEN h.QrPayload LIKE N'FVN-HU:%' THEN N'FVN-HU'
         WHEN h.QrPayload LIKE N'FVN1%' THEN N'FVN1'
         ELSE N'OTHER' END,
    h.HandlingUnitStatus
ORDER BY h.SiteCode, QrKind, h.HandlingUnitStatus;

PRINT N'3. Receipt đã POSTED nhưng thiếu ReceivedHandlingUnitId: từng dòng và ComponentLot liên quan';

SELECT
    r.ComponentReceiptLineId,
    r.SiteCode,
    r.PartNo,
    r.MaterialLotId,
    r.ReceivedQty,
    r.InventoryTransactionId,
    r.ReceivedHandlingUnitId,
    r.ReceivedLabelPrintId,
    cl.ComponentLotId,
    cl.QrPayload AS ComponentLotQrPayload,
    cl.IssuedQty AS ComponentLotIssuedQty,
    cl.ReceivedQty AS ComponentLotReceivedQty,
    sourceHu.HandlingUnitId AS QrMatchedHandlingUnitId,
    sourceHu.HandlingUnitStatus AS QrMatchedPhysicalStatus,
    sourceLife.LifecycleState AS QrMatchedLifecycleState,
    sourceContent.PackedQty AS QrMatchedContentQty,
    CASE
      WHEN cl.ComponentLotId IS NULL THEN N'NO_COMPONENT_LOT_LINK'
      WHEN sourceHu.HandlingUnitId IS NULL THEN N'NO_HU_WITH_COMPONENT_QR'
      WHEN sourceContent.HandlingUnitId IS NULL THEN N'HU_QR_EXISTS_BUT_NO_MATCHING_PART_LOT_CONTENT'
      WHEN sourceContent.PackedQty <> r.ReceivedQty THEN N'HU_CONTENT_QTY_DIFFERS_FROM_RECEIPT_QTY'
      WHEN ISNULL(sourceLife.LifecycleState, N'') <> N'IN_STOCK' THEN N'HU_LIFECYCLE_NOT_IN_STOCK'
      ELSE N'QR_PART_LOT_QTY_LIFECYCLE_CANDIDATE_ONLY'
    END AS TraceAssessment
FROM MES.FVN_ComponentReceiptLine r
LEFT JOIN MES.FVN_ComponentLot cl
    ON cl.ComponentLotId = r.ComponentLotId
LEFT JOIN MES.FVN_HandlingUnit sourceHu
    ON sourceHu.QrPayload = cl.QrPayload
LEFT JOIN MES.FVN_HandlingUnitContent sourceContent
    ON sourceContent.HandlingUnitId = sourceHu.HandlingUnitId
   AND sourceContent.MaterialLotId = r.MaterialLotId
   AND sourceContent.PartNo = r.PartNo
LEFT JOIN MES.FVN_HandlingUnitLifecycle sourceLife
    ON sourceLife.HandlingUnitId = sourceHu.HandlingUnitId
WHERE r.InventoryTransactionId IS NOT NULL
  AND r.ReceivedHandlingUnitId IS NULL
ORDER BY r.SiteCode, r.ComponentReceiptLineId;

PRINT N'4. Receipt allocation audit: số dòng allocation, mapping và receipt posted chưa có mapping';

SELECT
    COUNT_BIG(*) AS PostedReceiptLineCount,
    SUM(CASE WHEN r.ReceivedHandlingUnitId IS NULL THEN CONVERT(bigint, 1) ELSE CONVERT(bigint, 0) END) AS MissingReceivedHuCount,
    SUM(CASE WHEN r.ReceivedHandlingUnitId IS NOT NULL THEN CONVERT(bigint, 1) ELSE CONVERT(bigint, 0) END) AS MappedReceiptCount,
    (SELECT COUNT_BIG(*) FROM MES.FVN_ComponentReceiptHandlingUnitAllocation) AS AllocationAuditCount
FROM MES.FVN_ComponentReceiptLine r
WHERE r.InventoryTransactionId IS NOT NULL;

PRINT N'5. Kiểm tra schema hiện có và migration ledger 303/310; không suy diễn migration thiếu';

SELECT
    v.MigrationVersion,
    CASE WHEN m.MigrationVersion IS NULL THEN N'MISSING' ELSE N'APPLIED' END AS LedgerStatus,
    m.MigrationName
FROM (VALUES('303'),('310')) v(MigrationVersion)
LEFT JOIN MES.FVN_SchemaMigration m
    ON m.MigrationVersion = v.MigrationVersion
ORDER BY v.MigrationVersion;

SELECT
    OBJECT_ID(N'MES.FVN_ComponentReceiptHandlingUnitAllocation', N'U') AS ReceiptAllocationTableObjectId,
    COL_LENGTH(N'MES.FVN_ComponentReceiptLine', N'ReceivedHandlingUnitId') AS ReceivedHandlingUnitIdColumnLength,
    COL_LENGTH(N'MES.FVN_ComponentReceiptLine', N'ReceivedLabelPrintId') AS ReceivedLabelPrintIdColumnLength,
    OBJECT_ID(N'MES.tr_FVN_ComponentReceiptLine_HULifecycle', N'TR') AS ReceiptLifecycleTriggerObjectId,
    OBJECT_ID(N'MES.tr_FVN_ComponentReceiptHUAllocation_AppendOnly', N'TR') AS ReceiptAllocationAppendOnlyTriggerObjectId;

PRINT N'END: read-only trace completed. No rows were changed.';
