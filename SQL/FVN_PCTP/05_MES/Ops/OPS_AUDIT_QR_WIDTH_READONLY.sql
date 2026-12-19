/* OPS_AUDIT_QR_WIDTH_READONLY
   Chỉ đọc. Kiểm kê MỌI nơi lưu / truyền chuỗi QR đang hẹp hơn FvnLabelCodec.MaxQrLength (850 ký tự = 1700 byte nvarchar),
   vì QR v3 (FVN|Base64URL(JSON)) dài hơn nhiều so với FVN1|<lô>|<STT>. Tham số hoặc biến nvarchar(120) sẽ CẮT IM LẶNG QR dài.
   Dùng kết quả để sinh migration 375 từ định nghĩa đang chạy (không sửa mù theo file lịch sử).
   Không ALTER, không UPDATE. Chạy trong FVN_PCTP với quyền VIEW DEFINITION. SQL Server 2016. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 66140,N'Chỉ chạy trong FVN_PCTP.',1;
DECLARE @TargetChars int=850;

/* 1. Cột lưu QR hẹp hơn 850 ký tự (kèm: có nằm trong index/unique/PK/FK không). */
SELECT N'1_COLUMN' AS Section, s.name+N'.'+t.name AS ObjectName, c.name AS ColumnName,
       ty.name AS TypeName, CASE WHEN ty.name IN(N'nvarchar',N'nchar') THEN c.max_length/2 ELSE c.max_length END AS CurrentChars,
       CASE WHEN EXISTS(SELECT 1 FROM sys.index_columns ic WHERE ic.object_id=c.object_id AND ic.column_id=c.column_id) THEN 1 ELSE 0 END AS InAnyIndex,
       CASE WHEN EXISTS(SELECT 1 FROM sys.index_columns ic JOIN sys.indexes i ON i.object_id=ic.object_id AND i.index_id=ic.index_id
                        WHERE ic.object_id=c.object_id AND ic.column_id=c.column_id AND (i.is_unique=1 OR i.is_primary_key=1)) THEN 1 ELSE 0 END AS InUniqueOrPk,
       CASE WHEN EXISTS(SELECT 1 FROM sys.foreign_key_columns f WHERE (f.parent_object_id=c.object_id AND f.parent_column_id=c.column_id)
                           OR (f.referenced_object_id=c.object_id AND f.referenced_column_id=c.column_id)) THEN 1 ELSE 0 END AS InForeignKey,
       c.is_computed AS IsComputed
FROM sys.columns c
JOIN sys.tables t ON t.object_id=c.object_id
JOIN sys.schemas s ON s.schema_id=t.schema_id
JOIN sys.types ty ON ty.user_type_id=c.user_type_id
WHERE c.name LIKE N'%Qr%' AND ty.name IN(N'nvarchar',N'varchar',N'nchar',N'char')
  AND c.max_length<>-1
  AND (CASE WHEN ty.name IN(N'nvarchar',N'nchar') THEN c.max_length/2 ELSE c.max_length END)<@TargetChars
ORDER BY CurrentChars,ObjectName,ColumnName;

/* 2. Index chứa cột QR: tổng byte khóa sau khi nới lên 850 (giới hạn khóa nonclustered 1700 byte). */
SELECT N'2_INDEX_KEY_BYTES_AFTER_WIDEN' AS Section, s.name+N'.'+t.name AS ObjectName, i.name AS IndexName, i.is_unique AS IsUnique,
       SUM(CASE WHEN c.name LIKE N'%Qr%' AND ty.name IN(N'nvarchar',N'nchar') THEN @TargetChars*2
                WHEN c.max_length=-1 THEN 9999 ELSE c.max_length END) AS KeyBytesAfterWiden,
       CASE WHEN SUM(CASE WHEN c.name LIKE N'%Qr%' AND ty.name IN(N'nvarchar',N'nchar') THEN @TargetChars*2
                          WHEN c.max_length=-1 THEN 9999 ELSE c.max_length END)>1700 THEN N'VƯỢT 1700 - phải tách khóa/dùng hash' ELSE N'OK' END AS Verdict
