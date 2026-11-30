/*
 Migration 100: delivered part keys - customer part (MAHANG) -> Cross Reference -> Sales Part (mã bán) -> Inventory Part (mã nhà máy).

 Why: dbo.FVN_LUUPHIEUGIAOHANG.MAHANG is the CUSTOMER part code (the code printed on the delivery label), but the table was keyed only
 to IFS.FVN_InventoryPart (FK_FVN_LUU_IFSPart) and migration 095 resolved PartNo by joining MAHANG straight to Inventory Part, which is
 wrong for a customer code. IFS chain (097/098): Cross Reference (CustomerNo, CatalogNo, CustomerPartNo) -> Sales Part (CatalogNo,
 InventoryPartNo) -> Inventory Part (PartNo). Cross Reference key stays (SiteCode, CustomerNo, CatalogNo): the duplicate rows seen in the
 IFS sync have the same CUSTOMER_PART_NO, so CustomerPartNo is not part of the key.

 1. dbo.FVN_LUUPHIEUGIAOHANG.CustomerCode is narrowed nvarchar(60) -> nvarchar(30) to match IFS CUSTOMER_NO (FK needs identical length).
    dbo.FVN_LUUPHIEUGIAOHANG gets CustomerPartNo, CatalogNo, PartSource (CROSS_REF / DIRECT_INVENTORY / NULL). PartNo = factory part,
    CustomerCode = IFS CUSTOMER_NO (filled only when the Cross Reference gives exactly one customer).
 2. New FKs (a NULL column skips the check, rows with unknown customer stay valid):
      FK_FVN_LUU_SalesPart (SiteCode, CatalogNo)                -> IFS.FVN_SalesPart
      FK_FVN_LUU_CrossRef  (SiteCode, CustomerCode, CatalogNo)  -> IFS.FVN_SalesPartCrossReference
    FK_FVN_LUU_IFSPart and FK_FVN_LUU_MESLot are unchanged. PartNo = SalesPart.InventoryPartNo is NOT a FK on purpose: IFS may change
    the inventory part of a sales part and the sync must not be blocked by delivered history; MES.vw_FVN_DeliveryPartKeyCheck reports it.
 3. MES.usp_FVN_DeliveryLot_Resolve (095) resolves PartNo through the chain. Never TOP 1: several different Inventory Parts for one
    customer code leave PartNo NULL (LOT status NO_PART). Legacy fallback (MAHANG is an Inventory Part) only when IFS has no Cross
    Reference for that code, marked PartSource = DIRECT_INVENTORY.
 4. MES.vw_FVN_DeliveredLot gets CustomerPartNo, CatalogNo, CustomerCode (appended at the end); MES.vw_FVN_DeliveryPartKeyCheck lists
    every delivery row with its key status: OK / DIRECT_INVENTORY / NO_CUSTOMER_PART / NO_CROSS_REF / AMBIGUOUS / PART_DIFFERS_FROM_SALES_PART.

 Apply after 095 and 097 in FVN_PCTP. Re-runnable. SQL Server 2016 SP1+.
 Rollback: ALTER TABLE dbo.FVN_LUUPHIEUGIAOHANG DROP CONSTRAINT FK_FVN_LUU_CrossRef, FK_FVN_LUU_SalesPart;
           DROP VIEW MES.vw_FVN_DeliveryPartKeyCheck; re-run 095 (proc + view); the three new columns may stay (nullable);
           DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '100';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55420, 'Migration 100 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '095')
    THROW 55421, 'Migration 095 must be applied before 100.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '097')
    THROW 55422, 'Migration 097 (IFS Sales Part / Cross Reference) must be applied before 100.', 1;
IF OBJECT_ID(N'IFS.FVN_SalesPart', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_SalesPartCrossReference', N'U') IS NULL
    THROW 55423, 'IFS.FVN_SalesPart / IFS.FVN_SalesPartCrossReference are missing (migration 097).', 1;
GO

/* ------------------------------------------------------------------ 1. columns */
IF COL_LENGTH(N'dbo.FVN_LUUPHIEUGIAOHANG', N'CustomerPartNo') IS NULL ALTER TABLE dbo.FVN_LUUPHIEUGIAOHANG ADD CustomerPartNo nvarchar(100) NULL;
IF COL_LENGTH(N'dbo.FVN_LUUPHIEUGIAOHANG', N'CatalogNo')      IS NULL ALTER TABLE dbo.FVN_LUUPHIEUGIAOHANG ADD CatalogNo nvarchar(100) NULL;
IF COL_LENGTH(N'dbo.FVN_LUUPHIEUGIAOHANG', N'PartSource')     IS NULL ALTER TABLE dbo.FVN_LUUPHIEUGIAOHANG ADD PartSource varchar(20) NULL;
GO

