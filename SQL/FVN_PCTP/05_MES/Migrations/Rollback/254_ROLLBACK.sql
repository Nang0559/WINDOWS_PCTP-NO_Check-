/* Rollback 254. Restores the 250 procedures. Keeps LOT registrations. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58650,N'Rollback 254 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistributionLine l
          JOIN MES.FVN_ProductionOutputDestinationRule r ON r.RuleId=l.DestinationRuleId WHERE r.PartNo IS NULL)
    THROW 58651,N'Đã có phân chia dùng kho mặc định Site; không rollback.',1;
DROP TRIGGER MES.TR_FVN_InventoryBalance_OutputHold;
DROP TRIGGER MES.TR_FVN_OutputReceipt_RequireHandover;
DELETE MES.FVN_ProductionOutputDestinationRule WHERE PartNo IS NULL;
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
    IF @SiteCode=N'' OR @PartNo IS NULL OR @DestinationSlotId<=0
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
    IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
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
    IF COALESCE(@QtyPerCarton,(SELECT QtyPerCarton FROM MES.FVN_ProductionPackSpec
                               WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND IsActive=1)) IS NULL
       OR COALESCE(@QtyPerPallet,(SELECT QtyPerPallet FROM MES.FVN_ProductionPackSpec
                                  WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND IsActive=1)) IS NULL
        THROW 58279, 'Pack spec is required either on the rule or on the Site/Part master.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        IF EXISTS
        (
            SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule r WITH (UPDLOCK,HOLDLOCK)
            WHERE r.SiteCode=@SiteCode AND r.PartNo=@PartNo AND r.RuleId<>ISNULL(@RuleId,0)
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
           COUNT(*) OVER() AS MatchingRuleCount
    FROM MES.FVN_ProductionOutputDestinationRule r
    JOIN dbo.FVN_SlotMesLocation sm
      ON sm.SiteCode=r.SiteCode AND sm.SlotId=r.DestinationSlotId
     AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot a
      ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
     AND a.IsActive=1 AND a.AreaCode='FG'
    LEFT JOIN MES.FVN_ProductionPackSpec ps
      ON ps.SiteCode=r.SiteCode AND ps.PartNo=r.PartNo AND ps.IsActive=1
    WHERE r.SiteCode=@Site AND r.PartNo=@Part
      AND ((r.CustomerNo=@CustomerNo) OR (r.CustomerNo IS NULL AND @CustomerNo IS NULL))
      AND (r.CatalogNo IS NULL OR r.CatalogNo=@CatalogNo)
      AND r.IsActive=1 AND r.EffectiveFrom<=CONVERT(date,SYSUTCDATETIME())
      AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=CONVERT(date,SYSUTCDATETIME()))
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
            FROM MES.FVN_ProductionOutputDestinationRule r
            WHERE r.SiteCode=@Site AND r.PartNo=@Part AND r.RuleId=i.DestinationRuleId
              AND ((r.CustomerNo=i.CustomerNo) OR (r.CustomerNo IS NULL AND i.CustomerNo IS NULL))
              AND (r.CatalogNo IS NULL OR r.CatalogNo=i.CatalogNo)
              AND r.IsActive=1 AND r.EffectiveFrom<=CONVERT(date,SYSUTCDATETIME())
              AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=CONVERT(date,SYSUTCDATETIME()))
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
DROP PROCEDURE MES.usp_FVN_ProductionOutput_LotConfirm;
DROP PROCEDURE MES.usp_FVN_ProductionOutput_VoucherCartons;
DROP PROCEDURE MES.usp_FVN_ProductionOutput_PackageState;
DROP FUNCTION MES.fn_FVN_ProductionOutput_Destination;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='254';
GO
