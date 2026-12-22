/*
 Read-only verification for FVN_PCTP DB test.
 No DDL/DML, no temp tables, no calls to write procedures.
 403 intentionally does not add a schema-migration ledger row; its result is
 inferred from ProductPartSource metadata. Missing 404 is reported, not fatal.
*/
SET NOCOUNT ON;

IF DB_NAME()<>N'FVN_PCTP'
BEGIN
    SELECT DB_NAME() AS CurrentDatabase,
           N'STOP: run this read-only check in FVN_PCTP DB test.' AS CheckStatus;
    RETURN;
END;

/* A1. Ledger: 402/404 are expected; 403 is a repair script with no ledger row. */
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    SELECT N'MES.FVN_SchemaMigration' AS ObjectName,N'NOT FOUND' AS CheckStatus;
ELSE
    SELECT e.MigrationVersion,e.ExpectedLedgerStatus,
           CASE WHEN m.MigrationVersion IS NOT NULL THEN N'PRESENT'
                WHEN e.MigrationVersion='403' THEN N'NO ROW EXPECTED (repair script; verify metadata below)'
                ELSE N'MISSING' END AS ActualStatus,
           m.MigrationName
    FROM (VALUES('402',N'ledger row expected'),('403',N'no ledger row by design'),('404',N'ledger row expected'))
         e(MigrationVersion,ExpectedLedgerStatus)
    LEFT JOIN MES.FVN_SchemaMigration m ON m.MigrationVersion=e.MigrationVersion
    ORDER BY e.MigrationVersion;

/* A2. ProductPartSource definition. Check definition is evaluated after removing
      whitespace, brackets, quotes and parentheses to tolerate SQL formatting. */
IF OBJECT_ID(N'MES.FVN_ProductionPlanLine',N'U') IS NULL
    SELECT N'MES.FVN_ProductionPlanLine' AS ObjectName,N'NOT FOUND' AS CheckStatus;
ELSE
BEGIN
    SELECT c.name AS ColumnName,t.name AS SqlType,c.max_length AS MaxLengthBytes,
           c.is_nullable,
           dc.name AS DefaultConstraintName,dc.definition AS DefaultDefinition,
           CASE WHEN c.name IS NULL THEN N'MISSING'
                WHEN t.name='varchar' AND c.max_length=8 AND c.is_nullable=0 THEN N'PASS'
                ELSE N'CHECK TYPE/LENGTH/NULLABILITY' END AS ColumnStatus,
           cc.name AS CheckConstraintName,cc.definition AS CheckDefinition,
           cc.is_disabled AS CheckIsDisabled,cc.is_not_trusted AS CheckIsNotTrusted,
           CASE WHEN cc.name IS NULL THEN N'MISSING'
                WHEN cc.is_disabled=1 OR cc.is_not_trusted=1 THEN N'DISABLED OR NOT TRUSTED'
                WHEN REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(LOWER(cc.definition),N' ',N''),N'(',N''),N')',N''),N'''',N''),N'[',N''),N']',N'')
                     IN (N'productpartsourceinifs,manual',N'productpartsourceinmanual,ifs') THEN N'PASS'
                ELSE N'CHECK DEFINITION' END AS CheckStatus,
           CASE WHEN dc.name IS NULL THEN N'MISSING'
                WHEN REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(LOWER(dc.definition),N' ',N''),N'(',N''),N')',N''),N'''',N''),N'[',N''),N']',N'')=N'ifs' THEN N'PASS'
                ELSE N'CHECK DEFAULT' END AS DefaultStatus
    FROM (SELECT OBJECT_ID(N'MES.FVN_ProductionPlanLine') AS object_id) o
    LEFT JOIN sys.columns c ON c.object_id=o.object_id AND c.name=N'ProductPartSource'
    LEFT JOIN sys.types t ON t.user_type_id=c.user_type_id
    LEFT JOIN sys.default_constraints dc ON dc.parent_object_id=c.object_id AND dc.parent_column_id=c.column_id
    LEFT JOIN sys.check_constraints cc ON cc.parent_object_id=o.object_id
        AND cc.name=N'CK_FVN_ProductionPlanLine_ProductPartSource';
END;

/* A3. Guard presence and disabled state. */
SELECT expected.TriggerName,
       CASE WHEN tr.object_id IS NULL THEN N'NOT FOUND'
            WHEN tr.is_disabled=1 THEN N'FOUND / DISABLED'
            ELSE N'FOUND / ENABLED' END AS TriggerStatus,
       tr.is_disabled,tr.is_instead_of_trigger
