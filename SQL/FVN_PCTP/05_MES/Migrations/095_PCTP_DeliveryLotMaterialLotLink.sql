/*
 Migration 095: link every delivered LOT of a saved delivery line (dbo.FVN_LUUPHIEUGIAOHANG) to MES.FVN_MaterialLot.

 Why: FVN_LUUPHIEUGIAOHANG.MaterialLotId (016) is the correct key for a FINISHED-GOODS LOT (MES.FVN_MaterialLot holds RAW / WIP / FG / PACK lots;
 genealogy MES.FVN_FinishedLotGenealogy joins FG lot -> component lots), but nothing ever filled it (the save INSERTs in GIAOHANGYMN do not write
 PartNo / MaterialLotId) and the column cannot be right for a merged line: LUUPHIEUGIAOHANG.LOT is "LOT1-SL1,LOT2-SL2" (several LOTs per row,
 13 or 20 character keys). Tracing from a delivered row to its component lots therefore needed text matching on LOT.

 Adds:
   - dbo.FVN_LUUPHIEUGIAOHANG_Lot: one row per LOT of a delivery row (LotSeq, LotNo, Quantity, PartNo, MaterialLotId, ResolveStatus).
       ResolveStatus RESOLVED / AMBIGUOUS (13-char legacy key matches several MES lots) / NOT_FOUND / NO_PART (MAHANG is not an IFS part of the Site)
       / BAD_TOKEN (LOT shorter than 13 characters). MaterialLotId is only ever set when exactly one MES lot matches; nothing is guessed.
   - MES.usp_FVN_DeliveryLot_Resolve @SiteCode, @Stt | @DeliveryRowId | (nothing = every row not fully resolved): parses LOT exactly like
     LotCodeHelper.ParseCompositeLotTolerant (separators , ; | CR LF; quantity = text after the LAST '-' when positive; 20 char key, else 13 char key),
     rebuilds the detail rows, sets FVN_LUUPHIEUGIAOHANG.PartNo (= MAHANG when it is an IFS part) and, when the row has exactly one RESOLVED LOT,
     FVN_LUUPHIEUGIAOHANG.MaterialLotId. A merged row keeps header MaterialLotId NULL; its lots are in the detail table.
     Returns the lots that could not be resolved (warning list) unless @ReturnWarnings = 0. Safe to re-run (detail rows are derived).
   - MES.vw_FVN_DeliveredLot: delivered LOTs with delivery columns and the MES lot, ready for the trace
       (then MES.usp_FVN_ComponentLot_Trace @LotNo, 'UPSTREAM', @SiteCode from 034 for the component lots).
   - Back-fill of every existing delivery row, with a summary at the end.
 Nothing is deleted from existing tables. SQL Server 2016 (STRING_SPLIT; stub + ALTER instead of the one-step create-or-alter form). Apply after 094 and BEFORE the matching application build.
 Rollback: DROP VIEW MES.vw_FVN_DeliveredLot; DROP PROCEDURE MES.usp_FVN_DeliveryLot_Resolve; DROP TABLE dbo.FVN_LUUPHIEUGIAOHANG_Lot;
           UPDATE dbo.FVN_LUUPHIEUGIAOHANG SET MaterialLotId = NULL WHERE <rows written by 095>; DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '095';
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 55410, 'Migration 095 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '094')
    THROW 55411, 'Migration 094 must be applied before 095.', 1;
IF OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG', N'U') IS NULL OR OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_InventoryPart', N'U') IS NULL
    THROW 55412, 'dbo.FVN_LUUPHIEUGIAOHANG / MES.FVN_MaterialLot / IFS.FVN_InventoryPart are missing (migrations 013, 016).', 1;
IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG') AND name = N'UQ_FVN_LUU_SiteDelivery')
    THROW 55413, 'UQ_FVN_LUU_SiteDelivery (SiteCode, DeliveryRowId) is missing on dbo.FVN_LUUPHIEUGIAOHANG.', 1;
GO

/* ------------------------------------------------------------------ 1. detail table: one row per LOT of a delivery row */
IF OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG_Lot', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_LUUPHIEUGIAOHANG_Lot
    (
        DeliveryLotId bigint IDENTITY(1,1) NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        DeliveryRowId bigint NOT NULL,
        LotSeq int NOT NULL,
        RawToken nvarchar(500) NOT NULL,
        LotNo nvarchar(500) NOT NULL,
        Quantity decimal(18,3) NULL,
        PartNo nvarchar(100) NULL,
        MaterialLotId bigint NULL,
        ResolveStatus varchar(20) NOT NULL,
        ResolvedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_LUU_Lot_Resolved DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_FVN_LUUPHIEUGIAOHANG_Lot PRIMARY KEY (DeliveryLotId),
        CONSTRAINT UQ_FVN_LUU_Lot_Seq UNIQUE (SiteCode, DeliveryRowId, LotSeq),
        CONSTRAINT FK_FVN_LUU_Lot_Delivery FOREIGN KEY (SiteCode, DeliveryRowId)
            REFERENCES dbo.FVN_LUUPHIEUGIAOHANG (SiteCode, DeliveryRowId) ON DELETE CASCADE,
        CONSTRAINT FK_FVN_LUU_Lot_MESLot FOREIGN KEY (SiteCode, PartNo, MaterialLotId)
            REFERENCES MES.FVN_MaterialLot (SiteCode, PartNo, MaterialLotId),
        CONSTRAINT CK_FVN_LUU_Lot_Status CHECK (ResolveStatus IN ('RESOLVED', 'AMBIGUOUS', 'NOT_FOUND', 'NO_PART', 'BAD_TOKEN')),
        CONSTRAINT CK_FVN_LUU_Lot_Resolved CHECK ((ResolveStatus = 'RESOLVED' AND MaterialLotId IS NOT NULL AND PartNo IS NOT NULL)
                                                  OR (ResolveStatus <> 'RESOLVED' AND MaterialLotId IS NULL)),
        CONSTRAINT CK_FVN_LUU_Lot_Qty CHECK (Quantity IS NULL OR Quantity > 0)
    );
    CREATE INDEX IX_FVN_LUU_Lot_MaterialLot ON dbo.FVN_LUUPHIEUGIAOHANG_Lot (SiteCode, PartNo, MaterialLotId) WHERE MaterialLotId IS NOT NULL;
    CREATE INDEX IX_FVN_LUU_Lot_Status ON dbo.FVN_LUUPHIEUGIAOHANG_Lot (SiteCode, ResolveStatus) WHERE ResolveStatus <> 'RESOLVED';
