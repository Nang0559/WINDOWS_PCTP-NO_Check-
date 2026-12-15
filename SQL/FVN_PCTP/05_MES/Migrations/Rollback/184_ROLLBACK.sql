/*
 Rollback of migration 184: restores usp_FVN_ComponentRequest_Create (183) and usp_FVN_ComponentDemand_ListV2 (034), drops the 184 trigger,
 procedure, function and column. NetRequiredQty / PartAvailableQty keep the values computed against WIP (the old PART-based values are not
 recomputed); re-run MES.usp_FVN_GenerateComponentDemand only for plan lines whose demand you delete by hand. Run in FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 54230, 'Rollback 184 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '184') RETURN;
GO
IF OBJECT_ID(N'MES.tr_FVN_ComponentDemandLine_NetAgainstWip', N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_ComponentDemandLine_NetAgainstWip;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentRequest_Create
    @ProductionPlanLineId bigint,
    @RequestedBy nvarchar(100),
    @NeededAtUtc datetime2(0) = NULL,
    @Note nvarchar(500) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @ProductionPlanLineId <= 0 THROW 54110, 'ProductionPlanLineId must be positive.', 1;
    IF NULLIF(LTRIM(RTRIM(@RequestedBy)), N'') IS NULL THROW 54111, 'RequestedBy is required.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @DemandId bigint, @Site nvarchar(30), @RequestId bigint, @No nvarchar(40);

        SELECT @DemandId = h.ComponentDemandId, @Site = h.SiteCode
        FROM MES.FVN_ComponentDemandHeader h WITH (UPDLOCK, HOLDLOCK)
        WHERE h.ProductionPlanLineId = @ProductionPlanLineId AND h.Status <> 'CANCELLED';
        IF @DemandId IS NULL THROW 54112, 'Dong ke hoach chua co nhu cau linh kien theo BOM (chua FIRM hoac chua sinh demand).', 1;

        DECLARE @Need TABLE (ComponentDemandLineId bigint PRIMARY KEY, ComponentPartNo nvarchar(100), UomCode nvarchar(40), Qty decimal(19,6));
        INSERT @Need (ComponentDemandLineId, ComponentPartNo, UomCode, Qty)
        SELECT l.ComponentDemandLineId, l.ComponentPartNo, l.UomCode,
               (CASE WHEN l.NetRequiredQty - l.IssuedQty > 0 THEN l.NetRequiredQty - l.IssuedQty ELSE 0 END) - ISNULL(rq.OpenQty, 0)
        FROM MES.FVN_ComponentDemandLine l
        OUTER APPLY (SELECT SUM(rl.RequestedQty - rl.IssuedQty) AS OpenQty
                     FROM MES.FVN_ComponentRequestLine rl
                     JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId AND r.Status IN ('REQUESTED','PARTIAL')
                     WHERE rl.ComponentDemandLineId = l.ComponentDemandLineId) rq
        WHERE l.ComponentDemandId = @DemandId
          AND l.SupplyMode = 'BUY'   /* linh kien tu san xuat (MAKE) da la WIP, khong yeu cau kho PART */
          AND (CASE WHEN l.NetRequiredQty - l.IssuedQty > 0 THEN l.NetRequiredQty - l.IssuedQty ELSE 0 END) - ISNULL(rq.OpenQty, 0) > 0;

        IF NOT EXISTS (SELECT 1 FROM @Need)
            THROW 54113, 'Khong con linh kien can yeu cau: da cap du hoac da co yeu cau dang mo cho toan bo phan con thieu.', 1;

        INSERT MES.FVN_ComponentRequest (RequestNo, SiteCode, ComponentDemandId, ProductionPlanLineId, NeededAtUtc, Note, RequestedBy)
        VALUES (N'TMP-' + CONVERT(nvarchar(36), NEWID()), @Site, @DemandId, @ProductionPlanLineId, @NeededAtUtc, @Note, LTRIM(RTRIM(@RequestedBy)));
        SET @RequestId = SCOPE_IDENTITY();
        SET @No = N'RQ' + CONVERT(nvarchar(8), SYSUTCDATETIME(), 112) + N'-' + RIGHT(N'00000' + CONVERT(nvarchar(12), @RequestId), 5);
        UPDATE MES.FVN_ComponentRequest SET RequestNo = @No WHERE ComponentRequestId = @RequestId;

        INSERT MES.FVN_ComponentRequestLine (ComponentRequestId, ComponentDemandLineId, ComponentPartNo, UomCode, RequestedQty)
        SELECT @RequestId, ComponentDemandLineId, ComponentPartNo, UomCode, Qty FROM @Need;

        COMMIT TRANSACTION;
        SELECT @RequestId AS ComponentRequestId, @No AS RequestNo, COUNT(*) AS LineCount, SUM(Qty) AS TotalQty FROM @Need;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END
GO
ALTER PROCEDURE MES.usp_FVN_ComponentDemand_ListV2 @ProductionPlanLineId bigint
AS
BEGIN
 SET NOCOUNT ON;
 SELECT h.ComponentDemandId,h.Status DemandStatus,l.ComponentDemandLineId,
  l.ComponentPartNo,ip.Description ComponentDescription,l.RequiredQty,l.PartAvailableQty,
  l.NetRequiredQty,l.IssuedQty,
  CASE WHEN l.NetRequiredQty-l.IssuedQty>0 THEN l.NetRequiredQty-l.IssuedQty ELSE 0 END OutstandingQty,
  l.UomCode,l.OperationNo,l.SupplyMode,l.SourceAreaCode
 FROM MES.FVN_ComponentDemandHeader h
 JOIN MES.FVN_ComponentDemandLine l ON l.ComponentDemandId=h.ComponentDemandId
 LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=l.SiteCode AND ip.PartNo=l.ComponentPartNo
 WHERE h.ProductionPlanLineId=@ProductionPlanLineId
 ORDER BY l.ComponentPartNo;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_RefreshNet', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentDemand_RefreshNet;
IF OBJECT_ID(N'MES.fn_FVN_ComponentDemandNet', N'IF') IS NOT NULL DROP FUNCTION MES.fn_FVN_ComponentDemandNet;
GO
IF COL_LENGTH(N'MES.FVN_ComponentDemandLine', N'WipAvailableQty') IS NOT NULL
BEGIN
    ALTER TABLE MES.FVN_ComponentDemandLine DROP CONSTRAINT DF_FVN_ComponentDemandLine_WipAvail;
    ALTER TABLE MES.FVN_ComponentDemandLine DROP COLUMN WipAvailableQty;
END
GO
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '184';
GO
