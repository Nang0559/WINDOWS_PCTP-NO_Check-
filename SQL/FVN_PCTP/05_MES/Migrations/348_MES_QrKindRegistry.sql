/* 348 - Bảng đăng ký tiền tố QR duy nhất phía SQL (khớp PCTP.Shared.QrKindRegistry).
   Chỉ thêm hàm đọc; KHÔNG đổi dữ liệu, KHÔNG đổi tiền tố đang sinh. SQL Server 2016, chạy lại được.
   Rollback: DROP FUNCTION dbo.ufn_FVN_QrKind; DROP TABLE dbo.FVN_QrPrefix; */
SET NOCOUNT ON;
IF OBJECT_ID(N'dbo.FVN_QrPrefix', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.FVN_QrPrefix
    (
        Prefix     nvarchar(16) NOT NULL CONSTRAINT PK_FVN_QrPrefix PRIMARY KEY,
        Kind       varchar(20)  NOT NULL,   -- COMPONENT | FG | WIP | PALLET_PROCESS
        IsLegacy   bit          NOT NULL CONSTRAINT DF_FVN_QrPrefix_Legacy DEFAULT (0),
        IsEmitted  bit          NOT NULL CONSTRAINT DF_FVN_QrPrefix_Emit DEFAULT (1)
    );
END;

MERGE dbo.FVN_QrPrefix AS t
USING (VALUES
    (N'FVN|',    'COMPONENT',      0, 0),
    (N'FVN1|',   'COMPONENT',      1, 1),
    (N'FVNFG|',  'FG',             0, 0),
    (N'FVN-HU:', 'FG',             1, 1),
    (N'FVNWIP|', 'WIP',            0, 0),
    (N'FVN2|',   'PALLET_PROCESS', 0, 1)
) AS s(Prefix, Kind, IsLegacy, IsEmitted) ON t.Prefix = s.Prefix
WHEN NOT MATCHED THEN INSERT (Prefix, Kind, IsLegacy, IsEmitted) VALUES (s.Prefix, s.Kind, s.IsLegacy, s.IsEmitted);
GO

IF OBJECT_ID(N'dbo.ufn_FVN_QrKind',N'FN') IS NULL
    EXEC(N'CREATE FUNCTION dbo.ufn_FVN_QrKind(@Qr nvarchar(400)) RETURNS varchar(20) AS BEGIN RETURN ''UNKNOWN''; END;');
GO
ALTER FUNCTION dbo.ufn_FVN_QrKind(@Qr nvarchar(400))
RETURNS varchar(20)
AS
BEGIN
    DECLARE @q nvarchar(400) = LTRIM(RTRIM(ISNULL(@Qr, N'')));
    DECLARE @kind varchar(20);
    SELECT TOP (1) @kind = p.Kind
    FROM dbo.FVN_QrPrefix p
    WHERE LEN(@q) > LEN(p.Prefix) AND LEFT(@q, LEN(p.Prefix)) = p.Prefix   -- collation CI mặc định của DB
    ORDER BY LEN(p.Prefix) DESC;
    RETURN ISNULL(@kind, 'UNKNOWN');
END;
GO
