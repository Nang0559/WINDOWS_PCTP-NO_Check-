/*
 Migration 118: two READ-ONLY procedures that make the remaining delivery cut-over measurable before any stock is posted.
 Prerequisites: 101 (MES.vw_FVN_StockPartCoverage), 112 (dbo.FVN_DeliveryTmpLine), 114 (usp_FVN_Delivery_MergeLot).

 1. dbo.usp_FVN_Delivery_PreflightLegacyDependencies
      Lists every legacy object the WinForms delivery module still references by name (staging/QR tables, Usp_Qrcode_* procedures,
      retired functions) with Exists=1/0 in THIS database, and the CoverageStatus counts of MES.vw_FVN_StockPartCoverage.
      Run it before deployment: a row with Exists=0 and BlockingIfMissing=1 is a screen that will fail at run time
      (e.g. Msg 4121 for dbo.ufn_QRcode_ADD_CMD_MANG, Msg 208 for QRCODE_CHANGETIME), and coverage rows other than OK / SAME_CODE are
      customer part codes that the three-layer resolver will stop on when the order is loaded.
 2. dbo.usp_FVN_Delivery_ConfirmStockPlan
      Dry-run of the stock deduction for the staged delivery lines that already carry a LOT payload ("LOT-qty,LOT-qty").
      For every line it works on the ACTUAL factory PartNo of the line (never the customer MAHANG), allocates each LOT to
      dbo.FVN_SlotLot rows of (SiteCode, ItemCode = PartNo, LotNo) oldest ImportDate first, and reports shortages, LOTs that exist
      only under another factory part, rows without a MES MaterialLotId, and FIFO exceptions (older stock of the same factory part
      that is not on the line) for parts that enforce FIFO.
      It writes nothing and posts nothing: no MES movement, no SlotLot, no STOCKTP. It is the specification and the test oracle for
      the posting procedure that will call dbo.usp_FVN_PCTP_PostStockMovement.
 SQL Server 2016 RTM compatible (no CREATE OR ALTER). Re-runnable.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' OR OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
BEGIN
    RAISERROR(N'Migration 118 must run in FVN_PCTP. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='112')
   OR NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='114')
   OR OBJECT_ID(N'dbo.FVN_DeliveryTmpLine', N'U') IS NULL
   OR OBJECT_ID(N'dbo.FVN_SlotLot', N'U') IS NULL
BEGIN
    RAISERROR(N'Migration 118 needs migrations 112 and 114 (dbo.FVN_DeliveryTmpLine) and dbo.FVN_SlotLot. Nothing was changed.', 16, 1);
    SET NOEXEC ON;
END
GO

/* ---------- 1. legacy dependency preflight ---------- */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_PreflightLegacyDependencies', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_PreflightLegacyDependencies AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_PreflightLegacyDependencies
AS
BEGIN
    SET NOCOUNT ON;

    CREATE TABLE #Dep
    (
        ObjectName sysname NOT NULL,
        ObjectKind varchar(12) NOT NULL,          -- TABLE / PROCEDURE / FUNCTION
        UsedBy nvarchar(200) NOT NULL,
        BlockingIfMissing bit NOT NULL,
        ReplacedBy nvarchar(200) NULL
    );
    INSERT #Dep(ObjectName,ObjectKind,UsedBy,BlockingIfMissing,ReplacedBy) VALUES
    (N'TMPPHIEUGIAOHANG',            'TABLE',    N'Phieu staging (MP)',                         1, N'dbo.FVN_DeliveryTmpLine (112)'),
    (N'TMPPHIEUGIAOHANG_SP',         'TABLE',    N'Phieu staging (SP)',                         1, N'dbo.FVN_DeliveryTmpLine (112)'),
    (N'TMPPHIEUGIAOHANGDB',          'TABLE',    N'Phieu staging (Giao DB)',                    1, N'dbo.FVN_DeliveryTmpLine (112)'),
    (N'TMPPHIEUGIAOHANG_100002',     'TABLE',    N'Phieu staging (customer 100002)',            1, N'dbo.FVN_DeliveryTmpLine (112)'),
    (N'TMPPHIEUGIAOHANG_100003',     'TABLE',    N'Phieu staging (customer 100003)',            1, N'dbo.FVN_DeliveryTmpLine (112)'),
    (N'DOCQRCODE',                   'TABLE',    N'QR stream (MP)',                             1, N'dbo.FVN_DocQrCode (020)'),
    (N'DOCQRCODE_SP',                'TABLE',    N'QR stream (SP)',                             1, N'dbo.FVN_DocQrCode (020)'),
    (N'DOCQRCODE_DB',                'TABLE',    N'QR stream (Giao DB)',                        1, N'dbo.FVN_DocQrCodeDb (020)'),
    (N'DOCQRCODE_100003',            'TABLE',    N'QR stream (customer 100003)',                1, N'dbo.FVN_DocQrCode (020)'),
    (N'tbl_QR_MAY_DOCQR',            'TABLE',    N'QR scanner machine selection',               1, NULL),
    (N'B20ItemQuyCach',              'TABLE',    N'CAPNHAPTMP packing standard',                1, N'IFS.FVN_SalesPart conversion factors (no replacement yet)'),
    (N'Usp_Qrcode_LOAD_PHIEU_DOCQR2405',     'PROCEDURE', N'Order load into staging',           1, N'dbo.usp_FVN_Delivery_StageOrderDocQr (114)'),
    (N'Usp_Qrcode_LOAD_PHIEU_DOCQRView2405', 'PROCEDURE', N'Order load (view tables)',          1, N'dbo.usp_FVN_Delivery_StageOrderDocQr (114)'),
    (N'Usp_Qrcode_Take_Lot2405',     'PROCEDURE', N'QR LOT allocation',                         1, N'dbo.usp_FVN_Delivery_TakeLotAndMerge (112/114)'),
    (N'Usp_Qrcode_Take_LotYMVN',     'PROCEDURE', N'QR LOT allocation (YMVN)',                  1, N'dbo.usp_FVN_Delivery_TakeLotAndMerge (112/114)'),
    (N'Usp_Qrcode_Take_LotYMVN2405', 'PROCEDURE', N'QR LOT allocation (YMVN)',                  1, N'dbo.usp_FVN_Delivery_TakeLotAndMerge (112/114)'),
    (N'Usp_Qrcode_Update_Stock',     'PROCEDURE', N'Stock deduction',                           1, N'usp_FVN_Delivery_ConfirmStock (not written yet)'),
    (N'Usp_Qrcode_Update_Stock2405', 'PROCEDURE', N'Stock deduction',                           1, N'usp_FVN_Delivery_ConfirmStock (not written yet)'),
    (N'Usp_Qrcode_gheplot',          'PROCEDURE', N'Merge LOT',                                 1, N'dbo.usp_FVN_Delivery_MergeLot (114)'),
    (N'Usp_Qrcode_gheplotYM1',       'PROCEDURE', N'Merge LOT (YMVN)',                          1, N'dbo.usp_FVN_Delivery_MergeLot (114)'),
    (N'Usp_Qrcode_gheplotYM2',       'PROCEDURE', N'Merge LOT (YMVN)',                          1, N'dbo.usp_FVN_Delivery_MergeLot (114)'),
    (N'Usp_gheplotPrint',            'PROCEDURE', N'Merged/split LOT label',                    1, N'usp_FVN_Report_MergeLotLabel (not written yet)'),
    (N'Usp_gheplotPrintYM1',         'PROCEDURE', N'Merged/split LOT label (YMVN)',             1, N'usp_FVN_Report_MergeLotLabel (not written yet)'),
    (N'ufn_QRcode_ADD_CMD_MANG',     'FUNCTION',  N'Retired; CheckCoMaNG now evaluates inline',  0, N'PhieuValidationRepository.CheckCoMaNG');

    SELECT d.ObjectName, d.ObjectKind, d.UsedBy, d.BlockingIfMissing, d.ReplacedBy,
           CONVERT(bit, CASE WHEN o.object_id IS NULL THEN 0 ELSE 1 END) AS ExistsInThisDatabase
    FROM #Dep d
    LEFT JOIN sys.objects o
           ON o.name = d.ObjectName AND SCHEMA_NAME(o.schema_id) = N'dbo'
          AND o.type IN ('U','V','P','FN','IF','TF')
    ORDER BY CASE WHEN o.object_id IS NULL AND d.BlockingIfMissing=1 THEN 0 ELSE 1 END, d.ObjectKind, d.ObjectName;

    IF OBJECT_ID(N'MES.vw_FVN_StockPartCoverage', N'V') IS NULL
        SELECT CAST(N'MES.vw_FVN_StockPartCoverage is missing (apply migration 101).' AS nvarchar(200)) AS CoverageStatus,
               CAST(NULL AS int) AS CustomerPartCount;
    ELSE
        EXEC(N'SELECT CoverageStatus, COUNT(*) AS CustomerPartCount
               FROM MES.vw_FVN_StockPartCoverage
               GROUP BY CoverageStatus
               ORDER BY CASE CoverageStatus WHEN N''OK'' THEN 2 WHEN N''SAME_CODE'' THEN 2 ELSE 1 END, CoverageStatus;');
END;
GO

/* ---------- 2. stock deduction dry run (factory-part FIFO) ---------- */
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE dbo.usp_FVN_Delivery_ConfirmStockPlan AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_Delivery_ConfirmStockPlan
    @SiteCode     nvarchar(30),
    @DeliveryKind varchar(20),
    @CustomerNo   nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 52190, N'Site không hoạt động.', 1;
    IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'') IS NULL
        THROW 52191, N'Thiếu CustomerNo.', 1;

    /* 1. Lines that carry a LOT payload and are not confirmed yet. */
    CREATE TABLE #Line(TmpLineId bigint NOT NULL PRIMARY KEY, STT int NOT NULL, MAHANG nvarchar(100) NOT NULL,
                       PartNo nvarchar(100) NULL, SOLUONG int NOT NULL, LOT nvarchar(1000) NOT NULL);
    INSERT #Line(TmpLineId,STT,MAHANG,PartNo,SOLUONG,LOT)
    SELECT TmpLineId,STT,MAHANG,PartNo,SOLUONG,LOT
    FROM dbo.FVN_DeliveryTmpLine
    WHERE SiteCode=@SiteCode AND DeliveryKind=@DeliveryKind AND CustomerNo=@CustomerNo
      AND NULLIF(LTRIM(RTRIM(LOT)),N'') IS NOT NULL AND ISNULL(STATUS,N'NG')<>N'OK';

    /* 2. LOT payload "LOT1-qty,LOT2-qty" -> (line, LOT, qty); the quantity follows the LAST hyphen (lot numbers may contain hyphens). */
    CREATE TABLE #Need(TmpLineId bigint NOT NULL, LotNo nvarchar(400) NULL, NeedQty int NULL, BadToken nvarchar(500) NULL);
    INSERT #Need(TmpLineId,LotNo,NeedQty,BadToken)
    SELECT t.TmpLineId,
           CASE WHEN h.Pos>1 AND h.Pos<LEN(t.Token) AND TRY_CONVERT(int,SUBSTRING(t.Token,h.Pos+1,20))>0
                THEN LEFT(t.Token,h.Pos-1) END,
           CASE WHEN h.Pos>1 AND h.Pos<LEN(t.Token) THEN TRY_CONVERT(int,SUBSTRING(t.Token,h.Pos+1,20)) END,
           CASE WHEN NOT (h.Pos>1 AND h.Pos<LEN(t.Token) AND TRY_CONVERT(int,SUBSTRING(t.Token,h.Pos+1,20))>0) THEN t.Token END
    FROM
    (
        SELECT l.TmpLineId, LTRIM(RTRIM(s.value)) AS Token
        FROM #Line l CROSS APPLY STRING_SPLIT(l.LOT, N',') s
        WHERE NULLIF(LTRIM(RTRIM(s.value)),N'') IS NOT NULL
    ) t
    CROSS APPLY (SELECT CASE WHEN CHARINDEX(N'-',t.Token)=0 THEN 0
                             ELSE LEN(t.Token)-CHARINDEX(N'-',REVERSE(t.Token))+1 END AS Pos) h;

    CREATE TABLE #NeedLot(TmpLineId bigint NOT NULL, LotNo nvarchar(400) NOT NULL, NeedQty int NOT NULL,
                          PRIMARY KEY(TmpLineId,LotNo));
    INSERT #NeedLot(TmpLineId,LotNo,NeedQty)
    SELECT TmpLineId,LotNo,SUM(NeedQty) FROM #Need WHERE LotNo IS NOT NULL GROUP BY TmpLineId,LotNo;

    /* 3. Allocation: oldest ImportDate first inside (SiteCode, factory PartNo, LOT). */
    CREATE TABLE #Alloc(TmpLineId bigint NOT NULL, LotNo nvarchar(400) NOT NULL, SlotId int NOT NULL, SlotLotId int NOT NULL,
                        MaterialLotId bigint NULL, SlotQty int NOT NULL, TakeQty int NOT NULL, ImportDate datetime NULL);
    ;WITH s AS
    (
        SELECT n.TmpLineId,n.LotNo,n.NeedQty,sl.SlotId,sl.SlotLotId,sl.MaterialLotId,sl.Quantity AS SlotQty,sl.ImportDate,
               SUM(sl.Quantity) OVER (PARTITION BY n.TmpLineId,n.LotNo
                                      ORDER BY ISNULL(sl.ImportDate,'19000101'),sl.SlotLotId
                                      ROWS UNBOUNDED PRECEDING) AS Cum
        FROM #NeedLot n
        JOIN #Line l ON l.TmpLineId=n.TmpLineId AND l.PartNo IS NOT NULL
        JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0
    )
    INSERT #Alloc(TmpLineId,LotNo,SlotId,SlotLotId,MaterialLotId,SlotQty,TakeQty,ImportDate)
    SELECT TmpLineId,LotNo,SlotId,SlotLotId,MaterialLotId,SlotQty,
           CASE WHEN Cum-SlotQty>=NeedQty THEN 0 WHEN Cum>=NeedQty THEN NeedQty-(Cum-SlotQty) ELSE SlotQty END,
           ImportDate
    FROM s;
    DELETE FROM #Alloc WHERE TakeQty<=0;

    /* 4. One result set: allocation rows plus one problem row per defective line / LOT. */
    SELECT * FROM
    (
        SELECT l.STT, l.MAHANG AS CustomerPartNo, l.PartNo AS FactoryPartNo, n.LotNo, n.NeedQty,
               a.SlotId, a.SlotLotId, a.MaterialLotId, a.TakeQty, a.SlotQty AS SlotQtyBefore,
               CASE WHEN a.MaterialLotId IS NULL THEN 'NO_MES_LOT' ELSE 'OK' END AS PlanStatus,
               CAST(NULL AS nvarchar(300)) AS Detail
        FROM #Alloc a
        JOIN #NeedLot n ON n.TmpLineId=a.TmpLineId AND n.LotNo=a.LotNo
        JOIN #Line l ON l.TmpLineId=a.TmpLineId

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, n.LotNo, n.NeedQty, NULL, NULL, NULL,
               n.NeedQty-ISNULL(x.Taken,0), NULL,
               CASE WHEN EXISTS (SELECT 1 FROM dbo.FVN_SlotLot o
                                 WHERE o.SiteCode=@SiteCode AND o.LotNo=n.LotNo AND o.Quantity>0
                                   AND o.ItemCode<>l.PartNo) THEN 'LOT_OTHER_PART' ELSE 'SHORT' END,
               CASE WHEN EXISTS (SELECT 1 FROM dbo.FVN_SlotLot o
                                 WHERE o.SiteCode=@SiteCode AND o.LotNo=n.LotNo AND o.Quantity>0 AND o.ItemCode<>l.PartNo)
                    THEN N'LOT chỉ còn dưới mã nhà máy khác với PartNo của dòng; không trừ chéo biến thể.'
                    ELSE N'Không đủ tồn theo (Site, PartNo, LOT).' END
        FROM #NeedLot n
        JOIN #Line l ON l.TmpLineId=n.TmpLineId AND l.PartNo IS NOT NULL
        OUTER APPLY (SELECT SUM(a.TakeQty) AS Taken FROM #Alloc a WHERE a.TmpLineId=n.TmpLineId AND a.LotNo=n.LotNo) x
        WHERE n.NeedQty>ISNULL(x.Taken,0)

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, NULL, l.SOLUONG, NULL, NULL, NULL, NULL, NULL,
               'NO_FACTORY_PART', N'Dòng chưa có PartNo nhà máy (chưa qua TakeLot/quét tem FCC); không được dùng mã khách để trừ tồn.'
        FROM #Line l WHERE l.PartNo IS NULL

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, b.BadToken, NULL, NULL, NULL, NULL, NULL, NULL,
               'BAD_LOT_FORMAT', N'LOT payload không đúng dạng LOT-số lượng.'
        FROM #Need b JOIN #Line l ON l.TmpLineId=b.TmpLineId WHERE b.BadToken IS NOT NULL

        UNION ALL
        SELECT l.STT, l.MAHANG, l.PartNo, NULL, l.SOLUONG, NULL, NULL, NULL, NULL, NULL,
               'QTY_MISMATCH', N'Tổng số lượng LOT khác SOLUONG của dòng giao.'
        FROM #Line l
        CROSS APPLY (SELECT SUM(NeedQty) AS Total FROM #NeedLot WHERE TmpLineId=l.TmpLineId) t
        WHERE ISNULL(t.Total,0)<>l.SOLUONG

        UNION ALL
        /* FIFO exception: only for parts that enforce FIFO; older stock of the SAME factory part that is not on the line. */
        SELECT l.STT, l.MAHANG, l.PartNo, o.LotNo, NULL, o.SlotId, o.SlotLotId, o.MaterialLotId, NULL, o.Quantity,
               'FIFO_EXCEPTION', N'Còn LOT cũ hơn của cùng mã nhà máy chưa nằm trên dòng giao.'
        FROM #Line l
        JOIN dbo.FVN_ItemFifoConfig f ON f.SiteCode=@SiteCode AND f.PartNo=l.PartNo AND f.EnforceFifo=1
        CROSS APPLY (SELECT MIN(ISNULL(a.ImportDate,'19000101')) AS MinChosen FROM #Alloc a WHERE a.TmpLineId=l.TmpLineId) c
        JOIN dbo.FVN_SlotLot o ON o.SiteCode=@SiteCode AND o.ItemCode=l.PartNo AND o.Quantity>0
                              AND ISNULL(o.ImportDate,'19000101')<c.MinChosen
                              AND NOT EXISTS (SELECT 1 FROM #NeedLot n WHERE n.TmpLineId=l.TmpLineId AND n.LotNo=o.LotNo)
        WHERE c.MinChosen IS NOT NULL
    ) p
    ORDER BY p.STT, CASE p.PlanStatus WHEN 'OK' THEN 0 ELSE 1 END, p.LotNo, p.SlotId;
END;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='118')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('118',N'Delivery legacy-dependency preflight and read-only ConfirmStock plan (factory-part FIFO)');
GO
SET NOEXEC OFF;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='118';
GO
