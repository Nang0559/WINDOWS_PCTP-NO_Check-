/*
 Migration 342: forecast quality, stockout censoring and firm-plan BOM demand.
 SQL Server 2016 / compatibility level 130.
 Does not change stock, ledger or historical business documents.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64200,N'Migration 342 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 64201,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='339')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='340')
    THROW 64202,N'Cần áp dụng migration 339 và 340 trước 342.',1;
IF OBJECT_ID(N'MES.FVN_AiForecast',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_LocationArea',N'V') IS NULL
    THROW 64203,N'Thiếu bảng sổ kho hoặc view phân vùng kho.',1;
IF OBJECT_ID(N'MES.FVN_ProductionPlanLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionPlan',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentDemandHeader',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentDemandLine',N'U') IS NULL
    THROW 64204,N'Thiếu bảng kế hoạch sản xuất/BOM demand.',1;
GO
IF COL_LENGTH(N'MES.FVN_AiForecast',N'IsCensored') IS NULL
    ALTER TABLE MES.FVN_AiForecast ADD IsCensored bit NOT NULL
        CONSTRAINT DF_FVN_AiForecast_IsCensored DEFAULT(0) WITH VALUES;
GO

/*
 Training excludes internal transfers automatically because only ISSUE is used;
 MOVE PART -> WIP is not demand. ISSUE rows reversed later and reversal rows
 themselves are excluded from training/scoring. SCRAP/QUARANTINE/ADJUST are
 never normal consumption.
 Historical stockout days are censored: their recorded ISSUE is only fulfilled
 demand, not total demand. Stock level is reconstructed backwards from the
 current PART/AVAILABLE balance and the append-only transaction ledger.
*/
ALTER PROCEDURE MES.usp_FVN_AI_ForecastRun @SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Today date=CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME()));
    DECLARE @From date=DATEADD(DAY,-180,@Today), @Lock int;

    BEGIN TRANSACTION;
    EXEC @Lock=sys.sp_getapplock @Resource=N'FVN_AI_FORECAST',@LockMode='Exclusive',@LockTimeout=30000;
    IF @Lock<0 THROW 64205,N'Đang có phiên dự báo khác chạy.',1;

    SELECT t.SiteCode,t.PartNo,
           CONVERT(date,DATEADD(HOUR,7,t.TransactionAtUtc)) AS D,
           SUM(t.Quantity) AS Qty
    INTO #Issue
    FROM MES.FVN_InventoryTransaction t
    WHERE t.MovementType='ISSUE'
      AND (@SiteCode IS NULL OR t.SiteCode=@SiteCode)
      AND t.TransactionAtUtc>=DATEADD(HOUR,-7,CONVERT(datetime2(3),@From))
      AND t.ReversalOfTransactionId IS NULL
      AND NOT EXISTS
          (SELECT 1 FROM MES.FVN_InventoryTransaction x
           WHERE x.ReversalOfTransactionId=t.InventoryTransactionId)
    GROUP BY t.SiteCode,t.PartNo,CONVERT(date,DATEADD(HOUR,7,t.TransactionAtUtc));

    SELECT t.SiteCode,t.PartNo,t.InventoryTransactionId,t.TransactionAtUtc,
        CONVERT(date,DATEADD(HOUR,7,t.TransactionAtUtc)) AS D,
        CAST(
          CASE WHEN t.FromStockState='AVAILABLE' AND fa.AreaCode='PART' AND fa.AreaCount=1
               THEN -t.Quantity ELSE 0 END
          + CASE WHEN t.ToStockState='AVAILABLE' AND ta.AreaCode='PART' AND ta.AreaCount=1
                 THEN t.Quantity ELSE 0 END
        AS decimal(19,6)) AS DeltaQty
    INTO #StockEvent
    FROM MES.FVN_InventoryTransaction t
    LEFT JOIN MES.vw_FVN_LocationArea fa
      ON fa.SiteCode=t.SiteCode AND fa.LocationNo=t.FromLocationNo
    LEFT JOIN MES.vw_FVN_LocationArea ta
      ON ta.SiteCode=t.SiteCode AND ta.LocationNo=t.ToLocationNo
    WHERE (@SiteCode IS NULL OR t.SiteCode=@SiteCode)
      AND t.TransactionAtUtc>=DATEADD(HOUR,-7,CONVERT(datetime2(3),@From))
      AND t.TransactionAtUtc<SYSUTCDATETIME()
      AND ((t.FromStockState='AVAILABLE' AND fa.AreaCode='PART' AND fa.AreaCount=1)
        OR (t.ToStockState='AVAILABLE' AND ta.AreaCode='PART' AND ta.AreaCount=1));

    SELECT b.SiteCode,b.PartNo,
           SUM(b.OnHandQty) AS CurrentPartAvailable
    INTO #CurrentPart
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea la
      ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo
     AND la.AreaCode='PART' AND la.AreaCount=1
    WHERE b.StockState='AVAILABLE'
      AND (@SiteCode IS NULL OR b.SiteCode=@SiteCode)
    GROUP BY b.SiteCode,b.PartNo;

    ;WITH N AS
    (
        SELECT TOP(181) ROW_NUMBER() OVER(ORDER BY (SELECT NULL))-1 AS n
        FROM sys.all_objects
    ),
    P AS
    (
        SELECT SiteCode,PartNo,MIN(D) AS FirstDay,
               SUM(CASE WHEN D<@Today THEN 1 ELSE 0 END) AS IssueDays
        FROM #Issue GROUP BY SiteCode,PartNo
    )
    SELECT P.SiteCode,P.PartNo,P.IssueDays,c.D,
           CAST(ISNULL(i.Qty,0) AS decimal(19,6)) AS RawQty
    INTO #DailyRaw
    FROM P CROSS JOIN N
    CROSS APPLY(SELECT DATEADD(DAY,N.n,@From) AS D)c
    LEFT JOIN #Issue i ON i.SiteCode=P.SiteCode AND i.PartNo=P.PartNo AND i.D=c.D
    WHERE c.D>=P.FirstDay AND c.D<=@Today;

    /* Opening balance at local day start = current balance - all subsequent ledger deltas. */
    SELECT d.SiteCode,d.PartNo,d.D,
        CAST(ISNULL(cp.CurrentPartAvailable,0)
          - ISNULL(SUM(CASE WHEN e.D>=d.D THEN e.DeltaQty ELSE 0 END),0)
          AS decimal(19,6)) AS OpeningQty
    INTO #DailyOpening
    FROM #DailyRaw d
    LEFT JOIN #CurrentPart cp ON cp.SiteCode=d.SiteCode AND cp.PartNo=d.PartNo
    LEFT JOIN #StockEvent e ON e.SiteCode=d.SiteCode AND e.PartNo=d.PartNo
    GROUP BY d.SiteCode,d.PartNo,d.D,cp.CurrentPartAvailable;

    ;WITH Running AS
    (
        SELECT e.SiteCode,e.PartNo,e.D,e.TransactionAtUtc,e.InventoryTransactionId,
            SUM(e.DeltaQty) OVER(PARTITION BY e.SiteCode,e.PartNo,e.D
              ORDER BY e.TransactionAtUtc,e.InventoryTransactionId
              ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS RunningDelta
        FROM #StockEvent e
    ),
    Intraday AS
    (
        SELECT r.SiteCode,r.PartNo,r.D,
            MIN(o.OpeningQty+r.RunningDelta) AS MinimumQty
        FROM Running r
        JOIN #DailyOpening o ON o.SiteCode=r.SiteCode AND o.PartNo=r.PartNo AND o.D=r.D
        GROUP BY r.SiteCode,r.PartNo,r.D
    )
    SELECT d.SiteCode,d.PartNo,d.IssueDays,d.D,
        CAST(CASE WHEN o.OpeningQty<=0 OR ISNULL(i.MinimumQty,o.OpeningQty)<=0
                  THEN 1 ELSE 0 END AS bit) AS IsCensored,
        CAST(CASE WHEN o.OpeningQty<=0 OR ISNULL(i.MinimumQty,o.OpeningQty)<=0
                  THEN NULL ELSE d.RawQty END AS decimal(19,6)) AS Qty
    INTO #Daily
    FROM #DailyRaw d
    JOIN #DailyOpening o ON o.SiteCode=d.SiteCode AND o.PartNo=d.PartNo AND o.D=d.D
    LEFT JOIN Intraday i ON i.SiteCode=d.SiteCode AND i.PartNo=d.PartNo AND i.D=d.D;

    ;WITH W AS
    (
        SELECT SiteCode,PartNo,IssueDays,D,
          ROW_NUMBER() OVER(PARTITION BY SiteCode,PartNo ORDER BY D) AS rn,
          AVG(Qty) OVER(PARTITION BY SiteCode,PartNo ORDER BY D ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING) AS Avg7,
          COUNT(Qty) OVER(PARTITION BY SiteCode,PartNo ORDER BY D ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING) AS N7,
          AVG(Qty) OVER(PARTITION BY SiteCode,PartNo ORDER BY D ROWS BETWEEN 28 PRECEDING AND 1 PRECEDING) AS Avg28,
          COUNT(Qty) OVER(PARTITION BY SiteCode,PartNo ORDER BY D ROWS BETWEEN 28 PRECEDING AND 1 PRECEDING) AS N28,
          AVG(Qty) OVER(PARTITION BY SiteCode,PartNo,DATEDIFF(DAY,0,D)%7 ORDER BY D ROWS BETWEEN 4 PRECEDING AND 1 PRECEDING) AS Dow4,
          COUNT(Qty) OVER(PARTITION BY SiteCode,PartNo,DATEDIFF(DAY,0,D)%7 ORDER BY D ROWS BETWEEN 4 PRECEDING AND 1 PRECEDING) AS NDow4
        FROM #Daily
    )
    INSERT MES.FVN_AiForecast(SiteCode,PartNo,ForecastDate,Method,PredictedQty,IsBackfill,IsCensored)
    SELECT w.SiteCode,w.PartNo,w.D,m.Method,m.Qty,
           CASE WHEN w.D<@Today THEN 1 ELSE 0 END, d.IsCensored
    FROM W
    JOIN #Daily d ON d.SiteCode=w.SiteCode AND d.PartNo=w.PartNo AND d.D=w.D
    CROSS APPLY(VALUES
      ('AVG7',CASE WHEN w.N7>=4 THEN w.Avg7 END),
      ('AVG28',CASE WHEN w.N28>=14 THEN w.Avg28 END),
      ('DOW4',CASE WHEN w.NDow4>=2 THEN w.Dow4 END)
    )m(Method,Qty)
    WHERE w.IssueDays>=10 AND w.rn>28 AND w.D>=DATEADD(DAY,-59,@Today)
      AND m.Qty IS NOT NULL
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_AiForecast f
        WHERE f.SiteCode=w.SiteCode AND f.PartNo=w.PartNo
          AND f.ForecastDate=w.D AND f.Method=m.Method);

    UPDATE f SET ActualQty=d.Qty,IsCensored=d.IsCensored
    FROM MES.FVN_AiForecast f
    JOIN #Daily d ON d.SiteCode=f.SiteCode AND d.PartNo=f.PartNo AND d.D=f.ForecastDate
    WHERE d.D<@Today
      AND (f.ActualQty IS NULL OR d.D>=DATEADD(DAY,-14,@Today) OR f.IsCensored<>d.IsCensored);

    UPDATE f SET IsChosen=1
    FROM MES.FVN_AiForecast f
    JOIN MES.vw_FVN_AiForecastAdvice a
      ON a.SiteCode=f.SiteCode AND a.PartNo=f.PartNo AND a.Method=f.Method
    WHERE f.ForecastDate=@Today AND (@SiteCode IS NULL OR f.SiteCode=@SiteCode)
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_AiForecast x
        WHERE x.SiteCode=f.SiteCode AND x.PartNo=f.PartNo
          AND x.ForecastDate=@Today AND x.IsChosen=1);

    COMMIT TRANSACTION;