FROM (VALUES
    (N'MES.tr_FVN_ComponentRequest_BlockManualPlan'),
    (N'MES.tr_FVN_ComponentDemandReview_BlockManualPlan'),
    (N'MES.tr_FVN_ProductionPlanLine_BlockManualWithCommonDemand')
) expected(TriggerName)
LEFT JOIN sys.triggers tr ON tr.object_id=OBJECT_ID(expected.TriggerName,N'TR')
ORDER BY expected.TriggerName;

/* A4. Existing common request/review rows attached to MANUAL plans. */
IF OBJECT_ID(N'MES.FVN_ComponentRequest',N'U') IS NOT NULL
   AND COL_LENGTH(N'MES.FVN_ComponentRequest',N'ProductionPlanLineId') IS NOT NULL
   AND COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NOT NULL
    EXEC sys.sp_executesql N'
        SELECT TOP (100) N''REQUEST'' AS CommonRowType,
               p.SiteCode,p.ProductionPlanLineId,p.ProductPartNo,p.ProductPartSource,
               r.ProductionPlanLineId AS LinkedPlanLineId
        FROM MES.FVN_ComponentRequest r
        JOIN MES.FVN_ProductionPlanLine p ON p.ProductionPlanLineId=r.ProductionPlanLineId
        WHERE p.ProductPartSource=N''MANUAL''
        ORDER BY p.SiteCode,p.ProductionPlanLineId;';
ELSE
    SELECT N'REQUEST' AS CommonRowType,N'OBJECT/COLUMN UNAVAILABLE; not evaluated' AS CheckStatus;

IF OBJECT_ID(N'MES.FVN_ComponentDemandReview',N'U') IS NOT NULL
   AND COL_LENGTH(N'MES.FVN_ComponentDemandReview',N'ProductionPlanLineId') IS NOT NULL
   AND COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NOT NULL
    EXEC sys.sp_executesql N'
        SELECT TOP (100) N''REVIEW'' AS CommonRowType,
               p.SiteCode,p.ProductionPlanLineId,p.ProductPartNo,p.ProductPartSource,
               r.ProductionPlanLineId AS LinkedPlanLineId
        FROM MES.FVN_ComponentDemandReview r
        JOIN MES.FVN_ProductionPlanLine p ON p.ProductionPlanLineId=r.ProductionPlanLineId
        WHERE p.ProductPartSource=N''MANUAL''
        ORDER BY p.SiteCode,p.ProductionPlanLineId;';
ELSE
    SELECT N'REVIEW' AS CommonRowType,N'OBJECT/COLUMN UNAVAILABLE; not evaluated' AS CheckStatus;

/* B1. Site + Part + canonical MaterialLotId reconciliation. Receipt and
      delivery are event totals; WIP/FG are current balances. Do not add these
      four columns as if they were four independent stocks. A mismatch is an
      investigation signal because FG can have non-production receipt sources. */
IF OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NOT NULL
   AND OBJECT_ID(N'MES.vw_FVN_LocationArea',N'V') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_ProductionOutputDistribution',N'U') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_CustomerOrderPartRequestIssueLine',N'U') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_DeliveryAllocation',N'U') IS NOT NULL
   AND OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NOT NULL
