/*
 Migration 105: resolve delivery part keys on every saved delivery row.

 Requires 100 and 104. MAHANG / CustomerPartNo is the customer code.
 CatalogNo is Sales Part; PartNo is factory Inventory Part.
 Re-resolves after INSERT or changes to SiteCode, MAHANG, CustomerCode or LOT.
 Ambiguous / missing mappings clear stale CatalogNo and PartNo; they are never retained as guessed keys.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 55460, 'Migration 105 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '100')
    THROW 55461, 'Migration 100 must be applied before 105.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '104')
    THROW 55462, 'Migration 104 must be applied before 105.', 1;
IF OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG', N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_DeliveryLot_Resolve', N'P') IS NULL
    THROW 55463, 'Delivery table or migration-100 LOT resolver is missing.', 1;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliveryPartKey_Resolve', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryPartKey_Resolve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryPartKey_Resolve
    @SiteCode nvarchar(30),
    @DeliveryRowId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    IF @SiteCode = N'' THROW 55464, N'SiteCode is required.', 1;

    DECLARE @CustomerPartNo nvarchar(100), @CustomerNo nvarchar(30);
    SELECT @CustomerPartNo = NULLIF(LTRIM(RTRIM(MAHANG)), N''),
           @CustomerNo = NULLIF(LTRIM(RTRIM(CustomerCode)), N'')
    FROM dbo.FVN_LUUPHIEUGIAOHANG
    WHERE SiteCode = @SiteCode AND DeliveryRowId = @DeliveryRowId;
    IF @@ROWCOUNT = 0 THROW 55465, N'Delivery row not found for SiteCode + DeliveryRowId.', 1;

    DECLARE @RefCount int = 0, @PartCount int = 0, @CatalogCount int = 0, @CustomerCount int = 0;
    DECLARE @PartNo nvarchar(100) = NULL, @CatalogNo nvarchar(100) = NULL, @ResolvedCustomerNo nvarchar(30) = NULL;
    DECLARE @PartSource varchar(20) = NULL;

    IF @CustomerPartNo IS NOT NULL
    BEGIN
        SELECT @RefCount = COUNT(*)
        FROM IFS.FVN_SalesPartCrossReference AS x
        WHERE x.SiteCode = @SiteCode AND x.IsPresentInIfs = 1
          AND (@CustomerNo IS NULL OR x.CustomerNo = @CustomerNo)
          AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N''))
            = UPPER(REPLACE(REPLACE(@CustomerPartNo, N'-', N''), N' ', N''));

        IF @RefCount > 0
        BEGIN
            SELECT @PartCount = COUNT(DISTINCT ip.PartNo),
                   @PartNo = MIN(ip.PartNo),
                   @CatalogCount = COUNT(DISTINCT sp.CatalogNo),
                   @CatalogNo = MIN(sp.CatalogNo),
                   @CustomerCount = COUNT(DISTINCT x.CustomerNo),
                   @ResolvedCustomerNo = MIN(x.CustomerNo)
            FROM IFS.FVN_SalesPartCrossReference AS x
            JOIN IFS.FVN_SalesPart AS sp
              ON sp.SiteCode = x.SiteCode AND sp.CatalogNo = x.CatalogNo AND sp.IsPresentInIfs = 1
            JOIN IFS.FVN_InventoryPart AS ip
              ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
            WHERE x.SiteCode = @SiteCode AND x.IsPresentInIfs = 1
              AND (@CustomerNo IS NULL OR x.CustomerNo = @CustomerNo)
              AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N''))
                = UPPER(REPLACE(REPLACE(@CustomerPartNo, N'-', N''), N' ', N''));

            IF @PartCount <> 1 SET @PartNo = NULL;
            IF @CatalogCount <> 1 SET @CatalogNo = NULL;
            IF @CustomerCount <> 1 SET @ResolvedCustomerNo = NULL;
            IF @PartNo IS NOT NULL SET @PartSource = 'CROSS_REF';
        END
        ELSE
        BEGIN
            /* DIRECT_INVENTORY is permitted only when no active cross reference exists for this Site/customer/code. */
            SELECT @PartCount = COUNT(*), @PartNo = MIN(ip.PartNo)
            FROM IFS.FVN_InventoryPart AS ip
            WHERE ip.SiteCode = @SiteCode
              AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(ip.PartNo)), N'-', N''), N' ', N''))
                = UPPER(REPLACE(REPLACE(@CustomerPartNo, N'-', N''), N' ', N''));
            IF @PartCount = 1 SET @PartSource = 'DIRECT_INVENTORY';
            ELSE SET @PartNo = NULL;
        END
    END

    UPDATE u
       SET CustomerPartNo = @CustomerPartNo,
           CustomerCode = COALESCE(u.CustomerCode, @ResolvedCustomerNo),
           CatalogNo = @CatalogNo,
           PartNo = @PartNo,
           PartSource = @PartSource,
           MaterialLotId = CASE WHEN @PartNo IS NULL OR ISNULL(u.PartNo, N'') <> ISNULL(@PartNo, N'')
                                THEN NULL ELSE u.MaterialLotId END
    FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
    WHERE u.SiteCode = @SiteCode AND u.DeliveryRowId = @DeliveryRowId;
