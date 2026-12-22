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
IF OBJECT_ID(N'MES.FVN_ComponentRequest',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentDemandReview',N'U') IS NULL
 OR COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NULL
    THROW 68204,N'Thiếu schema request/review hoặc ProductPartSource.',1;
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
