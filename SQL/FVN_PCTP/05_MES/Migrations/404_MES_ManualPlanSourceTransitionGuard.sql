/*
 Migration 404: prevent an IFS plan line with common request/review rows from
 being reclassified as MANUAL after migration 402. Forward-only, idempotent,
 SQL Server 2016 compatible. No inventory, HU, KhoCore or receipt writes.
 Take a verified FVN_PCTP backup before applying.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP' THROW 68400,N'Migration 404 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 68401,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='402')
    THROW 68402,N'Cần migration 402 trước migration 404.',1;
IF OBJECT_ID(N'MES.FVN_ProductionPlanLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentRequest',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentDemandReview',N'U') IS NULL
   OR COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NULL
    THROW 68403,N'Thiếu schema plan/request/review cần cho guard migration 404.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='404') RETURN;

BEGIN TRY
    BEGIN TRANSACTION;

    /* Fail closed if requests/reviews already point to MANUAL lines. Do not
       silently rewrite or delete business rows; reconcile them before retry. */
    IF EXISTS
    (
        SELECT 1
        FROM MES.FVN_ComponentRequest r
        JOIN MES.FVN_ProductionPlanLine p ON p.ProductionPlanLineId=r.ProductionPlanLineId
        WHERE p.ProductPartSource='MANUAL'
    ) OR EXISTS
    (
        SELECT 1
        FROM MES.FVN_ComponentDemandReview r
        JOIN MES.FVN_ProductionPlanLine p ON p.ProductionPlanLineId=r.ProductionPlanLineId
        WHERE p.ProductPartSource='MANUAL'
    )
        THROW 68404,N'Có request/review IFS đang gắn plan MANUAL; cần đối soát trước khi cài guard 404.',1;

    EXEC(N'
CREATE TRIGGER MES.tr_FVN_ProductionPlanLine_BlockManualWithCommonDemand
ON MES.FVN_ProductionPlanLine
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF UPDATE(ProductPartSource) AND EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_ComponentRequest r ON r.ProductionPlanLineId=i.ProductionPlanLineId
        WHERE i.ProductPartSource=''MANUAL''
    )
        THROW 68405,N''Không thể đổi plan line sang MANUAL khi đã có common component request.'',1;
    IF UPDATE(ProductPartSource) AND EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_ComponentDemandReview r ON r.ProductionPlanLineId=i.ProductionPlanLineId
        WHERE i.ProductPartSource=''MANUAL''
    )
        THROW 68406,N''Không thể đổi plan line sang MANUAL khi đã có common demand review.'',1;
END');

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('404',N'Block MANUAL plan source transitions with common IFS demand');
    COMMIT;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK;
    THROW;
END CATCH;
