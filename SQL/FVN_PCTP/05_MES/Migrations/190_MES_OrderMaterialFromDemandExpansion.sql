/*
 Migration 190: production-order materials follow the recursive BOM demand (189); MAKE criterion made explicit; generator hardening.

 Fixes found in the review of 183-189:
   P0  usp_FVN_ProductionOrder_CreateFromPlan (034) built FVN_ProductionOrderMaterial from the single-level IFS BOM, so an A -> B(VIRTUAL) order
       carried a row for B and none for LK1. Now the rows come from MES.FVN_ComponentDemandExpansion (BUY_LEAF / MAKE_TRACKED / NO_TRACK_LEAF), grouped by
       part x virtual parent x BOM operation. New columns record ComponentDemandLineId, VirtualParentPartNo and VirtualOperationNo (the operation of the
       virtual parent inside its own parent BOM), so consumption of LK1 can be attributed to the virtual operation of B. LK1 still goes PART -> WIP ->
       CONSUME_FROM_WIP through the existing 186 path; no new event type and no WIP stock for B.
       Demand generated before 189 has no expansion rows; it falls back to one material row per demand line. A plan line without any demand is refused (58941).
   P0  "has an effective BOM => MAKE" (189) turned purchased parts that also carry an IFS BOM into MAKE. A part is MAKE_TRACKED only when
         (a) it has an active legacy MES.FVN_ProductionPartPolicy row (OutputLotType), or
         (b) it has an effective BOM AND (its BomTypeDb is flagged IsMakeBom in the new MES.FVN_ProductionBomTypeConfig OR an explicit TRACKED
             tracking policy exists for it).
       MES.FVN_ProductionBomTypeConfig ships EMPTY on purpose (the BomTypeDb values are not in this repo). Until the operations team fills it, a part
       with only a BOM and no policy is BUY (the pre-189 behaviour). Run Diagnostics/ComponentDemandMakeClassification.sql on real data first.
   P2  Same part MAKE in one branch and BUY/NO_TRACK in another used to be merged with MAKE winning: now refused (58937).
   P2  Leaf (BUY / NO_TRACK) without an IFS inventory part row used to be dropped silently: now refused (58936), consistent with 58933 for MAKE.
   P1  MES.fn_FVN_ComponentDemandLineShortage is the single definition of Outstanding / Open / Short quantity (use it in new code).
   P2  Demand already generated is NOT recomputed when a policy changes (no retroactive change, as required for NO_TRACK removal). Instead
       MES.vw_FVN_ComponentDemandPolicyDrift lists open demand whose stored tracking mode differs from today's effective policy, for the controller.

 Not changed: 183 / 184 / 187 request, net and review procedures. They still carry their own copy of the shortage formula; moving them onto the
 new function is a separate, tested change (they were not re-deployed here).
 SQL Server 2016 compatible; no CREATE OR ALTER. Apply after 189 in FVN_PCTP. Rollback: Rollback/190_ROLLBACK.sql.
 NOT EXECUTED: written from reading the code; no SQL Server was available. Test on a disposable copy first.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 58950, 'Migration 190 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58951, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '189')
    THROW 58952, 'Migration 189 is required.', 1;
IF OBJECT_ID(N'MES.FVN_ComponentDemandExpansion', N'U') IS NULL
   OR OBJECT_ID(N'MES.fn_FVN_EffectiveBomAlternatives', N'IF') IS NULL
    THROW 58953, 'Migration 189 objects are missing.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionOrderMaterial', N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionOrder_CreateFromPlan', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionOrder_MaterialList', N'P') IS NULL
    THROW 58954, 'Migration 034 production order objects are missing.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionPartTrackingPolicy', N'U') IS NULL
    THROW 58955, 'Migration 187/188 tracking policy is missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '190')
    RETURN;   /* same batch as the work below: RETURN must skip it */

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Sql nvarchar(max);

    /* ---- 1. BOM types that mean "manufactured" (empty until configured) ---- */
    IF OBJECT_ID(N'MES.FVN_ProductionBomTypeConfig', N'U') IS NULL
        CREATE TABLE MES.FVN_ProductionBomTypeConfig
        (
            BomTypeDb    nvarchar(80)  NOT NULL CONSTRAINT PK_FVN_ProductionBomTypeConfig PRIMARY KEY,
            IsMakeBom    bit           NOT NULL CONSTRAINT DF_FVN_ProductionBomTypeConfig_Make DEFAULT(1),
            Note         nvarchar(200) NULL,
            UpdatedAtUtc datetime2(3)  NOT NULL CONSTRAINT DF_FVN_ProductionBomTypeConfig_Upd DEFAULT(SYSUTCDATETIME()),
            UpdatedBy    nvarchar(100) NULL
        );

    /* ---- 2. order material attribution columns ---- */
    IF COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'ComponentDemandLineId') IS NULL
        ALTER TABLE MES.FVN_ProductionOrderMaterial ADD ComponentDemandLineId bigint NULL;
    IF COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'VirtualParentPartNo') IS NULL
        ALTER TABLE MES.FVN_ProductionOrderMaterial ADD VirtualParentPartNo nvarchar(100) NULL;
    IF COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'VirtualOperationNo') IS NULL
        ALTER TABLE MES.FVN_ProductionOrderMaterial ADD VirtualOperationNo nvarchar(40) NULL;
    IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_ProductionOrderMaterial_DemandLine')
        EXEC (N'ALTER TABLE MES.FVN_ProductionOrderMaterial ADD CONSTRAINT FK_FVN_ProductionOrderMaterial_DemandLine
                FOREIGN KEY (ComponentDemandLineId) REFERENCES MES.FVN_ComponentDemandLine (ComponentDemandLineId)');

    /* ---- 3. single definition of the shortage formula ---- */
    IF OBJECT_ID(N'MES.fn_FVN_ComponentDemandLineShortage', N'IF') IS NOT NULL
        DROP FUNCTION MES.fn_FVN_ComponentDemandLineShortage;
    EXEC (N'
    CREATE FUNCTION MES.fn_FVN_ComponentDemandLineShortage (@ComponentDemandId bigint)
    RETURNS TABLE
    AS
    RETURN
    (
        SELECT l.ComponentDemandLineId, l.ComponentPartNo, l.SupplyMode, l.NetRequiredQty, l.IssuedQty,
               CASE WHEN l.NetRequiredQty - l.IssuedQty > 0 THEN l.NetRequiredQty - l.IssuedQty ELSE 0 END AS OutstandingQty,
               ISNULL(rq.OpenQty, 0) AS OpenRequestQty,
               CASE WHEN l.NetRequiredQty - l.IssuedQty - ISNULL(rq.OpenQty, 0) > 0
                    THEN l.NetRequiredQty - l.IssuedQty - ISNULL(rq.OpenQty, 0) ELSE 0 END AS ShortQty
        FROM MES.FVN_ComponentDemandLine l
        OUTER APPLY (SELECT SUM(rl.RequestedQty - rl.IssuedQty) AS OpenQty
                     FROM MES.FVN_ComponentRequestLine rl
                     JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId AND r.Status IN (''REQUESTED'', ''PARTIAL'')
                     WHERE rl.ComponentDemandLineId = l.ComponentDemandLineId) rq
        WHERE l.ComponentDemandId = @ComponentDemandId
    )');

    /* ---- 4. drift report: open demand vs today''s effective policy (read-only) ---- */
    IF OBJECT_ID(N'MES.vw_FVN_ComponentDemandPolicyDrift', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ComponentDemandPolicyDrift;
    EXEC (N'
    CREATE VIEW MES.vw_FVN_ComponentDemandPolicyDrift
    AS
    SELECT h.ComponentDemandId, h.ProductionPlanLineId, h.SiteCode, x.ComponentPartNo, x.OperationNo,
           x.TrackingMode AS StoredTrackingMode, t.TrackingMode AS CurrentTrackingMode
    FROM MES.FVN_ComponentDemandHeader h
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId = h.ProductionPlanLineId
    JOIN MES.FVN_ComponentDemandExpansion x ON x.ComponentDemandId = h.ComponentDemandId
    CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(h.SiteCode, l.ProductionLineCode, x.OperationNo, x.ComponentPartNo,
                                                       CONVERT(date, SYSUTCDATETIME())) t
    WHERE h.Status NOT IN (''FULFILLED'', ''CANCELLED'')
      AND t.TrackingMode <> x.TrackingMode');

    /* ---- 5. generator (replaces 189 body) ---- */
    SET @Sql = REPLACE(N'ALTER PROCEDURE MES.usp_FVN_GenerateComponentDemand
 @ProductionPlanLineId bigint, @CreatedBy nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @SiteCode nvarchar(30), @ProductPartNo nvarchar(100), @PlanQty decimal(19,6), @PlanDate date, @LineCode nvarchar(30);
 SELECT @SiteCode = l.SiteCode, @ProductPartNo = l.ProductPartNo, @PlanQty = l.PlannedQty,
        @PlanDate = ISNULL(l.ProductionDate, p.PlanDate), @LineCode = l.ProductionLineCode
 FROM MES.FVN_ProductionPlanLine l JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = l.ProductionPlanId
 WHERE l.ProductionPlanLineId = @ProductionPlanLineId;
 IF @SiteCode IS NULL THROW 53320, ~Production plan line not found.~, 1;
 IF EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId = @ProductionPlanLineId)
  THROW 53321, ~Component demand has already been generated for this plan line.~, 1;

 DECLARE @AsOf datetime2(0) = CAST(@PlanDate AS datetime2(0)), @BomCount int, @MaxDepth int = 10;
 SELECT @BomCount = COUNT(*) FROM MES.fn_FVN_EffectiveBomAlternatives(@SiteCode, @ProductPartNo, @AsOf);
 IF @BomCount = 0 THROW 53322, ~No effective IFS BOM alternative exists for the planned product/date.~, 1;
 IF @BomCount > 1 THROW 53323, ~More than one effective IFS BOM alternative exists; engineering selection is required.~, 1;

 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @EngChgLevel nvarchar(24), @BomTypeDb nvarchar(80), @AlternativeNo nvarchar(80), @DemandId bigint;
  SELECT TOP(1) @EngChgLevel = a.EngChgLevel, @BomTypeDb = a.BomTypeDb, @AlternativeNo = a.AlternativeNo
  FROM MES.fn_FVN_EffectiveBomAlternatives(@SiteCode, @ProductPartNo, @AsOf) a;

  INSERT MES.FVN_ComponentDemandHeader (SiteCode, ProductionPlanLineId, ProductPartNo, PlannedQty,
         BomEngChgLevel, BomTypeDb, AlternativeNo, CreatedBy)
  VALUES (@SiteCode, @ProductionPlanLineId, @ProductPartNo, @PlanQty, @EngChgLevel, @BomTypeDb, @AlternativeNo, @CreatedBy);
  SET @DemandId = SCOPE_IDENTITY();

  CREATE TABLE #Node
  (
   NodeNo int IDENTITY(1,1) NOT NULL PRIMARY KEY,
   ParentNodeNo int NULL, BomLevel int NOT NULL,
   ParentPartNo nvarchar(100) NOT NULL, VirtualParentPartNo nvarchar(100) NULL,
   ComponentPartNo nvarchar(100) NOT NULL, OperationNo nvarchar(40) NULL,
   QtyPerParent decimal(19,6) NOT NULL, RequiredQty decimal(19,6) NOT NULL,
   UomCode nvarchar(40) NULL, PathText nvarchar(2000) NOT NULL,
   AltCount int NULL, MakeBomCount int NULL, TrackingMode varchar(8) NULL, TrackingPolicyId bigint NULL,
   OutputLotType varchar(8) NULL, Disposition varchar(20) NULL
  );

  /* level 1: components of the planned product */
  INSERT #Node (ParentNodeNo, BomLevel, ParentPartNo, VirtualParentPartNo, ComponentPartNo, OperationNo,
                QtyPerParent, RequiredQty, UomCode, PathText)
  SELECT NULL, 1, @ProductPartNo, NULL, c.ComponentPartNo, CONVERT(nvarchar(40), c.OperationNo),
         CONVERT(decimal(19,6), c.QtyPerAssembly), CONVERT(decimal(19,6), c.QtyPerAssembly * @PlanQty),
         CONVERT(nvarchar(40), ip.UnitMeas),
         N~|~ + @ProductPartNo + N~|~ + c.ComponentPartNo + N~|~
  FROM IFS.FVN_BomComponent c
  LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = c.ComponentContract AND ip.PartNo = c.ComponentPartNo
  WHERE c.SiteCode = @SiteCode AND c.PartNo = @ProductPartNo
    AND c.EngChgLevel = @EngChgLevel AND c.BomTypeDb = @BomTypeDb AND c.AlternativeNo = @AlternativeNo
    AND c.EffectiveInDate <= @AsOf AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate >= @AsOf)
    AND c.QtyPerAssembly > 0;

  DECLARE @Level int = 1, @Added int = 1, @Part nvarchar(100), @Msg nvarchar(2048);
  WHILE @Added > 0
  BEGIN
   /* resolve policy / BOM presence for this level */
   UPDATE n
   SET n.AltCount = (SELECT COUNT(*) FROM MES.fn_FVN_EffectiveBomAlternatives(@SiteCode, n.ComponentPartNo, @AsOf)),
       n.MakeBomCount = (SELECT COUNT(*) FROM MES.fn_FVN_EffectiveBomAlternatives(@SiteCode, n.ComponentPartNo, @AsOf) ab
                         JOIN MES.FVN_ProductionBomTypeConfig bc ON bc.BomTypeDb = ab.BomTypeDb AND bc.IsMakeBom = 1),
       n.TrackingMode = t.TrackingMode,
       n.TrackingPolicyId = t.TrackingPolicyId,
       n.OutputLotType = (SELECT TOP(1) pp.OutputLotType FROM MES.FVN_ProductionPartPolicy pp
                          WHERE pp.SiteCode = @SiteCode AND pp.PartNo = n.ComponentPartNo AND pp.IsActive = 1)
   FROM #Node n
   CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(@SiteCode, @LineCode, n.OperationNo, n.ComponentPartNo, @PlanDate) t
   WHERE n.BomLevel = @Level;

   SET @Part = NULL;
   SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
   WHERE n.BomLevel = @Level AND n.TrackingMode = ~VIRTUAL~ AND n.AltCount = 0 ORDER BY n.NodeNo;
   IF @Part IS NOT NULL
   BEGIN
    SET @Msg = CONCAT(N~VIRTUAL part has no effective IFS BOM to explode: ~, @Part);
    THROW 58931, @Msg, 1;
   END;
   SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
   WHERE n.BomLevel = @Level AND n.TrackingMode = ~VIRTUAL~ AND n.AltCount > 1 ORDER BY n.NodeNo;
   IF @Part IS NOT NULL
   BEGIN
    SET @Msg = CONCAT(N~VIRTUAL part has more than one effective BOM alternative; engineering selection is required: ~, @Part);
    THROW 58932, @Msg, 1;
   END;

   UPDATE #Node
   SET Disposition = CASE WHEN TrackingMode = ~NO_TRACK~ THEN ~NO_TRACK_LEAF~
                          WHEN TrackingMode = ~VIRTUAL~  THEN ~VIRTUAL_EXPLODED~
                          WHEN OutputLotType IS NOT NULL
                               OR (AltCount >= 1 AND (MakeBomCount >= 1 OR TrackingPolicyId IS NOT NULL)) THEN ~MAKE_TRACKED~
                          ELSE ~BUY_LEAF~ END
   WHERE BomLevel = @Level;

   SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
   WHERE n.BomLevel = @Level AND n.Disposition = ~MAKE_TRACKED~ AND n.UomCode IS NULL ORDER BY n.NodeNo;
   IF @Part IS NOT NULL
   BEGIN
    SET @Msg = CONCAT(N~Tracked sub-assembly has no IFS inventory part row for this Site: ~, @Part);
    THROW 58933, @Msg, 1;
   END;

   SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
   WHERE n.BomLevel = @Level AND n.Disposition IN (~BUY_LEAF~, ~NO_TRACK_LEAF~) AND n.UomCode IS NULL ORDER BY n.NodeNo;
   IF @Part IS NOT NULL
   BEGIN
    SET @Msg = CONCAT(N~Purchased/NO_TRACK component has no IFS inventory part row for this Site: ~, @Part);
    THROW 58936, @Msg, 1;
   END;

   IF @Level >= @MaxDepth AND EXISTS (SELECT 1 FROM #Node WHERE BomLevel = @Level AND Disposition = ~VIRTUAL_EXPLODED~)
    THROW 58934, ~Virtual BOM explosion exceeds the maximum depth of 10 levels.~, 1;

   /* explode VIRTUAL parts one level deeper */
   INSERT #Node (ParentNodeNo, BomLevel, ParentPartNo, VirtualParentPartNo, ComponentPartNo, OperationNo,
                 QtyPerParent, RequiredQty, UomCode, PathText)
   SELECT n.NodeNo, @Level + 1, n.ComponentPartNo, n.ComponentPartNo, c.ComponentPartNo,
          CONVERT(nvarchar(40), c.OperationNo),
          CONVERT(decimal(19,6), c.QtyPerAssembly), CONVERT(decimal(19,6), n.RequiredQty * c.QtyPerAssembly),
          CONVERT(nvarchar(40), ip.UnitMeas),
          n.PathText + c.ComponentPartNo + N~|~
   FROM #Node n
   CROSS APPLY MES.fn_FVN_EffectiveBomAlternatives(@SiteCode, n.ComponentPartNo, @AsOf) alt
   JOIN IFS.FVN_BomComponent c
     ON c.SiteCode = @SiteCode AND c.PartNo = n.ComponentPartNo
    AND c.EngChgLevel = alt.EngChgLevel AND c.BomTypeDb = alt.BomTypeDb AND c.AlternativeNo = alt.AlternativeNo
    AND c.EffectiveInDate <= @AsOf AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate >= @AsOf)
    AND c.QtyPerAssembly > 0
   LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = c.ComponentContract AND ip.PartNo = c.ComponentPartNo
   WHERE n.BomLevel = @Level AND n.Disposition = ~VIRTUAL_EXPLODED~;
   SET @Added = @@ROWCOUNT;

   SET @Part = NULL;
   SELECT TOP(1) @Part = ch.ComponentPartNo
   FROM #Node ch JOIN #Node pa ON pa.NodeNo = ch.ParentNodeNo
   WHERE ch.BomLevel = @Level + 1 AND CHARINDEX(N~|~ + ch.ComponentPartNo + N~|~, pa.PathText) > 0
   ORDER BY ch.NodeNo;
   IF @Part IS NOT NULL
   BEGIN
    SET @Msg = CONCAT(N~BOM cycle detected while exploding virtual parts at: ~, @Part);
    THROW 58935, @Msg, 1;
   END;

   SET @Level = @Level + 1;
  END;

  SET @Part = NULL;
  SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
  WHERE n.Disposition IN (~MAKE_TRACKED~, ~BUY_LEAF~, ~NO_TRACK_LEAF~)
  GROUP BY n.ComponentPartNo
  HAVING MAX(CASE WHEN n.Disposition = ~MAKE_TRACKED~ THEN 1 ELSE 0 END) = 1
     AND MAX(CASE WHEN n.Disposition <> ~MAKE_TRACKED~ THEN 1 ELSE 0 END) = 1
  ORDER BY MIN(n.NodeNo);
  IF @Part IS NOT NULL
  BEGIN
   SET @Msg = CONCAT(N~Same part is MAKE (tracked) in one BOM branch and purchased/NO_TRACK in another; fix the tracking policy or BOM: ~, @Part);
   THROW 58937, @Msg, 1;
  END;

  /* one demand line per part; VIRTUAL parents produce no line, their children do */
  ;WITH Req AS
  (
   SELECT n.ComponentPartNo,
          SUM(n.RequiredQty) AS RequiredQty,
          MAX(n.UomCode) AS UomCode,
          MAX(n.OperationNo) AS OperationNo,
          CASE WHEN MAX(CASE WHEN n.Disposition = ~MAKE_TRACKED~ THEN 1 ELSE 0 END) = 1 THEN ~MAKE~ ELSE ~BUY~ END AS SupplyMode,
          CASE WHEN MAX(CASE WHEN n.Disposition = ~MAKE_TRACKED~ THEN 1 ELSE 0 END) = 1
               THEN ISNULL(MAX(n.OutputLotType), ~WIP~) ELSE ~PART~ END AS SourceAreaCode
   FROM #Node n
   WHERE n.Disposition IN (~MAKE_TRACKED~, ~BUY_LEAF~, ~NO_TRACK_LEAF~) AND n.UomCode IS NOT NULL
   GROUP BY n.ComponentPartNo
  )
  INSERT MES.FVN_ComponentDemandLine (ComponentDemandId, SiteCode, ComponentPartNo, RequiredQty,
         PartAvailableQty, NetRequiredQty, UomCode, OperationNo, SupplyMode, SourceAreaCode)
  SELECT @DemandId, @SiteCode, r.ComponentPartNo, r.RequiredQty,
         ISNULL(stock.AvailableQty, 0),
         CASE WHEN r.RequiredQty - ISNULL(stock.AvailableQty, 0) > 0 THEN r.RequiredQty - ISNULL(stock.AvailableQty, 0) ELSE 0 END,
         r.UomCode, r.OperationNo, r.SupplyMode, r.SourceAreaCode
  FROM Req r
  OUTER APPLY
  (
   SELECT SUM(b.OnHandQty - b.ReservedQty) AS AvailableQty
   FROM MES.FVN_InventoryBalance b
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode = b.SiteCode AND loc.LocationNo = b.LocationNo
   JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = loc.SiteCode AND la.LocationNo = loc.LocationNo
        AND la.AreaCount = 1 AND la.AreaCode = r.SourceAreaCode
   WHERE b.SiteCode = @SiteCode AND b.PartNo = r.ComponentPartNo
     AND b.StockState = CASE WHEN r.SourceAreaCode = ~WIP~ THEN ~WIP~ ELSE ~AVAILABLE~ END
  ) stock;

  IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId)
   THROW 53324, ~IFS BOM has no usable inventory component rows for this Site.~, 1;

  INSERT MES.FVN_ComponentDemandExpansion (ComponentDemandId, NodeNo, ParentNodeNo, BomLevel, ParentPartNo,
         VirtualParentPartNo, ComponentPartNo, OperationNo, QtyPerParent, RequiredQty,
         TrackingMode, TrackingPolicyId, Disposition, PathText)
  SELECT @DemandId, NodeNo, ParentNodeNo, BomLevel, ParentPartNo, VirtualParentPartNo, ComponentPartNo,
         OperationNo, QtyPerParent, RequiredQty, TrackingMode, TrackingPolicyId, Disposition, PathText
  FROM #Node;

  UPDATE MES.FVN_ComponentDemandHeader SET Status = ~FULFILLED~
  WHERE ComponentDemandId = @DemandId
    AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId AND NetRequiredQty > 0);

  COMMIT;
  SELECT @DemandId AS ComponentDemandId, COUNT(*) AS ComponentCount
  FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId;
 END TRY
 BEGIN CATCH
  IF XACT_STATE() <> 0 ROLLBACK;
  THROW;
 END CATCH
