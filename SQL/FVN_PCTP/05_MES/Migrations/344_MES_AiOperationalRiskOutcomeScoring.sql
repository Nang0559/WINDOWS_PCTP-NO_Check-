/*
 Migration 344: actual-outcome scoring for delivery lateness, NG evidence and inbound reversals.
 SQL Server 2016 / compatibility level 130.
 Delivery outcome uses DeliverySession.ClosedAtUtc against DeliverySessionLine.DueAt.
 No synthetic delivery timestamp is inferred from the saved delivery document.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64400,N'Migration 344 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='341')
 THROW 64401,N'Cần migration 341.',1;
IF OBJECT_ID(N'MES.FVN_DeliverySession',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_DeliverySessionLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentNgReturn',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentNgReturnLine',N'U') IS NULL
 THROW 64402,N'Thiếu nguồn dữ liệu delivery, inventory hoặc NG đã xác minh.',1;
GO
IF OBJECT_ID(N'MES.FVN_AiRiskPrediction',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_AiRiskPrediction
    (
        RiskPredictionId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_AiRiskPrediction PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        RiskType varchar(24) NOT NULL,
        EntityKey nvarchar(150) NOT NULL,
        PartNo nvarchar(100) NULL,
        PredictedAtUtc datetime2(3) NOT NULL,
        TargetAtUtc datetime2(3) NULL,
        Probability decimal(7,6) NOT NULL,
        ModelCode varchar(40) NOT NULL,
        ActualOutcome bit NULL,
        ActualOutcomeAtUtc datetime2(3) NULL,
        ActualSource nvarchar(160) NULL,
        ScoreStatus varchar(16) NOT NULL CONSTRAINT DF_FVN_AiRiskPrediction_Status DEFAULT('PENDING'),
        IsIntervened bit NOT NULL CONSTRAINT DF_FVN_AiRiskPrediction_Intervened DEFAULT(0),
        InterventionNote nvarchar(500) NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_AiRiskPrediction_Created DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT CK_FVN_AiRiskPrediction_Type CHECK(RiskType IN('DELIVERY_LATE','NG_RISK','INBOUND_REVERSAL')),
        CONSTRAINT CK_FVN_AiRiskPrediction_Probability CHECK(Probability>=0 AND Probability<=1),
        CONSTRAINT CK_FVN_AiRiskPrediction_Status CHECK(ScoreStatus IN('PENDING','SCORED','EXCLUDED')),
        CONSTRAINT FK_FVN_AiRiskPrediction_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode)
    );
    CREATE UNIQUE INDEX UX_FVN_AiRiskPrediction_Key
      ON MES.FVN_AiRiskPrediction(SiteCode,RiskType,EntityKey,ModelCode,PredictedAtUtc);
    CREATE INDEX IX_FVN_AiRiskPrediction_Score
      ON MES.FVN_AiRiskPrediction(RiskType,ScoreStatus,TargetAtUtc)
      INCLUDE(SiteCode,EntityKey,Probability,ActualOutcome);
END;
GO

/* A due date is not an actual delivery time. Only ClosedAtUtc from a confirmed
   delivery session is the observed closure timestamp for the lateness label. */