BEGIN
    EXEC sys.sp_executesql N'
    WITH BalanceByLot AS
    (
        SELECT b.SiteCode,b.PartNo,b.MaterialLotId,
               SUM(CASE WHEN b.StockState=N''WIP'' AND a.AreaCount=1 AND a.AreaCode=N''WIP''
                        THEN b.OnHandQty-b.ReservedQty ELSE 0 END) AS WipAvailableQty,
               SUM(CASE WHEN b.StockState=N''AVAILABLE'' AND a.AreaCount=1 AND a.AreaCode=N''FG''
                        THEN b.OnHandQty-b.ReservedQty ELSE 0 END) AS FgOnHandQty
        FROM MES.FVN_InventoryBalance b
        JOIN MES.vw_FVN_LocationArea a ON a.SiteCode=b.SiteCode AND a.LocationNo=b.LocationNo
        GROUP BY b.SiteCode,b.PartNo,b.MaterialLotId
    ), OutputByLot AS
    (
        SELECT d.SiteCode,d.PartNo,d.MaterialLotId,
               SUM(d.GoodQty) AS RecordedGoodQty,
               SUM(d.AllocatedQty) AS AllocatedOkQty,
               SUM(d.WipRemainderQty) AS WipRemainderSnapshotQty
        FROM MES.FVN_ProductionOutputDistribution d
        WHERE d.Status=N''RECORDED''
        GROUP BY d.SiteCode,d.PartNo,d.MaterialLotId
    ), ReceiptByLot AS
    (
        SELECT d.SiteCode,d.PartNo,d.MaterialLotId,SUM(r.Qty) AS PostedFgReceiptQty
        FROM MES.FVN_ProductionOutputReceipt r
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=r.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
        WHERE r.ReceiptStatus=N''POSTED''
        GROUP BY d.SiteCode,d.PartNo,d.MaterialLotId
    ), CorqIssueByLot AS
    (
        SELECT i.SiteCode,i.PartNo,i.MaterialLotId,SUM(i.Quantity) AS CorqIssuedQty
        FROM MES.FVN_CustomerOrderPartRequestIssueLine i
        GROUP BY i.SiteCode,i.PartNo,i.MaterialLotId
    ), DeliveryByLot AS
    (
        SELECT a.SiteCode,a.PartNo,a.MaterialLotId,SUM(a.AllocatedQty) AS PostedDeliveredQty
        FROM MES.FVN_DeliveryAllocation a
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=a.SiteCode AND la.LocationNo=a.LocationNo
            AND la.AreaCount=1 AND la.AreaCode=N''FG''
        WHERE a.AllocationStatus=N''POSTED''
        GROUP BY a.SiteCode,a.PartNo,a.MaterialLotId
    ), LotKeys AS
    (
        SELECT SiteCode,PartNo,MaterialLotId FROM BalanceByLot
        UNION SELECT SiteCode,PartNo,MaterialLotId FROM OutputByLot
        UNION SELECT SiteCode,PartNo,MaterialLotId FROM ReceiptByLot
        UNION SELECT SiteCode,PartNo,MaterialLotId FROM CorqIssueByLot
        UNION SELECT SiteCode,PartNo,MaterialLotId FROM DeliveryByLot
    )
    SELECT k.SiteCode,k.PartNo,ml.LotNo,k.MaterialLotId,
           ISNULL(b.WipAvailableQty,0) AS WipAvailableQty,
           ISNULL(o.RecordedGoodQty,0) AS RecordedGoodQty,
           ISNULL(o.AllocatedOkQty,0) AS AllocatedOkQty,
           ISNULL(o.WipRemainderSnapshotQty,0) AS WipRemainderSnapshotQty,
           ISNULL(r.PostedFgReceiptQty,0) AS PostedFgReceiptQty,
           ISNULL(b.FgOnHandQty,0) AS CurrentFgOnHandQty,
           ISNULL(c.CorqIssuedQty,0) AS CorqIssuedQty,
           ISNULL(d.PostedDeliveredQty,0) AS PostedDeliveredQty,
           ISNULL(d.PostedDeliveredQty,0)-ISNULL(r.PostedFgReceiptQty,0) AS DeliveredMinusProductionReceiptQty,
           ISNULL(b.FgOnHandQty,0)-(ISNULL(r.PostedFgReceiptQty,0)-ISNULL(d.PostedDeliveredQty,0)) AS FgBalanceDeltaVsProductionOnly,
           CASE WHEN ISNULL(d.PostedDeliveredQty,0)>ISNULL(r.PostedFgReceiptQty,0)
                THEN N''INVESTIGATE: delivered exceeds production receipts (other FG sources may exist)''
                ELSE N''REVIEW WITH FULL FG LEDGER; values are not additive stock buckets'' END AS ReconciliationHint
    FROM LotKeys k
    LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=k.MaterialLotId
    LEFT JOIN BalanceByLot b ON b.SiteCode=k.SiteCode AND b.PartNo=k.PartNo AND b.MaterialLotId=k.MaterialLotId
    LEFT JOIN OutputByLot o ON o.SiteCode=k.SiteCode AND o.PartNo=k.PartNo AND o.MaterialLotId=k.MaterialLotId
    LEFT JOIN ReceiptByLot r ON r.SiteCode=k.SiteCode AND r.PartNo=k.PartNo AND r.MaterialLotId=k.MaterialLotId
    LEFT JOIN CorqIssueByLot c ON c.SiteCode=k.SiteCode AND c.PartNo=k.PartNo AND c.MaterialLotId=k.MaterialLotId
    LEFT JOIN DeliveryByLot d ON d.SiteCode=k.SiteCode AND d.PartNo=k.PartNo AND d.MaterialLotId=k.MaterialLotId
    ORDER BY k.SiteCode,k.PartNo,ml.LotNo,k.MaterialLotId;';
