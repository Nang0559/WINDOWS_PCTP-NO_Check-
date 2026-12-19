/* 375 - Nới các cột lưu QR HU/pallet lên 850 ký tự cho QR FVN v3 (UNIFIED_LABEL_STANDARD.md §4).
   LÝ DO: QR v3 = "FVN|"+Base64URL(JSON) dài điển hình ~270, tối đa lý thuyết ~759 ký tự (FvnLabelCodec.MaxQrLength=850).
   MES.FVN_HandlingUnit.QrPayload đang nvarchar(120) và FVN_HandlingUnitLabelPrint.QrPayloadSnapshot nvarchar(500).
   QR do C# dựng (FvnLabelIssuer); SQL chỉ lưu và so khớp chuỗi, KHÔNG dựng/parse QR.
   1. Nới (chỉ tăng độ dài, giữ nguyên COLLATE và NULL/NOT NULL) cho bảng lõi HU + lịch sử in và các bảng vệ tinh mang QR HU/pallet.
   2. FVN_HandlingUnitLabelPrint.QrPayloadHash là cột computed PERSISTED + index IX_FVN_HULabelPrint_Qr_Time: drop, nới, tạo lại.
      Biểu thức băm giữ nguyên kết quả cho chuỗi <=500 ký tự (cùng byte UTF-16), nên hash của dữ liệu cũ không đổi; chỉ bỏ giới hạn cắt
      varbinary(1000) (sẽ cắt âm thầm QR dài hơn 500 ký tự).
   3. Trước khi ALTER kiểm tra: cột nằm trong computed column khác, hoặc khóa index vượt 1700 byte (900 với clustered) => THROW nêu rõ tên.
   KHÔNG thêm CHECK 'FVN|%' và KHÔNG đổi dữ liệu: các writer 350/370/371 vẫn ghi QR cũ cho tới khi được chuyển sang C#;
   chặn QR cũ là bước cutover sau cùng. Còn các procedure có tham số @...Qr... nvarchar(120): xem Diagnostics/375_READINESS_READONLY.sql.
   SQL Server 2016 RTM, không CREATE OR ALTER, chạy lại được. Yêu cầu 374. Rollback: Rollback/375_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66200,N'Migration 375 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='374')
    THROW 66201,N'Cần migration 374 trước 375.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @QrWidth int=850;  /* = FvnLabelCodec.MaxQrLength; test đối chiếu hai giá trị */
    DECLARE @PrintTbl nvarchar(128)=N'MES.FVN_HandlingUnitLabelPrint',@RebuildHash bit=0;

    DECLARE @Targets TABLE(Seq int IDENTITY(1,1) PRIMARY KEY,ObjName nvarchar(128) NOT NULL,ColName sysname NOT NULL,IsCore bit NOT NULL);
    INSERT @Targets(ObjName,ColName,IsCore) VALUES
     (N'MES.FVN_HandlingUnit',N'QrPayload',1),
     (N'MES.FVN_HandlingUnitLabelPrint',N'QrPayloadSnapshot',1),
     (N'MES.FVN_ProductionOutputPallet',N'QrPayload',0),
     (N'MES.FVN_ProductionOutputPalletVoucher',N'QrPayload',0),
     (N'MES.FVN_ComponentPallet',N'QrPayload',0),
     (N'MES.FVN_ComponentLotCombineLine',N'HandlingUnitQrPayload',0),
     (N'MES.FVN_LotPlan',N'ResultQr',0),
     (N'MES.FVN_LotPlanScan',N'QrPayload',0);

    /* --- Bảng lịch sử in: gỡ hash + index phụ thuộc trước khi nới --- */
    DECLARE @PrintObj int=OBJECT_ID(@PrintTbl,N'U'),@PrintLen int=COL_LENGTH(@PrintTbl,N'QrPayloadSnapshot');
    IF @PrintObj IS NOT NULL AND @PrintLen>=0 AND @PrintLen<@QrWidth*2 AND COL_LENGTH(@PrintTbl,N'QrPayloadHash') IS NOT NULL
    BEGIN
        IF EXISTS(SELECT 1 FROM sys.index_columns ic
                  JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
                  JOIN sys.indexes i ON i.object_id=ic.object_id AND i.index_id=ic.index_id
                  WHERE ic.object_id=@PrintObj AND c.name=N'QrPayloadHash' AND i.name<>N'IX_FVN_HULabelPrint_Qr_Time')
            THROW 66203,N'QrPayloadHash được index khác ngoài IX_FVN_HULabelPrint_Qr_Time; xem lại trước khi nới cột.',1;
        IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'IX_FVN_HULabelPrint_Qr_Time' AND object_id=@PrintObj)
            DROP INDEX IX_FVN_HULabelPrint_Qr_Time ON MES.FVN_HandlingUnitLabelPrint;
        ALTER TABLE MES.FVN_HandlingUnitLabelPrint DROP COLUMN QrPayloadHash;
        SET @RebuildHash=1;
    END;

    /* --- Nới từng cột --- */
    DECLARE @i int=1,@n int=(SELECT COUNT(*) FROM @Targets);
    DECLARE @ObjName nvarchar(128),@Col sysname,@IsCore bit,@Obj int,@ColId int,@MaxLen smallint,@IsNull bit,
            @Coll sysname,@Type sysname,@Bad sysname,@Sql nvarchar(1000);
    WHILE @i<=@n
    BEGIN
        SELECT @ObjName=ObjName,@Col=ColName,@IsCore=IsCore FROM @Targets WHERE Seq=@i;
        SET @i+=1;
        SET @Obj=OBJECT_ID(@ObjName,N'U'); SET @ColId=NULL;
        IF @Obj IS NOT NULL
            SELECT @ColId=c.column_id,@MaxLen=c.max_length,@IsNull=c.is_nullable,@Coll=c.collation_name,@Type=t.name
            FROM sys.columns c JOIN sys.types t ON t.user_type_id=c.user_type_id
            WHERE c.object_id=@Obj AND c.name=@Col;
        IF @ColId IS NULL
        BEGIN
            IF @IsCore=1 THROW 66204,N'Thiếu bảng/cột lõi cần nới (MES.FVN_HandlingUnit.QrPayload hoặc FVN_HandlingUnitLabelPrint.QrPayloadSnapshot).',1;
            CONTINUE;
        END;
        IF @Type<>N'nvarchar'
            THROW 66205,N'Cột QR không phải nvarchar; không nới tự động.',1;
        IF @MaxLen=-1 OR @MaxLen>=@QrWidth*2 CONTINUE;

        IF EXISTS(SELECT 1 FROM sys.computed_columns cc WHERE cc.object_id=@Obj AND cc.definition LIKE N'%'+@Col+N'%')
            THROW 66206,N'Cột QR đang nằm trong một computed column; xử lý thủ công trước khi nới.',1;

        SET @Bad=NULL;
        SELECT TOP(1) @Bad=i.name FROM sys.indexes i
        WHERE i.object_id=@Obj AND i.index_id>0
          AND EXISTS(SELECT 1 FROM sys.index_columns k WHERE k.object_id=i.object_id AND k.index_id=i.index_id
                     AND k.column_id=@ColId AND k.is_included_column=0)
          AND (SELECT SUM(CASE WHEN c2.column_id=@ColId THEN @QrWidth*2 ELSE c2.max_length END)
               FROM sys.index_columns k2 JOIN sys.columns c2 ON c2.object_id=k2.object_id AND c2.column_id=k2.column_id
               WHERE k2.object_id=i.object_id AND k2.index_id=i.index_id AND k2.is_included_column=0)
              > CASE WHEN i.type=1 THEN 900 ELSE 1700 END;
        IF @Bad IS NOT NULL
        BEGIN
            DECLARE @Msg nvarchar(300)=CONCAT(N'Index ',@Bad,N' trên ',@ObjName,N'.',@Col,N' vượt giới hạn khóa sau khi nới lên ',@QrWidth,N' ký tự.');
            THROW 66207,@Msg,1;
        END;

        SET @Sql=N'ALTER TABLE '+QUOTENAME(OBJECT_SCHEMA_NAME(@Obj))+N'.'+QUOTENAME(OBJECT_NAME(@Obj))
                +N' ALTER COLUMN '+QUOTENAME(@Col)+N' nvarchar('+CONVERT(nvarchar(10),@QrWidth)+N') COLLATE '+@Coll
                +CASE WHEN @IsNull=1 THEN N' NULL;' ELSE N' NOT NULL;' END;
        EXEC sys.sp_executesql @Sql;
    END;

    /* --- Dựng lại hash + index (động: cột mới tạo trong cùng batch) --- */
    IF @RebuildHash=1
    BEGIN
        EXEC(N'ALTER TABLE MES.FVN_HandlingUnitLabelPrint ADD QrPayloadHash AS
               CONVERT(binary(32),HASHBYTES(''SHA2_256'',CONVERT(varbinary(1700),QrPayloadSnapshot))) PERSISTED;');
        EXEC(N'CREATE INDEX IX_FVN_HULabelPrint_Qr_Time
               ON MES.FVN_HandlingUnitLabelPrint(QrPayloadHash,RequestedAtUtc DESC,LabelPrintId DESC)
               INCLUDE(QrPayloadSnapshot,LabelSubjectType,LabelSubjectId,PrintPurpose,PrintStatus,
                       ReprintReason,PreviousLabelDisposition,LabelTemplateCode,LabelTemplateVersion);');
    END;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='375')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('375',N'FVN QR v3: widen HU/print/pallet QR columns to 850');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT OBJECT_SCHEMA_NAME(c.object_id)+N'.'+OBJECT_NAME(c.object_id) AS TableName,c.name AS ColumnName,c.max_length/2 AS MaxChars
FROM sys.columns c
WHERE (c.object_id=OBJECT_ID(N'MES.FVN_HandlingUnit') AND c.name=N'QrPayload')
   OR (c.object_id=OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint') AND c.name=N'QrPayloadSnapshot');
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='375';
GO