END', N'~', N'''');
    EXEC (@Sql);

    /* ---- 6. production order creation + material list ---- */
    EXEC(N'
 ALTER PROCEDURE MES.usp_FVN_ProductionOrder_CreateFromPlan
  @ProductionPlanLineId bigint,@OrderNo nvarchar(80),@CreatedBy nvarchar(100)
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  IF NULLIF(LTRIM(RTRIM(@OrderNo)),N'''') IS NULL THROW 53410,''OrderNo is required.'',1;
  IF NULLIF(LTRIM(RTRIM(@CreatedBy)),N'''') IS NULL THROW 53411,''CreatedBy is required.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @Site nvarchar(30),@Part nvarchar(100),@Qty decimal(19,6),@Uom nvarchar(30),
    @PlanDate date,@Shift nvarchar(20),@PlanLine nvarchar(30),@LotLine varchar(3),@Dept varchar(4),
    @OrderId bigint,@BomCount int,@Eng nvarchar(24),@BomType nvarchar(80),@Alt nvarchar(80),
    @RoutingId bigint,@RoutingCount int;
   SELECT @Site=l.SiteCode,@Part=l.ProductPartNo,@Qty=l.PlannedQty,@Uom=l.UomCode,
    @PlanDate=ISNULL(l.ProductionDate,p.PlanDate),@Shift=l.ShiftCode,@PlanLine=l.ProductionLineCode
   FROM MES.FVN_ProductionPlanLine l JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
   WHERE l.ProductionPlanLineId=@ProductionPlanLineId;
   IF @Site IS NULL THROW 53412,''Production plan line not found.'',1;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionPartPolicy WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1)
    THROW 53418,''Production output type policy (WIP/FG) is not configured for this part/site.'',1;
   SELECT @LotLine=LotLineCode,@Dept=DepartmentCode FROM MES.FVN_ProductionLotCodeMap
    WHERE SiteCode=@Site AND PlanProductionLineCode=@PlanLine AND IsActive=1;
   IF @LotLine IS NULL THROW 53413,''Production line to LOT line/department mapping is not configured.'',1;
   IF ISNULL(LEN(@Shift),0)<>2 THROW 53414,''Production ShiftCode must be exactly two characters for LOT creation.'',1;
   SELECT @RoutingCount=COUNT(*),@RoutingId=MIN(RoutingId)
   FROM MES.FVN_ProductionRouting WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1
    AND EffectiveFrom<=@PlanDate AND (EffectiveTo IS NULL OR EffectiveTo>=@PlanDate);
   IF @RoutingCount=0 THROW 53428,''No effective production routing is configured for this product/date.'',1;
   IF @RoutingCount>1 THROW 53429,''More than one effective production routing exists for this product/date.'',1;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionRoutingStep WHERE RoutingId=@RoutingId AND IsActive=1)
    THROW 53430,''The effective production routing has no active operation steps.'',1;
   IF (SELECT COUNT(*) FROM MES.FVN_ProductionRoutingStep WHERE RoutingId=@RoutingId AND IsActive=1 AND IsFinalOutput=1)<>1
    OR NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionRoutingStep x WHERE x.RoutingId=@RoutingId AND x.IsActive=1 AND x.IsFinalOutput=1
      AND x.SequenceNo=(SELECT MAX(y.SequenceNo) FROM MES.FVN_ProductionRoutingStep y WHERE y.RoutingId=@RoutingId AND y.IsActive=1))
    THROW 53431,''Routing must have exactly one final output step at the last sequence.'',1;
   SELECT @BomCount=COUNT(*) FROM IFS.FVN_BomHeader h JOIN IFS.FVN_BomAlternative a
    ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
   WHERE h.SiteCode=@Site AND h.PartNo=@Part AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
    AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
   IF @BomCount=0 THROW 53415,''No effective IFS BOM exists for this product and date.'',1;
   IF @BomCount>1 THROW 53416,''More than one effective IFS BOM exists; resolve alternative before order creation.'',1;
   SELECT TOP(1) @Eng=h.EngChgLevel,@BomType=h.BomTypeDb,@Alt=a.AlternativeNo
   FROM IFS.FVN_BomHeader h JOIN IFS.FVN_BomAlternative a
    ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
   WHERE h.SiteCode=@Site AND h.PartNo=@Part AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
    AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
   IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder WHERE SiteCode=@Site AND OrderNo=@OrderNo)
    THROW 53417,''Production order number already exists.'',1;
   IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder
     WHERE SiteCode=@Site AND ProductPartNo=@Part AND ProductionDate=@PlanDate
      AND ShiftCode=@Shift AND ProductionLineCode=@PlanLine AND DepartmentCode=@Dept)
    THROW 53419,''The 20-character LOT key is identical for this product/date/shift/line/department. Combine plan quantity into one production order instead of creating a second order.'',1;
   INSERT MES.FVN_ProductionOrder(SiteCode,OrderNo,ProductPartNo,BomRevisionId,ProductionPlanLineId,
    PlannedQty,CompletedQty,UomCode,Status,ShiftCode,ProductionLineCode,ProductionDate,DepartmentCode,RoutingId,LotLineCode)
   VALUES(@Site,@OrderNo,@Part,NULL,@ProductionPlanLineId,@Qty,0,@Uom,''CREATED'',@Shift,@PlanLine,@PlanDate,@Dept,@RoutingId,@LotLine);
   SET @OrderId=SCOPE_IDENTITY();
   DECLARE @DemandId bigint;
   SELECT @DemandId=h.ComponentDemandId FROM MES.FVN_ComponentDemandHeader h
    WHERE h.ProductionPlanLineId=@ProductionPlanLineId AND h.Status<>''CANCELLED'';
   IF @DemandId IS NULL
    THROW 58941,''Plan line has no BOM component demand (FIRM / generate demand first); production order materials come from the demand.'',1;
   IF EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandExpansion WHERE ComponentDemandId=@DemandId)
    /* 189+ demand: one material row per part x virtual parent x BOM operation, so VIRTUAL consumption stays attributable */
    INSERT MES.FVN_ProductionOrderMaterial(ProductionOrderId,BomComponentId,SiteCode,ComponentPartNo,
     RequiredQty,UomCode,OperationNo,IsBackflush,ComponentDemandLineId,VirtualParentPartNo,VirtualOperationNo)
    SELECT @OrderId,NULL,@Site,x.ComponentPartNo,SUM(x.RequiredQty),dl.UomCode,x.OperationNo,0,
     dl.ComponentDemandLineId,x.VirtualParentPartNo,vp.OperationNo
    FROM MES.FVN_ComponentDemandExpansion x
    JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId=x.ComponentDemandId AND dl.ComponentPartNo=x.ComponentPartNo
    LEFT JOIN MES.FVN_ComponentDemandExpansion vp ON vp.ComponentDemandId=x.ComponentDemandId
     AND vp.NodeNo=x.ParentNodeNo AND x.VirtualParentPartNo IS NOT NULL
    WHERE x.ComponentDemandId=@DemandId AND x.Disposition IN(''BUY_LEAF'',''MAKE_TRACKED'',''NO_TRACK_LEAF'')
    GROUP BY x.ComponentPartNo,dl.UomCode,x.OperationNo,dl.ComponentDemandLineId,x.VirtualParentPartNo,vp.OperationNo;
   ELSE
    /* demand generated before 189 (single level, no expansion trace): one row per demand line */
    INSERT MES.FVN_ProductionOrderMaterial(ProductionOrderId,BomComponentId,SiteCode,ComponentPartNo,
     RequiredQty,UomCode,OperationNo,IsBackflush,ComponentDemandLineId)
    SELECT @OrderId,NULL,@Site,dl.ComponentPartNo,dl.RequiredQty,dl.UomCode,dl.OperationNo,0,dl.ComponentDemandLineId
    FROM MES.FVN_ComponentDemandLine dl WHERE dl.ComponentDemandId=@DemandId AND dl.RequiredQty>0;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOrderMaterial WHERE ProductionOrderId=@OrderId)
    THROW 53432,''IFS BOM has no component rows for this production order.'',1;
   UPDATE MES.FVN_ProductionOrder SET Status=''RELEASED'',ReleasedAtUtc=SYSUTCDATETIME(),ReleasedBy=@CreatedBy
    WHERE ProductionOrderId=@OrderId;
   COMMIT;
   SELECT @OrderId ProductionOrderId,@OrderNo OrderNo,@Part ProductPartNo,@Qty PlannedQty;
  END TRY
  BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH
 END');

    EXEC (N'
    ALTER PROCEDURE MES.usp_FVN_ProductionOrder_MaterialList @ProductionOrderId bigint
    AS
    BEGIN
        SET NOCOUNT ON;
        SELECT ProductionOrderMaterialId, ComponentPartNo, RequiredQty, UomCode, OperationNo, IsBackflush,
               VirtualParentPartNo, VirtualOperationNo
        FROM MES.FVN_ProductionOrderMaterial
        WHERE ProductionOrderId = @ProductionOrderId
        ORDER BY OperationNo, ComponentPartNo, VirtualParentPartNo;
    END');

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('190', N'Order materials from recursive demand expansion; explicit MAKE criterion; generator hardening; shortage function; policy drift view');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '190';
GO
