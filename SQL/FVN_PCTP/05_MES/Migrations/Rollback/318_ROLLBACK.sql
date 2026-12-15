/* Rollback 318: trả trigger về bản 188 (thông báo tiếng Anh), bỏ thủ tục và view. Không đổi dữ liệu chính sách. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63190,N'Chỉ chạy trong FVN_PCTP.',1;
GO
DROP PROCEDURE IF EXISTS MES.usp_FVN_ComponentDemand_ListNoTrack;
DROP VIEW IF EXISTS MES.vw_FVN_ComponentDemandLineTrackingPolicy;
GO
ALTER TRIGGER MES.tr_FVN_ComponentRequestLine_BlockNoTrack
ON MES.FVN_ComponentRequestLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=i.ComponentDemandLineId
        JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
        JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=dh.ProductionPlanLineId
        CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode
            (dl.SiteCode,pl.ProductionLineCode,dl.OperationNo,dl.ComponentPartNo,CONVERT(date,SYSUTCDATETIME())) pm
        WHERE pm.TrackingMode='NO_TRACK'
    )
        THROW 58820,'NO_TRACK part cannot be requested through production ComponentRequest. Warehouse must create a direct replenishment issue.',1;
END;
GO
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='318';
GO
