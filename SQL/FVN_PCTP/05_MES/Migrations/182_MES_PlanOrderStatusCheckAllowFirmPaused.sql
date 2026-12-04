/*
 Migration 182: the CHECK constraints on MES.FVN_ProductionPlan.Status and MES.FVN_ProductionOrder.Status accept every status the
 workflow (migration 036) writes.

 Symptom ("Chot ke hoach" on a VALIDATED plan, after migration 181):
   The UPDATE statement conflicted with the CHECK constraint "CK_MES_Plan_Status". The conflict occurred in database "FVN_PCTP",
   table "MES.FVN_ProductionPlan", column 'Status'.
 Cause:
   Migration 002 created CK_MES_Plan_Status as Status IN ('IMPORTED','VALIDATED','RELEASED','CLOSED','CANCELLED') and
   CK_MES_Order_Status as Status IN ('CREATED','RELEASED','RUNNING','COMPLETED','CLOSED','CANCELLED'). Migration 036
   (usp_FVN_ProductionWorkflow_Transition) then writes Status = 'FIRM' for a plan (ToStatus 20) and Status = 'PAUSED' for an order
   (ToStatus 30), and 038 / 046 / 047 / 066 read 'FIRM'. No migration ever widened the constraints, so FIRM on a plan and PAUSE on an
   order are always rejected (the transaction rolls back and the data stays unchanged).

 Fix: replace the two CHECK constraints (same names) by ones that also allow 'FIRM' (plan) and 'PAUSED' (order). Only widens: every
 existing row still satisfies the new constraint, and the constraints are re-created WITH CHECK (trusted). No data is changed.
 Idempotent: a constraint that already allows the value is left alone; a missing constraint is created. Not gated by the registry.
 SQL Server 2016 compatible. Apply after 036 in FVN_PCTP. Rollback: Rollback/182_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 54000, 'Migration 182 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 54001, 'MES migration registry is missing.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionPlan', N'U') IS NULL OR COL_LENGTH(N'MES.FVN_ProductionPlan', N'Status') IS NULL
    THROW 54002, 'MES.FVN_ProductionPlan (Status) is missing.', 1;
IF OBJECT_ID(N'MES.FVN_ProductionOrder', N'U') IS NULL OR COL_LENGTH(N'MES.FVN_ProductionOrder', N'Status') IS NULL
    THROW 54003, 'MES.FVN_ProductionOrder (Status) is missing.', 1;

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Targets TABLE (
        TableName nvarchar(256) NOT NULL,
        ConstraintName sysname NOT NULL,
        RequiredValue nvarchar(20) NOT NULL,
        AllowedList nvarchar(max) NOT NULL);
    INSERT @Targets (TableName, ConstraintName, RequiredValue, AllowedList) VALUES
        (N'MES.FVN_ProductionPlan', N'CK_MES_Plan_Status', N'FIRM',
         N'''IMPORTED'',''VALIDATED'',''FIRM'',''RELEASED'',''CLOSED'',''CANCELLED'''),
        (N'MES.FVN_ProductionOrder', N'CK_MES_Order_Status', N'PAUSED',
         N'''CREATED'',''RELEASED'',''RUNNING'',''PAUSED'',''COMPLETED'',''CLOSED'',''CANCELLED''');

    DECLARE @TableName nvarchar(256), @ConstraintName sysname, @Required nvarchar(20), @Allowed nvarchar(max);
    DECLARE @ObjectId int, @Found int, @Missing int, @Name sysname, @Sql nvarchar(max);

    DECLARE target_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT TableName, ConstraintName, RequiredValue, AllowedList FROM @Targets;
    OPEN target_cursor;
    FETCH NEXT FROM target_cursor INTO @TableName, @ConstraintName, @Required, @Allowed;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @ObjectId = OBJECT_ID(@TableName, N'U');

        /* every CHECK on the Status column of this table: the named one plus any other that mentions [Status] */
        SELECT @Found = COUNT(*),
               @Missing = SUM(CASE WHEN cc.definition LIKE N'%''' + @Required + N'''%' THEN 0 ELSE 1 END)
        FROM sys.check_constraints cc
        WHERE cc.parent_object_id = @ObjectId
          AND (cc.name = @ConstraintName OR cc.definition LIKE N'%[[]Status]%');

        IF ISNULL(@Found, 0) = 0 OR ISNULL(@Missing, 0) > 0
        BEGIN
            DECLARE drop_cursor CURSOR LOCAL FAST_FORWARD FOR
                SELECT cc.name FROM sys.check_constraints cc
                WHERE cc.parent_object_id = @ObjectId
                  AND (cc.name = @ConstraintName OR cc.definition LIKE N'%[[]Status]%');
            OPEN drop_cursor;
            FETCH NEXT FROM drop_cursor INTO @Name;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SET @Sql = N'ALTER TABLE ' + @TableName + N' DROP CONSTRAINT ' + QUOTENAME(@Name) + N';';
                EXEC (@Sql);
                FETCH NEXT FROM drop_cursor INTO @Name;
            END;
            CLOSE drop_cursor;
            DEALLOCATE drop_cursor;

            /* WITH CHECK validates the existing rows (it only widens the old rule, so they pass) and leaves the constraint trusted */
            SET @Sql = N'ALTER TABLE ' + @TableName + N' WITH CHECK ADD CONSTRAINT ' + QUOTENAME(@ConstraintName)
                     + N' CHECK ([Status] IN (' + @Allowed + N'));';
            EXEC (@Sql);
        END;

        /* verify */
        IF NOT EXISTS (SELECT 1 FROM sys.check_constraints cc
                       WHERE cc.parent_object_id = @ObjectId AND cc.name = @ConstraintName
                         AND cc.is_not_trusted = 0
                         AND cc.definition LIKE N'%''' + @Required + N'''%')
            THROW 54004, 'A Status CHECK constraint does not allow the workflow status after migration 182.', 1;

        FETCH NEXT FROM target_cursor INTO @TableName, @ConstraintName, @Required, @Allowed;
    END;
    CLOSE target_cursor;
    DEALLOCATE target_cursor;

    IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '182')
        INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
        VALUES ('182', N'Plan Status CHECK allows FIRM and order Status CHECK allows PAUSED (workflow 036 writes both)');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '182';
SELECT OBJECT_NAME(cc.parent_object_id) AS TableName, cc.name AS ConstraintName, cc.is_not_trusted, cc.definition
FROM sys.check_constraints cc
WHERE cc.name IN (N'CK_MES_Plan_Status', N'CK_MES_Order_Status');
GO
