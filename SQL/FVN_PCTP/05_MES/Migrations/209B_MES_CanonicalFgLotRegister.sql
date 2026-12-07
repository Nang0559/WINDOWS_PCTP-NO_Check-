/*
 Migration 209B: noi luu CANONICAL cho "so dang ky nhap LOT thanh pham" thay cho dbo.FVN_STOCKTP / dbo.vFVN_STOCKTP,
 va chuyen 6 object SQL con phu thuoc sang noi do (gate G01 cua 209).

 Tao moi (chi them):
   MES.FVN_FgLotReceiptRegister          thuoc tinh LOT khong co trong so cai: CASX, SLSX, SATUS, LineCodes, DeptCode, NGAYSX, SP
   MES.vw_FVN_FgLotRegister              view CUNG TEN CUNG THU TU CUNG KIEU cot voi dbo.vFVN_STOCKTP (tru NGAYNHAP1-5/SLNHAP1-5/STATUSNHAP,
                                         khong object nao con dung). Nguon = MES.FVN_MaterialLot (LotType='FG') + so cai + register.
                                         SLNHAP/NGAYNHAP = PROD_RECEIPT/NHAP_TP (UTC+7); SLXUAT/NGAYXUAT = ISSUE (UTC+7);
                                         SLCONLAI = OnHandQty; SLCONLAITMP = MES.FVN_YmvnLotTmp (ton tam YMVN, gia tri nhap).
   MES.FVN_YmvnLotTmp                    ton tam YMVN (scratch) thay cot SLCONLAITMP
   MES.usp_FVN_FgLotRegister_Upsert      ghi thuoc tinh LOT khi nhap kho (thay INSERT/UPDATE vao FVN_STOCKTP)
   MES.usp_FVN_FgLotRegister_SetStatus   dong/mo LOT (thay UPDATE FVN_STOCKTP SET SATUS)
 Doi (ALTER, giu ban cu trong MES.FVN_LegacyObjectArchive de rollback):
   dbo.usp_FVN_Report_CurrentStock, dbo.Usp_Qrcode_Update_Stock2405, dbo.vFVN_NhapTP,
   MES.usp_FVN_DeliveryPartKey_ResolveFromLots, MES.vw_FVN_StockPartVariants, MES.vw_FVN_ProductionLotItemIdStatus
   Cach doi: lay OBJECT_DEFINITION dang chay, thay ten dbo.FVN_STOCKTP / dbo.vFVN_STOCKTP bang MES.vw_FVN_FgLotRegister, roi ALTER.
   (Khong sao chep lai nhung file proc dai; luon xuat phat tu dinh nghia da trien khai.)

 GIA DINH can ban xac nhan: (1) LOT thanh pham trong MES.FVN_MaterialLot co LotType='FG'; (2) ISSUE trong so cai la nhap luong DUONG
 hoac am - view dung ABS(SUM). Yeu cau 201 (cot ProductionLot), 135, 209 (+209A). SQL Server 2016 RTM. NOT EXECUTED: viet tu doc code.
 Rollback: Rollback/209B_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59620, 'Migration 209B may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL THROW 59621, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '201') THROW 59622, 'Migration 201 must be applied before 209B.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209') THROW 59623, 'Migration 209 must be applied before 209B.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209A') THROW 59626, 'Migration 209A (gate fix) must be applied before 209B.', 1;
IF OBJECT_ID(N'MES.FVN_LegacyObjectArchive', N'U') IS NULL THROW 59624, 'MES.FVN_LegacyObjectArchive is missing (migration 209).', 1;
IF OBJECT_ID(N'MES.FVN_InventoryBalance', N'U') IS NULL THROW 59625, 'MES.FVN_InventoryBalance is missing.', 1;
GO

/* 1. Register: thuoc tinh LOT khong the suy ra tu so cai. Khong can ProductionOrder (LOT nhap ngoai MES van co dong). */
IF OBJECT_ID(N'MES.FVN_FgLotReceiptRegister', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_FgLotReceiptRegister
    (
        SiteCode          nvarchar(30)  NOT NULL,
        MaterialLotId     bigint        NOT NULL,
        ShiftCode         smallint      NULL,      -- CASX
        PlannedQty        int           NULL,      -- SLSX
        ReceiptStatusCode smallint      NULL,      -- SATUS (1 = da ket thuc LOT)
        LineCodes         nvarchar(20)  NULL,
        DeptCode          nvarchar(20)  NULL,
        ProductionDate    smalldatetime NULL,      -- NGAYSX
        SpCode            nvarchar(200) NULL,      -- SP (ma san pham khach/phu, doc boi Usp_Qrcode_Update_Stock2405)
        CreatedAtUtc      datetime2(3)  NOT NULL CONSTRAINT DF_MES_FgLotRegister_Created DEFAULT (SYSUTCDATETIME()),
        UpdatedAtUtc      datetime2(3)  NOT NULL CONSTRAINT DF_MES_FgLotRegister_Updated DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_MES_FgLotReceiptRegister PRIMARY KEY (SiteCode, MaterialLotId),
        CONSTRAINT FK_MES_FgLotReceiptRegister_Lot FOREIGN KEY (MaterialLotId) REFERENCES MES.FVN_MaterialLot (MaterialLotId),
        CONSTRAINT CK_MES_FgLotReceiptRegister_Qty CHECK (PlannedQty IS NULL OR PlannedQty >= 0)
    );
END;
GO

/* 1b. Ton tam YMVN (SLCONLAITMP cu): gia tri NHAP khi duyet don, KHONG phai reservation so cai. GIAOHANGYMN.CAPNHAPTMP ghi vao day. */
IF OBJECT_ID(N'MES.FVN_YmvnLotTmp', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_YmvnLotTmp
    (
        SiteCode      nvarchar(30) NOT NULL,
        MaterialLotId bigint       NOT NULL,
        TmpQty        int          NOT NULL,
        UpdatedAtUtc  datetime2(3) NOT NULL CONSTRAINT DF_MES_FVN_YmvnLotTmp_At DEFAULT (SYSUTCDATETIME()),
        CONSTRAINT PK_MES_FVN_YmvnLotTmp PRIMARY KEY (SiteCode, MaterialLotId),
        CONSTRAINT FK_MES_FVN_YmvnLotTmp_Lot FOREIGN KEY (MaterialLotId) REFERENCES MES.FVN_MaterialLot (MaterialLotId)
    );
END;
GO

/* 2. View canonical (dong goi trong EXEC de co the ALTER lai). */
IF OBJECT_ID(N'MES.vw_FVN_FgLotRegister', N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_FgLotRegister AS SELECT CAST(NULL AS int) AS Placeholder;');
GO
ALTER VIEW MES.vw_FVN_FgLotRegister
AS
SELECT
    ml.LotNo                                                         AS LOT,
    ml.PartNo                                                        AS PART,
    ip.Description                                                   AS NAME,
    CONVERT(smallint, COALESCE(rg.ShiftCode, pl.ShiftCode))          AS CASX,
    COALESCE(rg.ProductionDate, CONVERT(smalldatetime, ml.ManufacturedDate)) AS NGAYSX,
    CONVERT(int, COALESCE(rg.PlannedQty, pl.PlannedQty))             AS SLSX,
    CONVERT(smalldatetime, DATEADD(HOUR, 7, r.FirstReceiptUtc))      AS NGAYNHAP,          -- ledger UTC -> gio VN (GMT+7), nhu 201
    CONVERT(int, ISNULL(r.ReceivedQty, 0))                           AS SLNHAP,
    CONVERT(smalldatetime, DATEADD(HOUR, 7, x.LastIssueUtc))         AS NGAYXUAT,
    CONVERT(int, ISNULL(x.IssuedQty, 0))                             AS SLXUAT,
    CONVERT(int, ISNULL(b.OnHandQty, 0))                             AS SLCONLAI,
    pp.ModelCode                                                     AS MODEL,
    CONVERT(int, tmp.TmpQty)                                         AS SLCONLAITMP,      -- ton tam YMVN (nhap), NULL neu chua dat
    CONVERT(smallint, COALESCE(rg.ReceiptStatusCode, pl.ReceiptStatusCode)) AS SATUS,
    rg.SpCode                                                        AS SP,
    COALESCE(rg.LineCodes, pl.LineCodes)                             AS LineCodes,
    COALESCE(rg.DeptCode, pl.DeptCode)                               AS DeptCode,
    ml.SiteCode                                                      AS SiteCode,
    ml.MaterialLotId                                                 AS MaterialLotId
FROM MES.FVN_MaterialLot AS ml
LEFT JOIN IFS.FVN_InventoryPart AS ip
       ON ip.SiteCode = ml.SiteCode AND ip.PartNo = ml.PartNo
LEFT JOIN dbo.FVN_PartOperationalProfile AS pp
       ON pp.SiteCode = ml.SiteCode AND pp.PartNo = ml.PartNo
LEFT JOIN MES.FVN_FgLotReceiptRegister AS rg
       ON rg.SiteCode = ml.SiteCode AND rg.MaterialLotId = ml.MaterialLotId
LEFT JOIN MES.FVN_ProductionLot AS pl
       ON pl.MaterialLotId = ml.MaterialLotId
LEFT JOIN MES.FVN_YmvnLotTmp AS tmp
       ON tmp.SiteCode = ml.SiteCode AND tmp.MaterialLotId = ml.MaterialLotId
LEFT JOIN
(
    SELECT SiteCode, PartNo, MaterialLotId, SUM(OnHandQty) AS OnHandQty, SUM(ReservedQty) AS ReservedQty
    FROM MES.FVN_InventoryBalance
    GROUP BY SiteCode, PartNo, MaterialLotId
) AS b
       ON b.SiteCode = ml.SiteCode AND b.PartNo = ml.PartNo AND b.MaterialLotId = ml.MaterialLotId
LEFT JOIN
(
    SELECT SiteCode, PartNo, MaterialLotId, SUM(Quantity) AS ReceivedQty, MIN(TransactionAtUtc) AS FirstReceiptUtc
    FROM MES.FVN_InventoryTransaction
    WHERE MovementType = 'PROD_RECEIPT' AND ReferenceType = 'NHAP_TP'
    GROUP BY SiteCode, PartNo, MaterialLotId
) AS r
       ON r.SiteCode = ml.SiteCode AND r.PartNo = ml.PartNo AND r.MaterialLotId = ml.MaterialLotId
LEFT JOIN
(
    SELECT SiteCode, PartNo, MaterialLotId, ABS(SUM(Quantity)) AS IssuedQty, MAX(TransactionAtUtc) AS LastIssueUtc
    FROM MES.FVN_InventoryTransaction
    WHERE MovementType = 'ISSUE'
    GROUP BY SiteCode, PartNo, MaterialLotId
) AS x
       ON x.SiteCode = ml.SiteCode AND x.PartNo = ml.PartNo AND x.MaterialLotId = ml.MaterialLotId
WHERE ml.LotType = 'FG';
GO

/* 3. Ghi thuoc tinh LOT (thay INSERT/UPDATE dbo.FVN_STOCKTP). SLNHAP/NGAYNHAP do so cai (NhapTpReceivingService) ghi, KHONG ghi o day. */
IF OBJECT_ID(N'MES.usp_FVN_FgLotRegister_Upsert', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgLotRegister_Upsert AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgLotRegister_Upsert
    @SiteCode          nvarchar(30),
    @MaterialLotId     bigint,
    @ShiftCode         smallint      = NULL,
    @PlannedQty        int           = NULL,
    @ReceiptStatusCode smallint      = NULL,
    @LineCodes         nvarchar(20)  = NULL,
    @DeptCode          nvarchar(20)  = NULL,
    @ProductionDate    smalldatetime = NULL,
    @SpCode            nvarchar(200) = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @SiteCode IS NULL OR @MaterialLotId IS NULL OR @MaterialLotId <= 0
        THROW 59630, N'FgLotRegister_Upsert: SiteCode and MaterialLotId are required.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId = @MaterialLotId AND SiteCode = @SiteCode)
        THROW 59631, N'FgLotRegister_Upsert: MaterialLotId does not exist in this Site.', 1;

    UPDATE MES.FVN_FgLotReceiptRegister WITH (UPDLOCK, HOLDLOCK)
       SET ShiftCode         = ISNULL(@ShiftCode, ShiftCode),
           PlannedQty        = ISNULL(@PlannedQty, PlannedQty),
           ReceiptStatusCode = ISNULL(@ReceiptStatusCode, ReceiptStatusCode),
           LineCodes         = ISNULL(@LineCodes, LineCodes),
           DeptCode          = ISNULL(@DeptCode, DeptCode),
           ProductionDate    = ISNULL(@ProductionDate, ProductionDate),
           SpCode            = ISNULL(@SpCode, SpCode),
           UpdatedAtUtc      = SYSUTCDATETIME()
     WHERE SiteCode = @SiteCode AND MaterialLotId = @MaterialLotId;

    IF @@ROWCOUNT = 0
        INSERT MES.FVN_FgLotReceiptRegister
            (SiteCode, MaterialLotId, ShiftCode, PlannedQty, ReceiptStatusCode, LineCodes, DeptCode, ProductionDate, SpCode)
        VALUES
            (@SiteCode, @MaterialLotId, @ShiftCode, @PlannedQty, @ReceiptStatusCode, @LineCodes, @DeptCode, @ProductionDate, @SpCode);
END;
GO

/* 4. Dong/mo LOT theo ma LOT (thay UPDATE dbo.FVN_STOCKTP SET SATUS). Tra ve so dong tac dong (0 hoac 1). */
IF OBJECT_ID(N'MES.usp_FVN_FgLotRegister_SetStatus', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_FgLotRegister_SetStatus AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_FgLotRegister_SetStatus
    @SiteCode   nvarchar(30),
    @LotNo      nvarchar(120),
    @StatusCode smallint            -- 1 = ket thuc LOT, 0 = mo lai
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @MaterialLotId bigint, @Cnt int;
    SELECT @Cnt = COUNT(*), @MaterialLotId = MAX(MaterialLotId)
    FROM MES.FVN_MaterialLot WHERE SiteCode = @SiteCode AND LotNo = @LotNo AND LotType = 'FG';
    IF @Cnt = 0 THROW 59632, N'FgLotRegister_SetStatus: LOT not found in MES.FVN_MaterialLot (FG).', 1;
    IF @Cnt > 1 THROW 59633, N'FgLotRegister_SetStatus: LOT identifies more than one FG part; resolve by MaterialLotId.', 1;
    EXEC MES.usp_FVN_FgLotRegister_Upsert @SiteCode = @SiteCode, @MaterialLotId = @MaterialLotId, @ReceiptStatusCode = @StatusCode;
    SELECT CONVERT(int, 1) AS RowsAffected;
END;
GO

/* 5. Chuyen 6 object sang view canonical. Mot transaction; luu ban cu truoc khi ALTER. */
BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @targets TABLE (Seq int IDENTITY(1,1) PRIMARY KEY, SchemaName sysname, ObjName sysname, ObjType varchar(20));
    INSERT @targets (SchemaName, ObjName, ObjType) VALUES
        (N'dbo', N'vFVN_NhapTP',                           'VIEW'),
        (N'MES', N'vw_FVN_StockPartVariants',              'VIEW'),
        (N'MES', N'vw_FVN_ProductionLotItemIdStatus',      'VIEW'),
        (N'dbo', N'usp_FVN_Report_CurrentStock',           'PROCEDURE'),
        (N'dbo', N'Usp_Qrcode_Update_Stock2405',           'PROCEDURE'),
        (N'MES', N'usp_FVN_DeliveryPartKey_ResolveFromLots','PROCEDURE');

    DECLARE @i int = 1, @n int = (SELECT COUNT(*) FROM @targets);
    DECLARE @sch sysname, @obj sysname, @typ varchar(20), @oid int, @def nvarchar(max), @new nvarchar(max), @pos int;
    DECLARE @new_name nvarchar(60) = N'MES.vw_FVN_FgLotRegister';

    WHILE @i <= @n
    BEGIN
        SELECT @sch = SchemaName, @obj = ObjName, @typ = ObjType FROM @targets WHERE Seq = @i;
        SET @oid = OBJECT_ID(QUOTENAME(@sch) + N'.' + QUOTENAME(@obj));
        SET @def = CASE WHEN @oid IS NULL THEN NULL ELSE OBJECT_DEFINITION(@oid) END;

        IF @def IS NULL
            PRINT N'209B: bo qua (khong ton tai): ' + @sch + N'.' + @obj;
        ELSE IF @def NOT LIKE N'%FVN[_]STOCKTP%'
            PRINT N'209B: da sach (khong con FVN_STOCKTP): ' + @sch + N'.' + @obj;
        ELSE
        BEGIN
            INSERT MES.FVN_LegacyObjectArchive (MigrationVersion, SchemaName, ObjectName, ObjectType, DefinitionText)
            VALUES ('209B', @sch, @obj, @typ, @def);

            SET @new = @def COLLATE Latin1_General_CI_AS;
            SET @new = REPLACE(@new, N'[dbo].[vFVN_STOCKTP]', @new_name);
            SET @new = REPLACE(@new, N'[dbo].[FVN_STOCKTP]',  @new_name);
            SET @new = REPLACE(@new, N'dbo.vFVN_STOCKTP',     @new_name);
            SET @new = REPLACE(@new, N'dbo.FVN_STOCKTP',      @new_name);
            SET @new = REPLACE(@new, N'vFVN_STOCKTP',         N'vw_FVN_FgLotRegister');   -- chi con trong comment/chuoi
            SET @new = REPLACE(@new, N'FVN_STOCKTP',          N'FVN_FgLotRegister');      -- nt.

            /*
               OBJECT_DEFINITION may preserve leading comments and SET ANSI_NULLS /
               SET QUOTED_IDENTIFIER statements. Strip only leading comments, then
               locate the DDL keyword instead of assuming it is at character 1.
               Keep SET statements: SQL Server requires their captured settings.
            */
            SET @new = LTRIM(@new);
            WHILE LEN(@new) > 0 AND UNICODE(LEFT(@new, 1)) IN (9, 10, 13, 32)
                SET @new = SUBSTRING(@new, 2, LEN(@new));
            WHILE LEFT(@new, 2) = N'/*'
            BEGIN
                SET @pos = CHARINDEX(N'*/', @new, 3);
                IF @pos = 0 BREAK;
                SET @new = LTRIM(SUBSTRING(@new, @pos + 2, LEN(@new)));
            END;
            WHILE LEFT(@new, 2) = N'--'
            BEGIN
                SET @pos = CHARINDEX(CHAR(10), @new);
                IF @pos = 0
                BEGIN
                    SET @new = N'';
                    BREAK;
                END;
                SET @new = LTRIM(SUBSTRING(@new, @pos + 1, LEN(@new)));
            END;

            /* Convert CREATE [OR ALTER] to ALTER at its actual position. */
            SET @pos = PATINDEX(N'%[Cc][Rr][Ee][Aa][Tt][Ee] [Oo][Rr] [Aa][Ll][Tt][Ee][Rr]%', @new);
            IF @pos > 0
                SET @new = STUFF(@new, @pos, 15, N'ALTER');
            ELSE
            BEGIN
                SET @pos = PATINDEX(N'%[Cc][Rr][Ee][Aa][Tt][Ee]%', @new);
                IF @pos > 0
                    SET @new = STUFF(@new, @pos, 6, N'ALTER');
                ELSE
                BEGIN
                    SET @pos = PATINDEX(N'%[Aa][Ll][Tt][Ee][Rr]%', @new);
                    IF @pos = 0
                        THROW 59640, N'209B: definition has no CREATE/ALTER DDL after leading comments; aborting.', 1;
                END;
            END;

            EXEC (@new);
            PRINT N'209B: da chuyen sang MES.vw_FVN_FgLotRegister: ' + @sch + N'.' + @obj;
        END;
        SET @i += 1;
    END;

    /* Khong con object nao (ngoai nhom bi go cung bang) tham chieu bang/view cu. */
    DECLARE @Blockers int;
    EXEC MES.usp_FVN_LegacyInventory_RetirementGate @BlockerCount = @Blockers OUTPUT, @Quiet = 0, @IgnoreData = 1;
    IF @Blockers > 0 THROW 59641, N'209B: retirement gate still reports BLOCKER rows (see result set). Rolled back.', 1;

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209B')
        INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
        VALUES ('209B', N'Canonical FG lot register (MES.FVN_FgLotReceiptRegister + MES.vw_FVN_FgLotRegister); 6 legacy-dependent SQL objects moved off dbo.FVN_STOCKTP');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '209B';
GO