FROM sys.indexes i
JOIN sys.tables t ON t.object_id=i.object_id
JOIN sys.schemas s ON s.schema_id=t.schema_id
JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=0
JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
JOIN sys.types ty ON ty.user_type_id=c.user_type_id
WHERE i.object_id IN(SELECT c2.object_id FROM sys.columns c2 WHERE c2.name LIKE N'%Qr%')
GROUP BY s.name,t.name,i.name,i.is_unique
HAVING SUM(CASE WHEN c.name LIKE N'%Qr%' THEN 1 ELSE 0 END)>0
ORDER BY ObjectName,IndexName;

/* 3. Tham số thủ tục/hàm tên có Qr, hẹp hơn 850 ký tự (nơi cắt im lặng). */
SELECT N'3_PARAMETER' AS Section, s.name+N'.'+o.name AS ObjectName, o.type_desc AS ObjectType, p.name AS ParameterName,
       CASE WHEN ty.name IN(N'nvarchar',N'nchar') THEN p.max_length/2 ELSE p.max_length END AS CurrentChars, p.is_output AS IsOutput
FROM sys.parameters p
JOIN sys.objects o ON o.object_id=p.object_id AND o.type IN(N'P',N'FN',N'IF',N'TF')
JOIN sys.schemas s ON s.schema_id=o.schema_id
JOIN sys.types ty ON ty.user_type_id=p.user_type_id
WHERE p.name LIKE N'%Qr%' AND ty.name IN(N'nvarchar',N'varchar',N'nchar',N'char') AND p.max_length<>-1
  AND (CASE WHEN ty.name IN(N'nvarchar',N'nchar') THEN p.max_length/2 ELSE p.max_length END)<@TargetChars
ORDER BY CurrentChars,ObjectName,ParameterName;

/* 4. Module có biến cục bộ / bảng tạm khai báo QR hẹp (ứng viên: tìm rộng, cần đọc định nghĩa để xác nhận). */
SELECT N'4_MODULE_LOCAL_DECLARATION_CANDIDATE' AS Section, s.name+N'.'+o.name AS ObjectName, o.type_desc AS ObjectType,
       CASE WHEN m.definition LIKE N'%Qr%nvarchar(120)%' THEN 1 ELSE 0 END AS Has120,
       CASE WHEN m.definition LIKE N'%Qr%nvarchar(300)%' THEN 1 ELSE 0 END AS Has300,
       CASE WHEN m.definition LIKE N'%Qr%nvarchar(400)%' THEN 1 ELSE 0 END AS Has400,
       CASE WHEN m.definition LIKE N'%Qr%nvarchar(500)%' THEN 1 ELSE 0 END AS Has500,
       CASE WHEN m.definition LIKE N'%LEN(%Qr%)>120%' OR m.definition LIKE N'%LEN(%Qr%)> 120%' THEN 1 ELSE 0 END AS HasLenCheck120
FROM sys.sql_modules m
JOIN sys.objects o ON o.object_id=m.object_id
JOIN sys.schemas s ON s.schema_id=o.schema_id
WHERE o.type IN(N'P',N'FN',N'IF',N'TF',N'V',N'TR')
  AND (m.definition LIKE N'%Qr%nvarchar(120)%' OR m.definition LIKE N'%Qr%nvarchar(300)%'
       OR m.definition LIKE N'%Qr%nvarchar(400)%' OR m.definition LIKE N'%Qr%nvarchar(500)%'
       OR m.definition LIKE N'%LEN(%Qr%)>120%' OR m.definition LIKE N'%LEN(%Qr%)> 120%')
ORDER BY ObjectName;

/* 5. Dữ liệu hiện có: QR dài nhất đang lưu ở HU (xác nhận chưa có v3 nào bị cắt). */
IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NOT NULL
    SELECT N'5_DATA' AS Section, COUNT(*) AS HuRows, MAX(LEN(QrPayload)) AS MaxQrChars,
           SUM(CASE WHEN QrPayload LIKE N'FVN|%' AND LEN(QrPayload)>40 AND QrPayload NOT LIKE N'FVN|%|%' THEN 1 ELSE 0 END) AS LooksLikeV3Envelope
    FROM MES.FVN_HandlingUnit;
