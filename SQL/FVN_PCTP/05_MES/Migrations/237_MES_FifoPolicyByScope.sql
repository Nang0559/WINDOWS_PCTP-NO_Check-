/*
 Migration 237: FIFO switch by scope (Site / Area / Location / Part) for COMPONENT issue.
   Most specific rule wins:
     1 Part + Location   2 Part + Area   3 Part (dbo.FVN_ItemFifoConfig, unchanged, also used by FG delivery)
     4 Location          5 Area          6 Site          no rule = not enforced (236).
   The scope only decides WHETHER FIFO is checked. The LOTs compared stay the whole PART area stock of the part, as before.
   A Location rule applies when the carton is taken from a slot of that Location.
   Finished-goods delivery still reads level 3 only. WIP consumption (usp_FVN_ProductionMaterial_ConsumeHandlingUnit) is not changed.
 Apply after 236. SQL Server 2016 compatible. Re-runnable. Stock is never written.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61670, 'Migration 237 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '236')
    THROW 61671, 'Migration 236 must be applied before 237.', 1;
IF OBJECT_ID(N'dbo.usp_FVN_ItemFifoConfig_Upsert', N'P') IS NULL
    THROW 61672, 'dbo.usp_FVN_ItemFifoConfig_Upsert (migration 021) is missing.', 1;
IF OBJECT_ID(N'MES.vw_FVN_LocationArea', N'V') IS NULL
    THROW 61673, 'MES.vw_FVN_LocationArea (migration 096) is missing.', 1;
GO

IF OBJECT_ID(N'dbo.FVN_FifoPolicy', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_FifoPolicy
    (
        FifoPolicyId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_FifoPolicy PRIMARY KEY,
        SiteCode     nvarchar(30)  NOT NULL,
        AreaCode     varchar(8)    NULL,
        LocationNo   nvarchar(100) NULL,
        PartNo       nvarchar(100) NULL,
        EnforceFifo  bit           NOT NULL,
        UpdatedAt    datetime      NOT NULL,
        UpdatedBy    nvarchar(50)  NOT NULL,
        CONSTRAINT FK_FVN_FifoPolicy_Site FOREIGN KEY (SiteCode) REFERENCES dbo.FVN_PCTPSite (SiteCode),
        CONSTRAINT CK_FVN_FifoPolicy_Area CHECK (AreaCode IS NULL OR AreaCode IN ('PART','WIP','FG')),
        CONSTRAINT CK_FVN_FifoPolicy_AreaOrLocation CHECK (AreaCode IS NULL OR LocationNo IS NULL),
        /* Part only = level 3, kept in dbo.FVN_ItemFifoConfig */
        CONSTRAINT CK_FVN_FifoPolicy_NotPartOnly CHECK (PartNo IS NULL OR AreaCode IS NOT NULL OR LocationNo IS NOT NULL)
    );
    CREATE UNIQUE INDEX UX_FVN_FifoPolicy_Scope ON dbo.FVN_FifoPolicy (SiteCode, AreaCode, LocationNo, PartNo);
