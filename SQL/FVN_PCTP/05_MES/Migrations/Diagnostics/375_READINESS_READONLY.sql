/* Chỉ đọc. Chạy TRƯỚC và SAU migration 375. Không ghi, không tạo đối tượng.
   Liệt kê những gì còn có thể cắt/khước từ QR v3 (850 ký tự): cột, tham số procedure, thân procedure còn hằng 120,
   và số HU theo họ QR (v3 'FVN|' + Base64URL so với grammar cũ). */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' BEGIN SELECT N'WRONG_DATABASE' AS CheckName,DB_NAME() AS ActualValue; RETURN; END;

/* 1. Cột tên có 'Qr' kiểu nvarchar hẹp hơn 850 ký tự */
SELECT N'NARROW_QR_COLUMN' AS CheckName,OBJECT_SCHEMA_NAME(c.object_id)+N'.'+OBJECT_NAME(c.object_id) AS ObjectName,
       c.name AS ColumnName,c.max_length/2 AS MaxChars
FROM sys.columns c JOIN sys.tables t ON t.object_id=c.object_id JOIN sys.types ty ON ty.user_type_id=c.user_type_id
WHERE c.name LIKE N'%Qr%' AND ty.name=N'nvarchar' AND c.max_length>0 AND c.max_length<1700
  AND c.name NOT LIKE N'%Hash%' AND c.name NOT LIKE N'%Kind%'
ORDER BY MaxChars,ObjectName;

/* 2. Tham số procedure/function nhận QR hẹp hơn 850: truyền 850 ký tự vào đây bị CẮT ÂM THẦM, không báo lỗi */
SELECT N'NARROW_QR_PARAMETER' AS CheckName,OBJECT_SCHEMA_NAME(p.object_id)+N'.'+OBJECT_NAME(p.object_id) AS ObjectName,
       p.name AS ParameterName,p.max_length/2 AS MaxChars
FROM sys.parameters p JOIN sys.types ty ON ty.user_type_id=p.user_type_id
JOIN sys.objects o ON o.object_id=p.object_id AND o.type IN(N'P',N'FN',N'IF',N'TF')
WHERE p.name LIKE N'@%Qr%' AND ty.name=N'nvarchar' AND p.max_length>0 AND p.max_length<1700
ORDER BY MaxChars,ObjectName;

/* 2b. Procedure còn @...Qr... kiểu nvarchar hẹp VÀ output (nới tham số phải đi kèm nới biến cục bộ) */
SELECT N'MODULE_QR_LITERAL_120' AS CheckName,OBJECT_SCHEMA_NAME(m.object_id)+N'.'+OBJECT_NAME(m.object_id) AS ObjectName
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id AND o.type IN(N'P',N'FN',N'IF',N'TF',N'V')
WHERE m.definition LIKE N'%Qr%' AND (REPLACE(m.definition,N' ',N'') LIKE N'%LEN(@%Qr%)>120%'
   OR REPLACE(m.definition,N' ',N'') LIKE N'%@%Qr%nvarchar(120)%')
ORDER BY ObjectName;

/* 3. Họ QR trong HU (dữ liệu cũ phải hết trước khi chặn grammar cũ) */
SELECT N'HU_QR_FAMILY' AS CheckName,
       CASE WHEN QrPayload LIKE N'FVN|%' AND QrPayload NOT LIKE N'FVN|%|%' THEN N'V3_CANDIDATE'
            WHEN QrPayload LIKE N'FVN-HU:%' THEN N'LEGACY_FVN-HU'
            WHEN QrPayload LIKE N'FVN1|%' OR QrPayload LIKE N'FVN|%|%' THEN N'LEGACY_LOT_TEM'
            WHEN QrPayload LIKE N'FVNFG|%' OR QrPayload LIKE N'FVNWIP|%' OR QrPayload LIKE N'FVN2|%' OR QrPayload LIKE N'FVNG|%' THEN N'LEGACY_OTHER_PREFIX'
            ELSE N'UNKNOWN' END AS QrFamily,
       COUNT(*) AS HandlingUnits
FROM MES.FVN_HandlingUnit
GROUP BY CASE WHEN QrPayload LIKE N'FVN|%' AND QrPayload NOT LIKE N'FVN|%|%' THEN N'V3_CANDIDATE'
            WHEN QrPayload LIKE N'FVN-HU:%' THEN N'LEGACY_FVN-HU'
            WHEN QrPayload LIKE N'FVN1|%' OR QrPayload LIKE N'FVN|%|%' THEN N'LEGACY_LOT_TEM'
            WHEN QrPayload LIKE N'FVNFG|%' OR QrPayload LIKE N'FVNWIP|%' OR QrPayload LIKE N'FVN2|%' OR QrPayload LIKE N'FVNG|%' THEN N'LEGACY_OTHER_PREFIX'
            ELSE N'UNKNOWN' END;
