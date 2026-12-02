/*
 Migration 132: delivery identity on canonical QR + FG-only inventory allocation.
 Prerequisites: 118, 127. SQL Server 2016. Re-runnable.
 Delivery identity is (SiteCode, CustomerNo, DeliveryKind); inventory source is
 SITE -> FG AREA -> WAREHOUSE -> RACK -> SLOT -> LOT.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 57950,N'Migration 132 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='118')
    THROW 57951,N'Phải chạy migration 118 trước.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127')
    THROW 57952,N'Phải chạy migration 127 trước.',1;
GO
IF COL_LENGTH(N'dbo.FVN_DocQrCode',N'CustomerNo') IS NULL
    ALTER TABLE dbo.FVN_DocQrCode ADD CustomerNo nvarchar(30) NULL;
IF COL_LENGTH(N'dbo.FVN_DocQrCode',N'DeliveryKind') IS NULL
    ALTER TABLE dbo.FVN_DocQrCode ADD DeliveryKind varchar(20) NULL;
IF OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NOT NULL
BEGIN
    IF COL_LENGTH(N'dbo.FVN_DocQrCodeDb',N'CustomerNo') IS NULL
        ALTER TABLE dbo.FVN_DocQrCodeDb ADD CustomerNo nvarchar(30) NULL;
    IF COL_LENGTH(N'dbo.FVN_DocQrCodeDb',N'DeliveryKind') IS NULL
        ALTER TABLE dbo.FVN_DocQrCodeDb ADD DeliveryKind varchar(20) NULL;
END;
GO
/* Backfill only when the old QR uniquely matches a delivery staging row. */
;WITH MatchMain AS
(
    SELECT q.QrRowId,MIN(l.CustomerNo) CustomerNo,MIN(l.DeliveryKind) DeliveryKind,
           COUNT_BIG(*) MatchCount
    FROM dbo.FVN_DocQrCode q
    JOIN dbo.FVN_DeliveryTmpLine l
      ON l.SiteCode=q.SiteCode AND l.STT=q.STTBAN AND l.MAHANG=q.MAHANGHVN
     AND (q.PartNoHvn IS NULL OR l.PartNo=q.PartNoHvn)
    WHERE q.CustomerNo IS NULL OR q.DeliveryKind IS NULL
    GROUP BY q.QrRowId
)
UPDATE q SET CustomerNo=m.CustomerNo,DeliveryKind=m.DeliveryKind
FROM dbo.FVN_DocQrCode q JOIN MatchMain m ON m.QrRowId=q.QrRowId
WHERE m.MatchCount=1;
IF OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NOT NULL
BEGIN
    ;WITH MatchDb AS
    (
        SELECT q.QrRowId,MIN(l.CustomerNo) CustomerNo,MIN(l.DeliveryKind) DeliveryKind,
               COUNT_BIG(*) MatchCount
        FROM dbo.FVN_DocQrCodeDb q
        JOIN dbo.FVN_DeliveryTmpLine l
          ON l.SiteCode=q.SiteCode AND l.STT=q.STTBAN AND l.MAHANG=q.MAHANGHVN
         AND (q.PartNoHvn IS NULL OR l.PartNo=q.PartNoHvn)
        WHERE q.CustomerNo IS NULL OR q.DeliveryKind IS NULL
        GROUP BY q.QrRowId
    )
    UPDATE q SET CustomerNo=m.CustomerNo,DeliveryKind=m.DeliveryKind
    FROM dbo.FVN_DocQrCodeDb q JOIN MatchDb m ON m.QrRowId=q.QrRowId
    WHERE m.MatchCount=1;
END;
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_DocQrCode') AND name=N'IX_FVN_DocQrCode_DeliveryContext')
    CREATE INDEX IX_FVN_DocQrCode_DeliveryContext
      ON dbo.FVN_DocQrCode(SiteCode,CustomerNo,DeliveryKind,STT)
      INCLUDE(STTBAN,MAHANGHVN,PartNoHvn,PartNoFcc,LOTFCC,SLTEMFCC,KETQUA);
IF OBJECT_ID(N'dbo.FVN_DocQrCodeDb',N'U') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM sys.indexes WHERE object_id=OBJECT_ID(N'dbo.FVN_DocQrCodeDb') AND name=N'IX_FVN_DocQrCodeDb_DeliveryContext')
    CREATE INDEX IX_FVN_DocQrCodeDb_DeliveryContext
      ON dbo.FVN_DocQrCodeDb(SiteCode,CustomerNo,DeliveryKind,STT)
      INCLUDE(STTBAN,MAHANGHVN,PartNoHvn,PartNoFcc,LOTFCC,SLTEMFCC,KETQUA);
