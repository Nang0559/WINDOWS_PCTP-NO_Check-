/*
 Migration 254: closes gaps of 250-253.
 Site default destination, rule priority, output LOT confirmation/registration, printed + handover states,
 and a ledger-level guard so no flow can take WIP that is allocated but not yet received.
 SQL Server 2016 RTM / compatibility 130. Apply after 253. Rollback: Rollback/254_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58602,N'Migration 254 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='253')
    THROW 58603,N'Cần chạy migration 253 trước migration 254.',1;
GO
IF COLUMNPROPERTY(OBJECT_ID(N'MES.FVN_ProductionOutputDestinationRule'),'PartNo','AllowsNull')=0
BEGIN
    DROP INDEX IX_FVN_OutputDestRule_Resolve ON MES.FVN_ProductionOutputDestinationRule;
    ALTER TABLE MES.FVN_ProductionOutputDestinationRule ALTER COLUMN PartNo nvarchar(100) NULL;
    CREATE INDEX IX_FVN_OutputDestRule_Resolve ON MES.FVN_ProductionOutputDestinationRule
        (SiteCode,PartNo,CustomerNo,CatalogNo,IsActive,EffectiveFrom,EffectiveTo)
        INCLUDE (DestinationSlotId,QtyPerCarton,QtyPerPallet);
END;
IF OBJECT_ID(N'MES.FVN_ProductionOutputLotConfirm',N'U') IS NULL
    CREATE TABLE MES.FVN_ProductionOutputLotConfirm
    (
        OperationExecutionId bigint NOT NULL CONSTRAINT PK_FVN_OutputLotConfirm PRIMARY KEY,
        MaterialLotId bigint NOT NULL,
        ProductionLotCode nvarchar(120) NOT NULL,
        ConfirmedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputLotConfirm_At DEFAULT SYSUTCDATETIME(),
        ConfirmedBy nvarchar(100) NOT NULL
    );
IF COL_LENGTH(N'MES.FVN_ProductionOutputPalletVoucher',N'PrintedAtUtc') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputPalletVoucher ADD
        PrintedAtUtc datetime2(3) NULL, PrintedBy nvarchar(100) NULL,
        HandedOverAtUtc datetime2(3) NULL, HandedOverBy nvarchar(100) NULL;
GO
/* Seed 40-FG as the Site default only where it is an unambiguous active FG slot. Editable in the app. */
INSERT MES.FVN_ProductionOutputDestinationRule(SiteCode,PartNo,DestinationSlotId,CreatedBy)
SELECT sm.SiteCode,NULL,MIN(sm.SlotId),N'MIGRATION-254'
FROM dbo.FVN_SlotMesLocation sm
JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId AND a.IsActive=1 AND a.AreaCode='FG'
WHERE sm.LocationNo=N'40-FG' AND sm.IsPrimary=1 AND sm.IsActive=1
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule r WHERE r.SiteCode=sm.SiteCode AND r.PartNo IS NULL)
GROUP BY sm.SiteCode HAVING COUNT(*)=1;
GO
IF OBJECT_ID(N'MES.fn_FVN_ProductionOutput_Destination',N'IF') IS NOT NULL
    DROP FUNCTION MES.fn_FVN_ProductionOutput_Destination;
