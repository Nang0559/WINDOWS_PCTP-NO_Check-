/* 359 - Chặn thùng đang được kế hoạch LOT giữ, ngay trong SQL (tách/ghép ở mọi màn, xuất linh kiện, giao thành phẩm).
   SCANNED = đã quét vào kế hoạch PLANNED/COMPLETE: không tách/ghép/xuất, trừ chứng từ MERGE của chính kế hoạch đó.
   RESULT  = tem kết quả của kế hoạch LINKED chưa xuất: không tách/ghép; được xuất (đó là mục đích của tem).
   SQL Server 2016 RTM. CHƯA chạy thử trên SQL Server. Rollback: Rollback/359_ROLLBACK.sql. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65760,N'Migration 359 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='358') THROW 65761,N'Cần migration 358.',1;
GO
IF OBJECT_ID(N'MES.vw_FVN_LotPlanHeldHu',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_LotPlanHeldHu AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_LotPlanHeldHu
AS
SELECT s.HandlingUnitId,p.LotPlanId,CONVERT(varchar(8),'SCANNED') AS HoldKind
FROM MES.FVN_LotPlanScan s JOIN MES.FVN_LotPlan p ON p.LotPlanId=s.LotPlanId
WHERE p.PlanStatus IN('PLANNED','COMPLETE')
UNION ALL
SELECT h.HandlingUnitId,p.LotPlanId,'RESULT'
FROM MES.FVN_LotPlan p JOIN MES.FVN_HandlingUnit h ON h.QrPayload=p.ResultQr AND h.SiteCode=p.SiteCode
WHERE p.PlanStatus='LINKED'
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=h.HandlingUnitId
                 AND e.EventType IN('ISSUE_TO_WIP','DIRECT_ISSUE','REPLACEMENT_ISSUE'))
  AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=h.HandlingUnitId AND k.ClaimStatus<>'RELEASED');
GO
/* 1. Lập chứng từ tách/ghép HU chung. */
IF OBJECT_ID(N'MES.trg_FVN_HUOperationLine_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_HUOperationLine_LotPlanHold;
GO
CREATE TRIGGER MES.trg_FVN_HUOperationLine_LotPlanHold ON MES.FVN_HandlingUnitOperationLine AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Plan bigint;
    SELECT TOP(1) @Plan=k.LotPlanId
    FROM inserted i
    JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=i.OperationId
    JOIN MES.vw_FVN_LotPlanHeldHu k ON k.HandlingUnitId=i.HandlingUnitId
    WHERE i.LineRole='SOURCE' AND o.IdempotencyKey<>N'LOTPLAN-'+CONVERT(nvarchar(20),k.LotPlanId)+N'-MERGE';
    IF @Plan IS NOT NULL
    BEGIN
        DECLARE @m nvarchar(300)=N'Thùng đang được kế hoạch LOT #'+CONVERT(nvarchar(20),@Plan)+N' giữ, không tách/ghép được. Hủy kế hoạch trước.';
        THROW 65762,@m,1;
    END;
END;
GO
/* 2. Ghi sổ: xuất linh kiện và tách/ghép (kể cả thủ tục cũ của 226/233/290). */
IF OBJECT_ID(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_HUMaterialEvent_LotPlanHold;
GO
CREATE TRIGGER MES.trg_FVN_HUMaterialEvent_LotPlanHold ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Plan bigint;
    SELECT TOP(1) @Plan=k.LotPlanId
    FROM inserted i
    JOIN MES.vw_FVN_LotPlanHeldHu k ON k.HandlingUnitId=i.HandlingUnitId
    WHERE (k.HoldKind='SCANNED' AND i.EventType IN('ISSUE_TO_WIP','DIRECT_ISSUE','REPLACEMENT_ISSUE'))
       OR (i.EventType IN('SPLIT_OUT','MERGE_OUT')
           AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine l
                          JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
                          WHERE l.HandlingUnitId=i.HandlingUnitId AND l.LineRole='SOURCE'
                            AND o.IdempotencyKey=N'LOTPLAN-'+CONVERT(nvarchar(20),k.LotPlanId)+N'-MERGE'));
    IF @Plan IS NOT NULL
    BEGIN
        DECLARE @m nvarchar(300)=N'Thùng đang được kế hoạch LOT #'+CONVERT(nvarchar(20),@Plan)+N' giữ, không xuất/tách/ghép được.';
        THROW 65763,@m,1;
    END;
END;
GO
/* 3. Giao thành phẩm. */
IF OBJECT_ID(N'MES.trg_FVN_HUDeliveryClaim_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_HUDeliveryClaim_LotPlanHold;
GO
CREATE TRIGGER MES.trg_FVN_HUDeliveryClaim_LotPlanHold ON MES.FVN_HandlingUnitDeliveryClaim AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Plan bigint;
    SELECT TOP(1) @Plan=k.LotPlanId FROM inserted i JOIN MES.vw_FVN_LotPlanHeldHu k ON k.HandlingUnitId=i.HandlingUnitId
    WHERE k.HoldKind='SCANNED' AND i.ClaimStatus<>'RELEASED';
    IF @Plan IS NOT NULL
    BEGIN
        DECLARE @m nvarchar(300)=N'Thùng đang được kế hoạch LOT #'+CONVERT(nvarchar(20),@Plan)+N' giữ, không giao được.';
        THROW 65764,@m,1;
    END;
END;
GO
/* 4. Ghép LOT thành phẩm. */
IF OBJECT_ID(N'MES.trg_FVN_FgLotCombineLine_LotPlanHold',N'TR') IS NOT NULL DROP TRIGGER MES.trg_FVN_FgLotCombineLine_LotPlanHold;
GO
CREATE TRIGGER MES.trg_FVN_FgLotCombineLine_LotPlanHold ON MES.FVN_FgLotCombineLine AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Plan bigint;
    SELECT TOP(1) @Plan=k.LotPlanId FROM inserted i JOIN MES.vw_FVN_LotPlanHeldHu k ON k.HandlingUnitId=i.HandlingUnitId;
    IF @Plan IS NOT NULL
    BEGIN
        DECLARE @m nvarchar(300)=N'Thùng đang được kế hoạch LOT #'+CONVERT(nvarchar(20),@Plan)+N' giữ, không ghép được.';
        THROW 65765,@m,1;
    END;
END;
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL GRANT SELECT ON OBJECT::MES.vw_FVN_LotPlanHeldHu TO MES_Operator;
GO
IF OBJECT_ID(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold',N'TR') IS NOT NULL
   AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='359')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('359',N'Block HU held by LOT plan (split/merge/issue/delivery)');
GO
