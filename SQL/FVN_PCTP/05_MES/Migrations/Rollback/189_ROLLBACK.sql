/*
 Rollback of migration 189. Restores the pre-189 (096) base generator and drops the 189 objects. Roll back 190 first.
 Existing demand rows keep the SupplyMode / SourceAreaCode they were generated with; the expansion trace table is DROPPED with its data.
 Run in FVN_PCTP. NOT EXECUTED: written from reading the code; test on a disposable copy first.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 51890, 'Rollback 189 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '189') RETURN;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '190')
    THROW 58990, 'Roll back migration 190 before 189.', 1;
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Sql nvarchar(max) = N'
ALTER PROCEDURE MES.usp_FVN_GenerateComponentDemand
  @ProductionPlanLineId bigint,@CreatedBy nvarchar(100)
 AS
 BEGIN
  SET NOCOUNT ON; SET XACT_ABORT ON;
  DECLARE @SiteCode nvarchar(30),@ProductPartNo nvarchar(100),@PlanQty decimal(19,6),@PlanDate date;
  SELECT @SiteCode=l.SiteCode,@ProductPartNo=l.ProductPartNo,@PlanQty=l.PlannedQty,
   @PlanDate=ISNULL(l.ProductionDate,p.PlanDate)
  FROM MES.FVN_ProductionPlanLine l JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
  WHERE l.ProductionPlanLineId=@ProductionPlanLineId;
  IF @SiteCode IS NULL THROW 53320,''Production plan line not found.'',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId=@ProductionPlanLineId)
   THROW 53321,''Component demand has already been generated for this plan line.'',1;
  DECLARE @BomCount int;
  SELECT @BomCount=COUNT(*)
  FROM IFS.FVN_BomHeader h
  JOIN IFS.FVN_BomAlternative a ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo
   AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
  WHERE h.SiteCode=@SiteCode AND h.PartNo=@ProductPartNo
   AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
   AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
  IF @BomCount=0 THROW 53322,''No effective IFS BOM alternative exists for the planned product/date.'',1;
  IF @BomCount>1 THROW 53323,''More than one effective IFS BOM alternative exists; engineering selection is required.'',1;
  BEGIN TRY
   BEGIN TRANSACTION;
   DECLARE @EngChgLevel nvarchar(24),@BomTypeDb nvarchar(80),@AlternativeNo nvarchar(80),@DemandId bigint;
   SELECT TOP(1) @EngChgLevel=h.EngChgLevel,@BomTypeDb=h.BomTypeDb,@AlternativeNo=a.AlternativeNo
   FROM IFS.FVN_BomHeader h JOIN IFS.FVN_BomAlternative a
    ON a.SiteCode=h.SiteCode AND a.PartNo=h.PartNo AND a.EngChgLevel=h.EngChgLevel AND a.BomTypeDb=h.BomTypeDb
   WHERE h.SiteCode=@SiteCode AND h.PartNo=@ProductPartNo
    AND h.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
    AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)));
   INSERT MES.FVN_ComponentDemandHeader(SiteCode,ProductionPlanLineId,ProductPartNo,PlannedQty,
    BomEngChgLevel,BomTypeDb,AlternativeNo,CreatedBy)
   VALUES(@SiteCode,@ProductionPlanLineId,@ProductPartNo,@PlanQty,@EngChgLevel,@BomTypeDb,@AlternativeNo,@CreatedBy);
   SET @DemandId=SCOPE_IDENTITY();

   ;WITH Required AS(
    SELECT c.ComponentPartNo,
     SUM(CONVERT(decimal(19,6),c.QtyPerAssembly*@PlanQty)) AS RequiredQty,
     MAX(CONVERT(nvarchar(40),ip.UnitMeas)) AS UomCode,
     MAX(CONVERT(nvarchar(40),c.OperationNo)) AS OperationNo
    FROM IFS.FVN_BomComponent c
    JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=c.ComponentContract AND ip.PartNo=c.ComponentPartNo
    WHERE c.SiteCode=@SiteCode AND c.PartNo=@ProductPartNo
     AND c.EngChgLevel=@EngChgLevel AND c.BomTypeDb=@BomTypeDb AND c.AlternativeNo=@AlternativeNo
     AND c.EffectiveInDate<=CAST(@PlanDate AS datetime2(0))
     AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate>=CAST(@PlanDate AS datetime2(0)))
     AND c.QtyPerAssembly>0
    GROUP BY c.ComponentPartNo
   )
   INSERT MES.FVN_ComponentDemandLine(ComponentDemandId,SiteCode,ComponentPartNo,RequiredQty,
    PartAvailableQty,NetRequiredQty,UomCode,OperationNo)
   SELECT @DemandId,@SiteCode,r.ComponentPartNo,r.RequiredQty,
    ISNULL(stock.AvailableQty,0),
    CASE WHEN r.RequiredQty-ISNULL(stock.AvailableQty,0)>0 THEN r.RequiredQty-ISNULL(stock.AvailableQty,0) ELSE 0 END,
    r.UomCode,r.OperationNo
   FROM Required r
   OUTER APPLY(
    SELECT SUM(b.OnHandQty-b.ReservedQty) AS AvailableQty
    FROM MES.FVN_InventoryBalance b
    JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=b.SiteCode AND loc.LocationNo=b.LocationNo
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=loc.SiteCode AND la.LocationNo=loc.LocationNo AND la.AreaCount=1 AND la.AreaCode=''PART''
    WHERE b.SiteCode=@SiteCode AND b.PartNo=r.ComponentPartNo AND b.StockState=''AVAILABLE''
   ) stock;
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId=@DemandId)
    THROW 53324,''IFS BOM has no usable inventory component rows for this Site.'',1;
   UPDATE MES.FVN_ComponentDemandHeader SET Status=''FULFILLED''
    WHERE ComponentDemandId=@DemandId
     AND NOT EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandLine
       WHERE ComponentDemandId=@DemandId AND NetRequiredQty>0);
   COMMIT;
   SELECT @DemandId AS ComponentDemandId,COUNT(*) AS ComponentCount
   FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId=@DemandId;
  END TRY
  BEGIN CATCH
   IF XACT_STATE()<>0 ROLLBACK;
   THROW;
  END CATCH
 END';
    EXEC (@Sql);
    IF OBJECT_ID(N'MES.FVN_ComponentDemandExpansion', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentDemandExpansion;
    IF OBJECT_ID(N'MES.fn_FVN_EffectiveBomAlternatives', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_EffectiveBomAlternatives;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '189';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
