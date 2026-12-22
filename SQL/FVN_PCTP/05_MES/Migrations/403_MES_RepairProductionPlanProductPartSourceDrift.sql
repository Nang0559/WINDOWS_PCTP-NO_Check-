/*
 Migration 403: repair the ProductPartSource portion of migration 337 schema drift.
 Forward-only and idempotent. Does not alter migration ledger or rewrite migration 337.
 SQL Server 2016 compatible. Take a verified DB backup before applying.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP' THROW 68300,N'Migration 403 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 68301,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='337')
    THROW 68302,N'Cần ledger migration 337 trước khi bù schema drift.',1;
IF OBJECT_ID(N'MES.FVN_ProductionPlanLine',N'U') IS NULL
    THROW 68303,N'Thiếu bảng MES.FVN_ProductionPlanLine; không thể bù riêng ProductPartSource.',1;

BEGIN TRY
    BEGIN TRANSACTION;

    /* Match 337 exactly: varchar(8) NOT NULL DEFAULT ('IFS') WITH VALUES. */
    IF COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NULL
    BEGIN
        ALTER TABLE MES.FVN_ProductionPlanLine
            ADD ProductPartSource varchar(8) NOT NULL
                CONSTRAINT DF_FVN_ProductionPlanLine_ProductPartSource DEFAULT('IFS') WITH VALUES;
    END;

    IF NOT EXISTS
    (
        SELECT 1
        FROM sys.columns c
        JOIN sys.types t ON t.user_type_id=c.user_type_id
        WHERE c.object_id=OBJECT_ID(N'MES.FVN_ProductionPlanLine')
          AND c.name=N'ProductPartSource'
          AND t.name=N'varchar' AND c.max_length=8 AND c.is_nullable=0
    )
        THROW 68304,N'ProductPartSource đã tồn tại nhưng sai kiểu/độ dài/nullability; dừng để rà dữ liệu trước khi sửa.',1;

    DECLARE @DefaultId int,@DefaultDefinition nvarchar(max),@NormalizedDefault nvarchar(max);
    SELECT @DefaultId=dc.object_id,@DefaultDefinition=dc.definition
    FROM sys.default_constraints dc
    JOIN sys.columns c ON c.object_id=dc.parent_object_id AND c.column_id=dc.parent_column_id
    WHERE dc.parent_object_id=OBJECT_ID(N'MES.FVN_ProductionPlanLine') AND c.name=N'ProductPartSource';

    IF @DefaultId IS NULL
    BEGIN
        EXEC(N'ALTER TABLE MES.FVN_ProductionPlanLine
            ADD CONSTRAINT DF_FVN_ProductionPlanLine_ProductPartSource DEFAULT(''IFS'') FOR ProductPartSource;');
    END
    ELSE
    BEGIN
        SET @NormalizedDefault=LOWER(@DefaultDefinition);
        SET @NormalizedDefault=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@NormalizedDefault,N' ',N''),N'(',N''),N')',N''),N'''',N''),N'[',N'');
        SET @NormalizedDefault=REPLACE(@NormalizedDefault,N']',N'');
        IF @NormalizedDefault NOT IN(N'ifs',N'((ifs))')
            THROW 68305,N'Default hiện hữu của ProductPartSource không phải IFS; dừng để tránh đổi chính sách dữ liệu.',1;
    END;

    DECLARE @CheckId int,@CheckDefinition nvarchar(max),@NormalizedCheck nvarchar(max);
    SELECT @CheckId=cc.object_id,@CheckDefinition=cc.definition
    FROM sys.check_constraints cc
    WHERE cc.parent_object_id=OBJECT_ID(N'MES.FVN_ProductionPlanLine')
      AND cc.name=N'CK_FVN_ProductionPlanLine_ProductPartSource';

    IF @CheckId IS NULL
    BEGIN
        EXEC(N'ALTER TABLE MES.FVN_ProductionPlanLine WITH CHECK
            ADD CONSTRAINT CK_FVN_ProductionPlanLine_ProductPartSource
            CHECK(ProductPartSource IN(''IFS'',''MANUAL''));');
    END
    ELSE
    BEGIN
        SET @NormalizedCheck=LOWER(@CheckDefinition);
        SET @NormalizedCheck=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@NormalizedCheck,N' ',N''),N'(',N''),N')',N''),N'''',N''),N'[',N'');
        SET @NormalizedCheck=REPLACE(@NormalizedCheck,N']',N'');
        IF @NormalizedCheck NOT IN
           (N'productpartsource=ifsorproductpartsource=manual',N'productpartsource=manualorproductpartsource=ifs')
            THROW 68306,N'Check constraint cùng tên nhưng định nghĩa không khớp migration 337.',1;
        IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE object_id=@CheckId AND (is_disabled=1 OR is_not_trusted=1))
            ALTER TABLE MES.FVN_ProductionPlanLine WITH CHECK CHECK CONSTRAINT CK_FVN_ProductionPlanLine_ProductPartSource;
    END;

    COMMIT TRANSACTION;
    SELECT N'MES.FVN_ProductionPlanLine.ProductPartSource' AS RepairedObject,
           N'varchar(8) NOT NULL DEFAULT (''IFS''); CHECK IN (''IFS'',''MANUAL'')' AS ExpectedDefinition;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK;
    THROW;
END CATCH;
