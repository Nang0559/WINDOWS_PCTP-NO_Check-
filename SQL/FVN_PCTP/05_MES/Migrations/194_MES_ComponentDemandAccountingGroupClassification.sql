/*
 Migration 194: phan loai LINH KIEN / BAN THANH PHAM (WIP) theo IFS Accounting Group (Inventory Basic Data) khi sinh nhu cau linh kien.

 Nguyen nhan loi (doc tu 189/190):
   Generator 190 chi coi mot part la MAKE (ban thanh pham) khi: co dong MES.FVN_ProductionPartPolicy, hoac co BOM hieu luc VA
   (BomTypeDb nam trong MES.FVN_ProductionBomTypeConfig - bang nay GIAO RONG - hoac co tracking policy TRACKED).
   Ca ba dieu kien deu rong tren du lieu thuc => moi component = BUY / PART => yeu cau linh kien liet ke ca ban thanh pham.
   Trong khi IFS.FVN_InventoryPart.AccountingGroup (WIP / RM / PPL / PPI / PS / CS / FG) da duoc dong bo tu IFS nhung KHONG duoc dung.

 Thay doi:
   1. MES.FVN_ProductionAccountingGroupConfig (AccountingGroup -> SupplyMode BUY/MAKE, SourceAreaCode PART/WIP/FG), seed 7 nhom IFS,
      sua duoc tren DB (khong hard-code trong code).
   2. Generator: part co AccountingGroup cau hinh MAKE => MAKE_TRACKED (SourceAreaCode = OutputLotType cu, neu khong thi SourceAreaCode cua nhom).
      Cac quy tac 190 con lai giu nguyen (VIRTUAL / NO_TRACK thang; legacy policy; BomType; TRACKED). Nhom chua cau hinh / NULL => xu ly nhu 190.
   3. MES.vw_FVN_ComponentPartClassification: moi part 1 dong, cho biet phan loai hieu luc va ly do + canh bao mau thuan (nhom BUY nhung co BOM...).
 Khong doi: 183/184 (chi yeu cau dong BUY), 187, 191, 192, 193. Nhu cau da sinh KHONG bi tinh lai: huy nhu cau/phieu cu va sinh lai.
 ASSUMPTION can xac nhan: FG seed la MAKE/FG; CS (client supply) seed la BUY/PART.
 SQL Server 2016; khong dung CREATE OR ALTER. Ap dung sau 193 trong FVN_PCTP. Rollback: Rollback/194_ROLLBACK.sql.
 NOT EXECUTED: viet tu doc code, chua co SQL Server de chay. Chay Diagnostics/ComponentPartClassification.sql truoc, test tren ban sao.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 58960, 'Migration 194 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58961, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '190')
    THROW 58962, 'Migration 190 is required.', 1;
IF COL_LENGTH(N'IFS.FVN_InventoryPart', N'AccountingGroup') IS NULL
    THROW 58963, 'IFS.FVN_InventoryPart.AccountingGroup is missing.', 1;
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemand')) NOT LIKE N'%MakeBomCount%'
    THROW 58964, 'usp_FVN_GenerateComponentDemand is not the 190 body; review before replacing it.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '194')
    RETURN;   /* same batch as the work below: RETURN must skip it */

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Sql nvarchar(max);

    /* ---- 1. accounting group -> make/buy ---- */
    IF OBJECT_ID(N'MES.FVN_ProductionAccountingGroupConfig', N'U') IS NULL
        CREATE TABLE MES.FVN_ProductionAccountingGroupConfig
        (
            AccountingGroup nvarchar(20)  NOT NULL CONSTRAINT PK_FVN_ProductionAccountingGroupConfig PRIMARY KEY,
            SupplyMode      varchar(4)    NOT NULL,
            SourceAreaCode  varchar(8)    NOT NULL,
            Note            nvarchar(200) NULL,
            UpdatedAtUtc    datetime2(3)  NOT NULL CONSTRAINT DF_FVN_ProductionAccountingGroupConfig_Upd DEFAULT(SYSUTCDATETIME()),
            UpdatedBy       nvarchar(100) NULL,
            CONSTRAINT CK_FVN_ProductionAccountingGroupConfig CHECK
                ((SupplyMode = 'BUY' AND SourceAreaCode = 'PART') OR (SupplyMode = 'MAKE' AND SourceAreaCode IN ('WIP', 'FG')))
        );

    EXEC (N'
    INSERT MES.FVN_ProductionAccountingGroupConfig (AccountingGroup, SupplyMode, SourceAreaCode, Note, UpdatedBy)
    SELECT v.AccountingGroup, v.SupplyMode, v.SourceAreaCode, v.Note, N''migration 194''
    FROM (VALUES
        (N''WIP'', ''MAKE'', ''WIP'', N''Work In Process: ban thanh pham''),
        (N''FG'',  ''MAKE'', ''FG'',  N''Finished Goods (can xac nhan khi dung lam component)''),
        (N''RM'',  ''BUY'',  ''PART'', N''Raw Material''),
        (N''PPL'', ''BUY'',  ''PART'', N''Purchase Parts Local''),
        (N''PPI'', ''BUY'',  ''PART'', N''Purchase Parts Import''),
        (N''PS'',  ''BUY'',  ''PART'', N''Purchase Subcount''),
        (N''CS'',  ''BUY'',  ''PART'', N''Client Supply'')
    ) v (AccountingGroup, SupplyMode, SourceAreaCode, Note)
    WHERE NOT EXISTS (SELECT 1 FROM MES.FVN_ProductionAccountingGroupConfig c WHERE c.AccountingGroup = v.AccountingGroup)');

    /* ---- 2. classification view: one row per part, with the reason ---- */
    IF OBJECT_ID(N'MES.vw_FVN_ComponentPartClassification', N'V') IS NOT NULL
        DROP VIEW MES.vw_FVN_ComponentPartClassification;
    EXEC (N'
    CREATE VIEW MES.vw_FVN_ComponentPartClassification
    AS
    SELECT ip.SiteCode, ip.PartNo, ip.Description, ip.AccountingGroup, ip.TypeCodeDb, ip.SupplyCodeDb, ip.PartStatus,
           CONVERT(bit, CASE WHEN bom.PartNo IS NULL THEN 0 ELSE 1 END) AS HasEffectiveBom,
           CASE WHEN pp.PartNo IS NOT NULL OR ag.SupplyMode = ''MAKE'' THEN ''MAKE'' ELSE ''BUY'' END AS EffectiveSupplyMode,
           CASE WHEN pp.PartNo IS NOT NULL THEN pp.OutputLotType
                WHEN ag.SupplyMode = ''MAKE'' THEN ag.SourceAreaCode ELSE ''PART'' END AS EffectiveSourceAreaCode,
           CASE WHEN pp.PartNo IS NOT NULL THEN ''LEGACY_POLICY''
                WHEN ag.AccountingGroup IS NOT NULL THEN ''ACCOUNTING_GROUP''
                ELSE ''GROUP_NOT_CONFIGURED'' END AS Reason,
           CONVERT(bit, CASE WHEN ag.SupplyMode = ''BUY'' AND bom.PartNo IS NOT NULL AND pp.PartNo IS NULL THEN 1
                             WHEN ag.SupplyMode = ''MAKE'' AND bom.PartNo IS NULL THEN 1 ELSE 0 END) AS NeedsReview
    FROM IFS.FVN_InventoryPart ip
    LEFT JOIN MES.FVN_ProductionAccountingGroupConfig ag ON ag.AccountingGroup = LTRIM(RTRIM(ip.AccountingGroup))
    LEFT JOIN MES.FVN_ProductionPartPolicy pp ON pp.SiteCode = ip.SiteCode AND pp.PartNo = ip.PartNo AND pp.IsActive = 1
    OUTER APPLY (SELECT TOP(1) h.PartNo FROM IFS.FVN_BomHeader h
                 WHERE h.SiteCode = ip.SiteCode AND h.PartNo = ip.PartNo
                   AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= SYSUTCDATETIME())) bom');

    /* ---- 3. generator (replaces 190 body) ---- */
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
   AltCount int NULL, MakeBomCount int NULL, AccGroupMake bit NULL, AccGroupArea varchar(8) NULL, TrackingMode varchar(8) NULL, TrackingPolicyId bigint NULL,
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
       n.AccGroupMake = (SELECT TOP(1) CONVERT(bit, CASE WHEN ag.SupplyMode = ~MAKE~ THEN 1 ELSE 0 END)
                         FROM IFS.FVN_InventoryPart ipx
                         JOIN MES.FVN_ProductionAccountingGroupConfig ag ON ag.AccountingGroup = LTRIM(RTRIM(ipx.AccountingGroup))
                         WHERE ipx.SiteCode = @SiteCode AND ipx.PartNo = n.ComponentPartNo),
       n.AccGroupArea = (SELECT TOP(1) ag.SourceAreaCode
                         FROM IFS.FVN_InventoryPart ipx
                         JOIN MES.FVN_ProductionAccountingGroupConfig ag ON ag.AccountingGroup = LTRIM(RTRIM(ipx.AccountingGroup))
                         WHERE ipx.SiteCode = @SiteCode AND ipx.PartNo = n.ComponentPartNo AND ag.SupplyMode = ~MAKE~),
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
                          WHEN OutputLotType IS NOT NULL OR AccGroupMake = 1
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
               THEN ISNULL(MAX(n.OutputLotType), ISNULL(MAX(n.AccGroupArea), ~WIP~)) ELSE ~PART~ END AS SourceAreaCode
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
    VALUES ('194', N'Component demand: MAKE/BUY classification from IFS Accounting Group config');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '194';
GO
