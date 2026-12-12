/*
 Migration 189: multi-level BOM demand that honours the effective TRACKED / VIRTUAL / NO_TRACK policy (187, 188).

 Rules implemented (per component row, resolved with MES.fn_FVN_ProductionPartTrackingMode for the plan line's
 Site / ProductionLine / the BOM row's OperationNo / PartNo / plan date):
   - NO_TRACK                                  -> leaf, never exploded, SupplyMode BUY (the 188 trigger still blocks ComponentRequest).
   - VIRTUAL                                   -> the part is NOT a demand line. Its effective BOM is exploded one level deeper
                                                  (qty multiplied down). Exploded parts are logged in MES.FVN_ComponentDemandExpansion
                                                  with VirtualParentPartNo so a later phase can record consumption at the virtual operation.
   - TRACKED (also the no-policy default) and the part has an effective IFS BOM, or an active legacy MES.FVN_ProductionPartPolicy row
                                               -> SupplyMode MAKE, SourceAreaCode = legacy OutputLotType, else WIP. NOT exploded:
                                                  it is requested through its own plan (the operator scans its LOT/HU at WIP).
   - otherwise                                 -> purchased leaf, SupplyMode BUY, SourceAreaCode PART.
 Guards: VIRTUAL part without exactly one effective BOM alternative (58931 / 58932), tracked sub-assembly without an IFS inventory
 part row (58933), depth > 10 (58934), BOM cycle (58935).

 ASSUMPTION (to confirm): MES.FVN_ProductionPartPolicy (034) is kept only as (a) the source of OutputLotType and (b) a way to force
 MAKE for a part that has no IFS BOM. The new tracking policy always wins for VIRTUAL / NO_TRACK.
 BEHAVIOUR CHANGE: before 189 the live generator (096) wrote no SupplyMode, so every component was BUY. After 189 a component that has
 an effective IFS BOM and no VIRTUAL policy becomes MAKE and leaves the PART request list. Existing ComponentDemand rows are NOT changed.

 Does not change: the 181 wrapper usp_FVN_GenerateComponentDemandV2, UQ_FVN_ComponentDemandLine_Part (one line per part, quantities are
 summed), the SupplyMode CHECK (BUY/MAKE), 183/184/187 request, net and review logic. SQL Server 2016 compatible; no CREATE OR ALTER.
 Apply after 188 in FVN_PCTP. Rollback: Rollback/189_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 58900, 'Migration 189 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58901, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '188')
    THROW 58902, 'Migration 188 is required.', 1;
IF OBJECT_ID(N'MES.fn_FVN_ProductionPartTrackingMode', N'IF') IS NULL
    THROW 58903, 'MES.fn_FVN_ProductionPartTrackingMode is missing (migration 187/188).', 1;
IF OBJECT_ID(N'MES.FVN_ProductionPartPolicy', N'U') IS NULL
    THROW 58904, 'MES.FVN_ProductionPartPolicy is missing (migration 034).', 1;
IF OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2', N'P') IS NULL
    THROW 58905, 'Demand generator procedures are missing (migration 033 / 181).', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2')) LIKE N'%FVN_BomComponent%'
    THROW 58906, 'usp_FVN_GenerateComponentDemandV2 is still the 034 body. Apply migration 181 (wrapper over the base generator) first.', 1;
IF COL_LENGTH(N'MES.FVN_ComponentDemandLine', N'SupplyMode') IS NULL
   OR COL_LENGTH(N'MES.FVN_ComponentDemandLine', N'SourceAreaCode') IS NULL
    THROW 58907, 'MES.FVN_ComponentDemandLine.SupplyMode / SourceAreaCode are missing (migration 034).', 1;
IF COL_LENGTH(N'MES.FVN_ProductionPlanLine', N'ProductionLineCode') IS NULL
    THROW 58908, 'MES.FVN_ProductionPlanLine.ProductionLineCode is missing (migration 033).', 1;
IF OBJECT_ID(N'MES.vw_FVN_LocationArea', N'V') IS NULL
    THROW 58909, 'MES.vw_FVN_LocationArea is missing (migration 096).', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '189')
    RETURN;   /* same batch as the work below: RETURN must skip it (a GO here would let the next batch run again) */

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Sql nvarchar(max);

    /* ---- 1. expansion trace: which part was consumed under which virtual parent ---- */
    IF OBJECT_ID(N'MES.FVN_ComponentDemandExpansion', N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ComponentDemandExpansion
        (
            ExpansionId         bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ComponentDemandExpansion PRIMARY KEY,
            ComponentDemandId   bigint        NOT NULL,
            NodeNo              int           NOT NULL,
            ParentNodeNo        int           NULL,
            BomLevel            int           NOT NULL,
            ParentPartNo        nvarchar(100) NOT NULL,
            VirtualParentPartNo nvarchar(100) NULL,      /* nearest VIRTUAL ancestor; NULL = consumed at product level */
            ComponentPartNo     nvarchar(100) NOT NULL,
            OperationNo         nvarchar(40)  NULL,
            QtyPerParent        decimal(19,6) NOT NULL,
            RequiredQty         decimal(19,6) NOT NULL,
            TrackingMode        varchar(8)    NOT NULL,
            TrackingPolicyId    bigint        NULL,
            Disposition         varchar(20)   NOT NULL,
            PathText            nvarchar(2000) NOT NULL,
            CONSTRAINT FK_FVN_ComponentDemandExpansion_Header FOREIGN KEY (ComponentDemandId)
                REFERENCES MES.FVN_ComponentDemandHeader (ComponentDemandId),
            CONSTRAINT UQ_FVN_ComponentDemandExpansion_Node UNIQUE (ComponentDemandId, NodeNo),
            CONSTRAINT CK_FVN_ComponentDemandExpansion_Disposition
                CHECK (Disposition IN ('BUY_LEAF', 'MAKE_TRACKED', 'VIRTUAL_EXPLODED', 'NO_TRACK_LEAF')),
            CONSTRAINT CK_FVN_ComponentDemandExpansion_Level CHECK (BomLevel >= 1)
        );
        CREATE INDEX IX_FVN_ComponentDemandExpansion_Virtual
            ON MES.FVN_ComponentDemandExpansion (ComponentDemandId, VirtualParentPartNo)
            INCLUDE (ComponentPartNo, RequiredQty, OperationNo, Disposition);
    END;

    /* ---- 2. effective BOM alternatives of one part (0 rows = no BOM, 1 = usable, >1 = ambiguous) ---- */
    IF OBJECT_ID(N'MES.fn_FVN_EffectiveBomAlternatives', N'IF') IS NOT NULL
        DROP FUNCTION MES.fn_FVN_EffectiveBomAlternatives;

    SET @Sql = REPLACE(N'
    CREATE FUNCTION MES.fn_FVN_EffectiveBomAlternatives
    (
        @SiteCode nvarchar(30), @PartNo nvarchar(100), @AsOf datetime2(0)
    )
    RETURNS TABLE
    AS
    RETURN
    (
        SELECT h.EngChgLevel, h.BomTypeDb, a.AlternativeNo
        FROM IFS.FVN_BomHeader h
        JOIN IFS.FVN_BomAlternative a
          ON a.SiteCode = h.SiteCode AND a.PartNo = h.PartNo
         AND a.EngChgLevel = h.EngChgLevel AND a.BomTypeDb = h.BomTypeDb
        WHERE h.SiteCode = @SiteCode AND h.PartNo = @PartNo
          AND h.EffectiveInDate <= @AsOf
          AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= @AsOf)
    )', N'~', N'''');
    EXEC (@Sql);

    /* ---- 3. recursive generator (the base procedure that the 181 wrapper V2 calls) ---- */
    SET @Sql = REPLACE(N'
ALTER PROCEDURE MES.usp_FVN_GenerateComponentDemand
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
   AltCount int NULL, TrackingMode varchar(8) NULL, TrackingPolicyId bigint NULL,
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
                          WHEN AltCount >= 1 OR OutputLotType IS NOT NULL THEN ~MAKE_TRACKED~
                          ELSE ~BUY_LEAF~ END
   WHERE BomLevel = @Level;

   SELECT TOP(1) @Part = n.ComponentPartNo FROM #Node n
   WHERE n.BomLevel = @Level AND n.Disposition = ~MAKE_TRACKED~ AND n.UomCode IS NULL ORDER BY n.NodeNo;
   IF @Part IS NOT NULL
   BEGIN
    SET @Msg = CONCAT(N~Tracked sub-assembly has no IFS inventory part row for this Site: ~, @Part);
    THROW 58933, @Msg, 1;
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

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('189', N'Recursive BOM demand: TRACKED stops as MAKE, VIRTUAL explodes, NO_TRACK leaf; expansion trace table');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '189';
GO