END;
GO

/* Seven-day firm production plan demand derived from the already resolved BOM demand.
   Unissued demand is counted once; PART -> WIP MOVE is not counted as consumption. */
IF OBJECT_ID(N'MES.vw_FVN_AiPlannedMaterialDemand7d',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_AiPlannedMaterialDemand7d;
GO
CREATE VIEW MES.vw_FVN_AiPlannedMaterialDemand7d
AS
SELECT p.SiteCode,l.ComponentPartNo AS PartNo,
       CONVERT(date,ISNULL(pl.ProductionDate,p.PlanDate)) AS DemandDate,
       SUM(CASE WHEN l.NetRequiredQty>l.IssuedQty
                THEN l.NetRequiredQty-l.IssuedQty ELSE 0 END) AS PlannedDemandQty,
       COUNT(DISTINCT pl.ProductionPlanLineId) AS ProductionPlanLines
FROM MES.FVN_ComponentDemandLine l
JOIN MES.FVN_ComponentDemandHeader h ON h.ComponentDemandId=l.ComponentDemandId
JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=h.ProductionPlanLineId
JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=pl.ProductionPlanId
WHERE h.Status IN('OPEN','PARTIAL')
  AND p.Status NOT IN('CANCELLED','CLOSED')
  AND ISNULL(pl.ProductionDate,p.PlanDate)>=CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME()))
  AND ISNULL(pl.ProductionDate,p.PlanDate)<DATEADD(DAY,7,CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME())))
