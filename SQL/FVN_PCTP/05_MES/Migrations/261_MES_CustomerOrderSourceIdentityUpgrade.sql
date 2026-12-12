/*
 Migration 261: explicit upgrade of legacy customer order source tables.
 Migration 152 deliberately validates existing tables without altering them.
 Migration 260 requires a stable bigint SourceRowId. This migration bridges that
 contract through an explicit DBA/admin call; it is NOT invoked on form open.
 SQL Server 2016 RTM compatible. No CREATE OR ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 62100, N'Migration 261 chỉ chạy trong FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 62101, N'Thiếu MES.FVN_SchemaMigration.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '260')
    THROW 62102, N'Cần áp dụng migration 260 trước migration 261.', 1;
GO

IF OBJECT_ID(N'MES.FVN_CustomerOrderSourceContractAudit', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_CustomerOrderSourceContractAudit
    (
        AuditId bigint IDENTITY(1,1) NOT NULL
            CONSTRAINT PK_FVN_CustomerOrderSourceContractAudit PRIMARY KEY,
        TableName sysname NOT NULL,
        ActionCode varchar(30) NOT NULL,
        SourceRowIdWasAdded bit NOT NULL,
        ActorCode nvarchar(128) NOT NULL,
        OccurredAtUtc datetime2(3) NOT NULL
            CONSTRAINT DF_FVN_CustomerOrderSourceContractAudit_Occurred DEFAULT SYSUTCDATETIME()
    );
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_CustomerOrderSource_UpgradeIdentity', N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_CustomerOrderSource_UpgradeIdentity AS RETURN 0;');
GO

ALTER PROCEDURE MES.usp_FVN_CustomerOrderSource_UpgradeIdentity
    @TableName sysname,
    @ActorCode nvarchar(128)
WITH EXECUTE AS OWNER
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @TableName = LTRIM(RTRIM(ISNULL(@TableName, N'')));
    SET @ActorCode = NULLIF(LTRIM(RTRIM(ISNULL(@ActorCode, N''))), N'');

    IF @TableName = N'' OR LEN(@TableName) > 128
       OR @TableName LIKE N'%[^A-Za-z0-9_]%'
       OR LEFT(@TableName, 1) LIKE N'[0-9]'
        THROW 62110, N'Tên OrderTable không hợp lệ.', 1;
    IF @ActorCode IS NULL
        THROW 62111, N'ActorCode bắt buộc để audit nâng cấp contract.', 1;

    DECLARE @QualifiedName nvarchar(261) = N'dbo.' + QUOTENAME(@TableName);
    DECLARE @ObjectId int = OBJECT_ID(@QualifiedName, N'U');
    IF @ObjectId IS NULL
        THROW 62112, N'Không tìm thấy user table dbo được cấu hình.', 1;

    IF EXISTS
    (
        SELECT required.ColumnName
        FROM (VALUES
            (N'Oder_no'), (N'NgayGiao'), (N'CUA'), (N'Part_no'),
            (N'Part_name'), (N'Slgiao'), (N'QCDG'), (N'Gear')
        ) required(ColumnName)
        LEFT JOIN sys.columns c
          ON c.object_id = @ObjectId AND c.name = required.ColumnName
        WHERE c.column_id IS NULL
    )
        THROW 62113, N'OrderTable thiếu cột theo contract TABLE_ORDER của migration 152.', 1;

    DECLARE @Added bit = 0;
    DECLARE @SourceColumnId int = NULL;
    SELECT @SourceColumnId = column_id
    FROM sys.columns
    WHERE object_id = @ObjectId AND name = N'SourceRowId';

    IF @SourceColumnId IS NULL
    BEGIN
        IF EXISTS (SELECT 1 FROM sys.identity_columns WHERE object_id = @ObjectId)
            THROW 62114, N'Bảng đã có cột IDENTITY khác; không thể tự thêm SourceRowId IDENTITY an toàn.', 1;

        BEGIN TRY
            BEGIN TRANSACTION;
            DECLARE @AlterSql nvarchar(max) =
                N'ALTER TABLE dbo.' + QUOTENAME(@TableName) +
                N' ADD SourceRowId bigint IDENTITY(1,1) NOT NULL;';
            EXEC sys.sp_executesql @AlterSql;
            SET @Added = 1;
            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH;

        SET @ObjectId = OBJECT_ID(@QualifiedName, N'U');
    END
    ELSE
    BEGIN
        IF NOT EXISTS
        (
            SELECT 1
            FROM sys.columns c
            JOIN sys.types t ON t.user_type_id = c.user_type_id
            WHERE c.object_id = @ObjectId
              AND c.name = N'SourceRowId'
              AND t.name = N'bigint'
              AND c.is_nullable = 0
        )
            THROW 62115, N'SourceRowId hiện hữu phải là bigint NOT NULL; migration không tự đổi kiểu dữ liệu.', 1;
        IF NOT EXISTS
        (
            SELECT 1 FROM sys.identity_columns
            WHERE object_id = @ObjectId AND name = N'SourceRowId'
        )
            THROW 62116, N'SourceRowId hiện hữu không phải IDENTITY; không thể bảo đảm identity ổn định bằng nâng cấp tự động.', 1;
    END;

    DECLARE @IndexName sysname = N'UX_FVN_OrderSrc_SourceRowId_' +
        CONVERT(varchar(32), HASHBYTES('MD5', @TableName), 2);
    IF NOT EXISTS
    (
        SELECT 1 FROM sys.indexes
        WHERE object_id = @ObjectId AND name = @IndexName AND is_unique = 1
    )
    BEGIN
        DECLARE @IndexSql nvarchar(max) =
            N'CREATE UNIQUE INDEX ' + QUOTENAME(@IndexName) +
            N' ON dbo.' + QUOTENAME(@TableName) + N'(SourceRowId);';
        EXEC sys.sp_executesql @IndexSql;
    END;

    INSERT MES.FVN_CustomerOrderSourceContractAudit
        (TableName, ActionCode, SourceRowIdWasAdded, ActorCode)
    VALUES(@TableName, 'SOURCE_IDENTITY_READY', @Added, @ActorCode);

    SELECT @TableName AS TableName,
           CAST(1 AS bit) AS SourceRowIdReady,
           @Added AS SourceRowIdAdded,
           @IndexName AS UniqueIndexName,
           N'Contract sẵn sàng cho migration 260 import. Re-upload phải UPDATE dòng hiện hữu, không DELETE/INSERT lại.' AS Important;
END;
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '261')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('261', N'Explicit upgrade of customer order source identity contract');
GO

SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '261';
GO
