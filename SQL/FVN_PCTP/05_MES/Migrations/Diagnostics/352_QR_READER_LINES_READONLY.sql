-- CHỈ ĐỌC. Liệt kê TỪNG DÒNG (số dòng + nội dung) trong định nghĩa đang chạy của mỗi module SQL còn
-- hard-code tiền tố QR hoặc cắt GUID ra khỏi chuỗi QR (SUBSTRING(@QrPayload,8,36)).
-- Dùng để viết migration 352 đúng với định nghĩa THẬT trong DB (repo chỉ có bản gốc, nhiều module đã bị vá động ở 240/290/312/314/317/351).
-- SQL Server 2016 RTM. Không ghi gì. Chạy trong FVN_PCTP, kết quả: Results to Grid -> chọn tất cả -> Copy with Headers.
SET NOCOUNT ON;

DECLARE @t TABLE (ModuleName sysname NOT NULL PRIMARY KEY, d nvarchar(max) NOT NULL);
INSERT @t(ModuleName, d)
SELECT s.name + N'.' + o.name, m.definition
FROM sys.sql_modules m
JOIN sys.objects o ON o.object_id = m.object_id
JOIN sys.schemas s ON s.schema_id = o.schema_id
WHERE o.type IN ('P','V','FN','IF','TF','TR')
  AND m.definition IS NOT NULL
  AND ( m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNF|%'
     OR m.definition LIKE N'%FVNG|%'   OR m.definition LIKE N'%,8,36)%' OR m.definition LIKE N'%, 8, 36)%' );

;WITH l AS
(
    SELECT t.ModuleName, CAST(1 AS int) AS [LineNo], CAST(1 AS bigint) AS St, CAST(CHARINDEX(NCHAR(10), t.d + NCHAR(10)) AS bigint) AS En
    FROM @t t
    UNION ALL
    SELECT l.ModuleName, l.[LineNo] + 1, l.En + 1, CAST(CHARINDEX(NCHAR(10), t.d + NCHAR(10), l.En + 1) AS bigint)
    FROM l
    JOIN @t t ON t.ModuleName = l.ModuleName
    WHERE l.En < LEN(t.d + NCHAR(10))
)
SELECT l.ModuleName, l.[LineNo],
       LEFT(REPLACE(SUBSTRING(t.d + NCHAR(10), l.St, l.En - l.St), NCHAR(13), N''), 400) AS LineText
FROM l
JOIN @t t ON t.ModuleName = l.ModuleName
WHERE SUBSTRING(t.d + NCHAR(10), l.St, l.En - l.St) LIKE N'%FVN-HU:%'
   OR SUBSTRING(t.d + NCHAR(10), l.St, l.En - l.St) LIKE N'%FVN1|%'
   OR SUBSTRING(t.d + NCHAR(10), l.St, l.En - l.St) LIKE N'%FVNF|%'
   OR SUBSTRING(t.d + NCHAR(10), l.St, l.En - l.St) LIKE N'%FVNG|%'
   OR SUBSTRING(t.d + NCHAR(10), l.St, l.En - l.St) LIKE N'%,8,36)%'
   OR SUBSTRING(t.d + NCHAR(10), l.St, l.En - l.St) LIKE N'%, 8, 36)%'
ORDER BY l.ModuleName, l.[LineNo]
OPTION (MAXRECURSION 0);
GO