END;
GO

/* ------------------------------------------------------------------ 2. resolver */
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

    CREATE TABLE #Rows (DeliveryRowId bigint NOT NULL PRIMARY KEY, PartNo nvarchar(100) NULL, Lot nvarchar(500) NOT NULL, Qty int NULL);
    INSERT #Rows (DeliveryRowId, PartNo, Lot, Qty)
    SELECT u.DeliveryRowId, p.PartNo, u.LOT, u.SOLUONG
    FROM dbo.FVN_LUUPHIEUGIAOHANG AS u
    LEFT JOIN IFS.FVN_InventoryPart AS p ON p.SiteCode = u.SiteCode AND p.PartNo = LTRIM(RTRIM(u.MAHANG))
    WHERE u.SiteCode = @SiteCode
      AND NULLIF(LTRIM(RTRIM(u.LOT)), N'') IS NOT NULL
      AND (   (@DeliveryRowId IS NOT NULL AND u.DeliveryRowId = @DeliveryRowId)
           OR (@DeliveryRowId IS NULL AND @Stt IS NOT NULL AND u.STT = @Stt
               AND u.CreatedAtUtc >= DATEADD(MINUTE, -ABS(ISNULL(@RecentMinutes, 60)), SYSUTCDATETIME()))
           OR (@DeliveryRowId IS NULL AND @Stt IS NULL
               AND (NOT EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot d WHERE d.SiteCode = u.SiteCode AND d.DeliveryRowId = u.DeliveryRowId)
                    OR EXISTS (SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot d WHERE d.SiteCode = u.SiteCode AND d.DeliveryRowId = u.DeliveryRowId
                                                                                  AND d.ResolveStatus <> 'RESOLVED'))));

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

        /* Header: PartNo = IFS part of MAHANG; MaterialLotId only when the row has exactly one LOT and it is RESOLVED. */
        UPDATE u SET PartNo = r.PartNo
        FROM dbo.FVN_LUUPHIEUGIAOHANG AS u JOIN #Rows AS r ON r.DeliveryRowId = u.DeliveryRowId
        WHERE u.SiteCode = @SiteCode AND r.PartNo IS NOT NULL AND (u.PartNo IS NULL OR u.PartNo <> r.PartNo);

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

/* ------------------------------------------------------------------ 3. trace view */
IF OBJECT_ID(N'MES.vw_FVN_DeliveredLot', N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_DeliveredLot AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_DeliveredLot
AS
SELECT d.SiteCode, d.DeliveryRowId, u.STT, u.CUA, u.MAHANG, u.TENHANG, u.NGAYGIAO, u.GIOGIAO, u.PO_NO, u.PO_ITEM, u.STATUSDOC,
       d.LotSeq, d.LotNo AS DeliveredLotNo, d.Quantity AS DeliveredQuantity,
       d.PartNo, d.MaterialLotId, m.LotNo AS MaterialLotNo, m.LotType, m.ManufacturedDate, d.ResolveStatus
FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot AS d
JOIN dbo.FVN_LUUPHIEUGIAOHANG AS u ON u.SiteCode = d.SiteCode AND u.DeliveryRowId = d.DeliveryRowId
LEFT JOIN MES.FVN_MaterialLot AS m ON m.SiteCode = d.SiteCode AND m.PartNo = d.PartNo AND m.MaterialLotId = d.MaterialLotId;
GO

/* ------------------------------------------------------------------ 4. back-fill existing delivery rows */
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

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '095')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('095', N'Delivered LOT to MES.FVN_MaterialLot link (FVN_LUUPHIEUGIAOHANG_Lot, usp_FVN_DeliveryLot_Resolve)');
GO

/* Summary: lots per Site and status. Anything not RESOLVED is listed by MES.vw_FVN_DeliveredLot (ResolveStatus <> 'RESOLVED'). */
SELECT SiteCode, ResolveStatus, COUNT(*) AS Lots FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot GROUP BY SiteCode, ResolveStatus ORDER BY SiteCode, ResolveStatus;
SELECT SiteCode, COUNT(*) AS DeliveryRows, SUM(CASE WHEN PartNo IS NOT NULL THEN 1 ELSE 0 END) AS WithPartNo,
       SUM(CASE WHEN MaterialLotId IS NOT NULL THEN 1 ELSE 0 END) AS WithMaterialLotId
FROM dbo.FVN_LUUPHIEUGIAOHANG GROUP BY SiteCode ORDER BY SiteCode;
GO