GO
/* Upgrade the already-deployed insert procedures without changing their payload contract. */
DECLARE @p sysname,@def nvarchar(max);
DECLARE qr CURSOR LOCAL FAST_FORWARD FOR
SELECT N'dbo.usp_FVN_DocQrCode_Insert' UNION ALL
SELECT N'dbo.usp_FVN_DocQrCodeDb_Insert';
OPEN qr; FETCH NEXT FROM qr INTO @p;
WHILE @@FETCH_STATUS=0
BEGIN
    IF OBJECT_ID(@p,N'P') IS NOT NULL
    BEGIN
        SET @def=OBJECT_DEFINITION(OBJECT_ID(@p,N'P'));
        IF @def IS NULL THROW 57953,N'Không đọc được định nghĩa QR insert procedure.',1;
        IF CHARINDEX(N'@CustomerNo nvarchar(30)',@def)=0 OR CHARINDEX(N'@DeliveryKind varchar(20)',@def)=0
        BEGIN
            SET @def=REPLACE(@def,N'@SiteCode nvarchar(30),',
                N'@SiteCode nvarchar(30),'+CHAR(10)+N'        @CustomerNo nvarchar(30),'+CHAR(10)+N'        @DeliveryKind varchar(20),');
            SET @def=REPLACE(@def,N'IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)',
                N'IF NULLIF(LTRIM(RTRIM(@CustomerNo)),N'''') IS NULL OR @DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')'+CHAR(10)+
                N'            THROW 57954, ''CustomerNo/DeliveryKind bắt buộc cho QR giao hàng.'', 1;'+CHAR(10)+
                N'        IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)');
            SET @def=REPLACE(@def,N'SiteCode, LOTFCC, MAHANGFCC, SLTEMFCC, LOTHVN, MAHANGHVN, SLTEMHVN,',
                N'SiteCode, CustomerNo, DeliveryKind, LOTFCC, MAHANGFCC, SLTEMFCC, LOTHVN, MAHANGHVN, SLTEMHVN,');
            SET @def=REPLACE(@def,N'SiteCode,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,',
                N'SiteCode,CustomerNo,DeliveryKind,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,');
            SET @def=REPLACE(@def,N'@SiteCode, @LOTFCC, @MAHANGFCC, @SLTEMFCC, @LOTHVN, @MAHANGHVN, @SLTEMHVN,',
                N'@SiteCode, @CustomerNo, @DeliveryKind, @LOTFCC, @MAHANGFCC, @SLTEMFCC, @LOTHVN, @MAHANGHVN, @SLTEMHVN,');
            SET @def=REPLACE(@def,N'@SiteCode,@LOTFCC,@MAHANGFCC,@SLTEMFCC,@LOTHVN,@MAHANGHVN,@SLTEMHVN,',
                N'@SiteCode,@CustomerNo,@DeliveryKind,@LOTFCC,@MAHANGFCC,@SLTEMFCC,@LOTHVN,@MAHANGHVN,@SLTEMHVN,');
            IF CHARINDEX(N'CustomerNo, DeliveryKind, LOTFCC',@def)=0 AND CHARINDEX(N'CustomerNo,DeliveryKind,LOTFCC',@def)=0
                THROW 57955,N'Không thể nâng cấp QR insert procedure theo mẫu an toàn.',1;
            /* OBJECT_DEFINITION returns CREATE PROCEDURE; execute as ALTER on SQL Server 2016. */
            IF LEFT(LTRIM(@def),6)=N'CREATE'
                SET @def=STUFF(@def,CHARINDEX(N'CREATE',@def),6,N'ALTER');
            EXEC sys.sp_executesql @def;
        END;
    END;
    FETCH NEXT FROM qr INTO @p;
END;
CLOSE qr; DEALLOCATE qr;
GO

/* Ensure already-upgraded insert procedures accept every supported delivery kind. */
DECLARE @insertProc sysname,@insertDef nvarchar(max),@insertNew nvarchar(max);
DECLARE insertQr CURSOR LOCAL FAST_FORWARD FOR
SELECT N'dbo.usp_FVN_DocQrCode_Insert' UNION ALL
SELECT N'dbo.usp_FVN_DocQrCodeDb_Insert';
OPEN insertQr; FETCH NEXT FROM insertQr INTO @insertProc;
WHILE @@FETCH_STATUS=0
BEGIN
    IF OBJECT_ID(@insertProc,N'P') IS NOT NULL
    BEGIN
        SET @insertDef=OBJECT_DEFINITION(OBJECT_ID(@insertProc,N'P'));
        IF @insertDef IS NULL THROW 57960,N'Không đọc được QR insert procedure khi cập nhật DeliveryKind.',1;
        SET @insertNew=@insertDef;
        IF CHARINDEX(N'@DeliveryKind NOT IN (''NORMAL'',''SP'')',@insertNew)>0
            SET @insertNew=REPLACE(@insertNew,
                N'@DeliveryKind NOT IN (''NORMAL'',''SP'')',
                N'@DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')');
        ELSE IF CHARINDEX(N'@DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')',@insertNew)=0
            AND CHARINDEX(N'@DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')',@insertNew)>0
            SET @insertNew=REPLACE(@insertNew,
                N'@DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')',
                N'@DeliveryKind IS NULL OR @DeliveryKind NOT IN (''NORMAL'',''SP'',''DB'',''CUSTOMER'')');
        IF @insertNew<>@insertDef
        BEGIN
            IF LEFT(LTRIM(@insertNew),6)=N'CREATE'
                SET @insertNew=STUFF(@insertNew,CHARINDEX(N'CREATE',@insertNew),6,N'ALTER');
            EXEC sys.sp_executesql @insertNew;
        END;
    END;
    FETCH NEXT FROM insertQr INTO @insertProc;
END;
CLOSE insertQr; DEALLOCATE insertQr;
GO

/* Scope QR candidate selection and atomic claim to the same delivery session. */
DECLARE @take nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_TakeLot',N'P'));
DECLARE @takeOld nvarchar(1000)=N'WHERE SiteCode=@site AND MAHANGHVN=@ma AND ISNULL(KETQUA,N'''' )<>N''DG'' AND ISNULL(SLTEMFCC,0)>0';
DECLARE @takeNew nvarchar(1200)=N'WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind AND MAHANGHVN=@ma AND ISNULL(KETQUA,N'''' )<>N''DG'' AND ISNULL(SLTEMFCC,0)>0';
IF @take IS NULL THROW 57958,N'dbo.usp_FVN_Delivery_TakeLot không tồn tại.',1;
IF CHARINDEX(N'CustomerNo=@customer AND DeliveryKind=@kind',@take)=0
BEGIN
    /* Preserve exact deployed source text; fail closed if it has drifted. */
    SET @take=REPLACE(@take,N'WHERE SiteCode=@site AND MAHANGHVN=@ma AND ISNULL(KETQUA,N'''' )<>N''DG'' AND ISNULL(SLTEMFCC,0)>0',
        N'WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind AND MAHANGHVN=@ma AND ISNULL(KETQUA,N'''' )<>N''DG'' AND ISNULL(SLTEMFCC,0)>0');
    SET @take=REPLACE(@take,N'WHERE SiteCode=@site AND MAHANGHVN=@ma AND ISNULL(KETQUA,N'''')<>N''DG'' AND ISNULL(SLTEMFCC,0)>0',
        N'WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind AND MAHANGHVN=@ma AND ISNULL(KETQUA,N'''')<>N''DG'' AND ISNULL(SLTEMFCC,0)>0');
    SET @take=REPLACE(@take,N'@site nvarchar(30),@ma nvarchar(100)',N'@site nvarchar(30),@ma nvarchar(100),@customer nvarchar(30),@kind varchar(20)');
    SET @take=REPLACE(@take,N'@SiteCode, @CustomerPartNo;',N'@SiteCode, @CustomerPartNo, @CustomerNo, @DeliveryKind;');
    SET @take=REPLACE(@take,N'@SiteCode,@CustomerPartNo;',N'@SiteCode,@CustomerPartNo,@CustomerNo,@DeliveryKind;');
    SET @take=REPLACE(@take,N'WHERE q.SiteCode=@site AND ISNULL(q.KETQUA,N'''' )<>N''DG'';',
        N'WHERE q.SiteCode=@site AND q.CustomerNo=@customer AND q.DeliveryKind=@kind AND ISNULL(q.KETQUA,N'''' )<>N''DG'';');
    SET @take=REPLACE(@take,N'WHERE q.SiteCode=@site AND ISNULL(q.KETQUA,N'''')<>N''DG'';',
        N'WHERE q.SiteCode=@site AND q.CustomerNo=@customer AND q.DeliveryKind=@kind AND ISNULL(q.KETQUA,N'''')<>N''DG'';');
    SET @take=REPLACE(@take,N'@stt int,@site nvarchar(30),@n int OUTPUT',N'@stt int,@site nvarchar(30),@customer nvarchar(30),@kind varchar(20),@n int OUTPUT');
    SET @take=REPLACE(@take,N'@STT, @SiteCode, @affected OUTPUT',N'@STT, @SiteCode, @CustomerNo, @DeliveryKind, @affected OUTPUT');
    SET @take=REPLACE(@take,N'@STT,@SiteCode,@affected OUTPUT',N'@STT,@SiteCode,@CustomerNo,@DeliveryKind,@affected OUTPUT');
    /* Verify both candidate selection and atomic claim were session-scoped. */
    IF (LEN(@take)-LEN(REPLACE(@take,N'CustomerNo=@customer',N'')))/LEN(N'CustomerNo=@customer')<2
       OR (LEN(@take)-LEN(REPLACE(@take,N'DeliveryKind=@kind',N'')))/LEN(N'DeliveryKind=@kind')<2
        THROW 57959,N'Không thể nâng cấp TakeLot theo customer/delivery session; candidate/claim filters thiếu.',1;
    IF LEFT(LTRIM(@take),6)=N'CREATE'
        SET @take=STUFF(@take,CHARINDEX(N'CREATE',@take),6,N'ALTER');
    EXEC sys.sp_executesql @take;
END;
GO

/* Restrict delivery stock planning to active, correctly mapped FG warehouse/rack/slot rows. */
DECLARE @plan nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'P'));
DECLARE @old nvarchar(1000)=N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0';
DECLARE @new nvarchar(3000)=N'JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo AND sl.Quantity>0
        JOIN dbo.FVN_Slot s ON s.SiteCode=sl.SiteCode AND s.SlotId=sl.SlotId AND s.IsActive=1
        JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
        JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1 AND w.AreaCode=''FG''
        JOIN dbo.FVN_Area a ON a.SiteCode=w.SiteCode AND a.AreaCode=w.AreaCode AND a.IsActive=1 AND a.AreaCode=''FG''
        JOIN dbo.FVN_InventoryAreaSlot ia ON ia.SiteCode=s.SiteCode AND ia.SlotId=s.SlotId AND ia.IsActive=1 AND ia.AreaCode=w.AreaCode';
IF @plan IS NULL THROW 57956,N'dbo.usp_FVN_Delivery_ConfirmStockPlan không tồn tại.',1;
IF CHARINDEX(N'ia.AreaCode=w.AreaCode',@plan)=0
BEGIN
    IF CHARINDEX(@old,@plan)=0 THROW 57957,N'Không tìm thấy join SlotLot trong plan; dừng để tránh sửa sai.',1;
    SET @plan=REPLACE(@plan,@old,@new);
    IF LEFT(LTRIM(@plan),6)=N'CREATE'
        SET @plan=STUFF(@plan,CHARINDEX(N'CREATE',@plan),6,N'ALTER');
    EXEC sys.sp_executesql @plan;
END;
GO
/* Do not record 132 unless every required procedure has the new contract. */
IF OBJECT_ID(N'dbo.usp_FVN_DocQrCode_Insert',N'P') IS NULL
   OR OBJECT_ID(N'dbo.usp_FVN_DocQrCodeDb_Insert',N'P') IS NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCode_Insert',N'P')) NOT LIKE N'%@CustomerNo nvarchar(30)%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCode_Insert',N'P')) NOT LIKE N'%@DeliveryKind varchar(20)%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCodeDb_Insert',N'P')) NOT LIKE N'%@CustomerNo nvarchar(30)%'
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_DocQrCodeDb_Insert',N'P')) NOT LIKE N'%@DeliveryKind varchar(20)%'
    THROW 57961,N'Migration 132 chưa nâng cấp đủ QR insert procedure.',1;
DECLARE @verifyTake nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_TakeLot',N'P'));
IF @verifyTake IS NULL
   OR (LEN(@verifyTake)-LEN(REPLACE(@verifyTake,N'CustomerNo=@customer',N'')))/LEN(N'CustomerNo=@customer')<2
   OR (LEN(@verifyTake)-LEN(REPLACE(@verifyTake,N'DeliveryKind=@kind',N'')))/LEN(N'DeliveryKind=@kind')<2
    THROW 57962,N'Migration 132 chưa nâng cấp TakeLot theo customer/delivery session.',1;
IF OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'P') IS NULL
   OR OBJECT_DEFINITION(OBJECT_ID(N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'P')) NOT LIKE N'%ia.AreaCode=w.AreaCode%'
    THROW 57963,N'Migration 132 chưa nâng cấp ConfirmStockPlan theo FG location.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='132')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('132',N'Delivery QR identity scope and FG warehouse/rack/slot allocation');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='132';
GO
