/* 407 - (1) Bản chụp danh sách LOT khi tem HU chuyển sang PRINTED. (2) Chấp nhận QR tham chiếu FG/WIP: FVN3RF| / FVN3RW|.
   - Chụp bằng trigger trên sổ in nên áp dụng cho mọi đường ghi. In lại cùng QR sao chép đúng bản chụp đầu tiên.
   - Không chụp bù cho lượt in đã có. Chạy TRƯỚC khi deploy ứng dụng. Chạy trên DB test trước.
   - Rollback: Rollback/407_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68170,N'Migration 407 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='406')
    THROW 68171,N'Cần migration 406 trước 407.',1;
GO
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrintContent',N'U') IS NULL
    CREATE TABLE MES.FVN_HandlingUnitLabelPrintContent
    (
        LabelPrintId bigint NOT NULL,
        HandlingUnitId bigint NOT NULL,
        MaterialLotId bigint NOT NULL,
        QrPayload nvarchar(850) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        LotNo nvarchar(120) NOT NULL,
        Quantity decimal(19,6) NOT NULL,
        Uom nvarchar(20) NULL,
        CapturedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HULabelPrintContent_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT PK_FVN_HandlingUnitLabelPrintContent PRIMARY KEY(LabelPrintId,MaterialLotId),
        INDEX IX_FVN_HULabelPrintContent_Hu NONCLUSTERED(HandlingUnitId,LabelPrintId)
    );

IF OBJECT_ID(N'MES.tr_FVN_HULabelPrintContent_Immutable',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HULabelPrintContent_Immutable ON MES.FVN_HandlingUnitLabelPrintContent AFTER UPDATE,DELETE AS
BEGIN
    IF EXISTS(SELECT 1 FROM deleted) THROW 68172,N''Bản chụp nội dung tem chỉ được thêm, không sửa/xóa.'',1;
END;');

IF OBJECT_ID(N'MES.tr_FVN_HULabelPrint_CaptureContent',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HULabelPrint_CaptureContent ON MES.FVN_HandlingUnitLabelPrint AFTER INSERT,UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS(SELECT 1 FROM inserted WHERE PrintStatus=''PRINTED'') RETURN;
    DECLARE @T TABLE(LabelPrintId bigint PRIMARY KEY,HandlingUnitId bigint,Qr nvarchar(850),FirstPrintId bigint NULL);
    INSERT @T(LabelPrintId,HandlingUnitId,Qr,FirstPrintId)
    SELECT i.LabelPrintId,h.HandlingUnitId,h.QrPayload,
           (SELECT MIN(s.LabelPrintId) FROM MES.FVN_HandlingUnitLabelPrintContent s
            WHERE s.HandlingUnitId=h.HandlingUnitId AND s.QrPayload=h.QrPayload)
    FROM inserted i
    JOIN MES.FVN_HandlingUnit h
      ON h.HandlingUnitId=COALESCE(i.HandlingUnitId,CASE WHEN i.LabelSubjectType=''HU'' THEN i.LabelSubjectId END)
    WHERE i.PrintStatus=''PRINTED''
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLabelPrintContent x WHERE x.LabelPrintId=i.LabelPrintId);

    INSERT MES.FVN_HandlingUnitLabelPrintContent(LabelPrintId,HandlingUnitId,MaterialLotId,QrPayload,PartNo,LotNo,Quantity,Uom)
    SELECT t.LabelPrintId,t.HandlingUnitId,s.MaterialLotId,t.Qr,s.PartNo,s.LotNo,s.Quantity,s.Uom
    FROM @T t JOIN MES.FVN_HandlingUnitLabelPrintContent s ON s.LabelPrintId=t.FirstPrintId;

    INSERT MES.FVN_HandlingUnitLabelPrintContent(LabelPrintId,HandlingUnitId,MaterialLotId,QrPayload,PartNo,LotNo,Quantity,Uom)
    SELECT t.LabelPrintId,t.HandlingUnitId,c.MaterialLotId,t.Qr,c.PartNo,ml.LotNo,c.PackedQty,c.Uom
    FROM @T t
    JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=t.HandlingUnitId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
    WHERE t.FirstPrintId IS NULL;
END;');

IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitLabelContent',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitLabelContent AS
WITH f AS
(
    SELECT s.HandlingUnitId,MIN(s.LabelPrintId) AS LabelPrintId
    FROM MES.FVN_HandlingUnitLabelPrintContent s
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=s.HandlingUnitId AND h.QrPayload=s.QrPayload
    GROUP BY s.HandlingUnitId
)
SELECT s.HandlingUnitId,s.MaterialLotId,s.PartNo,s.LotNo,s.Quantity,s.Uom,CONVERT(bit,1) AS IsSnapshot
FROM f JOIN MES.FVN_HandlingUnitLabelPrintContent s ON s.LabelPrintId=f.LabelPrintId
UNION ALL
SELECT c.HandlingUnitId,c.MaterialLotId,c.PartNo,ml.LotNo,c.PackedQty,c.Uom,CONVERT(bit,0)
FROM MES.FVN_HandlingUnitContent c
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
WHERE NOT EXISTS(SELECT 1 FROM f WHERE f.HandlingUnitId=c.HandlingUnitId);');

/* ---------- Validator: thêm FVN3RF| / FVN3RW| cạnh FVN3R| (405) ---------- */
DECLARE @Def nvarchar(max),@Anchor nvarchar(400),@Add nvarchar(max),@P int,@Name sysname,@i int=1;
WHILE @i<=2
BEGIN
    SET @Name=CASE @i WHEN 1 THEN N'MES.ufn_FVN_QrV3Check' ELSE N'MES.ufn_FVN_QrV3Json' END;
    SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Name,N'FN'));
    IF @Def IS NULL THROW 68173,N'Thiếu hàm kiểm QR v3.',1;
    IF CHARINDEX(N'FVN3RF|',@Def)=0
    BEGIN
        SET @Anchor=CASE @i WHEN 1 THEN N'IF @Qr IS NULL OR LEN(@Qr)<5 OR LEN(@Qr)>850 RETURN 0;'
                             ELSE N'IF @Qr IS NULL OR MES.ufn_FVN_QrV3Check(@Qr,NULL)=0 RETURN NULL;' END;
        SET @Add=CASE @i WHEN 1 THEN N'
    IF LEFT(@Qr,7) COLLATE Latin1_General_BIN2 IN(N''FVN3RF|'',N''FVN3RW|'')
    BEGIN
        DECLARE @TId nvarchar(850)=SUBSTRING(@Qr,8,850);
        IF DATALENGTH(@TId) NOT IN(52,72) RETURN 0;
        IF PATINDEX(N''%[^A-Za-z0-9]%'',REPLACE(@TId,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0 RETURN 0;
        IF @LabelId IS NOT NULL AND @TId COLLATE Latin1_General_100_BIN2<>CONVERT(nvarchar(36),@LabelId) COLLATE Latin1_General_100_BIN2 RETURN 0;
        RETURN 1;
    END;'
        ELSE N'
    IF LEFT(@Qr,7) COLLATE Latin1_General_BIN2 IN(N''FVN3RF|'',N''FVN3RW|'') RETURN NULL;' END;
        SET @P=CHARINDEX(@Anchor,@Def);
        IF @P=0 THROW 68174,N'Hàm kiểm QR v3 không khớp mốc cần vá.',1;
        SET @Def=STUFF(@Def,@P+LEN(@Anchor),0,@Add);
        SET @P=CHARINDEX(N'CREATE',@Def);
        IF @P>0 SET @Def=STUFF(@Def,@P,6,N'ALTER');
        EXEC sys.sp_executesql @Def;
    END;
    SET @i+=1;
END;

IF MES.ufn_FVN_QrV3Check(N'FVN3RF|3f2504e0-4f89-11d3-9a0c-0305e82c3301','3f2504e0-4f89-11d3-9a0c-0305e82c3301')<>1
 OR MES.ufn_FVN_QrV3Check(N'FVN3RW|3f2504e0-4f89-11d3-9a0c-0305e82c3301','00000000-0000-0000-0000-000000000001')<>0
 OR MES.ufn_FVN_QrV3Json(N'FVN3RF|3f2504e0-4f89-11d3-9a0c-0305e82c3301') IS NOT NULL
    THROW 68175,N'Self-test QR tham chiếu FG/WIP thất bại.',1;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='407')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('407',N'HU label content snapshot; FG/WIP reference QR');
COMMIT TRANSACTION;
GO
