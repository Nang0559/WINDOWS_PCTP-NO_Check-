/*
 Migration 402: hard stop MANUAL plan anchors at common component request/review boundaries.
 SQL Server 2016 RTM, compatibility 130. No stock, HU, KhoCore or receipt writes.
 Apply after 401; requires the 337 MANUAL plan source and 187 review workflow.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP' THROW 68200,N'Migration 402 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 68201,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='337')
    THROW 68202,N'Cần migration 337 trước migration 402.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='401')
    THROW 68203,N'Cần migration 401 trước migration 402.',1;
/* 187 owns the review table and requires both 183 (request) and 184. Keep
   ledger prerequisites distinct from schema-drift checks so DB setup errors
   identify the missing migration without weakening this fail-closed guard. */
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='183')
    THROW 68207,N'Cần migration 183 (ComponentRequest) trước migration 402.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='184')
    THROW 68208,N'Cần migration 184 trước migration 402; migration 187 phụ thuộc migration này.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='187')
    THROW 68209,N'Cần migration 187 (ComponentDemandReview) trước migration 402.',1;
IF OBJECT_ID(N'MES.FVN_ComponentRequest',N'U') IS NULL
    THROW 68210,N'Schema drift: thiếu đúng bảng MES.FVN_ComponentRequest dù ledger tiền đề đã có.',1;
IF OBJECT_ID(N'MES.FVN_ComponentDemandReview',N'U') IS NULL
    THROW 68211,N'Schema drift: thiếu đúng bảng MES.FVN_ComponentDemandReview dù ledger migration 187 đã có.',1;
IF COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NULL
    THROW 68212,N'Schema drift: thiếu đúng cột MES.FVN_ProductionPlanLine.ProductPartSource dù ledger migration 337 đã có.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='402') RETURN;

BEGIN TRY
    BEGIN TRANSACTION;
    EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentRequest_BlockManualPlan
ON MES.FVN_ComponentRequest
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_ProductionPlanLine p ON p.ProductionPlanLineId=i.ProductionPlanLineId
        WHERE p.ProductPartSource=''MANUAL''
    )
        THROW 68205,N''Kế hoạch MANUAL chỉ có demand snapshot; chưa hỗ trợ request/xuất kho.'' ,1;
END');

    EXEC(N'
CREATE TRIGGER MES.tr_FVN_ComponentDemandReview_BlockManualPlan
ON MES.FVN_ComponentDemandReview
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_ProductionPlanLine p ON p.ProductionPlanLineId=i.ProductionPlanLineId
        WHERE p.ProductPartSource=''MANUAL''
    )
        THROW 68206,N''Không thể rà soát/request demand MANUAL qua luồng cấp phát IFS.'' ,1;
END');

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('402',N'Block MANUAL demand anchors from shared request and review workflows');
    COMMIT;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK;
    THROW;
END CATCH;
