/*
 Migration 129: MaterialLotId - the ONE standard way to create / resolve a MES LOT (MES.FVN_MaterialLot).

 Rule: a LOT is identified by (SiteCode, PartNo, LotNo); MaterialLotId is its canonical number. A LOT is created ONCE, when the lot is born
 (component PO release / pack labels = RAW, production = WIP/FG, receiving of a lot that has no MES row = FG), and every other table only
 REFERENCES it by the composite foreign key (SiteCode, PartNo, MaterialLotId). LotNo text is input to be resolved, never a join key by itself.

 Adds (no table is altered, nothing is deleted, no existing procedure is changed):
   * MES.usp_FVN_MaterialLot_Ensure   get-or-create under UPDLOCK/HOLDLOCK: Site must be active, PartNo must be an IFS part of the Site, LotType in
                                      RAW/WIP/FG/PACK, an existing lot of another LotType is refused (53476) unless @EnforceLotType = 0.
                                      Joins the caller's transaction (own transaction only when none is open). Errors 53470-53476.
   * dbo.ufn_FVN_ResolveMaterialLotId exact (SiteCode, PartNo, LotNo); with @AllowLegacyKey = 1 also the 20/13-character legacy key, only when it
                                      maps to exactly ONE lot (same rule as 095/106). Otherwise NULL - nothing is guessed.
   * dbo.usp_FVN_MaterialLotId_Backfill  report (default) or fill (@Apply = 1) MaterialLotId of the PCTP tables that still hold NULL. Tables whose
                                      writers do not fill SiteCode/PartNo yet are only reported. Result 1 = counts per table, Result 2 = LOTs that
                                      could not be resolved (no MES lot / ambiguous). Safe to re-run; batches of 5000.
 Not changed on purpose: usp_FVN_ComponentPO_Release (031/061), usp_FVN_ComponentReceipt_Post (032) and the production-lot creation (034) already create
 the lot in the same transaction with the right LotType; their inline INSERTs follow the same rule as this procedure.
 SQL Server 2016 (no CREATE OR ALTER: drop + create). Apply after 128, BEFORE the matching PCTP build.
 Rollback: DROP PROCEDURE dbo.usp_FVN_MaterialLotId_Backfill; DROP PROCEDURE MES.usp_FVN_MaterialLot_Ensure; DROP FUNCTION dbo.ufn_FVN_ResolveMaterialLotId;
           DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '129'.  (Values written by the backfill are kept: they are correct links.)
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON;
GO
DECLARE @missing nvarchar(max) = N'';
IF DB_NAME() <> N'FVN_PCTP' SET @missing += N' [database must be FVN_PCTP]';
ELSE IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL SET @missing += N' [MES.FVN_SchemaMigration]';
ELSE
BEGIN
    IF OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NULL        SET @missing += N' [MES.FVN_MaterialLot (002/013)]';
    IF OBJECT_ID(N'MES.FVN_IfsInventoryPart', N'U') IS NULL   SET @missing += N' [MES.FVN_IfsInventoryPart (001/013)]';
    IF OBJECT_ID(N'dbo.FVN_PCTPSite', N'U') IS NULL           SET @missing += N' [dbo.FVN_PCTPSite (014)]';
END
IF @missing <> N''
BEGIN
    DECLARE @msg nvarchar(2000) = N'Migration 129 prerequisites missing:' + @missing + N'. Nothing was changed. Run 05_MES/Diagnostics/094_PrerequisiteCheck.sql and apply the missing migrations first.';
    RAISERROR(@msg, 16, 1);
    SET NOEXEC ON;
END
GO
IF OBJECT_ID(N'dbo.ufn_FVN_ResolveMaterialLotId', N'FN') IS NOT NULL DROP FUNCTION dbo.ufn_FVN_ResolveMaterialLotId;
GO
EXEC(N'CREATE FUNCTION dbo.ufn_FVN_ResolveMaterialLotId
(
    @SiteCode nvarchar(30), @PartNo nvarchar(100), @LotNo nvarchar(400), @AllowLegacyKey bit
)
RETURNS bigint
AS
BEGIN
    DECLARE @Site nvarchar(30) = LTRIM(RTRIM(@SiteCode)),
            @Part nvarchar(100) = LTRIM(RTRIM(@PartNo)),
            @Lot nvarchar(400) = LTRIM(RTRIM(@LotNo)),
            @Id bigint, @Cnt int, @KeyLen int;

    IF @Site IS NULL OR @Site = N'''' OR @Part IS NULL OR @Part = N'''' OR @Lot IS NULL OR @Lot = N''''
        RETURN NULL;

    SELECT @Id = MaterialLotId
    FROM MES.FVN_MaterialLot
    WHERE SiteCode = @Site AND PartNo = @Part AND LotNo = @Lot;
    IF @Id IS NOT NULL RETURN @Id;

    /* Legacy key (same rule as 095/106): 20 characters = full LOT, else 13 characters. Accepted only when it maps to ONE lot. */
    IF ISNULL(@AllowLegacyKey, 0) = 1
    BEGIN
        SET @KeyLen = CASE WHEN LEN(@Lot) >= 20 THEN 20 WHEN LEN(@Lot) >= 13 THEN 13 ELSE 0 END;
        IF @KeyLen > 0
        BEGIN
            SELECT @Cnt = COUNT(*), @Id = MIN(MaterialLotId)
            FROM MES.FVN_MaterialLot
            WHERE SiteCode = @Site AND PartNo = @Part AND LEFT(LotNo, @KeyLen) = LEFT(@Lot, @KeyLen);
            IF @Cnt = 1 RETURN @Id;
        END;
    END;
    RETURN NULL;
