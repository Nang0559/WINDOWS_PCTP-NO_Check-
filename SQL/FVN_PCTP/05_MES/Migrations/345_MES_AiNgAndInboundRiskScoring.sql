/*
 Migration 345: NG-rate risk features and inbound quantity anomaly/reversal scoring.
 NG negative labels are only produced for completed production orders; missing QC data is not GOOD.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64500,N'Migration 345 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='344')
 THROW 64501,N'Cần migration 344 trước.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOrder',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionPlanLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionPlan',N'U') IS NULL
 THROW 64502,N'Thiếu bảng sản xuất/kế hoạch.',1;
GO

/* Historical NG rate per produced part; sample size is lot count. */
IF OBJECT_ID(N'MES.vw_FVN_AiNgRiskFeatures7d',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_AiNgRiskFeatures7d;
GO
CREATE VIEW MES.vw_FVN_AiNgRiskFeatures7d
AS
WITH Historical AS
(
    SELECT o.SiteCode,o.ProductPartNo AS PartNo,
           SUM(COALESCE(l.FinalNgQty,l.NgQty)) AS NgQty,
           SUM(COALESCE(l.FinalGoodQty,l.GoodQty)+COALESCE(l.FinalNgQty,l.NgQty)) AS InspectedQty,
           COUNT(DISTINCT l.ProductionLotId) AS SampleLots,
           MAX(l.ProducedAtUtc) AS LastActualAtUtc
    FROM MES.FVN_ProductionOrder o
    JOIN MES.FVN_ProductionLot l ON l.ProductionOrderId=o.ProductionOrderId
    WHERE o.WorkflowStatusCode>=40 AND o.WorkflowStatusCode<900
      AND l.ProducedAtUtc>=DATEADD(DAY,-180,SYSUTCDATETIME())
    GROUP BY o.SiteCode,o.ProductPartNo
),
Planned AS
(
    SELECT p.SiteCode,l.ProductPartNo AS PartNo,
           CONVERT(date,ISNULL(l.ProductionDate,p.PlanDate)) AS ProductionDate,
           SUM(l.PlannedQty) AS PlannedQty,
           COUNT(DISTINCT l.ProductionPlanLineId) AS PlanLineCount
    FROM MES.FVN_ProductionPlanLine l
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
    WHERE p.WorkflowStatusCode=20
      AND ISNULL(l.ProductionDate,p.PlanDate)>=CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME()))
      AND ISNULL(l.ProductionDate,p.PlanDate)<DATEADD(DAY,7,CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME())))
    GROUP BY p.SiteCode,l.ProductPartNo,CONVERT(date,ISNULL(l.ProductionDate,p.PlanDate))
)
SELECT p.SiteCode,p.PartNo,p.ProductionDate,p.PlannedQty,p.PlanLineCount,
       ISNULL(h.SampleLots,0) AS SampleLots,
       ISNULL(h.NgQty,0) AS HistoricalNgQty,
       ISNULL(h.InspectedQty,0) AS HistoricalInspectedQty,
       CAST(CASE WHEN ISNULL(h.InspectedQty,0)>0 THEN h.NgQty/NULLIF(h.InspectedQty,0) END AS decimal(9,6)) AS HistoricalNgRate,
       h.LastActualAtUtc,
       CAST(CASE WHEN ISNULL(h.SampleLots,0)>=5 AND h.InspectedQty>0
                 THEN h.NgQty/NULLIF(h.InspectedQty,0) END AS decimal(7,6)) AS RuleRiskProbability,
       CASE WHEN ISNULL(h.SampleLots,0)<5 OR ISNULL(h.InspectedQty,0)=0 THEN 'NEED_QC_HISTORY'
            WHEN h.NgQty/NULLIF(h.InspectedQty,0)>=0.05 THEN 'HIGH_HISTORICAL_NG'
            WHEN h.NgQty/NULLIF(h.InspectedQty,0)>=0.02 THEN 'WATCH_HISTORICAL_NG'
            ELSE 'LOW_HISTORICAL_NG' END AS RiskBand
FROM Planned p
LEFT JOIN Historical h ON h.SiteCode=p.SiteCode AND h.PartNo=p.PartNo;
GO

/* Historical baseline for inbound transactions. Prediction is recorded after receipt,
   and only a reversal occurring after PredictedAtUtc is scored as a later reversal. */
IF OBJECT_ID(N'MES.vw_FVN_AiInboundAnomalyFeatures',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_AiInboundAnomalyFeatures;
GO
CREATE VIEW MES.vw_FVN_AiInboundAnomalyFeatures
AS
SELECT t.SiteCode,t.InventoryTransactionId,t.PartNo,t.MovementType,t.ReferenceType,
       t.Quantity,t.TransactionAtUtc,
       h.SampleCount,h.AvgQty,h.StdQty,
       CAST(CASE WHEN h.SampleCount>=10 AND h.StdQty>0
                 THEN (t.Quantity-h.AvgQty)/h.StdQty END AS decimal(12,4)) AS QuantityZScore,
       CASE WHEN h.SampleCount<10 THEN 'NEED_HISTORY'
            WHEN h.StdQty>0 AND (t.Quantity-h.AvgQty)/h.StdQty>=4 THEN 'VERY_HIGH'
            WHEN h.StdQty>0 AND (t.Quantity-h.AvgQty)/h.StdQty>=3 THEN 'HIGH'
            WHEN h.StdQty>0 AND (t.Quantity-h.AvgQty)/h.StdQty>=2.5 THEN 'WATCH'
            ELSE 'NORMAL' END AS AnomalyBand
FROM MES.FVN_InventoryTransaction t
OUTER APPLY
(
    SELECT COUNT_BIG(*) AS SampleCount,AVG(x.Quantity) AS AvgQty,STDEV(x.Quantity) AS StdQty
    FROM MES.FVN_InventoryTransaction x
    WHERE x.SiteCode=t.SiteCode AND x.PartNo=t.PartNo
      AND x.MovementType=t.MovementType
      AND x.TransactionAtUtc>=DATEADD(DAY,-180,t.TransactionAtUtc)
      AND x.TransactionAtUtc<t.TransactionAtUtc
      AND x.ReversalOfTransactionId IS NULL
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryTransaction xr WHERE xr.ReversalOfTransactionId=x.InventoryTransactionId)
) h
WHERE t.MovementType IN('RECEIPT','RETURN','PROD_RECEIPT','ADJUST_IN')
  AND t.ReversalOfTransactionId IS NULL;
