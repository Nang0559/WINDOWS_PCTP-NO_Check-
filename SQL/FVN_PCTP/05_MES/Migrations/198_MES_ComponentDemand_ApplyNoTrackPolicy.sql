/*
 Migration 198: ap chinh sach NO_TRACK len nhu cau DA SINH (MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy). Khong xoa gi.

 Truong hop: nhu cau sinh truoc khi khai bao NO_TRACK, ma NO_TRACK la dong la cua BOM cap 1 (khong co dong con) nhung dang
 mang SupplyMode MAKE/BUY va khong co dong khai trien NO_TRACK_LEAF (nen man hinh Lap chung tu kho linh kien khong thay).
 Thu tuc: voi dong nhu cau co chinh sach hieu luc = NO_TRACK ma chua co NO_TRACK_LEAF -> them 1 dong khai trien NO_TRACK_LEAF,
 dat SupplyMode = BUY, SourceAreaCode = PART (nhu 189), roi RefreshNet. Giu nguyen phieu yeu cau / review da co cua cac dong khac.
 Tu choi dong: IssuedQty > 0, dang nam trong phieu yeu cau chua huy (REQUESTED/PARTIAL/ISSUED), hoac part co dong khai trien con.
 Mac dinh @Apply = 0 chi XEM TRUOC. SQL Server 2016. NOT EXECUTED: viet tu doc code, chua co SQL Server de chay. Chay tren ban sao truoc.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59080, 'Migration 198 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '196') THROW 59081, 'Migration 196 is required.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '198') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy;
    EXEC(N'
CREATE PROCEDURE MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy
    @ProductionPlanLineId bigint, @ActorCode nvarchar(100), @Apply bit = 0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ProductionPlanLineId IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'''') IS NULL
        THROW 59090, ''Plan line and actor are required.'', 1;
    DECLARE @DemandId bigint, @Site nvarchar(30), @Parent nvarchar(100), @PlanQty decimal(19,6), @LineCode nvarchar(30), @PlanDate date;
    SELECT @DemandId = h.ComponentDemandId, @Site = h.SiteCode, @Parent = h.ProductPartNo, @PlanQty = h.PlannedQty,
           @LineCode = l.ProductionLineCode, @PlanDate = ISNULL(l.ProductionDate, p.PlanDate)
    FROM MES.FVN_ComponentDemandHeader h
    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId = h.ProductionPlanLineId
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = l.ProductionPlanId
    WHERE h.ProductionPlanLineId = @ProductionPlanLineId AND h.Status <> ''CANCELLED'';
    IF @DemandId IS NULL THROW 59091, ''Plan line has no component demand.'', 1;

    DECLARE @Plan TABLE (ComponentDemandLineId bigint PRIMARY KEY, ComponentPartNo nvarchar(100) NOT NULL, OperationNo nvarchar(40) NULL,
                         RequiredQty decimal(19,6) NOT NULL, OldSupplyMode varchar(4) NULL, TrackingPolicyId bigint NULL, Action varchar(40) NOT NULL);
    INSERT @Plan (ComponentDemandLineId, ComponentPartNo, OperationNo, RequiredQty, OldSupplyMode, TrackingPolicyId, Action)
    SELECT dl.ComponentDemandLineId, dl.ComponentPartNo, dl.OperationNo, dl.RequiredQty, dl.SupplyMode, t.TrackingPolicyId,
           CASE WHEN dl.IssuedQty > 0 THEN ''SKIPPED_ISSUED''
                WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentRequestLine rl JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId
                             WHERE rl.ComponentDemandLineId = dl.ComponentDemandLineId AND r.Status <> ''CANCELLED'') THEN ''SKIPPED_OPEN_REQUEST''
                WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion c WHERE c.ComponentDemandId = dl.ComponentDemandId
                             AND c.ParentPartNo = dl.ComponentPartNo) THEN ''SKIPPED_HAS_CHILDREN''
                ELSE ''APPLY_NO_TRACK'' END
    FROM MES.FVN_ComponentDemandLine dl
    CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(@Site, @LineCode, dl.OperationNo, dl.ComponentPartNo, @PlanDate) t
    WHERE dl.ComponentDemandId = @DemandId AND t.TrackingMode = ''NO_TRACK''
      AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion x WHERE x.ComponentDemandId = dl.ComponentDemandId
                      AND x.ComponentPartNo = dl.ComponentPartNo AND x.Disposition = ''NO_TRACK_LEAF'');

    IF @Apply = 1 AND EXISTS (SELECT 1 FROM @Plan WHERE Action = ''APPLY_NO_TRACK'')
    BEGIN
        BEGIN TRY
            BEGIN TRANSACTION;
            DECLARE @Next int = ISNULL((SELECT MAX(NodeNo) FROM MES.FVN_ComponentDemandExpansion WHERE ComponentDemandId = @DemandId), 0);
            INSERT MES.FVN_ComponentDemandExpansion (ComponentDemandId, NodeNo, ParentNodeNo, BomLevel, ParentPartNo, VirtualParentPartNo,
                   ComponentPartNo, OperationNo, QtyPerParent, RequiredQty, TrackingMode, TrackingPolicyId, Disposition, PathText)
            SELECT @DemandId, @Next + ROW_NUMBER() OVER (ORDER BY p.ComponentDemandLineId), NULL, 1, @Parent, NULL,
                   p.ComponentPartNo, p.OperationNo,
                   CASE WHEN @PlanQty > 0 THEN CONVERT(decimal(19,6), p.RequiredQty / @PlanQty) ELSE p.RequiredQty END,
                   p.RequiredQty, ''NO_TRACK'', p.TrackingPolicyId, ''NO_TRACK_LEAF'', N''|'' + @Parent + N''|'' + p.ComponentPartNo + N''|''
            FROM @Plan p WHERE p.Action = ''APPLY_NO_TRACK'';
            UPDATE dl SET SupplyMode = ''BUY'', SourceAreaCode = ''PART''
            FROM MES.FVN_ComponentDemandLine dl JOIN @Plan p ON p.ComponentDemandLineId = dl.ComponentDemandLineId
            WHERE p.Action = ''APPLY_NO_TRACK'';
            COMMIT;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK;
            THROW;
        END CATCH;
        EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId = @DemandId;
    END;

    SELECT @ProductionPlanLineId AS ProductionPlanLineId, @DemandId AS ComponentDemandId, p.ComponentDemandLineId, p.ComponentPartNo,
           p.OldSupplyMode, p.Action, CONVERT(bit, CASE WHEN @Apply = 1 AND p.Action = ''APPLY_NO_TRACK'' THEN 1 ELSE 0 END) AS Applied
    FROM @Plan p ORDER BY p.ComponentPartNo;
END');
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('198', N'Apply NO_TRACK policy to already-generated component demand leaf lines (preview/apply)');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
/* Dong 7: EXEC MES.usp_FVN_ComponentDemand_ApplyNoTrackPolicy @ProductionPlanLineId = 7, @ActorCode = N'<user>', @Apply = 0;  -- doc cot Action
           roi @Apply = 1 neu Action = APPLY_NO_TRACK */