/* A FK needs the same type, length and scale on both sides (Msg 1753). IFS.FVN_SalesPartCrossReference.CustomerNo is nvarchar(30) (IFS CUSTOMER_NO),
   but CustomerCode was created as nvarchar(60) in 016. It holds IFS customer numbers, so it is narrowed to nvarchar(30); stops if a longer value exists.
   No index or constraint uses CustomerCode, so ALTER COLUMN is allowed. Keeps NULL. Re-runnable. */
IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG') AND name = N'CustomerCode' AND max_length = 120)  /* nvarchar(60) = 120 bytes */
BEGIN
    IF EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG WHERE LEN(CustomerCode) > 30)
        THROW 55424, 'FVN_LUUPHIEUGIAOHANG.CustomerCode has values longer than 30 characters: fix them before migration 100 (IFS CUSTOMER_NO is nvarchar(30)).', 1;
    ALTER TABLE dbo.FVN_LUUPHIEUGIAOHANG ALTER COLUMN CustomerCode nvarchar(30) NULL;
END;
GO

/* ------------------------------------------------------------------ 2. foreign keys (nothing can violate them yet: CatalogNo is NULL until the back-fill below) */
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE parent_object_id = OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG') AND name = N'FK_FVN_LUU_SalesPart')
    ALTER TABLE dbo.FVN_LUUPHIEUGIAOHANG WITH CHECK ADD CONSTRAINT FK_FVN_LUU_SalesPart
        FOREIGN KEY (SiteCode, CatalogNo) REFERENCES IFS.FVN_SalesPart (SiteCode, CatalogNo);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE parent_object_id = OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG') AND name = N'FK_FVN_LUU_CrossRef')
    ALTER TABLE dbo.FVN_LUUPHIEUGIAOHANG WITH CHECK ADD CONSTRAINT FK_FVN_LUU_CrossRef
        FOREIGN KEY (SiteCode, CustomerCode, CatalogNo) REFERENCES IFS.FVN_SalesPartCrossReference (SiteCode, CustomerNo, CatalogNo);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE object_id = OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG') AND name = N'IX_FVN_LUU_Catalog')
    CREATE INDEX IX_FVN_LUU_Catalog ON dbo.FVN_LUUPHIEUGIAOHANG (SiteCode, CatalogNo) WHERE CatalogNo IS NOT NULL;
GO

