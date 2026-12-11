/*
 Migration 250: production output distribution foundation.
 Target: SQL Server 2016 RTM, compatibility level 130. No CREATE OR ALTER.
 Apply after 248, 249, 097, 065 and 155.
 This migration stores one immutable allocation snapshot per final operation execution.
 It does NOT post inventory, create FG stock, or claim that an allocation is a warehouse receipt.
 Warehouse destination rules are explicit configuration; no customer/location hard-coding.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 58250, N'Migration 250 chỉ chạy trong FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58251, N'MES.FVN_SchemaMigration chưa tồn tại.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '248')
    THROW 58252, N'Cần chạy migration 248 trước migration 250.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
    THROW 58253, N'Cần chạy migration 097 (IFS SalesPart/CrossReference) trước migration 250.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '065')
    THROW 58254, N'Cần chạy migration 065 (production pack spec) trước migration 250.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '155')
    THROW 58255, N'Cần chạy migration 155 (Handling Unit) trước migration 250.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionOperationExecution', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionLot', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOrder', N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume', N'P') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SalesPart', N'U') IS NULL
   OR OBJECT_ID(N'IFS.FVN_SalesPartCrossReference', N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionPackSpec', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_SlotMesLocation', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_InventoryAreaSlot', N'U') IS NULL
    THROW 58256, N'Thiếu bảng nền sản xuất, IFS, pack spec hoặc slot mapping.', 1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    IF OBJECT_ID(N'MES.FVN_ProductionOutputDestinationRule', N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputDestinationRule
        (
            RuleId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ProductionOutputDestinationRule PRIMARY KEY,
            SiteCode nvarchar(30) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            CustomerNo nvarchar(30) NULL,
            CatalogNo nvarchar(100) NULL,
            DestinationSlotId int NOT NULL,
            QtyPerCarton int NULL,
            QtyPerPallet int NULL,
            EffectiveFrom date NOT NULL CONSTRAINT DF_FVN_OutputDestRule_From DEFAULT (CONVERT(date, SYSUTCDATETIME())),
            EffectiveTo date NULL,
            IsActive bit NOT NULL CONSTRAINT DF_FVN_OutputDestRule_Active DEFAULT (1),
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputDestRule_Created DEFAULT (SYSUTCDATETIME()),
            CreatedBy nvarchar(100) NOT NULL,
            UpdatedAtUtc datetime2(3) NULL,
            UpdatedBy nvarchar(100) NULL,
            CONSTRAINT CK_FVN_OutputDestRule_Dates CHECK (EffectiveTo IS NULL OR EffectiveTo >= EffectiveFrom),
            CONSTRAINT CK_FVN_OutputDestRule_Pack CHECK
                ((QtyPerCarton IS NULL OR QtyPerCarton BETWEEN 1 AND 9999)
                 AND (QtyPerPallet IS NULL OR QtyPerPallet BETWEEN 1 AND 9999))
        );
        CREATE INDEX IX_FVN_OutputDestRule_Resolve
            ON MES.FVN_ProductionOutputDestinationRule
               (SiteCode, PartNo, CustomerNo, CatalogNo, IsActive, EffectiveFrom, EffectiveTo)
            INCLUDE (DestinationSlotId, QtyPerCarton, QtyPerPallet);
    END;

    IF OBJECT_ID(N'MES.FVN_ProductionOutputDistribution', N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputDistribution
        (
            DistributionId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ProductionOutputDistribution PRIMARY KEY,
            OperationExecutionId bigint NOT NULL,
            ProductionLotId bigint NOT NULL,
            SiteCode nvarchar(30) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            MaterialLotId bigint NOT NULL,
            SourceSlotId int NOT NULL,
            GoodQty decimal(19,6) NOT NULL,
            AllocatedQty decimal(19,6) NOT NULL,
            WipRemainderQty decimal(19,6) NOT NULL,
            Status varchar(16) NOT NULL CONSTRAINT DF_FVN_OutputDistribution_Status DEFAULT ('RECORDED'),
            IdempotencyKey nvarchar(180) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputDistribution_Created DEFAULT (SYSUTCDATETIME()),
            CreatedBy nvarchar(100) NOT NULL,
            CONSTRAINT UQ_FVN_OutputDistribution_Execution UNIQUE (OperationExecutionId),
            CONSTRAINT UQ_FVN_OutputDistribution_Idempotency UNIQUE (IdempotencyKey),
            CONSTRAINT FK_FVN_OutputDistribution_Execution FOREIGN KEY (OperationExecutionId)
                REFERENCES MES.FVN_ProductionOperationExecution(OperationExecutionId),
            CONSTRAINT FK_FVN_OutputDistribution_Lot FOREIGN KEY (ProductionLotId)
                REFERENCES MES.FVN_ProductionLot(ProductionLotId),
            CONSTRAINT FK_FVN_OutputDistribution_MaterialLot FOREIGN KEY (MaterialLotId)
                REFERENCES MES.FVN_MaterialLot(MaterialLotId),
            CONSTRAINT CK_FVN_OutputDistribution_Qty CHECK
                (GoodQty >= 0 AND AllocatedQty >= 0 AND WipRemainderQty >= 0
                 AND AllocatedQty + WipRemainderQty = GoodQty),
            CONSTRAINT CK_FVN_OutputDistribution_Status CHECK (Status IN ('RECORDED','CANCELLED'))
        );
    END;

    IF OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine', N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_ProductionOutputDistributionLine
        (
            DistributionLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_OutputDistributionLine PRIMARY KEY,
            DistributionId bigint NOT NULL,
            [LineNo] int NOT NULL,
            CustomerNo nvarchar(30) NULL,
            CatalogNo nvarchar(100) NULL,
            CustomerPartNo nvarchar(100) NULL,
            DestinationRuleId bigint NOT NULL,
            DestinationSlotId int NOT NULL,
            Qty decimal(19,6) NOT NULL,
            ReceivedQty decimal(19,6) NOT NULL CONSTRAINT DF_FVN_OutputDistributionLine_Received DEFAULT (0),
            QtyPerCarton int NOT NULL,
            QtyPerPallet int NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_OutputDistributionLine_Created DEFAULT (SYSUTCDATETIME()),
            CONSTRAINT FK_FVN_OutputDistributionLine_Header FOREIGN KEY (DistributionId)
                REFERENCES MES.FVN_ProductionOutputDistribution(DistributionId),
            CONSTRAINT FK_FVN_OutputDistributionLine_Rule FOREIGN KEY (DestinationRuleId)
                REFERENCES MES.FVN_ProductionOutputDestinationRule(RuleId),
            CONSTRAINT UQ_FVN_OutputDistributionLine_No UNIQUE (DistributionId, [LineNo]),
            CONSTRAINT CK_FVN_OutputDistributionLine_Qty CHECK ([LineNo] > 0 AND Qty > 0
                AND QtyPerCarton BETWEEN 1 AND 9999 AND QtyPerPallet BETWEEN 1 AND 9999)
        );
        CREATE INDEX IX_FVN_OutputDistributionLine_Destination
            ON MES.FVN_ProductionOutputDistributionLine (DestinationSlotId, DistributionId)
            INCLUDE (CustomerNo, Qty);
    END;

    IF COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine', N'ReceivedQty') IS NULL
        ALTER TABLE MES.FVN_ProductionOutputDistributionLine ADD ReceivedQty decimal(19,6) NOT NULL
            CONSTRAINT DF_FVN_OutputDistributionLine_Received DEFAULT (0) WITH VALUES;

    IF NOT EXISTS (SELECT 1 FROM sys.check_constraints
                   WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine')
                     AND name=N'CK_FVN_ProductionOutputDistributionLine_Received')
        EXEC(N'ALTER TABLE MES.FVN_ProductionOutputDistributionLine WITH CHECK ADD CONSTRAINT CK_FVN_ProductionOutputDistributionLine_Received CHECK (ReceivedQty>=0 AND ReceivedQty<=Qty);');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutputDestinationRule_Save', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutputDestinationRule_Save AS BEGIN SET NOCOUNT ON; END;');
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

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_CustomerCandidates', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_CustomerCandidates AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_CustomerCandidates
    @ProductionLotId bigint
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30), @Part nvarchar(100);
    SELECT @Site=o.SiteCode, @Part=o.ProductPartNo
    FROM MES.FVN_ProductionLot l
    JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
    WHERE l.ProductionLotId=@ProductionLotId;
    IF @Site IS NULL THROW 58257, 'Production LOT not found.', 1;

    SELECT x.CustomerNo, c.CustomerName, x.CatalogNo, x.CustomerPartNo,
           s.InventoryPartNo, s.Description AS SalesPartDescription,
           x.CustomerUnitMeas, x.ConvFactor, x.InvertedConvFactor
    FROM IFS.FVN_SalesPart s
    JOIN IFS.FVN_SalesPartCrossReference x
      ON x.SiteCode=s.SiteCode AND x.CatalogNo=s.CatalogNo
    LEFT JOIN IFS.FVN_Customer c ON c.CustomerNo=x.CustomerNo
    WHERE s.SiteCode=@Site AND s.InventoryPartNo=@Part
      AND s.IsPresentInIfs=1 AND x.IsPresentInIfs=1
    ORDER BY c.CustomerName, x.CustomerNo, x.CatalogNo, x.CustomerPartNo;
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutput_DestinationCandidates', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutput_DestinationCandidates AS BEGIN SET NOCOUNT ON; END;');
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

IF OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_Save', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_ProductionOutputDistribution_Save AS BEGIN SET NOCOUNT ON; END;');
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

/* Protect allocated output quantity from being consumed as ordinary WIP. */
IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume')) NOT LIKE N'%G250OutputHold%'
BEGIN
    DECLARE @g250Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume'));
    DECLARE @g250Anchor nvarchar(max)=N'AND b.StockState=@StockState AND b.OnHandQty-b.ReservedQty>=@Quantity)';
    DECLARE @g250Replacement nvarchar(max)=N'AND b.StockState=@StockState AND b.OnHandQty-b.ReservedQty-ISNULL((SELECT SUM(dl.Qty-dl.ReceivedQty) FROM MES.FVN_ProductionOutputDistribution d JOIN MES.FVN_ProductionOutputDistributionLine dl ON dl.DistributionId=d.DistributionId WHERE d.SiteCode=b.SiteCode AND d.PartNo=b.PartNo AND d.MaterialLotId=b.MaterialLotId AND d.SourceSlotId=@FromSlotId AND d.Status=''RECORDED''),0)>=@Quantity) /*G250OutputHold*/';
    IF @g250Def IS NULL OR CHARINDEX(@g250Anchor,@g250Def)=0
        THROW 58273, 'ProductionMaterial_Consume stock availability anchor not found; migration stopped without recording 250.', 1;
    SET @g250Def=REPLACE(@g250Def,@g250Anchor,@g250Replacement);
    SET @g250Def=STUFF(@g250Def,CHARINDEX(N'CREATE',@g250Def),6,N'ALTER');
    EXEC(@g250Def);
END;
GO

IF OBJECT_ID(N'MES.vw_FVN_ProductionOutputDistribution', N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_ProductionOutputDistribution;
GO
CREATE VIEW MES.vw_FVN_ProductionOutputDistribution
AS
SELECT d.DistributionId,d.OperationExecutionId,d.ProductionLotId,d.SiteCode,d.PartNo,d.MaterialLotId,
       d.SourceSlotId,d.GoodQty,d.AllocatedQty,d.WipRemainderQty,d.Status,
       l.DistributionLineId,l.[LineNo],l.CustomerNo,c.CustomerName,l.CatalogNo,l.CustomerPartNo,
       l.DestinationSlotId,l.Qty,l.QtyPerCarton,l.QtyPerPallet,d.CreatedAtUtc,d.CreatedBy
FROM MES.FVN_ProductionOutputDistribution d
LEFT JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
LEFT JOIN IFS.FVN_Customer c ON c.CustomerNo=l.CustomerNo;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '250')
    INSERT MES.FVN_SchemaMigration(MigrationVersion, MigrationName)
    VALUES ('250', N'Production output distribution foundation: per-final-execution allocation and explicit destination rules');
GO