GROUP BY p.SiteCode,l.ComponentPartNo,CONVERT(date,ISNULL(pl.ProductionDate,p.PlanDate));
GO

/* Advisory only: historical consumption baseline and explicit firm-plan BOM demand
   are shown separately to avoid silently treating them as the same demand stream. */
IF OBJECT_ID(N'MES.vw_FVN_AiShortageRisk7d',N'V') IS NOT NULL
    DROP VIEW MES.vw_FVN_AiShortageRisk7d;
GO
CREATE VIEW MES.vw_FVN_AiShortageRisk7d
AS
WITH PlanDemand AS
(
    SELECT SiteCode,PartNo,SUM(PlannedDemandQty) AS PlannedBomDemand7d,
           SUM(ProductionPlanLines) AS PlanLineCount
    FROM MES.vw_FVN_AiPlannedMaterialDemand7d
    GROUP BY SiteCode,PartNo
),
PartStock AS
(
    SELECT b.SiteCode,b.PartNo,SUM(b.OnHandQty-b.ReservedQty) AS PartAvailableQty
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea la
      ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo
     AND la.AreaCode='PART' AND la.AreaCount=1
    WHERE b.StockState='AVAILABLE'
    GROUP BY b.SiteCode,b.PartNo
)
SELECT COALESCE(p.SiteCode,a.SiteCode) AS SiteCode,
       COALESCE(p.PartNo,a.PartNo) AS PartNo,
       ISNULL(s.PartAvailableQty,0) AS PartAvailableQty,
       ISNULL(a.DailyRate,0)*7 AS HistoricalConsumptionBaseline7d,
       ISNULL(p.PlannedBomDemand7d,0) AS PlannedBomDemand7d,
       ISNULL(a.DailyRate,0)*7+ISNULL(p.PlannedBomDemand7d,0) AS CombinedPlanningSignal7d,
       ISNULL(s.PartAvailableQty,0)-ISNULL(p.PlannedBomDemand7d,0) AS StockAfterUnissuedFirmBom,
       ISNULL(p.PlanLineCount,0) AS PlanLineCount,
       CASE WHEN ISNULL(s.PartAvailableQty,0)<ISNULL(p.PlannedBomDemand7d,0) THEN 'FIRM_BOM_SHORTAGE'
            WHEN a.PartNo IS NULL THEN 'NEED_CONSUMPTION_HISTORY'
            WHEN ISNULL(s.PartAvailableQty,0)<ISNULL(a.DailyRate,0)*7+ISNULL(p.PlannedBomDemand7d,0) THEN 'WATCH_BASELINE_PLUS_PLAN'
            ELSE 'NO_CURRENT_SHORTAGE_SIGNAL' END AS RiskStatus,
       a.Method,a.ErrorPct,a.LiveErrorPct,a.LiveDays
FROM PlanDemand p
FULL OUTER JOIN MES.vw_FVN_AiForecastAdvice a
  ON a.SiteCode=p.SiteCode AND a.PartNo=p.PartNo
LEFT JOIN PartStock s
  ON s.SiteCode=COALESCE(p.SiteCode,a.SiteCode)
 AND s.PartNo=COALESCE(p.PartNo,a.PartNo);
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='342')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('342',N'AI stockout censoring and firm-plan BOM shortage signal');
GO