/* ------------------------------------------------------------------ 3. resolver (replaces the 095 version) */
IF OBJECT_ID(N'MES.usp_FVN_DeliveryLot_Resolve', N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryLot_Resolve AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryLot_Resolve
    @SiteCode       nvarchar(30),
    @Stt            smallint = NULL,      /* rows saved for this STT in the last @RecentMinutes (used right after a save) */
    @DeliveryRowId  bigint   = NULL,      /* exactly this row */
    @RecentMinutes  int      = 60,
    @ReturnWarnings bit      = 1          /* NULL @Stt and NULL @DeliveryRowId = every row of the Site that is not fully resolved */
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode = LTRIM(RTRIM(ISNULL(@SiteCode, N'')));
    IF @SiteCode = N'' THROW 55414, N'SiteCode là bắt buộc.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode) THROW 55415, N'Site chưa được khai báo (dbo.FVN_PCTPSite).', 1;

    CREATE TABLE #Rows (DeliveryRowId bigint NOT NULL PRIMARY KEY, PartNo nvarchar(100) NULL, Lot nvarchar(500) NOT NULL, Qty int NULL,
                        CustomerPartNo nvarchar(100) NULL, CustomerNo nvarchar(30) NULL, CatalogNo nvarchar(100) NULL, PartSource varchar(20) NULL);
    /* MAHANG = CUSTOMER part code (the code printed on the delivery label). */
    INSERT #Rows (DeliveryRowId, Lot, Qty, CustomerPartNo)
    SELECT u.DeliveryRowId, u.LOT, u.SOLUONG, NULLIF(LTRIM(RTRIM(u.MAHANG)), N'')
    FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
    WHERE u.SiteCode = @SiteCode
      AND NULLIF(LTRIM(RTRIM(u.LOT)), N'') IS NOT NULL
      AND (   (@DeliveryRowId IS NOT NULL AND u.DeliveryRowId = @DeliveryRowId)
           OR (@DeliveryRowId IS NULL AND @Stt IS NOT NULL AND u.STT = @Stt
               AND u.CreatedAtUtc >= DATEADD(MINUTE, -ABS(ISNULL(@RecentMinutes, 60)), SYSUTCDATETIME()))
           OR (@DeliveryRowId IS NULL AND @Stt IS NULL
               AND (NOT EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot d WHERE d.SiteCode = u.SiteCode AND d.DeliveryRowId = u.DeliveryRowId)
                    OR EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot d WHERE d.SiteCode = u.SiteCode AND d.DeliveryRowId = u.DeliveryRowId
                                                                                  AND d.ResolveStatus <> 'RESOLVED'))));

    /* Customer code -> Cross Reference -> Sales Part (CatalogNo) -> Inventory Part (factory PartNo).
       Codes compared without '-' and spaces, upper case (same normalization as MES.fn_FVN_DeliveryPartCheck).
       A row that already has CustomerCode is limited to that customer. Several candidates are never guessed:
       PartNo is set only when every candidate points to the same Inventory Part; CatalogNo / CustomerNo only when they are unique. */
    ;WITH cand AS
    (
        SELECT r.DeliveryRowId, x.CustomerNo, x.CatalogNo, sp.InventoryPartNo
        FROM #Rows AS r
        JOIN dbo.FVN_LUUPHIEUGIAOHANG AS u ON u.SiteCode = @SiteCode AND u.DeliveryRowId = r.DeliveryRowId
        JOIN IFS.FVN_SalesPartCrossReference AS x
          ON x.SiteCode = @SiteCode AND x.IsPresentInIfs = 1
         AND (u.CustomerCode IS NULL OR x.CustomerNo = u.CustomerCode)
         AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N'')) = UPPER(REPLACE(REPLACE(r.CustomerPartNo, N'-', N''), N' ', N''))
        JOIN IFS.FVN_SalesPart AS sp ON sp.SiteCode = x.SiteCode AND sp.CatalogNo = x.CatalogNo AND sp.IsPresentInIfs = 1
        JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = sp.SiteCode AND ip.PartNo = sp.InventoryPartNo
    ),
    agg AS
    (
        SELECT DeliveryRowId, COUNT(DISTINCT InventoryPartNo) AS Parts, MIN(InventoryPartNo) AS PartNo,
               COUNT(DISTINCT CatalogNo) AS Catalogs, MIN(CatalogNo) AS CatalogNo,
               COUNT(DISTINCT CustomerNo) AS Customers, MIN(CustomerNo) AS CustomerNo
        FROM cand GROUP BY DeliveryRowId
    )
    UPDATE r SET PartNo     = CASE WHEN a.Parts = 1 THEN a.PartNo END,
                 CatalogNo  = CASE WHEN a.Catalogs = 1 THEN a.CatalogNo END,
                 CustomerNo = CASE WHEN a.Customers = 1 THEN a.CustomerNo END,
                 PartSource = CASE WHEN a.Parts = 1 THEN 'CROSS_REF' END
    FROM #Rows AS r JOIN agg AS a ON a.DeliveryRowId = r.DeliveryRowId;

    /* Legacy fallback ONLY when IFS has no Cross Reference at all for this customer code: MAHANG is itself an Inventory Part.
       Marked PartSource = 'DIRECT_INVENTORY' so MES.vw_FVN_DeliveryPartKeyCheck lists it. */
    UPDATE r SET PartNo = ip.PartNo, PartSource = 'DIRECT_INVENTORY'
    FROM #Rows AS r
    JOIN dbo.FVN_LUUPHIEUGIAOHANG AS u ON u.SiteCode = @SiteCode AND u.DeliveryRowId = r.DeliveryRowId
    JOIN IFS.FVN_InventoryPart AS ip ON ip.SiteCode = @SiteCode AND ip.PartNo = r.CustomerPartNo
    WHERE r.PartNo IS NULL
      AND NOT EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference AS x
                      WHERE x.SiteCode = @SiteCode AND x.IsPresentInIfs = 1
                        AND (u.CustomerCode IS NULL OR x.CustomerNo = u.CustomerCode)
                        AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N'')) = UPPER(REPLACE(REPLACE(r.CustomerPartNo, N'-', N''), N' ', N'')));

    /* Tokens: same rules as LotCodeHelper.ParseCompositeLotTolerant. */
    CREATE TABLE #Tok
    (
        DeliveryRowId bigint NOT NULL, LotSeq int NOT NULL, RawToken nvarchar(500) NOT NULL, LotNo nvarchar(500) NOT NULL,
        Qty decimal(18,3) NULL, PartNo nvarchar(100) NULL, Status varchar(20) NULL, MaterialLotId bigint NULL,
        PRIMARY KEY (DeliveryRowId, LotSeq)
    );
    INSERT #Tok (DeliveryRowId, LotSeq, RawToken, LotNo, Qty, PartNo)
    SELECT r.DeliveryRowId,
           ROW_NUMBER() OVER (PARTITION BY r.DeliveryRowId ORDER BY (SELECT NULL)),
           LEFT(tk.Token, 500),
           LEFT(CASE WHEN q.Qty IS NOT NULL THEN LTRIM(RTRIM(LEFT(tk.Token, sp.Sep - 1))) ELSE tk.Token END, 500),
           q.Qty,
           r.PartNo
    FROM #Rows AS r
    CROSS APPLY (SELECT REPLACE(REPLACE(REPLACE(REPLACE(r.Lot, N';', N','), N'|', N','), CHAR(13), N','), CHAR(10), N',') AS Norm) AS n
    CROSS APPLY STRING_SPLIT(n.Norm, N',') AS s
    CROSS APPLY (SELECT LTRIM(RTRIM(s.value)) AS Token) AS tk
    CROSS APPLY (SELECT CASE WHEN CHARINDEX(N'-', REVERSE(tk.Token)) > 0 THEN LEN(tk.Token) - CHARINDEX(N'-', REVERSE(tk.Token)) + 1 ELSE 0 END AS Sep) AS sp
    CROSS APPLY (SELECT CASE WHEN sp.Sep > 1 AND sp.Sep < LEN(tk.Token)
                              AND TRY_CONVERT(decimal(18,3), LTRIM(RTRIM(SUBSTRING(tk.Token, sp.Sep + 1, 50)))) > 0
                             THEN TRY_CONVERT(decimal(18,3), LTRIM(RTRIM(SUBSTRING(tk.Token, sp.Sep + 1, 50)))) END AS Qty) AS q
    WHERE tk.Token <> N'';

    /* A single LOT without quantity takes the row quantity. */
    UPDATE t SET Qty = r.Qty
    FROM #Tok AS t JOIN #Rows AS r ON r.DeliveryRowId = t.DeliveryRowId
    WHERE t.Qty IS NULL AND r.Qty > 0 AND (SELECT COUNT(*) FROM #Tok x WHERE x.DeliveryRowId = t.DeliveryRowId) = 1;

    /* Resolve: exact LotNo first, else the 20 (or 13 legacy) character key. More than one match is AMBIGUOUS, never guessed. */
    UPDATE t
       SET Status = CASE WHEN t.PartNo IS NULL THEN 'NO_PART'
                         WHEN LEN(t.LotNo) < 13 THEN 'BAD_TOKEN'
                         WHEN ex.Cnt = 1 OR px.Cnt = 1 THEN 'RESOLVED'
                         WHEN px.Cnt > 1 THEN 'AMBIGUOUS'
                         ELSE 'NOT_FOUND' END,
           MaterialLotId = CASE WHEN t.PartNo IS NULL OR LEN(t.LotNo) < 13 THEN NULL
                                WHEN ex.Cnt = 1 THEN ex.Id
                                WHEN px.Cnt = 1 THEN px.Id END
    FROM #Tok AS t
    CROSS APPLY (SELECT CASE WHEN LEN(t.LotNo) >= 20 THEN 20 ELSE 13 END AS KeyLen) AS k
    OUTER APPLY (SELECT COUNT(*) AS Cnt, MIN(m.MaterialLotId) AS Id FROM MES.FVN_MaterialLot AS m
                 WHERE m.SiteCode = @SiteCode AND m.PartNo = t.PartNo AND m.LotNo = t.LotNo) AS ex
    OUTER APPLY (SELECT COUNT(*) AS Cnt, MIN(m.MaterialLotId) AS Id FROM MES.FVN_MaterialLot AS m
                 WHERE m.SiteCode = @SiteCode AND m.PartNo = t.PartNo AND LEFT(m.LotNo, k.KeyLen) = LEFT(t.LotNo, k.KeyLen)) AS px;

    BEGIN TRY
        BEGIN TRANSACTION;

        DELETE d FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d JOIN #Rows AS r ON r.DeliveryRowId = d.DeliveryRowId WHERE d.SiteCode = @SiteCode;

        INSERT dbo.FVN_LUUPHIEUGIAOHANG_Lot (SiteCode, DeliveryRowId, LotSeq, RawToken, LotNo, Quantity, PartNo, MaterialLotId, ResolveStatus)
        SELECT @SiteCode, DeliveryRowId, LotSeq, RawToken, LotNo, Qty, PartNo, MaterialLotId, Status FROM #Tok;

        /* Header keys: CustomerPartNo (= MAHANG), CatalogNo (sales part), PartNo (factory part), CustomerCode only when it is still empty.
           FK_FVN_LUU_MESLot references (SiteCode, PartNo, MaterialLotId): a changed PartNo clears MaterialLotId in the same statement
           (it is set again below). */
        UPDATE u SET CustomerPartNo = r.CustomerPartNo,
                     CatalogNo      = r.CatalogNo,
                     CustomerCode   = ISNULL(u.CustomerCode, r.CustomerNo),
                     PartSource     = r.PartSource,
                     PartNo         = ISNULL(r.PartNo, u.PartNo),
                     MaterialLotId  = CASE WHEN r.PartNo IS NOT NULL AND ISNULL(u.PartNo, N'') <> r.PartNo THEN NULL ELSE u.MaterialLotId END
        FROM dbo.FVN_LUUPHIEUGIAOHANG AS u JOIN #Rows AS r ON r.DeliveryRowId = u.DeliveryRowId
        WHERE u.SiteCode = @SiteCode
          AND (   ISNULL(u.CustomerPartNo, N'') <> ISNULL(r.CustomerPartNo, N'')
               OR ISNULL(u.CatalogNo, N'')      <> ISNULL(r.CatalogNo, N'')
               OR (u.CustomerCode IS NULL AND r.CustomerNo IS NOT NULL)
               OR ISNULL(u.PartSource, '')      <> ISNULL(r.PartSource, '')
               OR (r.PartNo IS NOT NULL AND ISNULL(u.PartNo, N'') <> r.PartNo));

        UPDATE u SET MaterialLotId = x.MaterialLotId
        FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
        JOIN (SELECT DeliveryRowId, MIN(MaterialLotId) AS MaterialLotId
              FROM #Tok GROUP BY DeliveryRowId
              HAVING COUNT(*) = 1 AND MAX(CASE WHEN Status = 'RESOLVED' THEN 1 ELSE 0 END) = 1) AS x ON x.DeliveryRowId = u.DeliveryRowId
        WHERE u.SiteCode = @SiteCode AND (u.MaterialLotId IS NULL OR u.MaterialLotId <> x.MaterialLotId);

        UPDATE u SET MaterialLotId = NULL
        FROM dbo.FVN_LUUPHIEUGIAOHANG AS u JOIN #Rows AS r ON r.DeliveryRowId = u.DeliveryRowId
        WHERE u.SiteCode = @SiteCode AND u.MaterialLotId IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM #Tok t WHERE t.DeliveryRowId = u.DeliveryRowId HAVING COUNT(*) = 1 AND MAX(CASE WHEN t.Status = 'RESOLVED' THEN 1 ELSE 0 END) = 1);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    IF @ReturnWarnings = 1
        SELECT t.DeliveryRowId, u.STT, u.MAHANG, t.RawToken, t.LotNo, t.Status AS ResolveStatus
        FROM #Tok AS t JOIN dbo.FVN_LUUPHIEUGIAOHANG AS u ON u.SiteCode = @SiteCode AND u.DeliveryRowId = t.DeliveryRowId
        WHERE t.Status <> 'RESOLVED'
        ORDER BY t.DeliveryRowId, t.LotSeq;
END;
GO

/* ------------------------------------------------------------------ 4. views */
IF OBJECT_ID(N'MES.vw_FVN_DeliveredLot', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_DeliveredLot AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_DeliveredLot
AS
SELECT d.SiteCode, d.DeliveryRowId, u.STT, u.CUA, u.MAHANG, u.TENHANG, u.NGAYGIAO, u.GIOGIAO, u.PO_NO, u.PO_ITEM, u.STATUSDOC,
       d.LotSeq, d.LotNo AS DeliveredLotNo, d.Quantity AS DeliveredQuantity,
       d.PartNo, d.MaterialLotId, m.LotNo AS MaterialLotNo, m.LotType, m.ManufacturedDate, d.ResolveStatus,
       u.CustomerPartNo, u.CatalogNo, u.CustomerCode
FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
JOIN dbo.FVN_LUUPHIEUGIAOHANG AS u ON u.SiteCode = d.SiteCode AND u.DeliveryRowId = d.DeliveryRowId
LEFT JOIN MES.FVN_MaterialLot AS m ON m.SiteCode = d.SiteCode AND m.PartNo = d.PartNo AND m.MaterialLotId = d.MaterialLotId;
GO

IF OBJECT_ID(N'MES.vw_FVN_DeliveryPartKeyCheck', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_DeliveryPartKeyCheck;
GO
CREATE VIEW MES.vw_FVN_DeliveryPartKeyCheck
AS
/* One row per saved delivery row. KeyStatus != OK is what has to be looked at in IFS (Cross Reference / Sales Part) or in the delivery data. */
SELECT u.SiteCode, u.DeliveryRowId, u.STT, u.CustomerCode, u.MAHANG AS CustomerPartNo, u.CatalogNo, u.PartNo AS FactoryPartNo,
       sp.InventoryPartNo AS SalesPartInventoryPartNo, u.PartSource,
       CASE WHEN NULLIF(LTRIM(RTRIM(u.MAHANG)), N'') IS NULL THEN 'NO_CUSTOMER_PART'
            WHEN u.PartSource = 'DIRECT_INVENTORY' THEN 'DIRECT_INVENTORY'
            WHEN u.CatalogNo IS NOT NULL AND u.PartNo IS NOT NULL AND sp.InventoryPartNo IS NOT NULL AND sp.InventoryPartNo <> u.PartNo THEN 'PART_DIFFERS_FROM_SALES_PART'
            WHEN u.PartNo IS NOT NULL AND u.CatalogNo IS NOT NULL THEN 'OK'
            WHEN u.PartNo IS NOT NULL THEN 'AMBIGUOUS'   /* one factory part, but several Sales Parts / customers share the code */
            WHEN EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference x
                         WHERE x.SiteCode = u.SiteCode AND x.IsPresentInIfs = 1
                           AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(x.CustomerPartNo)), N'-', N''), N' ', N'')) = UPPER(REPLACE(REPLACE(LTRIM(RTRIM(u.MAHANG)), N'-', N''), N' ', N''))) THEN 'AMBIGUOUS'
            ELSE 'NO_CROSS_REF' END AS KeyStatus
FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
LEFT JOIN IFS.FVN_SalesPart AS sp ON sp.SiteCode = u.SiteCode AND sp.CatalogNo = u.CatalogNo;
GO

/* ------------------------------------------------------------------ 5. back-fill existing delivery rows */
DECLARE @site nvarchar(30);
DECLARE sites CURSOR LOCAL FAST_FORWARD FOR SELECT DISTINCT SiteCode FROM dbo.FVN_LUUPHIEUGIAOHANG;
OPEN sites;
FETCH NEXT FROM sites INTO @site;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC MES.usp_FVN_DeliveryLot_Resolve @SiteCode = @site, @ReturnWarnings = 0;
    FETCH NEXT FROM sites INTO @site;
END;
CLOSE sites; DEALLOCATE sites;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '100')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('100', N'Delivered part keys: customer part -> Cross Reference -> Sales Part -> Inventory Part (FVN_LUUPHIEUGIAOHANG)');
GO

SELECT SiteCode, KeyStatus, COUNT(*) AS DeliveryRows FROM MES.vw_FVN_DeliveryPartKeyCheck GROUP BY SiteCode, KeyStatus ORDER BY SiteCode, KeyStatus;
GO
