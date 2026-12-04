/*
 Diagnostic: compare canonical WIP quantity with HandlingUnit carton attribution.
 Run after migration 186. This does not change inventory.
 Any UnattributedWipQty > 0 means the warehouse must reconcile existing cartons
 with MES.usp_FVN_HandlingUnit_WipOpeningBalance before production consumes them by HU QR.
 Any OverAttributedQty > 0 is a blocking data inconsistency.
 One-time warehouse cutover example (use the real QR, WIP SlotId and counted remaining qty):
 EXEC MES.usp_FVN_HandlingUnit_WipOpeningBalance
   @SiteCode=N'SWARM', @HandlingUnitQrPayload=N'FVN-HU:<real-uid>',
   @WipSlotId=123, @Quantity=100, @ConfirmedBy=N'<warehouse-supervisor>',
   @IdempotencyKey=N'<new-guid-without-dashes>';
 This is warehouse opening attribution only; it does not receive goods or post stock.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58690,N'Diagnostic must run in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NULL
    THROW 58691,N'Run migration 186 before this diagnostic.',1;

;WITH Canonical AS
(
    SELECT b.SiteCode,b.PartNo,b.MaterialLotId,sm.SlotId,b.LocationNo,
           SUM(b.OnHandQty-b.ReservedQty) AS CanonicalWipQty
    FROM MES.FVN_InventoryBalance b
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=b.SiteCode AND sm.LocationNo=b.LocationNo
      AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=sm.SiteCode AND ar.SlotId=sm.SlotId
      AND ar.AreaCode='WIP' AND ar.IsActive=1
    WHERE b.StockState='WIP' AND b.OnHandQty>b.ReservedQty
    GROUP BY b.SiteCode,b.PartNo,b.MaterialLotId,sm.SlotId,b.LocationNo
),
Attributed AS
(
    SELECT e.SiteCode,e.PartNo,e.MaterialLotId,
           CASE WHEN e.EventType IN('OPENING_WIP','ISSUE_TO_WIP') THEN e.ToSlotId ELSE e.FromSlotId END AS SlotId,
           SUM(CASE WHEN e.EventType IN('OPENING_WIP','ISSUE_TO_WIP') THEN e.Quantity ELSE -e.Quantity END) AS AttributedWipQty
    FROM MES.FVN_HandlingUnitMaterialEvent e
    WHERE e.EventType IN('OPENING_WIP','ISSUE_TO_WIP','CONSUME_FROM_WIP')
    GROUP BY e.SiteCode,e.PartNo,e.MaterialLotId,
             CASE WHEN e.EventType IN('OPENING_WIP','ISSUE_TO_WIP') THEN e.ToSlotId ELSE e.FromSlotId END
),
Combined AS
(
    SELECT c.SiteCode,c.PartNo,c.MaterialLotId,c.SlotId,c.LocationNo,c.CanonicalWipQty,
           ISNULL(a.AttributedWipQty,0) AS AttributedWipQty
    FROM Canonical c
    LEFT JOIN Attributed a ON a.SiteCode=c.SiteCode AND a.PartNo=c.PartNo
      AND a.MaterialLotId=c.MaterialLotId AND a.SlotId=c.SlotId
)
SELECT c.SiteCode,c.PartNo,l.LotNo,c.MaterialLotId,c.SlotId,c.LocationNo,
       c.CanonicalWipQty,c.AttributedWipQty,
       CASE WHEN c.CanonicalWipQty>c.AttributedWipQty
            THEN c.CanonicalWipQty-c.AttributedWipQty ELSE 0 END AS UnattributedWipQty,
       CASE WHEN c.AttributedWipQty>c.CanonicalWipQty
            THEN c.AttributedWipQty-c.CanonicalWipQty ELSE 0 END AS OverAttributedQty,
       CASE WHEN c.CanonicalWipQty<c.AttributedWipQty THEN 'BLOCK'
            WHEN c.CanonicalWipQty>c.AttributedWipQty THEN 'NEEDS_CARTON_OPENING'
            ELSE 'MATCHED' END AS ReconciliationStatus
FROM Combined c
JOIN MES.FVN_MaterialLot l ON l.MaterialLotId=c.MaterialLotId
ORDER BY c.SiteCode,c.PartNo,l.LotNo,c.SlotId;
GO

/* Current carton-level view, including opening balance, issue-to-WIP and actual consumption. */
SELECT SiteCode,PartNo,LotNo,ContainerCode,QrPayload,PackedQty,
       OpeningWipQty,IssuedToWipQty,ConsumedQty,WipRemainingQty,PartNotIssuedQty,CartonMaterialState,HandlingUnitStatus
FROM MES.vw_FVN_HandlingUnitWipBalance
ORDER BY SiteCode,PartNo,LotNo,ContainerCode;
GO
