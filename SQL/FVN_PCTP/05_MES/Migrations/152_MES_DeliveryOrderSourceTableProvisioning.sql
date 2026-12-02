/*
Migration 152: provision/validate a customer TABLE_ORDER source table.
The profile JSON stores table identifiers only. This procedure creates a missing
dbo source table using the approved PCTP order-source contract, or validates an
existing table. It does NOT import order rows.
Run in FVN_PCTP after MES base migrations. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 51520, N'Migration 152 chỉ chạy trong FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 51521, N'Thiếu MES.FVN_SchemaMigration.', 1;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliveryOrderSource_EnsureTable', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryOrderSource_EnsureTable AS RETURN 0;');
GO

ALTER PROCEDURE MES.usp_FVN_DeliveryOrderSource_EnsureTable
    @TableName nvarchar(128),
    @Actor nvarchar(128)
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @TableName = LTRIM(RTRIM(ISNULL(@TableName, N'')));
    SET @Actor = LTRIM(RTRIM(ISNULL(@Actor, N'')));

    IF @TableName = N'' OR LEN(@TableName) > 128
        THROW 51522, N'Tên bảng nguồn đơn hàng không hợp lệ.', 1;
    IF @TableName LIKE N'%[^A-Za-z0-9_]%'
       OR LEFT(@TableName, 1) LIKE N'[0-9]'
        THROW 51523, N'Tên bảng chỉ được dùng chữ, số và dấu gạch dưới; ký tự đầu không được là số.', 1;
    IF @Actor = N''
        THROW 51524, N'Actor bắt buộc để audit thao tác tạo bảng.', 1;

    DECLARE @ObjectName nvarchar(261) = N'dbo.' + QUOTENAME(@TableName);
    IF OBJECT_ID(@ObjectName) IS NOT NULL
       AND OBJECT_ID(@ObjectName, N'U') IS NULL
        THROW 51527, N'Tên bảng nguồn đã được sử dụng bởi object không phải user table.', 1;
    DECLARE @ObjectId int = OBJECT_ID(@ObjectName, N'U');

    IF @ObjectId IS NULL
    BEGIN
        DECLARE @CreateSql nvarchar(max) =
            N'CREATE TABLE dbo.' + QUOTENAME(@TableName) + N'
            (
                SourceRowId bigint IDENTITY(1,1) NOT NULL
                    CONSTRAINT ' + QUOTENAME(N'PK_' + LEFT(@TableName, 110) + N'_SourceRowId') + N' PRIMARY KEY,
                Oder_no nvarchar(100) NOT NULL,
                NgayGiao datetime NOT NULL,
                CUA nvarchar(80) NULL,
                Part_no nvarchar(100) NOT NULL,
                Part_name nvarchar(250) NULL,
                Slgiao decimal(18,4) NOT NULL,
                QCDG nvarchar(100) NULL,
                Gear nvarchar(100) NULL,
                ImportedAtUtc datetime2(3) NOT NULL
                    CONSTRAINT ' + QUOTENAME(N'DF_' + LEFT(@TableName, 110) + N'_ImportedAtUtc') + N' DEFAULT SYSUTCDATETIME(),
                ImportedBy nvarchar(128) NULL
            );';
        EXEC sys.sp_executesql @CreateSql;

        SET @ObjectId = OBJECT_ID(@ObjectName, N'U');
        IF @ObjectId IS NULL
            THROW 51525, N'Không tạo được bảng nguồn đơn hàng.', 1;

        DECLARE @IndexName sysname = N'IX_FVN_OrderSrc_' +
            CONVERT(varchar(32), HASHBYTES('MD5', @TableName), 2);
        DECLARE @IndexSql nvarchar(max) =
            N'CREATE INDEX ' + QUOTENAME(@IndexName) + N' ON dbo.' +
            QUOTENAME(@TableName) + N'(NgayGiao, CUA, Part_no, Oder_no);';
        EXEC sys.sp_executesql @IndexSql;
    END;

    IF EXISTS
    (
        SELECT required.ColumnName
        FROM (VALUES
            (N'Oder_no'),(N'NgayGiao'),(N'CUA'),(N'Part_no'),
            (N'Part_name'),(N'Slgiao'),(N'QCDG'),(N'Gear')
        ) required(ColumnName)
        LEFT JOIN sys.columns c
          ON c.object_id = @ObjectId AND c.name = required.ColumnName
        WHERE c.column_id IS NULL
    )
        THROW 51526, N'Bảng nguồn đã tồn tại nhưng thiếu cột theo chuẩn TABLE_ORDER. Không tự ALTER bảng dữ liệu hiện hữu.', 1;

    SELECT N'dbo.' + @TableName AS FullTableName,
           CASE WHEN @ObjectId IS NOT NULL THEN N'EXISTS_OR_CREATED' END AS Result,
           N'Bảng đã có cấu trúc hợp lệ. Cần nhập/đồng bộ dữ liệu PO vào bảng này.' AS Message,
           @Actor AS ProvisionedBy;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '152')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('152', N'Provision and validate delivery TABLE_ORDER source tables');
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '152';
GO