IF OBJECT_ID(N'MES.vw_FVN_AiDeliveryRiskFeatures',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_AiDeliveryRiskFeatures;
GO
CREATE VIEW MES.vw_FVN_AiDeliveryRiskFeatures
AS
WITH T AS(SELECT SYSUTCDATETIME() AS NowUtc)
SELECT s.SiteCode,s.DeliverySessionId,l.DeliverySessionLineId,
       l.FactoryPartNo AS PartNo,l.CustomerPartNo,l.RequiredQty,l.ShippedQty,
       CASE WHEN l.RequiredQty>l.ShippedQty THEN l.RequiredQty-l.ShippedQty ELSE 0 END AS RemainingQty,
       l.DueAt,s.SessionStatus,s.ClosedAtUtc,s.OrderSource,s.CustomerNo,
       DATEDIFF(HOUR,T.NowUtc,l.DueAt) AS HoursToDue,
       CAST(CASE
         WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<T.NowUtc THEN 1.0
         WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<=DATEADD(HOUR,24,T.NowUtc) THEN 0.95
         WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<=DATEADD(HOUR,72,T.NowUtc) THEN 0.80
         WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<=DATEADD(DAY,7,T.NowUtc) THEN 0.60
         ELSE 0.20 END AS decimal(7,6)) AS RuleRiskProbability,
       CASE WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<T.NowUtc THEN 'QUA_HAN_CHUA_DONG'
            WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<=DATEADD(HOUR,24,T.NowUtc) THEN 'SAT_HAN_24H'
            WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<=DATEADD(HOUR,72,T.NowUtc) THEN 'SAT_HAN_72H'
            WHEN s.SessionStatus IN('OPEN','PREPARING') AND l.DueAt<=DATEADD(DAY,7,T.NowUtc) THEN 'TRONG_7_NGAY'
            ELSE 'CHUA_CANH_BAO' END AS RiskBand
FROM MES.FVN_DeliverySessionLine l
JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=l.DeliverySessionId
CROSS JOIN T
WHERE l.DueAt IS NOT NULL
  AND l.LineStatus<>'CANCELLED'
  AND s.SessionStatus<>'CANCELLED';
GO

/* Actual inbound reversal label. This view is factual, not a prediction:
   a reversal exists only when a ledger row explicitly references the original transaction. */
IF OBJECT_ID(N'MES.vw_FVN_AiInboundReversalOutcome',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_AiInboundReversalOutcome;
GO
CREATE VIEW MES.vw_FVN_AiInboundReversalOutcome
AS
SELECT t.SiteCode,t.InventoryTransactionId,t.PartNo,t.MaterialLotId,t.MovementType,
       t.ReferenceType,t.ReferenceNo,t.Quantity,t.TransactionAtUtc AS ReceivedAtUtc,
       r.ReversalAtUtc,r.ReversalTransactionId,
       CAST(CASE WHEN r.ReversalTransactionId IS NULL THEN 0 ELSE 1 END AS bit) AS WasReversed
FROM MES.FVN_InventoryTransaction t
OUTER APPLY
(
    SELECT MIN(x.TransactionAtUtc) AS ReversalAtUtc,
           MIN(x.InventoryTransactionId) AS ReversalTransactionId
    FROM MES.FVN_InventoryTransaction x
    WHERE x.ReversalOfTransactionId=t.InventoryTransactionId
) r
WHERE t.MovementType IN('RECEIPT','RETURN','PROD_RECEIPT','ADJUST_IN')
  AND t.ReversalOfTransactionId IS NULL;
GO

/* Explicit NG evidence. A missing row is not proof of zero NG; negative labels
   require a completed inspection/production outcome and are not inferred here. */
IF OBJECT_ID(N'MES.vw_FVN_AiNgOutcome',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_AiNgOutcome;
GO
CREATE VIEW MES.vw_FVN_AiNgOutcome
AS
SELECT h.SiteCode,h.ProductionPlanLineId,h.NgReturnId,h.NgReturnNo,
       l.NgReturnLineId,l.PartNo,l.MaterialLotId,l.Quantity,l.SourceType,
       l.Disposition,h.Status AS NgReturnStatus,h.CreatedAtUtc AS NgDetectedAtUtc,
       l.DispositionAtUtc,l.DispositionTransactionId
FROM MES.FVN_ComponentNgReturn h
JOIN MES.FVN_ComponentNgReturnLine l ON l.NgReturnId=h.NgReturnId
WHERE h.Status<>'CANCELLED';
GO

IF OBJECT_ID(N'MES.usp_FVN_AI_DeliveryRisk_Generate',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_DeliveryRisk_Generate AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_DeliveryRisk_Generate
    @SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Now datetime2(3)=SYSUTCDATETIME();
    DECLARE @LocalDayStartUtc datetime2(3)=DATEADD(HOUR,-7,CONVERT(datetime2(3),CONVERT(date,DATEADD(HOUR,7,@Now))));
    INSERT MES.FVN_AiRiskPrediction
        (SiteCode,RiskType,EntityKey,PartNo,PredictedAtUtc,TargetAtUtc,Probability,ModelCode)
    SELECT f.SiteCode,'DELIVERY_LATE',CONVERT(nvarchar(150),f.DeliverySessionLineId),f.PartNo,
           @Now,f.DueAt,f.RuleRiskProbability,'DELIVERY_RULE_V1'
    FROM MES.vw_FVN_AiDeliveryRiskFeatures f
    WHERE (@SiteCode IS NULL OR f.SiteCode=@SiteCode)
      AND f.SessionStatus IN('OPEN','PREPARING')
      AND f.RemainingQty>0
      AND f.DueAt>=@Now AND f.DueAt<=DATEADD(DAY,7,@Now)
      AND NOT EXISTS
      (
          SELECT 1 FROM MES.FVN_AiRiskPrediction p
          WHERE p.SiteCode=f.SiteCode AND p.RiskType='DELIVERY_LATE'
            AND p.EntityKey=CONVERT(nvarchar(150),f.DeliverySessionLineId)
            AND p.ModelCode='DELIVERY_RULE_V1' AND p.PredictedAtUtc>=@LocalDayStartUtc
      );
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_AI_Risk_Score',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_Risk_Score AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_AI_Risk_Score
    @SiteCode nvarchar(30)=NULL,
    @InboundMatureDays int=30
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Now datetime2(3)=SYSUTCDATETIME();
    IF @InboundMatureDays<1 OR @InboundMatureDays>365 SET @InboundMatureDays=30;

    /* Delivery: score only after actual closure or after due time has passed.
       Prediction must pre-date DueAt; cancelled sessions are excluded. */
    UPDATE p
       SET ActualOutcome=CASE WHEN s.ClosedAtUtc>l.DueAt
                                  OR (s.ClosedAtUtc IS NULL AND @Now>l.DueAt) THEN 1 ELSE 0 END,
           ActualOutcomeAtUtc=COALESCE(s.ClosedAtUtc,l.DueAt),
           ActualSource=N'MES.FVN_DeliverySession.ClosedAtUtc vs FVN_DeliverySessionLine.DueAt',
           ScoreStatus='SCORED'
    FROM MES.FVN_AiRiskPrediction p
    JOIN MES.FVN_DeliverySessionLine l
      ON p.EntityKey=CONVERT(nvarchar(150),l.DeliverySessionLineId)
    JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=l.DeliverySessionId
    WHERE p.RiskType='DELIVERY_LATE' AND p.ScoreStatus='PENDING'
      AND (@SiteCode IS NULL OR p.SiteCode=@SiteCode)
      AND p.SiteCode=s.SiteCode AND p.PredictedAtUtc<l.DueAt
      AND (s.ClosedAtUtc IS NOT NULL OR @Now>l.DueAt)
      AND s.SessionStatus NOT IN('CANCELLED');

    /* Inbound: a reversal is a positive outcome; absence becomes negative only
       after a configurable maturity window. */
    UPDATE p
       SET ActualOutcome=CASE WHEN o.WasReversed=1 THEN 1 ELSE 0 END,
           ActualOutcomeAtUtc=COALESCE(o.ReversalAtUtc,DATEADD(DAY,@InboundMatureDays,o.ReceivedAtUtc)),
           ActualSource=N'MES.FVN_InventoryTransaction.ReversalOfTransactionId',
           ScoreStatus='SCORED'
    FROM MES.FVN_AiRiskPrediction p
    JOIN MES.vw_FVN_AiInboundReversalOutcome o
      ON p.EntityKey=CONVERT(nvarchar(150),o.InventoryTransactionId)
     AND p.SiteCode=o.SiteCode
    WHERE p.RiskType='INBOUND_REVERSAL' AND p.ScoreStatus='PENDING'
      AND (@SiteCode IS NULL OR p.SiteCode=@SiteCode)
      AND p.PredictedAtUtc<COALESCE(o.ReversalAtUtc,DATEADD(DAY,@InboundMatureDays,o.ReceivedAtUtc))
      AND (o.WasReversed=1 OR @Now>=DATEADD(DAY,@InboundMatureDays,o.ReceivedAtUtc));

    /* NG: only a verified positive NG event is auto-scored. No event is not
       automatically labelled GOOD because the absence of a report is not proof of inspection. */
    UPDATE p
       SET ActualOutcome=1,ActualOutcomeAtUtc=n.NgDetectedAtUtc,
           ActualSource=N'MES.vw_FVN_AiNgOutcome',ScoreStatus='SCORED'
    FROM MES.FVN_AiRiskPrediction p
    JOIN MES.vw_FVN_AiNgOutcome n
      ON p.EntityKey=CONVERT(nvarchar(150),n.ProductionPlanLineId)
     AND p.SiteCode=n.SiteCode
    WHERE p.RiskType='NG_RISK' AND p.ScoreStatus='PENDING'
      AND (@SiteCode IS NULL OR p.SiteCode=@SiteCode)
      AND n.ProductionPlanLineId IS NOT NULL
      AND n.NgDetectedAtUtc>p.PredictedAtUtc;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='344')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('344',N'AI risk outcome scoring for delivery, NG evidence and inbound reversals');
GO