END
');
GO
IF OBJECT_ID(N'MES.usp_FVN_MaterialLot_Ensure', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_MaterialLot_Ensure;
GO
EXEC(N'CREATE PROCEDURE MES.usp_FVN_MaterialLot_Ensure
    @SiteCode        nvarchar(30),
    @PartNo          nvarchar(100),
    @LotNo           nvarchar(120),
    @LotType         varchar(12),
    @LotStatus       varchar(20)   = NULL,
    @ManufacturedDate date         = NULL,
    @SupplierLotNo   nvarchar(120) = NULL,
    @SupplierCode    nvarchar(60)  = NULL,
    @ParentLotId     bigint        = NULL,
    @SourceSystem    varchar(20)   = ''MES'',
    @SourceReference nvarchar(200) = NULL,
    @EnforceLotType  bit           = 1,
    @MaterialLotId   bigint        = NULL OUTPUT,
    @WasCreated      bit           = 0 OUTPUT,
    @ReturnResult    bit           = 0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    SET @SiteCode = LTRIM(RTRIM(@SiteCode)); SET @PartNo = LTRIM(RTRIM(@PartNo)); SET @LotNo = LTRIM(RTRIM(@LotNo));
    SET @WasCreated = 0; SET @MaterialLotId = NULL;

    IF @SiteCode IS NULL OR NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 53470, N''MES.usp_FVN_MaterialLot_Ensure: SiteCode is not an active PCTP site.'', 1;
    IF @PartNo IS NULL OR @PartNo = N''''
        THROW 53471, N''MES.usp_FVN_MaterialLot_Ensure: PartNo is required.'', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_IfsInventoryPart WHERE SiteCode = @SiteCode AND PartNo = @PartNo)
        THROW 53472, N''MES.usp_FVN_MaterialLot_Ensure: PartNo is not an IFS part of this Site (a LOT is identified by SiteCode + PartNo + LotNo).'', 1;
    IF @LotNo IS NULL OR @LotNo = N''''
        THROW 53473, N''MES.usp_FVN_MaterialLot_Ensure: LotNo is required.'', 1;
    IF @LotType IS NULL OR @LotType NOT IN (''RAW'', ''WIP'', ''FG'', ''PACK'')
        THROW 53474, N''MES.usp_FVN_MaterialLot_Ensure: LotType must be RAW, WIP, FG or PACK.'', 1;
    IF @ParentLotId IS NOT NULL AND NOT EXISTS (SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId = @ParentLotId AND SiteCode = @SiteCode)
        THROW 53475, N''MES.usp_FVN_MaterialLot_Ensure: ParentLotId does not exist in this Site.'', 1;

    SET @LotStatus = ISNULL(@LotStatus, CASE WHEN @LotType = ''RAW'' THEN ''BLOCKED'' ELSE ''AVAILABLE'' END);

    DECLARE @OwnTran bit = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END, @ExistingType varchar(12);
    IF @OwnTran = 1 BEGIN TRANSACTION;

    SELECT @MaterialLotId = MaterialLotId, @ExistingType = LotType
    FROM MES.FVN_MaterialLot WITH (UPDLOCK, HOLDLOCK)
    WHERE SiteCode = @SiteCode AND PartNo = @PartNo AND LotNo = @LotNo;

    IF @MaterialLotId IS NULL
    BEGIN
        INSERT MES.FVN_MaterialLot (SiteCode, PartNo, LotNo, LotType, SupplierLotNo, SupplierCode, ManufacturedDate,
                                    LotStatus, ParentLotId, SourceSystem, SourceReference)
        VALUES (@SiteCode, @PartNo, @LotNo, @LotType, @SupplierLotNo, @SupplierCode, @ManufacturedDate,
                @LotStatus, @ParentLotId, @SourceSystem, @SourceReference);
        SET @MaterialLotId = SCOPE_IDENTITY();
        SET @WasCreated = 1;
    END
    ELSE IF @EnforceLotType = 1 AND @ExistingType <> @LotType
    BEGIN
        IF @OwnTran = 1 ROLLBACK TRANSACTION;
        THROW 53476, N''MES.usp_FVN_MaterialLot_Ensure: the LOT already exists with a different LotType.'', 1;
    END;

    IF @OwnTran = 1 COMMIT TRANSACTION;
    IF @ReturnResult = 1 SELECT @MaterialLotId AS MaterialLotId, @WasCreated AS WasCreated;
END
');
GO
IF OBJECT_ID(N'dbo.usp_FVN_MaterialLotId_Backfill', N'P') IS NOT NULL DROP PROCEDURE dbo.usp_FVN_MaterialLotId_Backfill;
GO
EXEC(N'CREATE PROCEDURE dbo.usp_FVN_MaterialLotId_Backfill
    @SiteCode nvarchar(30) = NULL,   -- NULL = every Site
    @Apply    bit          = 0       -- 0 = report only (default), 1 = fill MaterialLotId where exactly ONE lot matches
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;

    DECLARE @T TABLE (Seq int IDENTITY(1,1), TableName sysname, SiteCol sysname, PartExpr nvarchar(200), LotCol sysname, ApplyAllowed bit);
    /* PartExpr = the part column(s) that the FK (SiteCode, Part, MaterialLotId) of the table uses. ApplyAllowed = 0 where the writers do not
       fill SiteCode/PartNo reliably yet: those tables are only reported. */
    INSERT @T (TableName, SiteCol, PartExpr, LotCol, ApplyAllowed) VALUES
     (N''FVN_STOCKTP'',                  N''SiteCode'', N''PART'',                       N''LOT'',        1),
     (N''FVN_SlotLot'',                  N''SiteCode'', N''ItemCode'',                   N''LotNo'',      1),
     (N''FVN_StockHistory'',             N''SiteCode'', N''ItemCode'',                   N''LotNo'',      1),
     (N''FVN_StockLotAdjustmentHistory'',N''SiteCode'', N''ItemCode'',                   N''LotNo'',      1),
     (N''FVN_HangChoGiao'',              N''SiteCode'', N''COALESCE(PartNo, MaHang)'',   N''LotGoc'',     1),
     (N''FVN_HangChoGiaoPickDetail'',    N''SiteCode'', N''COALESCE(PartNo, ItemCode)'', N''LotNo'',      1),
     (N''FVN_InspectionLog'',            N''SiteCode'', N''COALESCE(PartNo, ItemCode)'', N''LotNoTong'',  0),
     (N''FVN_PCTPQuarantineReleaseAudit'',N''SiteCode'',N''PartNo'',                     N''LotNo'',      0),
     (N''FVN_PhieuXuLyBatThuongAffectedLot'',N''SiteCode'',N''PartNo'',                  N''LotNo'',      0),
     (N''FVN_PXLB_CompensationMovement'',N''SiteCode'', N''PartNo'',                     N''LotNo'',      0),
     (N''FVN_PXLB_ReworkMovement'',      N''SiteCode'', N''PartNo'',                     N''LotNo'',      0),
     (N''FVN_TraHangQTChungXuat'',       N''SiteCode'', N''COALESCE(PartNo, MaHang)'',   N''LotXuat'',    0),
     (N''FVN_TraHangQTChungGiao'',       N''SiteCode'', N''COALESCE(PartNo, MaHang)'',   N''LotGiao'',    0),
     (N''FVN_TraHangQTChungNhapNG'',     N''SiteCode'', N''COALESCE(PartNo, MaHang)'',   N''LotNhapLai'', 0);

    CREATE TABLE #Result (TableName sysname, NullRows int, Resolvable int, Unresolved int, Updated int, ApplyAllowed bit, Note nvarchar(200));
    CREATE TABLE #Unresolved (TableName sysname, SiteCode nvarchar(30), PartNo nvarchar(100), LotNo nvarchar(400), Cnt int);

    DECLARE @i int = 1, @n int = (SELECT COUNT(*) FROM @T), @tbl sysname, @sc sysname, @pe nvarchar(200), @lc sysname, @ap bit,
            @sql nvarchar(max), @nullRows int, @res int, @upd int;

    WHILE @i <= @n
    BEGIN
        SELECT @tbl = TableName, @sc = SiteCol, @pe = PartExpr, @lc = LotCol, @ap = ApplyAllowed FROM @T WHERE Seq = @i;
        SET @i += 1;

        IF OBJECT_ID(N''dbo.'' + QUOTENAME(@tbl), N''U'') IS NULL OR COL_LENGTH(N''dbo.'' + @tbl, N''MaterialLotId'') IS NULL
        BEGIN
            INSERT #Result VALUES (@tbl, 0, 0, 0, 0, @ap, N''table or MaterialLotId column not found''); CONTINUE;
        END;

        SET @sql = N''
SELECT @nullRows = COUNT(*),
       @res = SUM(CASE WHEN x.Id IS NOT NULL THEN 1 ELSE 0 END)
FROM dbo.'' + QUOTENAME(@tbl) + N'' AS t
CROSS APPLY (SELECT dbo.ufn_FVN_ResolveMaterialLotId(t.'' + QUOTENAME(@sc) + N'', '' + @pe + N'', t.'' + QUOTENAME(@lc) + N'', 1) AS Id) AS x
WHERE t.MaterialLotId IS NULL AND NULLIF(LTRIM(RTRIM(t.'' + QUOTENAME(@lc) + N'')), N'''''''') IS NOT NULL
  AND (@SiteCode IS NULL OR t.'' + QUOTENAME(@sc) + N'' = @SiteCode);'';
        EXEC sp_executesql @sql, N''@SiteCode nvarchar(30), @nullRows int OUTPUT, @res int OUTPUT'', @SiteCode, @nullRows OUTPUT, @res OUTPUT;
        SET @nullRows = ISNULL(@nullRows, 0); SET @res = ISNULL(@res, 0); SET @upd = 0;

        IF @Apply = 1 AND @ap = 1 AND @res > 0
        BEGIN
            SET @sql = N''
DECLARE @rows int = 1;
WHILE @rows > 0
BEGIN
    UPDATE TOP (5000) t SET MaterialLotId = x.Id
    FROM dbo.'' + QUOTENAME(@tbl) + N'' AS t
    CROSS APPLY (SELECT dbo.ufn_FVN_ResolveMaterialLotId(t.'' + QUOTENAME(@sc) + N'', '' + @pe + N'', t.'' + QUOTENAME(@lc) + N'', 1) AS Id) AS x
    WHERE t.MaterialLotId IS NULL AND x.Id IS NOT NULL
      AND (@SiteCode IS NULL OR t.'' + QUOTENAME(@sc) + N'' = @SiteCode);
    SET @rows = @@ROWCOUNT; SET @upd += @rows;
END;'';
            EXEC sp_executesql @sql, N''@SiteCode nvarchar(30), @upd int OUTPUT'', @SiteCode, @upd OUTPUT;
        END;

        SET @sql = N''
INSERT #Unresolved (TableName, SiteCode, PartNo, LotNo, Cnt)
SELECT TOP (200) @tbl, t.'' + QUOTENAME(@sc) + N'', '' + @pe + N'', t.'' + QUOTENAME(@lc) + N'', COUNT(*)
FROM dbo.'' + QUOTENAME(@tbl) + N'' AS t
WHERE t.MaterialLotId IS NULL AND NULLIF(LTRIM(RTRIM(t.'' + QUOTENAME(@lc) + N'')), N'''''''') IS NOT NULL
  AND (@SiteCode IS NULL OR t.'' + QUOTENAME(@sc) + N'' = @SiteCode)
  AND dbo.ufn_FVN_ResolveMaterialLotId(t.'' + QUOTENAME(@sc) + N'', '' + @pe + N'', t.'' + QUOTENAME(@lc) + N'', 1) IS NULL
GROUP BY t.'' + QUOTENAME(@sc) + N'', '' + @pe + N'', t.'' + QUOTENAME(@lc) + N''
ORDER BY COUNT(*) DESC;'';
        EXEC sp_executesql @sql, N''@tbl sysname, @SiteCode nvarchar(30)'', @tbl, @SiteCode;

        INSERT #Result VALUES (@tbl, @nullRows, @res, @nullRows - @res, @upd, @ap,
            CASE WHEN @ap = 0 THEN N''report only: writers do not fill SiteCode/PartNo yet'' ELSE NULL END);
    END;

    SELECT TableName, NullRows, Resolvable, Unresolved, Updated, ApplyAllowed, Note FROM #Result ORDER BY Unresolved DESC, TableName;
    SELECT TableName, SiteCode, PartNo, LotNo, Cnt AS RowCountNoLot FROM #Unresolved ORDER BY Cnt DESC, TableName;
END
');
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '129')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName) VALUES ('129', N'MaterialLotId standard: Ensure, Resolve, Backfill');
GO
SELECT MigrationVersion FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '129';
GO
SET NOEXEC OFF;
GO