END;
GO
IF OBJECT_ID(N'dbo.FVN_FifoPolicy_History', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_FifoPolicy_History
    (
        Id             int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_FifoPolicy_History PRIMARY KEY,
        SiteCode       nvarchar(30)  NOT NULL,
        AreaCode       varchar(8)    NULL,
        LocationNo     nvarchar(100) NULL,
        PartNo         nvarchar(100) NULL,
        EnforceFifoCu  bit NULL,
        EnforceFifoMoi bit NULL,          /* NULL = rule deleted */
        ThoiGian       datetime NOT NULL,
        NguoiThucHien  nvarchar(50) NOT NULL
    );
END;
GO

IF OBJECT_ID(N'dbo.ufn_FVN_FifoDecision', N'IF') IS NULL
    EXEC(N'CREATE FUNCTION dbo.ufn_FVN_FifoDecision() RETURNS TABLE AS RETURN SELECT 1 AS X;');
GO
/* One row (the winning rule) or no row (nothing configured = not enforced). */
ALTER FUNCTION dbo.ufn_FVN_FifoDecision
    (@SiteCode nvarchar(30), @AreaCode varchar(8), @LocationNo nvarchar(100), @PartNo nvarchar(100))
RETURNS TABLE
AS
RETURN
    SELECT TOP (1) x.RuleLevel, x.EnforceFifo
    FROM
    (
        SELECT CASE WHEN p.PartNo IS NOT NULL AND p.LocationNo IS NOT NULL THEN 1
                    WHEN p.PartNo IS NOT NULL THEN 2
                    WHEN p.LocationNo IS NOT NULL THEN 4
                    WHEN p.AreaCode IS NOT NULL THEN 5
                    ELSE 6 END AS RuleLevel,
               p.EnforceFifo
        FROM dbo.FVN_FifoPolicy p
        WHERE p.SiteCode = @SiteCode
          AND (p.PartNo IS NULL OR p.PartNo = @PartNo)
          AND (p.LocationNo IS NULL OR p.LocationNo = @LocationNo)
          AND (p.AreaCode IS NULL OR p.AreaCode = @AreaCode)
        UNION ALL
        SELECT 3, c.EnforceFifo
        FROM dbo.FVN_ItemFifoConfig c
        WHERE c.SiteCode = @SiteCode AND c.PartNo = @PartNo
    ) x
    ORDER BY x.RuleLevel;
GO

/* ==================== Screen procedures ==================== */
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_List', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_List;
GO
CREATE PROCEDURE dbo.usp_FVN_FifoPolicy_List @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT x.SiteCode, x.AreaCode, la.AreaCode AS LocationAreaCode, x.LocationNo, x.PartNo,
           i.Name AS TenHang, x.EnforceFifo, x.UpdatedAt, x.UpdatedBy
    FROM
    (
        SELECT SiteCode, AreaCode, LocationNo, PartNo, EnforceFifo, UpdatedAt, UpdatedBy
        FROM dbo.FVN_FifoPolicy WHERE SiteCode = @SiteCode
        UNION ALL
        SELECT SiteCode, NULL, NULL, PartNo, EnforceFifo, UpdatedAt, UpdatedBy
        FROM dbo.FVN_ItemFifoConfig WHERE SiteCode = @SiteCode
    ) x
    LEFT JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = x.SiteCode AND la.LocationNo = x.LocationNo AND la.AreaCount = 1
    OUTER APPLY (SELECT TOP (1) c.Name FROM dbo.vFVN_PCTP_ItemCatalog c WHERE c.Code = x.PartNo) i
    ORDER BY x.PartNo, x.LocationNo, x.AreaCode;
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_Save', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_Save;
GO
CREATE PROCEDURE dbo.usp_FVN_FifoPolicy_Save
    @SiteCode nvarchar(30), @AreaCode varchar(8) = NULL, @LocationNo nvarchar(100) = NULL, @PartNo nvarchar(100) = NULL,
    @EnforceFifo bit, @UpdatedBy nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @AreaCode = NULLIF(UPPER(LTRIM(RTRIM(@AreaCode))), '');
    SET @LocationNo = NULLIF(LTRIM(RTRIM(@LocationNo)), N'');
    SET @PartNo = NULLIF(LTRIM(RTRIM(@PartNo)), N'');
    IF @EnforceFifo IS NULL OR NULLIF(LTRIM(RTRIM(@UpdatedBy)), N'') IS NULL THROW 61674, 'EnforceFifo and UpdatedBy are required.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 61675, 'PCTP site is not registered or inactive.', 1;
    IF @AreaCode IS NOT NULL AND @LocationNo IS NOT NULL THROW 61676, 'Choose either an Area or a Location.', 1;

    IF @PartNo IS NOT NULL AND @AreaCode IS NULL AND @LocationNo IS NULL
    BEGIN
        EXEC dbo.usp_FVN_ItemFifoConfig_Upsert @SiteCode = @SiteCode, @PartNo = @PartNo, @EnforceFifo = @EnforceFifo, @UpdatedBy = @UpdatedBy;
        RETURN;
    END;

    IF @LocationNo IS NOT NULL AND NOT EXISTS
        (SELECT 1 FROM MES.vw_FVN_LocationArea WHERE SiteCode = @SiteCode AND LocationNo = @LocationNo AND AreaCount = 1)
        THROW 61677, 'Location is not mapped to exactly one Area in this Site.', 1;
    IF @PartNo IS NOT NULL AND NOT EXISTS (SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode = @SiteCode AND PartNo = @PartNo)
        THROW 61678, 'PartNo does not exist in IFS for the supplied SiteCode.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Id int, @Old bit;
        SELECT @Id = FifoPolicyId, @Old = EnforceFifo
        FROM dbo.FVN_FifoPolicy WITH (UPDLOCK, HOLDLOCK)
        WHERE SiteCode = @SiteCode AND ISNULL(AreaCode,'') = ISNULL(@AreaCode,'')
          AND ISNULL(LocationNo,N'') = ISNULL(@LocationNo,N'') AND ISNULL(PartNo,N'') = ISNULL(@PartNo,N'');
        IF @Id IS NULL OR @Old <> @EnforceFifo
        BEGIN
            IF @Id IS NULL
                INSERT dbo.FVN_FifoPolicy (SiteCode, AreaCode, LocationNo, PartNo, EnforceFifo, UpdatedAt, UpdatedBy)
                VALUES (@SiteCode, @AreaCode, @LocationNo, @PartNo, @EnforceFifo, GETDATE(), @UpdatedBy);
            ELSE
                UPDATE dbo.FVN_FifoPolicy SET EnforceFifo = @EnforceFifo, UpdatedAt = GETDATE(), UpdatedBy = @UpdatedBy WHERE FifoPolicyId = @Id;
            INSERT dbo.FVN_FifoPolicy_History (SiteCode, AreaCode, LocationNo, PartNo, EnforceFifoCu, EnforceFifoMoi, ThoiGian, NguoiThucHien)
            VALUES (@SiteCode, @AreaCode, @LocationNo, @PartNo, @Old, @EnforceFifo, GETDATE(), @UpdatedBy);
        END;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_Delete', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_Delete;
GO
CREATE PROCEDURE dbo.usp_FVN_FifoPolicy_Delete
    @SiteCode nvarchar(30), @AreaCode varchar(8) = NULL, @LocationNo nvarchar(100) = NULL, @PartNo nvarchar(100) = NULL,
    @UpdatedBy nvarchar(50)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @AreaCode = NULLIF(LTRIM(RTRIM(@AreaCode)), '');
    SET @LocationNo = NULLIF(LTRIM(RTRIM(@LocationNo)), N'');
    SET @PartNo = NULLIF(LTRIM(RTRIM(@PartNo)), N'');
    BEGIN TRY
        BEGIN TRANSACTION;
        IF @PartNo IS NOT NULL AND @AreaCode IS NULL AND @LocationNo IS NULL
        BEGIN
            DECLARE @DeletedPart TABLE (EnforceFifo bit);
            DELETE dbo.FVN_ItemFifoConfig OUTPUT deleted.EnforceFifo INTO @DeletedPart WHERE SiteCode = @SiteCode AND PartNo = @PartNo;
            INSERT dbo.FVN_ItemFifoConfig_History (SiteCode, PartNo, EnforceFifoCu, EnforceFifoMoi, ThoiGian, NguoiThucHien)
            SELECT @SiteCode, @PartNo, EnforceFifo, 0, GETDATE(), @UpdatedBy FROM @DeletedPart;
        END
        ELSE
        BEGIN
            DECLARE @Deleted TABLE (EnforceFifo bit);
            DELETE dbo.FVN_FifoPolicy OUTPUT deleted.EnforceFifo INTO @Deleted
            WHERE SiteCode = @SiteCode AND ISNULL(AreaCode,'') = ISNULL(@AreaCode,'')
              AND ISNULL(LocationNo,N'') = ISNULL(@LocationNo,N'') AND ISNULL(PartNo,N'') = ISNULL(@PartNo,N'');
            INSERT dbo.FVN_FifoPolicy_History (SiteCode, AreaCode, LocationNo, PartNo, EnforceFifoCu, EnforceFifoMoi, ThoiGian, NguoiThucHien)
            SELECT @SiteCode, @AreaCode, @LocationNo, @PartNo, EnforceFifo, NULL, GETDATE(), @UpdatedBy FROM @Deleted;
        END;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_History', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_History;
GO
CREATE PROCEDURE dbo.usp_FVN_FifoPolicy_History @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT TOP (1000) *
    FROM
    (
        SELECT ThoiGian, AreaCode, LocationNo, PartNo, EnforceFifoCu, EnforceFifoMoi, NguoiThucHien
        FROM dbo.FVN_FifoPolicy_History WHERE SiteCode = @SiteCode
        UNION ALL
        SELECT ThoiGian, NULL, NULL, PartNo, EnforceFifoCu, EnforceFifoMoi, NguoiThucHien
        FROM dbo.FVN_ItemFifoConfig_History WHERE SiteCode = @SiteCode
    ) h
    ORDER BY h.ThoiGian DESC;
END;
GO
IF OBJECT_ID(N'dbo.usp_FVN_FifoPolicy_Check', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_FifoPolicy_Check;
GO
CREATE PROCEDURE dbo.usp_FVN_FifoPolicy_Check @SiteCode nvarchar(30), @LocationNo nvarchar(100), @PartNo nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Area varchar(8) =
        (SELECT TOP (1) AreaCode FROM MES.vw_FVN_LocationArea WHERE SiteCode = @SiteCode AND LocationNo = @LocationNo AND AreaCount = 1);
    SELECT @Area AS AreaCode, d.RuleLevel, d.EnforceFifo
    FROM (SELECT 1 AS One) one
    OUTER APPLY dbo.ufn_FVN_FifoDecision(@SiteCode, @Area, @LocationNo, @PartNo) d;
END;
GO

/* ==================== Guards: exact single-occurrence text patches of the 236 definitions ==================== */
DECLARE @def nvarchar(max), @at int,
        @old nvarchar(max) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)',
        @new nvarchar(max) = N' AND EXISTS(SELECT 1 FROM (SELECT MAX(sm.LocationNo) AS LocationNo FROM dbo.FVN_SlotMesLocation sm WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@FromSlotId AND sm.IsPrimary=1 AND sm.IsActive=1) loc CROSS APPLY dbo.ufn_FVN_FifoDecision(@SiteCode,''PART'',loc.LocationNo,@PartNo) fd WHERE fd.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
IF CHARINDEX(N'ufn_FVN_FifoDecision', @def) = 0
BEGIN
    IF CHARINDEX(@old, @def) = 0 OR CHARINDEX(@old, @def, CHARINDEX(@old, @def) + 1) > 0
        THROW 61679, 'PostHandlingUnit does not contain exactly one 236 FIFO switch.', 1;
    SET @def = REPLACE(@def, @old, @new);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61680, 'Cannot locate CREATE in PostHandlingUnit definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO
DECLARE @def nvarchar(max), @at int,
        @old nvarchar(max) = N' AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@Site AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)',
        @new nvarchar(max) = N' AND EXISTS(SELECT 1 FROM (SELECT MAX(sm.LocationNo) AS LocationNo FROM dbo.FVN_SlotMesLocation sm WHERE sm.SiteCode=@Site AND sm.SlotId=@FromSlotId AND sm.IsPrimary=1 AND sm.IsActive=1) loc CROSS APPLY dbo.ufn_FVN_FifoDecision(@Site,''PART'',loc.LocationNo,@PartNo) fd WHERE fd.EnforceFifo=1)';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_WhVoucher_PostCarton'));
IF CHARINDEX(N'ufn_FVN_FifoDecision', @def) = 0
BEGIN
    IF CHARINDEX(@old, @def) = 0 OR CHARINDEX(@old, @def, CHARINDEX(@old, @def) + 1) > 0
        THROW 61681, 'usp_FVN_WhVoucher_PostCarton does not contain exactly one 236 FIFO switch.', 1;
    SET @def = REPLACE(@def, @old, @new);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61682, 'Cannot locate CREATE in usp_FVN_WhVoucher_PostCarton definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO
/* Candidates: EnforceFifo per carton, at the PART location the carton would be issued from (same choice as ResolveHandlingUnit). */
DECLARE @def nvarchar(max), @at int,
        @col nvarchar(200) = N'ISNULL(fc.EnforceFifo,0) AS EnforceFifo',
        @join nvarchar(300) = N'LEFT JOIN dbo.FVN_ItemFifoConfig fc ON fc.SiteCode=b.SiteCode AND fc.PartNo=b.PartNo',
        @apply nvarchar(max) = N'OUTER APPLY
    (
        SELECT TOP (1) sm.LocationNo
        FROM MES.FVN_InventoryBalance ib
        JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=ib.SiteCode AND la.LocationNo=ib.LocationNo AND la.AreaCount=1 AND la.AreaCode=''PART''
        JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=la.SiteCode AND sm.LocationNo=ib.LocationNo AND sm.IsPrimary=1 AND sm.IsActive=1
        JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
        JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
        JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
        WHERE ib.SiteCode=b.SiteCode AND ib.PartNo=b.PartNo AND ib.MaterialLotId=b.MaterialLotId
          AND ib.StockState=''AVAILABLE'' AND ib.OnHandQty>ib.ReservedQty
        ORDER BY ib.OnHandQty-ib.ReservedQty DESC, sm.SlotId
    ) issueFrom
    OUTER APPLY dbo.ufn_FVN_FifoDecision(b.SiteCode,''PART'',issueFrom.LocationNo,b.PartNo) fifoRule';
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_ListIssueCandidates'));
IF CHARINDEX(N'ufn_FVN_FifoDecision', @def) = 0
BEGIN
    IF CHARINDEX(@col, @def) = 0 OR CHARINDEX(@join, @def) = 0
        THROW 61683, 'usp_FVN_ComponentHU_ListIssueCandidates is not the 236 version.', 1;
    SET @def = REPLACE(@def, @col, N'ISNULL(fifoRule.EnforceFifo,0) AS EnforceFifo');
    SET @def = REPLACE(@def, @join, @apply);
    SET @at = CHARINDEX(N'CREATE', @def);
    IF @at = 0 THROW 61684, 'Cannot locate CREATE in candidates definition.', 1;
    SET @def = STUFF(@def, @at, 6, N'ALTER');
    EXEC(@def);
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '237')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('237', N'FIFO policy by Site / Area / Location / Part for component issue');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '237';
GO
