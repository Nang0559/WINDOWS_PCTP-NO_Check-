/*
 Migration 195: re-phan loai nhu cau linh kiem DA SINH (MES.usp_FVN_ComponentDemand_Reclassify).

 Van de: MES.usp_FVN_GenerateComponentDemandV2 (181) la ham idempotent - plan line da co nhu cau thi tra ve nhu cau cu, KHONG tinh lai.
 Migration 194 chi doi cach sinh nhu cau MOI, nen cac dong ke hoach da FIRM (14 dong tren man hinh Control Tower) van giu SupplyMode = BUY / PART
 cho ca ban thanh pham (WIP) va van duoc dua vao yeu cau linh kiem. Khong co duong nao de sinh lai (generator throw 53321 neu header ton tai).

 Thu tuc nay doi TAI CHO cac dong BUY -> MAKE khi part la ban thanh pham theo quy tac 194 (nhom ke toan cau hinh MAKE hoac legacy policy)
 va che do theo doi hieu luc la TRACKED. Mac dinh @Apply = 0 chi XEM TRUOC. Bo qua (khong sua) dong:
   SKIPPED_ISSUED              da cap linh kien;
   SKIPPED_OPEN_REQUEST        con phieu yeu cau REQUESTED/PARTIAL (huy phieu bang usp_FVN_ComponentRequest_Cancel roi chay lai);
   SKIPPED_REGENERATE_NEEDED   chinh sach VIRTUAL / NO_TRACK: cau truc nhu cau doi (them dong con), khong the sua tai cho.
 Sau khi doi, goi usp_FVN_ComponentDemand_RefreshNet de tinh lai ton WIP / PART va con thieu. Dong MAKE khong vao yeu cau linh kiem (183).
 Khong doi: 183/184/187/189/190/194, khong xoa dong nhu cau, khong dung toi ProductionOrderMaterial da tao.
 SQL Server 2016; khong CREATE OR ALTER. Ap dung sau 194 trong FVN_PCTP. Rollback: Rollback/195_ROLLBACK.sql (chi bo thu tuc, khong hoan lai du lieu).
 NOT EXECUTED: viet tu doc code, chua co SQL Server de chay. Chay @Apply = 0 truoc, test tren ban sao.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 58980, 'Migration 195 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58981, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '194')
    THROW 58982, 'Migration 194 is required.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_RefreshNet', N'P') IS NULL
   OR OBJECT_ID(N'MES.fn_FVN_ProductionPartTrackingMode', N'IF') IS NULL
    THROW 58983, 'Migration 184 / 187 objects are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '195')
    RETURN;   /* same batch as the work below: RETURN must skip it */

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @Sql nvarchar(max);

    IF OBJECT_ID(N'MES.usp_FVN_ComponentDemand_Reclassify', N'P') IS NOT NULL
        DROP PROCEDURE MES.usp_FVN_ComponentDemand_Reclassify;

    SET @Sql = REPLACE(N'CREATE PROCEDURE MES.usp_FVN_ComponentDemand_Reclassify
 @ProductionPlanLineId bigint, @ActorCode nvarchar(100), @Apply bit = 0
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @ProductionPlanLineId IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N~~) IS NULL
  THROW 58970, ~Plan line and actor are required.~, 1;
 DECLARE @DemandId bigint, @SiteCode nvarchar(30), @LineCode nvarchar(30), @PlanDate date;
 SELECT @DemandId = h.ComponentDemandId, @SiteCode = h.SiteCode, @LineCode = l.ProductionLineCode,
        @PlanDate = ISNULL(l.ProductionDate, p.PlanDate)
 FROM MES.FVN_ComponentDemandHeader h
 JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId = h.ProductionPlanLineId
 JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = l.ProductionPlanId
 WHERE h.ProductionPlanLineId = @ProductionPlanLineId AND h.Status <> ~CANCELLED~;
 IF @DemandId IS NULL THROW 58971, ~Plan line has no component demand.~, 1;

 DECLARE @Plan TABLE (ComponentDemandLineId bigint PRIMARY KEY, ComponentPartNo nvarchar(100) NOT NULL,
                      OldSupplyMode varchar(4) NOT NULL, NewSourceAreaCode varchar(8) NULL, Action varchar(40) NOT NULL);
 INSERT @Plan (ComponentDemandLineId, ComponentPartNo, OldSupplyMode, NewSourceAreaCode, Action)
 SELECT d.ComponentDemandLineId, d.ComponentPartNo, d.SupplyMode,
        ISNULL(pp.OutputLotType, ag.SourceAreaCode),
        CASE WHEN d.SupplyMode <> ~BUY~ THEN ~UNCHANGED~
             WHEN pp.OutputLotType IS NULL AND ISNULL(ag.SupplyMode, ~BUY~) <> ~MAKE~ THEN ~UNCHANGED~
             WHEN x.TrackingMode <> ~TRACKED~ THEN ~SKIPPED_REGENERATE_NEEDED~
             WHEN d.IssuedQty > 0 THEN ~SKIPPED_ISSUED~
             WHEN EXISTS (SELECT 1 FROM MES.FVN_ComponentRequestLine rl
                          JOIN MES.FVN_ComponentRequest r ON r.ComponentRequestId = rl.ComponentRequestId
                           AND r.Status IN (~REQUESTED~, ~PARTIAL~)
                          WHERE rl.ComponentDemandLineId = d.ComponentDemandLineId) THEN ~SKIPPED_OPEN_REQUEST~
             ELSE ~RECLASSIFY~ END
 FROM MES.FVN_ComponentDemandLine d
 CROSS APPLY MES.fn_FVN_ProductionPartTrackingMode(@SiteCode, @LineCode, d.OperationNo, d.ComponentPartNo, @PlanDate) x
 LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = d.SiteCode AND ip.PartNo = d.ComponentPartNo
 LEFT JOIN MES.FVN_ProductionAccountingGroupConfig ag ON ag.AccountingGroup = LTRIM(RTRIM(ip.AccountingGroup))
 OUTER APPLY (SELECT TOP(1) q.OutputLotType FROM MES.FVN_ProductionPartPolicy q
              WHERE q.SiteCode = d.SiteCode AND q.PartNo = d.ComponentPartNo AND q.IsActive = 1) pp
 WHERE d.ComponentDemandId = @DemandId;

 IF @Apply = 1 AND EXISTS (SELECT 1 FROM @Plan WHERE Action = ~RECLASSIFY~)
 BEGIN
  BEGIN TRY
   BEGIN TRANSACTION;
   UPDATE d SET d.SupplyMode = ~MAKE~, d.SourceAreaCode = p.NewSourceAreaCode
   FROM MES.FVN_ComponentDemandLine d JOIN @Plan p ON p.ComponentDemandLineId = d.ComponentDemandLineId
   WHERE p.Action = ~RECLASSIFY~;

   IF OBJECT_ID(N~MES.FVN_ComponentDemandExpansion~, N~U~) IS NOT NULL
    UPDATE x SET x.Disposition = ~MAKE_TRACKED~
    FROM MES.FVN_ComponentDemandExpansion x
    JOIN @Plan p ON p.ComponentPartNo = x.ComponentPartNo AND p.Action = ~RECLASSIFY~
    WHERE x.ComponentDemandId = @DemandId AND x.Disposition = ~BUY_LEAF~;

   EXEC MES.usp_FVN_ComponentDemand_RefreshNet @ComponentDemandId = @DemandId;
   COMMIT;
  END TRY
  BEGIN CATCH
   IF XACT_STATE() <> 0 ROLLBACK;
   THROW;
  END CATCH
 END;

 SELECT @ProductionPlanLineId AS ProductionPlanLineId, @DemandId AS ComponentDemandId, p.ComponentPartNo, p.OldSupplyMode,
        CASE WHEN p.Action = ~RECLASSIFY~ THEN ~MAKE~ ELSE p.OldSupplyMode END AS NewSupplyMode,
        CASE WHEN p.Action = ~RECLASSIFY~ THEN p.NewSourceAreaCode END AS NewSourceAreaCode,
        p.Action, CONVERT(bit, CASE WHEN @Apply = 1 AND p.Action = ~RECLASSIFY~ THEN 1 ELSE 0 END) AS Applied
 FROM @Plan p ORDER BY p.ComponentPartNo;
END', N'~', N'''');
    EXEC (@Sql);

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('195', N'Reclassify already-generated component demand BUY -> MAKE (preview/apply)');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK;
    THROW;
END CATCH;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '195';
GO