GO
/* Priority: 1 customer rule of the part, 2 general rule of the part, 3 Site default. Only the best level is returned. */
CREATE FUNCTION MES.fn_FVN_ProductionOutput_Destination
(@Site nvarchar(30),@Part nvarchar(100),@CustomerNo nvarchar(30),@CatalogNo nvarchar(100))
RETURNS TABLE
AS RETURN
(
    SELECT TOP (1) WITH TIES r.RuleId,r.SiteCode,r.PartNo,r.CustomerNo,r.CatalogNo,
           r.DestinationSlotId,r.QtyPerCarton,r.QtyPerPallet,p.RuleScope
    FROM MES.FVN_ProductionOutputDestinationRule r
    CROSS APPLY(SELECT CASE WHEN r.PartNo IS NULL THEN 3 WHEN r.CustomerNo IS NULL THEN 2 ELSE 1 END AS RuleScope) p
    WHERE r.SiteCode=@Site AND (r.PartNo=@Part OR r.PartNo IS NULL)
      AND (r.CustomerNo IS NULL OR r.CustomerNo=@CustomerNo)
      AND (r.CatalogNo IS NULL OR r.CatalogNo=@CatalogNo)
      AND r.IsActive=1 AND r.EffectiveFrom<=CONVERT(date,SYSUTCDATETIME())
      AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=CONVERT(date,SYSUTCDATETIME()))
    ORDER BY p.RuleScope
);
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutputDestinationRule_Save
    @RuleId bigint=NULL,
    @SiteCode nvarchar(30),
    @PartNo nvarchar(100),
    @CustomerNo nvarchar(30)=NULL,
    @CatalogNo nvarchar(100)=NULL,
    @DestinationSlotId int,
    @QtyPerCarton int=NULL,
    @QtyPerPallet int=NULL,
    @EffectiveFrom date,
    @EffectiveTo date=NULL,
    @IsActive bit=1,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @PartNo=NULLIF(LTRIM(RTRIM(ISNULL(@PartNo,N''))),N'');
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(ISNULL(@CustomerNo,N''))),N'');
    SET @CatalogNo=NULLIF(LTRIM(RTRIM(ISNULL(@CatalogNo,N''))),N'');
    IF @SiteCode=N'' OR (@PartNo IS NULL AND (@CustomerNo IS NOT NULL OR @CatalogNo IS NOT NULL)) OR @DestinationSlotId<=0
       OR NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode,N''))),N'') IS NULL
        THROW 58274, 'Site, Part, destination slot and actor are required.', 1;
    IF @CustomerNo IS NULL AND @CatalogNo IS NOT NULL
        THROW 58275, 'CatalogNo cannot be configured without CustomerNo.', 1;
    IF @EffectiveFrom IS NULL OR (@EffectiveTo IS NOT NULL AND @EffectiveTo<@EffectiveFrom)
        THROW 58275, 'Destination rule effective dates are invalid.', 1;
    IF (@QtyPerCarton IS NOT NULL AND @QtyPerCarton NOT BETWEEN 1 AND 9999)
       OR (@QtyPerPallet IS NOT NULL AND @QtyPerPallet NOT BETWEEN 1 AND 9999)
        THROW 58276, 'Pack quantities must be between 1 and 9999.', 1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 58277, 'Site is inactive or unknown.', 1;
    IF @PartNo IS NOT NULL AND NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        THROW 58278, 'Inventory Part is not present in synchronized IFS master.', 1;
    IF @CustomerNo IS NOT NULL AND NOT EXISTS
       (SELECT 1 FROM IFS.FVN_Customer WHERE CustomerNo=@CustomerNo)
        THROW 58279, 'Customer is not present in synchronized IFS customer master.', 1;
    IF @CatalogNo IS NOT NULL AND NOT EXISTS
       (SELECT 1 FROM IFS.FVN_SalesPart s
        JOIN IFS.FVN_SalesPartCrossReference x ON x.SiteCode=s.SiteCode AND x.CatalogNo=s.CatalogNo
        WHERE s.SiteCode=@SiteCode AND s.InventoryPartNo=@PartNo AND s.CatalogNo=@CatalogNo
          AND s.IsPresentInIfs=1 AND x.IsPresentInIfs=1
          AND (@CustomerNo IS NULL OR x.CustomerNo=@CustomerNo))
        THROW 58279, 'CatalogNo does not resolve to the selected Site/Part/Customer in IFS.', 1;
    IF NOT EXISTS
       (SELECT 1 FROM dbo.FVN_SlotMesLocation sm
        JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
        WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@DestinationSlotId
          AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='FG')
        THROW 58279, 'Destination slot must be an active FG slot in the selected Site.', 1;
    IF @PartNo IS NOT NULL AND (COALESCE(@QtyPerCarton,(SELECT QtyPerCarton FROM MES.FVN_ProductionPackSpec
                               WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND IsActive=1)) IS NULL
       OR COALESCE(@QtyPerPallet,(SELECT QtyPerPallet FROM MES.FVN_ProductionPackSpec
                                  WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND IsActive=1)) IS NULL)
        THROW 58279, 'Pack spec is required either on the rule or on the Site/Part master.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule r WITH (UPDLOCK,HOLDLOCK)
            WHERE r.SiteCode=@SiteCode AND ISNULL(r.PartNo,N'')=ISNULL(@PartNo,N'') AND r.RuleId<>ISNULL(@RuleId,0)
              AND ((r.CustomerNo=@CustomerNo) OR (r.CustomerNo IS NULL AND @CustomerNo IS NULL))
              AND (r.CatalogNo IS NULL OR @CatalogNo IS NULL OR r.CatalogNo=@CatalogNo)
              AND r.IsActive=1 AND @IsActive=1
              AND @EffectiveFrom<=ISNULL(r.EffectiveTo,CONVERT(date,'99991231',112))
              AND ISNULL(@EffectiveTo,CONVERT(date,'99991231',112))>=r.EffectiveFrom
        )
            THROW 58279, 'An overlapping active destination rule already exists; mapping must resolve uniquely.', 1;

        IF @RuleId IS NULL
        BEGIN
            INSERT MES.FVN_ProductionOutputDestinationRule
                (SiteCode,PartNo,CustomerNo,CatalogNo,DestinationSlotId,QtyPerCarton,QtyPerPallet,
                 EffectiveFrom,EffectiveTo,IsActive,CreatedBy)
            VALUES
                (@SiteCode,@PartNo,@CustomerNo,@CatalogNo,@DestinationSlotId,@QtyPerCarton,@QtyPerPallet,
                 @EffectiveFrom,@EffectiveTo,@IsActive,@ActorCode);
            SET @RuleId=SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            UPDATE MES.FVN_ProductionOutputDestinationRule
               SET SiteCode=@SiteCode,PartNo=@PartNo,CustomerNo=@CustomerNo,CatalogNo=@CatalogNo,
                   DestinationSlotId=@DestinationSlotId,QtyPerCarton=@QtyPerCarton,QtyPerPallet=@QtyPerPallet,
                   EffectiveFrom=@EffectiveFrom,EffectiveTo=@EffectiveTo,IsActive=@IsActive,
                   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
             WHERE RuleId=@RuleId;
            IF @@ROWCOUNT=0 THROW 58279, 'Destination rule not found.', 1;
        END;
        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_ProductionOutputDestinationRule WHERE RuleId=@RuleId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_DestinationCandidates
    @ProductionLotId bigint,
    @CustomerNo nvarchar(30)=NULL,
    @CatalogNo nvarchar(100)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30), @Part nvarchar(100);
    SELECT @Site=o.SiteCode, @Part=o.ProductPartNo
    FROM MES.FVN_ProductionLot l
    JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
    WHERE l.ProductionLotId=@ProductionLotId;
    IF @Site IS NULL THROW 58272, 'Production LOT not found.', 1;

    SELECT r.RuleId,r.SiteCode,r.PartNo,r.CustomerNo,r.CatalogNo,
           r.DestinationSlotId,sm.LocationNo,a.AreaCode,
           COALESCE(r.QtyPerCarton,ps.QtyPerCarton) AS QtyPerCarton,
           COALESCE(r.QtyPerPallet,ps.QtyPerPallet) AS QtyPerPallet,
           COUNT(*) OVER() AS MatchingRuleCount,r.RuleScope
    FROM MES.fn_FVN_ProductionOutput_Destination(@Site,@Part,@CustomerNo,@CatalogNo) r
    JOIN dbo.FVN_SlotMesLocation sm
      ON sm.SiteCode=r.SiteCode AND sm.SlotId=r.DestinationSlotId
     AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot a
      ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
     AND a.IsActive=1 AND a.AreaCode='FG'
    LEFT JOIN MES.FVN_ProductionPackSpec ps
      ON ps.SiteCode=r.SiteCode AND ps.PartNo=@Part AND ps.IsActive=1
    ORDER BY r.CatalogNo,r.RuleId;