GO

IF OBJECT_ID(N'MES.usp_FVN_AI_NgRisk_Generate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_NgRisk_Generate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_NgRisk_Generate
    @SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Now datetime2(3)=SYSUTCDATETIME();
    INSERT MES.FVN_AiRiskPrediction
        (SiteCode,RiskType,EntityKey,PartNo,PredictedAtUtc,TargetAtUtc,Probability,ModelCode)
    SELECT f.SiteCode,'NG_RISK',
           f.PartNo+N'|'+CONVERT(nvarchar(10),f.ProductionDate,23),
           f.PartNo,@Now,DATEADD(DAY,1,CONVERT(datetime2(3),f.ProductionDate)),
           f.RuleRiskProbability,'NG_HIST_RATE_V1'
    FROM MES.vw_FVN_AiNgRiskFeatures7d f
    WHERE (@SiteCode IS NULL OR f.SiteCode=@SiteCode)
      AND f.SampleLots>=5 AND f.RuleRiskProbability IS NOT NULL
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_AiRiskPrediction p
        WHERE p.SiteCode=f.SiteCode AND p.RiskType='NG_RISK'
          AND p.EntityKey=f.PartNo+N'|'+CONVERT(nvarchar(10),f.ProductionDate,23)
          AND p.ModelCode='NG_HIST_RATE_V1');
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_AI_InboundRisk_Generate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_InboundRisk_Generate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_InboundRisk_Generate
    @SiteCode nvarchar(30)=NULL,
    @LookbackHours int=24
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    IF @LookbackHours<1 OR @LookbackHours>168 SET @LookbackHours=24;
    DECLARE @Now datetime2(3)=SYSUTCDATETIME();
    INSERT MES.FVN_AiRiskPrediction
        (SiteCode,RiskType,EntityKey,PartNo,PredictedAtUtc,TargetAtUtc,Probability,ModelCode)
    SELECT f.SiteCode,'INBOUND_REVERSAL',CONVERT(nvarchar(150),f.InventoryTransactionId),
           f.PartNo,@Now,DATEADD(DAY,30,f.TransactionAtUtc),
           CAST(CASE WHEN f.QuantityZScore>=4 THEN 0.99
                     WHEN f.QuantityZScore>=3 THEN 0.90
                     WHEN f.QuantityZScore>=2.5 THEN 0.75 ELSE 0.50 END AS decimal(7,6)),
           'INBOUND_ZSCORE_V1'
    FROM MES.vw_FVN_AiInboundAnomalyFeatures f
    WHERE (@SiteCode IS NULL OR f.SiteCode=@SiteCode)
      AND f.TransactionAtUtc>=DATEADD(HOUR,-@LookbackHours,@Now)
      AND f.SampleCount>=10 AND f.QuantityZScore>=2.5
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryTransaction r
                     WHERE r.ReversalOfTransactionId=f.InventoryTransactionId)
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_AiRiskPrediction p
        WHERE p.SiteCode=f.SiteCode AND p.RiskType='INBOUND_REVERSAL'
          AND p.EntityKey=CONVERT(nvarchar(150),f.InventoryTransactionId)
          AND p.ModelCode='INBOUND_ZSCORE_V1');
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_AI_NgRisk_Score',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_NgRisk_Score AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_NgRisk_Score
    @SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    ;WITH Actual AS
    (
        SELECT o.SiteCode,o.ProductPartNo AS PartNo,o.ProductionDate,
               SUM(COALESCE(l.FinalNgQty,l.NgQty)) AS NgQty,
               SUM(COALESCE(l.FinalGoodQty,l.GoodQty)) AS GoodQty,
               MAX(l.ProducedAtUtc) AS ActualAtUtc
        FROM MES.FVN_ProductionOrder o
        JOIN MES.FVN_ProductionLot l ON l.ProductionOrderId=o.ProductionOrderId
        WHERE o.WorkflowStatusCode>=40 AND o.WorkflowStatusCode<900
        GROUP BY o.SiteCode,o.ProductPartNo,o.ProductionDate
    )
    UPDATE p
       SET ActualOutcome=CASE WHEN a.NgQty>0 THEN 1 ELSE 0 END,
           ActualOutcomeAtUtc=a.ActualAtUtc,
           ActualSource=N'MES.FVN_ProductionLot NgQty/FinalNgQty; completed production order',
           ScoreStatus='SCORED'
    FROM MES.FVN_AiRiskPrediction p
    JOIN Actual a ON a.SiteCode=p.SiteCode
      AND p.EntityKey=a.PartNo+N'|'+CONVERT(nvarchar(10),a.ProductionDate,23)
    WHERE p.RiskType='NG_RISK' AND p.ScoreStatus='PENDING'
      AND (@SiteCode IS NULL OR p.SiteCode=@SiteCode)
      AND a.ActualAtUtc>p.PredictedAtUtc;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='345')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('345',N'AI NG historical risk and inbound reversal scoring');
GO