END
ELSE
    SELECT N'B1' AS CheckName,N'REQUIRED OBJECT MISSING; reconciliation not evaluated' AS CheckStatus;

/* B2. Delivery/CORQ link evidence by channel. ID columns are direct-link
      evidence; LotNo/MaterialLotId/LocationNo attribution is not an HU FK. */
SELECT ch.ChannelName,ch.ObjectName,
       CASE WHEN OBJECT_ID(ch.ObjectName) IS NULL THEN N'OBJECT NOT FOUND'
            ELSE N'OBJECT FOUND' END AS ObjectStatus,
       STUFF((SELECT N', '+c.name
              FROM sys.columns c
              WHERE c.object_id=OBJECT_ID(ch.ObjectName)
                AND c.name IN(N'HandlingUnitId',N'CartonId',N'PalletId',N'DeliveryRowId',N'IssueLineId',N'MaterialLotId',N'LotNo',N'QrPayload',N'QrKey')
              ORDER BY c.column_id
              FOR XML PATH(N''),TYPE).value(N'.',N'nvarchar(max)'),1,2,N'') AS RelevantColumns,
       CASE WHEN EXISTS(SELECT 1 FROM sys.columns c WHERE c.object_id=OBJECT_ID(ch.ObjectName)
                        AND c.name IN(N'HandlingUnitId',N'CartonId',N'PalletId'))
            THEN N'DIRECT HU/CARTON/PALLET ID COLUMN PRESENT; verify row coverage/FK'
            ELSE N'NO DIRECT HU/CARTON/PALLET ID COLUMN FOUND' END AS HuPalletLinkStatus,
       CASE WHEN EXISTS(SELECT 1 FROM sys.columns c WHERE c.object_id=OBJECT_ID(ch.ObjectName)
                        AND c.name IN(N'DeliveryRowId',N'DeliverySessionId',N'RequestId',N'IssueLineId'))
            THEN N'DOCUMENT/REQUEST KEY COLUMN PRESENT; see RelevantColumns'
            ELSE N'NO RECOGNIZED DOCUMENT KEY COLUMN FOUND' END AS DocumentLinkStatus,
       ch.Readme
FROM (VALUES
    (N'Production FG receipt',N'MES.FVN_ProductionOutputReceipt',N'Receipt links to carton/line; carton links to HU and pallet. Not a customer dispatch document.'),
    (N'CORQ request issue',N'MES.FVN_CustomerOrderPartRequestIssueLine',N'IssueLine links to Request and InventoryTransaction; Site/Part/MaterialLot/LOT. Check for direct HU/Pallet/DeliveryRow columns above.'),
    (N'Posted customer delivery allocation',N'MES.FVN_DeliveryAllocation',N'Delivery allocation is posted by Site/Part/MaterialLot/FG Location. This is LOT/location attribution unless direct ID columns are present.'),
    (N'Customer delivery command ledger',N'dbo.FVN_DeliveryCommandLedger',N'Command ledger identifies business command/transaction; inspect its columns for delivery and HU linkage.'),
    (N'Customer delivery command QR',N'dbo.FVN_DeliveryCommandQr',N'QR row may represent customer QR; QR presence alone does not prove pallet/HU identity.')
) ch(ChannelName,ObjectName,Readme)
ORDER BY ch.ChannelName;

/* B3. Existing CORQ reconciliation view documents the actual legacy rule:
      delivered quantity is FIFO-attributed by LOT + FG location, not FK. */
IF OBJECT_ID(N'MES.vw_FVN_CustomerOrderPartIssueDelivery',N'V') IS NOT NULL
    EXEC sys.sp_executesql N'
        SELECT TOP (200) IssueLineId,RequestId,SiteCode,PartNo,MaterialLotId,LotNo,FgLocationNo,
               IssuedQty,LotLocationDeliveredQty,DeliveredQty,
               N''LOT + FG location attribution; no direct request-delivery FK'' AS LinkNature
        FROM MES.vw_FVN_CustomerOrderPartIssueDelivery
        ORDER BY SiteCode,PartNo,LotNo,IssuedAtUtc,IssueLineId;';
ELSE
    SELECT N'MES.vw_FVN_CustomerOrderPartIssueDelivery' AS ObjectName,
           N'NOT FOUND; use B2 channel metadata and manual UAT' AS CheckStatus;