END;
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutputDistribution_Save
    @OperationExecutionId bigint,
    @LinesJson nvarchar(max),
    @ActorCode nvarchar(100),
    @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @OperationExecutionId <= 0 OR ISNULL(ISJSON(@LinesJson),0) <> 1
        THROW 58258, 'OperationExecutionId or allocation JSON is invalid.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
       OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'') IS NULL
        THROW 58259, 'ActorCode and IdempotencyKey are required.', 1;

    CREATE TABLE #Input
    (
        [LineNo] int NOT NULL PRIMARY KEY,
        DestinationRuleId bigint NOT NULL,
        CustomerNo nvarchar(30) NULL,
        CatalogNo nvarchar(100) NULL,
        CustomerPartNo nvarchar(100) NULL,
        Qty decimal(19,6) NOT NULL
    );

    INSERT #Input([LineNo], DestinationRuleId, CustomerNo, CatalogNo, CustomerPartNo, Qty)
    SELECT [LineNo], DestinationRuleId, NULLIF(LTRIM(RTRIM(CustomerNo)),N''),
           NULLIF(LTRIM(RTRIM(CatalogNo)),N''), NULLIF(LTRIM(RTRIM(CustomerPartNo)),N''), Qty
    FROM OPENJSON(@LinesJson)
    WITH
    (
        [LineNo] int '$.lineNo',
        DestinationRuleId bigint '$.destinationRuleId',
        CustomerNo nvarchar(30) '$.customerNo',
        CatalogNo nvarchar(100) '$.catalogNo',
        CustomerPartNo nvarchar(100) '$.customerPartNo',
        Qty decimal(19,6) '$.qty'
    );

    IF NOT EXISTS (SELECT 1 FROM #Input)
        THROW 58260, 'At least one distribution line is required; unallocated GoodQty remains WIP.', 1;
    IF EXISTS (SELECT 1 FROM #Input WHERE [LineNo] <= 0 OR DestinationRuleId <= 0 OR Qty <= 0)
        THROW 58261, 'Each allocation line requires a positive line number and quantity.', 1;
    IF EXISTS (SELECT 1 FROM #Input WHERE Qty <> ROUND(Qty,0))
        THROW 58261, 'Finished-product allocation quantities must be whole PCS quantities.', 1;
    IF EXISTS (SELECT 1 FROM #Input WHERE CustomerNo IS NOT NULL AND (CatalogNo IS NULL OR CustomerPartNo IS NULL))
        THROW 58262, 'Customer allocation requires an exact CatalogNo and CustomerPartNo CrossReference.', 1;
    IF EXISTS (SELECT 1 FROM #Input WHERE CustomerNo IS NULL AND (CatalogNo IS NOT NULL OR CustomerPartNo IS NOT NULL))
        THROW 58262, 'CatalogNo/CustomerPartNo cannot be supplied without CustomerNo.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @Site nvarchar(30), @Part nvarchar(100), @LotId bigint, @MaterialLotId bigint,
                @SourceSlotId int, @GoodQty decimal(19,6), @AllocatedQty decimal(19,6),
                @WipRemainder decimal(19,6), @DistributionId bigint;

        SELECT @Site=o.SiteCode, @Part=o.ProductPartNo, @LotId=l.ProductionLotId,
               @MaterialLotId=l.MaterialLotId, @SourceSlotId=e.OutputSlotId, @GoodQty=e.GoodQty
        FROM MES.FVN_ProductionOperationExecution e WITH (UPDLOCK, HOLDLOCK)
        JOIN MES.FVN_ProductionLot l WITH (UPDLOCK, HOLDLOCK) ON l.ProductionLotId=e.ProductionLotId
        JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
        JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId=e.RoutingStepId
        WHERE e.OperationExecutionId=@OperationExecutionId
          AND s.IsFinalOutput=1 AND l.IsFinishedProduct=1;

        IF @Site IS NULL THROW 58263, 'Only a completed final-output execution of a finished-product LOT can be distributed.', 1;
        IF @GoodQty <> ROUND(@GoodQty,0)
            THROW 58263, 'Finished-product GoodQty must be a whole PCS quantity.', 1;
        IF @MaterialLotId IS NULL OR @SourceSlotId IS NULL
            THROW 58264, 'Final output LOT is missing its MaterialLot or source WIP slot.', 1;

        IF NOT EXISTS
        (
            SELECT 1 FROM dbo.FVN_SlotMesLocation sm
            JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
            WHERE sm.SiteCode=@Site AND sm.SlotId=@SourceSlotId
              AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='WIP'
        )
            THROW 58265, 'Final operation output slot must be an active WIP slot.', 1;

        IF EXISTS
        (
            SELECT 1 FROM #Input i
            WHERE i.CustomerNo IS NOT NULL
              AND NOT EXISTS
              (
                  SELECT 1
                  FROM IFS.FVN_SalesPart s
                  JOIN IFS.FVN_SalesPartCrossReference x
                    ON x.SiteCode=s.SiteCode AND x.CatalogNo=s.CatalogNo
                  WHERE s.SiteCode=@Site AND s.InventoryPartNo=@Part
                    AND s.CatalogNo=i.CatalogNo
                    AND x.CustomerNo=i.CustomerNo AND x.CustomerPartNo=i.CustomerPartNo
                    AND s.IsPresentInIfs=1 AND x.IsPresentInIfs=1
              )
        )
            THROW 58266, 'Customer/CatalogNo/CrossReference does not resolve to this Site + InventoryPart. Refresh IFS candidates and select an exact SalesPart.', 1;

        CREATE TABLE #Resolved
        (
            [LineNo] int NOT NULL PRIMARY KEY,
            CustomerNo nvarchar(30) NULL,
            CatalogNo nvarchar(100) NULL,
            CustomerPartNo nvarchar(100) NULL,
            Qty decimal(19,6) NOT NULL,
            RuleCount int NOT NULL,
            RuleId bigint NULL,
            DestinationSlotId int NULL,
            QtyPerCarton int NULL,
            QtyPerPallet int NULL
        );

        INSERT #Resolved([LineNo],CustomerNo,CatalogNo,CustomerPartNo,Qty,RuleCount,RuleId,DestinationSlotId,QtyPerCarton,QtyPerPallet)
        SELECT i.[LineNo], i.CustomerNo, i.CatalogNo,i.CustomerPartNo,
               i.Qty, rr.RuleCount, rr.RuleId, rr.DestinationSlotId,
               COALESCE(rr.QtyPerCarton, ps.QtyPerCarton),
               COALESCE(rr.QtyPerPallet, ps.QtyPerPallet)
        FROM #Input i
        OUTER APPLY
        (
            SELECT COUNT(*) AS RuleCount, MIN(r.RuleId) AS RuleId,
                   MIN(r.DestinationSlotId) AS DestinationSlotId,
                   MIN(r.QtyPerCarton) AS QtyPerCarton, MIN(r.QtyPerPallet) AS QtyPerPallet
            FROM MES.fn_FVN_ProductionOutput_Destination(@Site,@Part,i.CustomerNo,i.CatalogNo) r
            WHERE r.RuleId=i.DestinationRuleId
        ) rr
        LEFT JOIN MES.FVN_ProductionPackSpec ps
          ON ps.SiteCode=@Site AND ps.PartNo=@Part AND ps.IsActive=1;

        IF EXISTS (SELECT 1 FROM #Resolved WHERE RuleCount<>1 OR RuleId IS NULL OR DestinationSlotId IS NULL)
            THROW 58267, 'Destination rule is missing or ambiguous for one or more allocation lines. Configure exactly one active Site/Part/Customer/Catalog rule.', 1;
        IF EXISTS (SELECT 1 FROM #Resolved WHERE QtyPerCarton IS NULL OR QtyPerPallet IS NULL OR QtyPerCarton<=0 OR QtyPerPallet<=0)
            THROW 58268, 'Pack spec is missing or ambiguous. Configure Site + Part pack spec or explicit quantities on the destination rule.', 1;
        IF EXISTS
        (
            SELECT 1 FROM #Resolved r
            WHERE NOT EXISTS
            (
                SELECT 1 FROM dbo.FVN_SlotMesLocation sm
                JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
                WHERE sm.SiteCode=@Site AND sm.SlotId=r.DestinationSlotId
                  AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='FG'
            )
        )
            THROW 58269, 'Destination slot must be an active FG slot in the same Site.', 1;

        SELECT @AllocatedQty=SUM(Qty) FROM #Resolved;
        IF @AllocatedQty>@GoodQty
            THROW 58270, 'Total allocated quantity exceeds GoodQty of the final operation execution.', 1;
        SET @WipRemainder=@GoodQty-@AllocatedQty;

        IF EXISTS (SELECT 1 FROM MES.FVN_ProductionOutputDistribution WITH (UPDLOCK,HOLDLOCK)
                   WHERE OperationExecutionId=@OperationExecutionId)
        BEGIN
            SELECT @DistributionId=DistributionId
            FROM MES.FVN_ProductionOutputDistribution
            WHERE OperationExecutionId=@OperationExecutionId AND IdempotencyKey=@IdempotencyKey;
            IF @DistributionId IS NULL
                THROW 58271, 'A distribution already exists for this operation execution with a different idempotency key.', 1;
            COMMIT TRANSACTION;
            SELECT * FROM MES.FVN_ProductionOutputDistribution WHERE DistributionId=@DistributionId;
            SELECT * FROM MES.FVN_ProductionOutputDistributionLine WHERE DistributionId=@DistributionId ORDER BY [LineNo];
            RETURN;
        END;

        IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputLotConfirm WHERE OperationExecutionId=@OperationExecutionId)
            THROW 58600, 'Confirm the output LOT before saving the distribution.', 1;

        DECLARE @SourceLocation nvarchar(100), @Free decimal(19,6), @Held decimal(19,6);
        SELECT @SourceLocation=LocationNo FROM dbo.FVN_SlotMesLocation
         WHERE SiteCode=@Site AND SlotId=@SourceSlotId AND IsPrimary=1 AND IsActive=1;
        SELECT @Free=ISNULL(SUM(OnHandQty-ReservedQty),0) FROM MES.FVN_InventoryBalance WITH (UPDLOCK,HOLDLOCK)
         WHERE SiteCode=@Site AND PartNo=@Part AND MaterialLotId=@MaterialLotId
           AND LocationNo=@SourceLocation AND StockState='WIP';
        SELECT @Held=ISNULL(SUM(dl.Qty-dl.ReceivedQty),0)
          FROM MES.FVN_ProductionOutputDistribution d
          JOIN MES.FVN_ProductionOutputDistributionLine dl ON dl.DistributionId=d.DistributionId
         WHERE d.SiteCode=@Site AND d.PartNo=@Part AND d.MaterialLotId=@MaterialLotId
           AND d.SourceSlotId=@SourceSlotId AND d.Status='RECORDED';
        IF @Free-@Held<@AllocatedQty
            THROW 58601, 'Not enough free WIP: output was already moved or consumed.', 1;

        INSERT MES.FVN_ProductionOutputDistribution
            (OperationExecutionId,ProductionLotId,SiteCode,PartNo,MaterialLotId,SourceSlotId,
             GoodQty,AllocatedQty,WipRemainderQty,Status,IdempotencyKey,CreatedBy)
        VALUES
            (@OperationExecutionId,@LotId,@Site,@Part,@MaterialLotId,@SourceSlotId,
             @GoodQty,@AllocatedQty,@WipRemainder,'RECORDED',@IdempotencyKey,@ActorCode);
        SET @DistributionId=SCOPE_IDENTITY();

        INSERT MES.FVN_ProductionOutputDistributionLine
            (DistributionId,[LineNo],CustomerNo,CatalogNo,CustomerPartNo,DestinationRuleId,
             DestinationSlotId,Qty,QtyPerCarton,QtyPerPallet)
        SELECT @DistributionId,[LineNo],CustomerNo,CatalogNo,CustomerPartNo,RuleId,
               DestinationSlotId,Qty,QtyPerCarton,QtyPerPallet
        FROM #Resolved;

        COMMIT TRANSACTION;

        SELECT * FROM MES.FVN_ProductionOutputDistribution WHERE DistributionId=@DistributionId;
        SELECT * FROM MES.FVN_ProductionOutputDistributionLine WHERE DistributionId=@DistributionId ORDER BY [LineNo];
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_LotConfirm',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_LotConfirm AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_LotConfirm
    @OperationExecutionId bigint,@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @LotId bigint,@Date date,@Shift nvarchar(20),@Machine nvarchar(40),@Purpose varchar(3),@Code nvarchar(120);
    SELECT @LotId=l.MaterialLotId,@Date=o.ProductionDate,@Purpose=l.LotPurposeCode,
           @Shift=CASE WHEN LEFT(o.ShiftCode,1)='0' THEN NULL ELSE LEFT(o.ShiftCode,1) END,
           @Machine=m.MachineCode4
    FROM MES.FVN_ProductionOperationExecution e
    JOIN MES.FVN_ProductionLot l ON l.ProductionLotId=e.ProductionLotId AND l.IsFinishedProduct=1
    JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId=e.RoutingStepId AND s.IsFinalOutput=1
    JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
    LEFT JOIN MES.FVN_ProductionLotMachineCodeMap m ON m.SiteCode=o.SiteCode
         AND m.LotLineCode=o.LotLineCode AND m.DepartmentCode=o.DepartmentCode AND m.IsActive=1
    WHERE e.OperationExecutionId=@OperationExecutionId;
    IF @LotId IS NULL THROW 58604,N'Không tìm thấy LOT thành phẩm của lần hoàn thành công đoạn cuối.',1;
    BEGIN TRAN;
    SELECT @Code=ProductionLotCode FROM MES.FVN_LotCodeRegistration WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@LotId;
    IF @Code IS NULL
        EXEC MES.usp_FVN_LotCode_Register @MaterialLotId=@LotId,@RequestDate=@Date,@ShiftCode=@Shift,
             @MachineCode=@Machine,@LotPurposeCode=@Purpose,@Actor=@ActorCode,@RequireRule=0,@ReturnResult=0,
             @ProductionLotCode=@Code OUTPUT;
    IF @Code IS NULL THROW 58605,N'Không đăng ký được ProductionLotCode. Hãy phát hành rule mã LOT cho Part/Site.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputLotConfirm WITH(UPDLOCK,HOLDLOCK) WHERE OperationExecutionId=@OperationExecutionId)
        INSERT MES.FVN_ProductionOutputLotConfirm(OperationExecutionId,MaterialLotId,ProductionLotCode,ConfirmedBy)
        VALUES(@OperationExecutionId,@LotId,@Code,@ActorCode);
    COMMIT;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageState',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_PackageState AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PackageState
    @OperationExecutionId bigint,@Action varchar(10),@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Action NOT IN('PRINTED','HANDOVER') THROW 58606,N'Action phải là PRINTED hoặc HANDOVER.',1;
    BEGIN TRAN;
    DECLARE @V TABLE(VoucherId bigint NULL, PackageStatus varchar(20) NULL);
    INSERT @V SELECT v.VoucherId,v.PackageStatus
    FROM MES.FVN_ProductionOutputDistribution d
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
    LEFT JOIN MES.FVN_ProductionOutputPalletVoucher v WITH(UPDLOCK,HOLDLOCK) ON v.DistributionLineId=l.DistributionLineId
    WHERE d.OperationExecutionId=@OperationExecutionId AND d.Status='RECORDED';
    IF NOT EXISTS(SELECT 1 FROM @V) OR EXISTS(SELECT 1 FROM @V WHERE VoucherId IS NULL)
        THROW 58607,N'Chưa tạo đủ phiếu cho các dòng phân chia.',1;
    IF @Action='PRINTED'
        UPDATE v SET PackageStatus='PRINTED',PrintedAtUtc=SYSUTCDATETIME(),PrintedBy=@ActorCode
        FROM MES.FVN_ProductionOutputPalletVoucher v JOIN @V x ON x.VoucherId=v.VoucherId
        WHERE v.PackageStatus<>'CANCELLED';
    ELSE
    BEGIN
        IF EXISTS(SELECT 1 FROM @V WHERE PackageStatus<>'PRINTED')
            THROW 58608,N'Phải in phiếu trước khi bàn giao cho kho.',1;
        UPDATE v SET HandedOverAtUtc=SYSUTCDATETIME(),HandedOverBy=@ActorCode
        FROM MES.FVN_ProductionOutputPalletVoucher v JOIN @V x ON x.VoucherId=v.VoucherId
        WHERE v.HandedOverAtUtc IS NULL;
    END;
    COMMIT;
END;
GO
IF OBJECT_ID(N'MES.TR_FVN_OutputReceipt_RequireHandover',N'TR') IS NOT NULL
    DROP TRIGGER MES.TR_FVN_OutputReceipt_RequireHandover;
GO
CREATE TRIGGER MES.TR_FVN_OutputReceipt_RequireHandover ON MES.FVN_ProductionOutputReceipt AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted i
              JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=i.DistributionLineId
              WHERE v.HandedOverAtUtc IS NULL)
        THROW 58609,N'Sản xuất chưa xác nhận bàn giao phiếu này cho kho.',1;
END;
GO
IF OBJECT_ID(N'MES.TR_FVN_InventoryBalance_OutputHold',N'TR') IS NOT NULL
    DROP TRIGGER MES.TR_FVN_InventoryBalance_OutputHold;
GO
/* Covers every writer (NHAP_TP, MOVE, consume, adjust). A receipt in progress has a PENDING row,
   which releases exactly its own quantity from the hold. */
CREATE TRIGGER MES.TR_FVN_InventoryBalance_OutputHold ON MES.FVN_InventoryBalance AFTER UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM
        (
            SELECT SiteCode,PartNo,MaterialLotId,LocationNo
            FROM
            (
                SELECT SiteCode,PartNo,MaterialLotId,LocationNo,OnHandQty-ReservedQty AS Q FROM inserted WHERE StockState='WIP'
                UNION ALL
                SELECT SiteCode,PartNo,MaterialLotId,LocationNo,-(OnHandQty-ReservedQty) FROM deleted WHERE StockState='WIP'
            ) x
            GROUP BY SiteCode,PartNo,MaterialLotId,LocationNo
            HAVING SUM(Q)<0
        ) k
        CROSS APPLY
        (
            SELECT SUM(dl.Qty-dl.ReceivedQty-ISNULL(p.Qty,0)) AS Qty
            FROM MES.FVN_ProductionOutputDistribution d
            JOIN MES.FVN_ProductionOutputDistributionLine dl ON dl.DistributionId=d.DistributionId
            JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=d.SiteCode AND sm.SlotId=d.SourceSlotId
                 AND sm.IsPrimary=1 AND sm.IsActive=1
            OUTER APPLY(SELECT SUM(r.Qty) AS Qty FROM MES.FVN_ProductionOutputReceipt r
                        WHERE r.DistributionLineId=dl.DistributionLineId AND r.ReceiptStatus='PENDING') p
            WHERE d.Status='RECORDED' AND d.SiteCode=k.SiteCode AND d.PartNo=k.PartNo
              AND d.MaterialLotId=k.MaterialLotId AND sm.LocationNo=k.LocationNo
        ) h
        WHERE h.Qty>0 AND h.Qty>ISNULL((SELECT SUM(b.OnHandQty-b.ReservedQty) FROM MES.FVN_InventoryBalance b
              WHERE b.SiteCode=k.SiteCode AND b.PartNo=k.PartNo AND b.MaterialLotId=k.MaterialLotId
                AND b.LocationNo=k.LocationNo AND b.StockState='WIP'),0)
    )
        THROW 58610,N'WIP này đã được phân chia và đang chờ kho nhận; không thể lấy bằng luồng khác.',1;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_VoucherCartons',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_VoucherCartons AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_VoucherCartons
    @SiteCode nvarchar(30),@QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @VoucherId bigint;
    SELECT @VoucherId=v.VoucherId FROM MES.FVN_ProductionOutputPalletVoucher v
    WHERE v.SiteCode=@SiteCode AND v.PackageStatus<>'CANCELLED'
      AND (v.QrPayload=@QrPayload OR EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPallet p
           WHERE p.VoucherId=v.VoucherId AND p.QrPayload=@QrPayload));
    IF @VoucherId IS NULL THROW 58611,N'Không tìm thấy phiếu của QR này trong Site.',1;
    SELECT p.PalletNo AS [Pallet],c.CartonNo AS [Thùng],h.ContainerCode AS [Mã thùng],
           c.PlannedQty AS [Số lượng],c.ReceivedQty AS [Đã nhận],c.PlannedQty-c.ReceivedQty AS [Còn thiếu]
    FROM MES.FVN_ProductionOutputPallet p
    JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
    WHERE p.VoucherId=@VoucherId
    ORDER BY p.PalletNo,c.CartonNo;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='254')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('254',N'Production output: Site default destination, LOT confirm, print/handover state, WIP hold guard');
GO
