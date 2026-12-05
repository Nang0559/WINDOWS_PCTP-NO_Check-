/*
 Migration 197: sinh LAI nhu cau linh kien cua mot dong ke hoach (MES.usp_FVN_ComponentDemand_Regenerate).

 Van de: nhu cau sinh luc FIRM la bat bien (generator 53321 neu da co header). Khi chinh sach NO_TRACK / VIRTUAL
 duoc khai bao SAU khi FIRM, nhu cau cu van coi ma do la MAKE/BUY va (voi du lieu cu) khong co dong khai trien
 NO_TRACK_LEAF -> man hinh "Lap chung tu kho linh kien" khong thay ma NO_TRACK. 195 da ghi nhan: can sinh lai.

 Thu tuc: XOA header + dong nhu cau + khai trien cua dong ke hoach roi goi usp_FVN_GenerateComponentDemandV2 de sinh lai theo BOM
 va chinh sach hieu luc. Chi cho phep khi KHONG co du lieu phat sinh tu nhu cau cu:
   ComponentRequest, ComponentIssue (da cap), ComponentDemandReview, ProductionOrderMaterial, WhComponentVoucher
 hoac dong nhu cau da co IssuedQty > 0. Neu co, @Apply bi tu choi va thu tuc chi liet ke ly do chan.
 Mac dinh @Apply = 0 chi XEM TRUOC. KHONG hoan tac duoc (nhu cau cu bi xoa) - sao luu 3 bang nhu cau truoc khi Apply.
 SQL Server 2016. NOT EXECUTED: viet tu doc code, chua co SQL Server de chay. Chay tren ban sao truoc.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 59070, 'Migration 197 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '196') THROW 59071, 'Migration 196 is required.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '197') RETURN;
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Regenerate', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentDemand_Regenerate;
    EXEC(N'
CREATE PROCEDURE MES.usp_FVN_ComponentDemand_Regenerate
    @ProductionPlanLineId bigint, @ActorCode nvarchar(100), @Apply bit = 0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @ProductionPlanLineId IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'''') IS NULL
        THROW 59060, ''Plan line and actor are required.'', 1;
    DECLARE @DemandId bigint;
    SELECT @DemandId = ComponentDemandId FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId = @ProductionPlanLineId;
    IF @DemandId IS NULL THROW 59061, ''Plan line has no component demand; use usp_FVN_GenerateComponentDemandV2.'', 1;

    DECLARE @Block TABLE (Reason nvarchar(200) NOT NULL, Cnt int NOT NULL);
    INSERT @Block SELECT N''ComponentRequest'', COUNT(*) FROM MES.FVN_ComponentRequest WHERE ComponentDemandId = @DemandId;
    INSERT @Block SELECT N''ComponentIssue'', COUNT(*) FROM MES.FVN_ComponentIssue WHERE ComponentDemandId = @DemandId;
    INSERT @Block SELECT N''ComponentDemandReview'', COUNT(*) FROM MES.FVN_ComponentDemandReview WHERE ComponentDemandId = @DemandId;
    INSERT @Block SELECT N''WhComponentVoucher'', COUNT(*) FROM MES.FVN_WhComponentVoucher WHERE ComponentDemandId = @DemandId;
    INSERT @Block SELECT N''ProductionOrderMaterial'', COUNT(*) FROM MES.FVN_ProductionOrderMaterial m
        JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId = m.ComponentDemandLineId WHERE dl.ComponentDemandId = @DemandId;
    INSERT @Block SELECT N''DemandLine IssuedQty > 0'', COUNT(*) FROM MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId AND IssuedQty > 0;
    DECLARE @Blocked bit = CASE WHEN EXISTS (SELECT 1 FROM @Block WHERE Cnt > 0) THEN 1 ELSE 0 END;

    IF @Apply = 1
    BEGIN
        IF @Blocked = 1 THROW 59062, ''Demand has dependent data (see preview); regenerate refused.'', 1;
        BEGIN TRY
            BEGIN TRANSACTION;
            DELETE MES.FVN_ComponentDemandExpansion WHERE ComponentDemandId = @DemandId;
            DELETE MES.FVN_ComponentDemandLine WHERE ComponentDemandId = @DemandId;
            DELETE MES.FVN_ComponentDemandHeader WHERE ComponentDemandId = @DemandId;
            EXEC MES.usp_FVN_GenerateComponentDemandV2 @ProductionPlanLineId = @ProductionPlanLineId, @CreatedBy = @ActorCode;
            COMMIT;
        END TRY
        BEGIN CATCH
            IF XACT_STATE() <> 0 ROLLBACK;
            THROW;
        END CATCH;
        SELECT @DemandId = ComponentDemandId FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId = @ProductionPlanLineId;
        IF OBJECT_ID(N''MES.usp_FVN_ComponentDemand_RefreshNet'', N''P'') IS NOT NULL
            EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId = @DemandId;
    END;

    SELECT @ProductionPlanLineId AS ProductionPlanLineId, @DemandId AS ComponentDemandId, b.Reason AS BlockReason, b.Cnt AS BlockCount,
           @Blocked AS Blocked, @Apply AS ApplyRequested
    FROM @Block b ORDER BY b.Reason;
END');
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('197', N'Regenerate component demand for a plan line after tracking-policy change (preview/apply)');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
/* Dong 7 (031126FACE_ASSY):
   EXEC MES.usp_FVN_ComponentDemand_Regenerate @ProductionPlanLineId = 7, @ActorCode = N'<user>', @Apply = 0;  -- xem truoc, doc cot Blocked
   EXEC MES.usp_FVN_ComponentDemand_Regenerate @ProductionPlanLineId = 7, @ActorCode = N'<user>', @Apply = 1;  -- chi khi Blocked = 0 */