END;
GO

IF OBJECT_ID(N'dbo.tr_FVN_LUUPHIEUGIAOHANG_ResolvePartKeys', N'TR') IS NOT NULL
    DROP TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_ResolvePartKeys;
GO
CREATE TRIGGER dbo.tr_FVN_LUUPHIEUGIAOHANG_ResolvePartKeys
ON dbo.FVN_LUUPHIEUGIAOHANG
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF TRIGGER_NESTLEVEL() > 1 RETURN;
    IF NOT (UPDATE(SiteCode) OR UPDATE(MAHANG) OR UPDATE(CustomerCode) OR UPDATE(LOT)) RETURN;

    DECLARE @SiteCode nvarchar(30), @DeliveryRowId bigint, @Lot nvarchar(500);
    DECLARE rowsToResolve CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.SiteCode, i.DeliveryRowId, ISNULL(i.LOT, N'')
        FROM inserted AS i
        WHERE NULLIF(LTRIM(RTRIM(i.SiteCode)), N'') IS NOT NULL
          AND i.DeliveryRowId IS NOT NULL;
    OPEN rowsToResolve;
    FETCH NEXT FROM rowsToResolve INTO @SiteCode, @DeliveryRowId, @Lot;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        EXEC MES.usp_FVN_DeliveryPartKey_Resolve @SiteCode = @SiteCode, @DeliveryRowId = @DeliveryRowId;
        IF NULLIF(LTRIM(RTRIM(@Lot)), N'') IS NOT NULL
            EXEC MES.usp_FVN_DeliveryLot_Resolve @SiteCode = @SiteCode, @DeliveryRowId = @DeliveryRowId, @ReturnWarnings = 0;
        FETCH NEXT FROM rowsToResolve INTO @SiteCode, @DeliveryRowId, @Lot;
    END;
    CLOSE rowsToResolve;
    DEALLOCATE rowsToResolve;
END;
GO

/* Correct all existing saved rows, including rows whose previous migration-100 resolver preserved a stale PartNo. */
DECLARE @site nvarchar(30), @rowId bigint, @lot nvarchar(500);
DECLARE savedRows CURSOR LOCAL FAST_FORWARD FOR
    SELECT SiteCode, DeliveryRowId, ISNULL(LOT, N'')
    FROM dbo.FVN_LUUPHIEUGIAOHANG
    WHERE NULLIF(LTRIM(RTRIM(MAHANG)), N'') IS NOT NULL;
OPEN savedRows;
FETCH NEXT FROM savedRows INTO @site, @rowId, @lot;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC MES.usp_FVN_DeliveryPartKey_Resolve @SiteCode = @site, @DeliveryRowId = @rowId;
    IF NULLIF(LTRIM(RTRIM(@lot)), N'') IS NOT NULL
        EXEC MES.usp_FVN_DeliveryLot_Resolve @SiteCode = @site, @DeliveryRowId = @rowId, @ReturnWarnings = 0;
    FETCH NEXT FROM savedRows INTO @site, @rowId, @lot;
END;
CLOSE savedRows;
DEALLOCATE savedRows;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '105')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('105', N'Automatically resolve saved delivery customer/catalog/factory part keys; clear stale ambiguous keys');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '105';
GO
