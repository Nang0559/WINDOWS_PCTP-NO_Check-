/* 377 - Nới các tham số / biến QR của thủ tục SQL lên 850 ký tự cho QR FVN v3 (UNIFIED_LABEL_STANDARD.md §4; sau 375).
   LÝ DO: 375 đã nới CỘT lưu QR lên 850 (= FvnLabelCodec.MaxQrLength) nhưng hàng chục thủ tục vẫn khai @...Qr... nvarchar(120/400/500).
   QR v3 điển hình ~312 ký tự (1 LOT), ~459 (3 LOT), ~826 (8 LOT) => truyền vào tham số hẹp bị CẮT ÂM THẦM (T-SQL không báo lỗi),
   ví dụ MES.usp_FVN_HandlingUnit_LabelPrintRequest (@QrPayload nvarchar(120)) sẽ ghi yêu cầu in với QR sai.
   CÁCH LÀM (không đổi hành vi, chỉ tăng độ dài kiểu dữ liệu):
   1. Tập thủ tục đích = (a) mọi thủ tục MES/dbo có tham số tên chứa 'Qr' kiểu nvarchar hẹp hơn 850 (đọc từ sys.parameters của DB thật,
      trừ @QrStream, @QrKey, @CombineQrPayload, @DocQrTable: không phải chuỗi QR HU), (b) các writer/reader HU đã biết (danh sách tường minh bên dưới).
   2. Với từng thủ tục: đọc OBJECT_DEFINITION, thay các khai báo "<tên biến QR> nvarchar(120|400|500)" và cột bảng-biến cùng tên
      thành nvarchar(850), CREATE->ALTER, chạy lại bằng sp_executesql. Sao lưu định nghĩa cũ vào MES.FVN_QrProcWiden377Backup
      (Rollback/377_ROLLBACK.sql khôi phục). Không khớp mốc nào = thủ tục đó giữ nguyên (chạy lại an toàn).
   3. KIỂM CUỐI: nếu còn tham số QR hẹp (ngoài danh sách loại trừ) => THROW 66377 nêu tên, ROLLBACK toàn bộ (DDL nằm trong giao dịch).
   4. Chỉ ĐỌC: liệt kê các cột bảng còn QR hẹp (không tự nới: có thể nằm trong index/computed column, xử lý riêng như 375).
   KHÔNG sửa logic, KHÔNG dựng QR, KHÔNG đổi dữ liệu. Việc nối @LabelId/@IssuedQr vào writer là migration sau (378).
   SQL Server 2016 RTM, không CREATE OR ALTER, chạy lại được. Yêu cầu 375. Rollback: Rollback/377_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66700,N'Migration 377 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='375')
    THROW 66701,N'Cần migration 375 trước 377.',1;
GO
IF OBJECT_ID(N'MES.FVN_QrProcWiden377Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_QrProcWiden377Backup
    (
        BackupId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_QrProcWiden377Backup PRIMARY KEY,
        ObjectName nvarchar(300) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,
        ChangedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_QrProcWiden377Backup_At DEFAULT SYSUTCDATETIME()
    );
GO
IF OBJECT_ID(N'dbo.usp_FVN_377_WidenQr',N'P') IS NULL EXEC(N'CREATE PROCEDURE dbo.usp_FVN_377_WidenQr AS RETURN 0;');
GO
ALTER PROCEDURE dbo.usp_FVN_377_WidenQr @Proc nvarchar(300), @Changed bit OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET @Changed=0;
    DECLARE @Id int=OBJECT_ID(@Proc,N'P');
    IF @Id IS NULL RETURN;                                         /* thủ tục không tồn tại trong DB này: bỏ qua */
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(@Id),@New nvarchar(max),@Pos int;
    IF @Def IS NULL THROW 66710,N'Không đọc được định nghĩa thủ tục (mã hóa hoặc thiếu quyền VIEW DEFINITION).',1;
    SET @New=@Def;

    /* Tên (không phân biệt hoa/thường, khớp cả hậu tố) của biến/tham số/cột QR: "QR" bắt mọi tên kết thúc bằng Qr
       (@SourceQr, @ReceivedQr, @PalletQr, @PQr...), "QRPAYLOAD" bắt @QrPayload/@HandlingUnitQrPayload/@SourceQrPayload/cột QrPayload. */
    DECLARE @Names TABLE(N nvarchar(60) NOT NULL PRIMARY KEY);
    INSERT @Names(N) VALUES(N'QR'),(N'QRPAYLOAD'),(N'QR353');
    INSERT @Names(N)
    SELECT DISTINCT UPPER(pa.name) FROM sys.parameters pa
    WHERE pa.object_id=@Id AND pa.name LIKE N'%Qr%' AND UPPER(pa.name) NOT IN(N'@QRSTREAM',N'@QRKEY',N'@COMBINEQRPAYLOAD',N'@DOCQRTABLE')
      AND NOT EXISTS(SELECT 1 FROM @Names x WHERE x.N=UPPER(pa.name));

    /* Quét "<tên><khoảng trắng>nvarchar(<120|240|400|500>)": chịu căn cột (nhiều dấu cách/tab/xuống dòng); 3 chữ số -> 3 chữ số
       nên vị trí không lệch khi STUFF. */
    DECLARE @US nvarchar(max)=UPPER(@New),@NameN nvarchar(60),@FromS int,@PosS int,@QS int,@Digits nvarchar(3);
    DECLARE nc CURSOR LOCAL FAST_FORWARD FOR SELECT N FROM @Names;
    OPEN nc; FETCH NEXT FROM nc INTO @NameN;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @FromS=1;
        WHILE 1=1
        BEGIN
            SET @PosS=CHARINDEX(@NameN,@US,@FromS);
            IF @PosS=0 BREAK;
            SET @FromS=@PosS+LEN(@NameN);
            SET @QS=@FromS;
            WHILE SUBSTRING(@US,@QS,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @QS+=1;
            IF @QS=@FromS OR SUBSTRING(@US,@QS,8)<>N'NVARCHAR' CONTINUE;
            SET @QS+=8;
            WHILE SUBSTRING(@US,@QS,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @QS+=1;
            IF SUBSTRING(@US,@QS,1)<>N'(' CONTINUE;
            SET @QS+=1;
            WHILE SUBSTRING(@US,@QS,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @QS+=1;
            SET @Digits=SUBSTRING(@US,@QS,3);
            IF @Digits IN(N'120',N'240',N'400',N'500') AND SUBSTRING(@US,@QS+3,1) NOT LIKE N'[0-9]'
            BEGIN
                SET @New=STUFF(@New,@QS,3,N'850');
                SET @US=STUFF(@US,@QS,3,N'850');
            END;
        END;
        FETCH NEXT FROM nc INTO @NameN;
    END;
    CLOSE nc; DEALLOCATE nc;

    /* Khóa chính trên cột QR của bảng biến/bảng tạm: nvarchar(850) = 1700 byte vượt 900 byte của clustered key (cảnh báo,
       lỗi khi giá trị dài). Chỉ dùng để khử trùng và các nơi dùng đều đã SELECT DISTINCT: bỏ PRIMARY KEY, giữ NOT NULL. */
    SET @New=REPLACE(@New,N'QrPayload nvarchar(850) NOT NULL PRIMARY KEY',N'QrPayload nvarchar(850) NOT NULL');
    SET @New=REPLACE(@New,N'Qr nvarchar(850) NOT NULL PRIMARY KEY',N'Qr nvarchar(850) NOT NULL');

    /* Đọc danh sách QR từ XML bằng value(...,'nvarchar(120)') cũng cắt QR dài: chỉ nới ở thủ tục nhận danh sách QR. */
    IF @Proc IN(N'[MES].[usp_FVN_ComponentHU_Split]',N'[MES].[usp_FVN_ComponentHU_SplitMulti]',N'[MES].[usp_FVN_ComponentHU_Merge]',
                N'[MES].[usp_FVN_FgManualCombine]',N'[MES].[usp_FVN_ComponentHU_LabelData]')
    BEGIN
        SET @New=REPLACE(@New,N'''.'',''nvarchar(120)''',N'''.'',''nvarchar(850)''');
        SET @New=REPLACE(@New,N'''.'', ''nvarchar(120)''',N'''.'', ''nvarchar(850)''');
        SET @New=REPLACE(@New,N'''.'',''nvarchar(400)''',N'''.'',''nvarchar(850)''');
        SET @New=REPLACE(@New,N'''.'', ''nvarchar(400)''',N'''.'', ''nvarchar(850)''');
        SET @New=REPLACE(@New,N'''@qr'',''nvarchar(120)''',N'''@qr'',''nvarchar(850)''');
    END;

    IF @New=@Def RETURN;                                           /* không có gì để nới (đã nới hoặc không dùng) */

    /* Định nghĩa lưu trong DB có thể là CREATE/ALTER, thừa khoảng trắng, tab hoặc xuống dòng giữa hai từ khóa:
       quét từng "CREATE" (bỏ qua mọi khoảng trắng) đến khi theo sau là PROC; nếu đã là ALTER...PROC thì giữ nguyên. */
    DECLARE @U nvarchar(max)=UPPER(@New),@From int=1,@Q int,@Found int=0,@IsAlter bit=0;
    WHILE 1=1
    BEGIN
        SET @Pos=CHARINDEX(N'CREATE',@U,@From);
        IF @Pos=0 BREAK;
        SET @Q=@Pos+6;
        WHILE SUBSTRING(@U,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@U,@Q,4)=N'PROC' BEGIN SET @Found=@Pos; BREAK; END;
        SET @From=@Pos+6;
    END;
    IF @Found=0
    BEGIN
        SET @From=1;
        WHILE 1=1
        BEGIN
            SET @Pos=CHARINDEX(N'ALTER',@U,@From);
            IF @Pos=0 BREAK;
            SET @Q=@Pos+5;
            WHILE SUBSTRING(@U,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
            IF SUBSTRING(@U,@Q,4)=N'PROC' BEGIN SET @IsAlter=1; BREAK; END;
            SET @From=@Pos+5;
        END;
    END;
    IF @Found>0 SET @New=STUFF(@New,@Found,6,N'ALTER');
    ELSE IF @IsAlter=0
    BEGIN
        DECLARE @Diag nvarchar(600)=CONCAT(N'Không nhận diện được CREATE/ALTER PROCEDURE của ',@Proc,N'. Đầu định nghĩa: ',
            REPLACE(REPLACE(REPLACE(LEFT(@Def,160),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' '));
        THROW 66711,@Diag,1;
    END;

    INSERT MES.FVN_QrProcWiden377Backup(ObjectName,DefinitionBefore) VALUES(@Proc,@Def);
    EXEC sys.sp_executesql @New;
    SET @Changed=1;
END;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    /* ---------- 1. Tập thủ tục đích ---------- */
    DECLARE @Targets TABLE(Seq int IDENTITY(1,1) PRIMARY KEY,ProcName nvarchar(300) NOT NULL UNIQUE);
    INSERT @Targets(ProcName)
    SELECT DISTINCT QUOTENAME(SCHEMA_NAME(p.schema_id))+N'.'+QUOTENAME(p.name)
    FROM sys.procedures p
    JOIN sys.parameters pa ON pa.object_id=p.object_id
    JOIN sys.types t ON t.user_type_id=pa.user_type_id
    WHERE SCHEMA_NAME(p.schema_id) IN(N'MES',N'dbo') AND pa.name LIKE N'%Qr%'
      AND UPPER(pa.name) NOT IN(N'@QRSTREAM',N'@QRKEY',N'@COMBINEQRPAYLOAD',N'@DOCQRTABLE')
      AND t.name=N'nvarchar' AND pa.max_length>0 AND pa.max_length<1700;
    INSERT @Targets(ProcName)
    SELECT v.ProcName FROM (VALUES
        (N'[MES].[usp_FVN_HandlingUnit_Create]'),(N'[MES].[usp_FVN_HandlingUnit_AllocateQr]'),(N'[MES].[usp_FVN_HandlingUnitOperation_CreateOutput]'),
        (N'[MES].[usp_FVN_ComponentLot_SyncTemHandlingUnit]'),(N'[MES].[usp_FVN_ComponentLot_IssueTem]'),(N'[MES].[usp_FVN_ComponentTem_Split]'),
        (N'[MES].[usp_FVN_ComponentHU_Split]'),(N'[MES].[usp_FVN_ComponentHU_SplitMulti]'),(N'[MES].[usp_FVN_ComponentHU_Merge]'),
        (N'[MES].[usp_FVN_ComponentHU_LabelData]'),(N'[MES].[usp_FVN_FgHU_SplitMulti]'),(N'[MES].[usp_FVN_FgManualCombine]'),
        (N'[MES].[usp_FVN_Delivery_ScanAndAllocate]'),(N'[MES].[usp_FVN_Delivery_ScanMultiLotHandlingUnit]')) v(ProcName)
    WHERE NOT EXISTS(SELECT 1 FROM @Targets t WHERE t.ProcName=v.ProcName);

    /* ---------- 2. Nới từng thủ tục ---------- */
    DECLARE @i int=1,@n int=(SELECT COUNT(*) FROM @Targets),@P nvarchar(300),@Chg bit,@Done int=0;
    WHILE @i<=@n
    BEGIN
        SELECT @P=ProcName FROM @Targets WHERE Seq=@i; SET @i+=1;
        EXEC dbo.usp_FVN_377_WidenQr @Proc=@P,@Changed=@Chg OUTPUT;
        IF @Chg=1 SET @Done+=1;
    END;

    /* ---------- 3. Kiểm cuối: không còn tham số QR hẹp ---------- */
    DECLARE @Left nvarchar(2000)=NULL;
    SELECT @Left=ISNULL(@Left+N'; ',N'')+SCHEMA_NAME(p.schema_id)+N'.'+p.name+N'('+pa.name+N'='+CONVERT(nvarchar(10),pa.max_length/2)+N')'
    FROM sys.procedures p JOIN sys.parameters pa ON pa.object_id=p.object_id JOIN sys.types t ON t.user_type_id=pa.user_type_id
    WHERE SCHEMA_NAME(p.schema_id) IN(N'MES',N'dbo') AND pa.name LIKE N'%Qr%'
      AND UPPER(pa.name) NOT IN(N'@QRSTREAM',N'@QRKEY',N'@COMBINEQRPAYLOAD',N'@DOCQRTABLE')
      AND t.name=N'nvarchar' AND pa.max_length>0 AND pa.max_length<1700;
    IF @Left IS NOT NULL
    BEGIN
        SET @Left=LEFT(N'377: còn tham số QR hẹp sau khi nới (khai báo khác mẫu, xử lý thủ công rồi chạy lại): '+@Left,2000);
        THROW 66377,@Left,1;
    END;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='377')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('377',N'FVN QR v3: widen QR procedure params/vars to 850');
    COMMIT TRANSACTION;
    SELECT @Done AS ProceduresWidened,@n AS ProceduresChecked;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
DROP PROCEDURE dbo.usp_FVN_377_WidenQr;
GO

/* ---------- 4. Chỉ đọc: cột bảng còn QR hẹp (cần xử lý riêng, xem cách làm của 375) ---------- */
SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS TableName,c.name AS ColumnName,c.max_length/2 AS MaxChars
FROM sys.columns c JOIN sys.objects o ON o.object_id=c.object_id AND o.type=N'U'
JOIN sys.types t ON t.user_type_id=c.user_type_id
WHERE SCHEMA_NAME(o.schema_id) IN(N'MES',N'dbo') AND t.name=N'nvarchar' AND c.max_length>0 AND c.max_length<1700
  AND (c.name LIKE N'%Qr%' AND c.name NOT IN(N'QrStream',N'QrKey',N'QrHash',N'CombineQrPayload'))
ORDER BY TableName,ColumnName;
GO
