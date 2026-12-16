/*
 Migration 339: AI dự báo tiêu hao, tự chấm điểm và tự chọn cách tính tốt nhất theo từng mã. SQL Server 2016.
 - Nhu cầu = tổng ISSUE theo ngày (giờ UTC+7), bỏ giao dịch đảo và giao dịch đã bị đảo.
 - 3 cách tính: AVG7, AVG28, DOW4 (cùng thứ, 4 tuần). Mỗi dự báo chỉ dùng dữ liệu TRƯỚC ngày được dự báo.
 - Chỉ ghi vào MES.FVN_AiForecast, không đụng tồn kho hay chứng từ.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63900,N'Migration 339 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_InventoryTransaction') IS NULL OR OBJECT_ID(N'MES.FVN_InventoryBalance') IS NULL
    THROW 63901,N'Thiếu sổ kho MES.FVN_InventoryTransaction / FVN_InventoryBalance.',1;
GO
IF OBJECT_ID(N'MES.FVN_AiForecast',N'U') IS NULL
    CREATE TABLE MES.FVN_AiForecast
    (
        SiteCode nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        ForecastDate date NOT NULL,
        Method varchar(8) NOT NULL,
        PredictedQty decimal(19,6) NOT NULL,
        ActualQty decimal(19,6) NULL,
        IsBackfill bit NOT NULL,          -- 1: dựng lại từ dữ liệu cũ
        IsChosen bit NOT NULL CONSTRAINT DF_FVN_AiForecast_Chosen DEFAULT(0),
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_AiForecast_Created DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT PK_FVN_AiForecast PRIMARY KEY(SiteCode,PartNo,ForecastDate,Method)
    );
GO
IF OBJECT_ID(N'MES.vw_FVN_AiForecastAdvice',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_AiForecastAdvice;
GO
CREATE VIEW MES.vw_FVN_AiForecastAdvice
AS
WITH T AS (SELECT CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME())) AS Today),
Score AS
(
    SELECT f.SiteCode,f.PartNo,f.Method,
           AVG(ABS(f.PredictedQty-f.ActualQty)) AS Mae,
           SUM(ABS(f.PredictedQty-f.ActualQty))/NULLIF(SUM(f.ActualQty),0)*100 AS ErrorPct
    FROM MES.FVN_AiForecast f CROSS JOIN T
    WHERE f.ActualQty IS NOT NULL AND f.ForecastDate>=DATEADD(DAY,-28,T.Today)
    GROUP BY f.SiteCode,f.PartNo,f.Method
    HAVING COUNT(*)>=14
),
Best AS
(
    SELECT *,ROW_NUMBER() OVER(PARTITION BY SiteCode,PartNo ORDER BY Mae,Method) AS rn FROM Score
),
Rate AS
(
    SELECT f.SiteCode,f.PartNo,f.Method,AVG(f.PredictedQty) AS DailyRate,MAX(f.ForecastDate) AS LastForecastDate
    FROM MES.FVN_AiForecast f CROSS JOIN T
    WHERE f.ForecastDate>DATEADD(DAY,-7,T.Today)
    GROUP BY f.SiteCode,f.PartNo,f.Method
),
Live AS  -- sai số thật: cách được chọn TẠI THỜI ĐIỂM dự báo
(
    SELECT f.SiteCode,f.PartNo,COUNT(*) AS LiveDays,
           SUM(ABS(f.PredictedQty-f.ActualQty))/NULLIF(SUM(f.ActualQty),0)*100 AS LiveErrorPct
    FROM MES.FVN_AiForecast f CROSS JOIN T
    WHERE f.IsChosen=1 AND f.IsBackfill=0 AND f.ActualQty IS NOT NULL AND f.ForecastDate>=DATEADD(DAY,-28,T.Today)
    GROUP BY f.SiteCode,f.PartNo
),
Stock AS
(
    SELECT SiteCode,PartNo,SUM(OnHandQty-ReservedQty) AS AvailableQty
    FROM MES.FVN_InventoryBalance
    WHERE StockState IN('AVAILABLE','WIP','FG')
    GROUP BY SiteCode,PartNo
)
SELECT b.SiteCode,b.PartNo,b.Method,r.DailyRate,
       ISNULL(s.AvailableQty,0) AS AvailableQty,
       ISNULL(s.AvailableQty,0)/NULLIF(r.DailyRate,0) AS DaysLeft,
       b.ErrorPct,l.LiveErrorPct,ISNULL(l.LiveDays,0) AS LiveDays,r.LastForecastDate
FROM Best b
JOIN Rate r ON r.SiteCode=b.SiteCode AND r.PartNo=b.PartNo AND r.Method=b.Method
LEFT JOIN Stock s ON s.SiteCode=b.SiteCode AND s.PartNo=b.PartNo
LEFT JOIN Live l ON l.SiteCode=b.SiteCode AND l.PartNo=b.PartNo
WHERE b.rn=1;
GO
IF OBJECT_ID(N'MES.usp_FVN_AI_ForecastRun',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_AI_ForecastRun;
GO
CREATE PROCEDURE MES.usp_FVN_AI_ForecastRun @SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @Today date=CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME()));
    DECLARE @From date=DATEADD(DAY,-180,@Today), @Lock int;

    BEGIN TRANSACTION;
    EXEC @Lock=sys.sp_getapplock @Resource=N'FVN_AI_FORECAST',@LockMode='Exclusive',@LockTimeout=30000;
    IF @Lock<0 THROW 63902,N'Đang có phiên dự báo khác chạy.',1;

    SELECT t.SiteCode,t.PartNo,CONVERT(date,DATEADD(HOUR,7,t.TransactionAtUtc)) AS D,SUM(t.Quantity) AS Qty
    INTO #Issue
    FROM MES.FVN_InventoryTransaction t
    WHERE t.MovementType='ISSUE' AND (@SiteCode IS NULL OR t.SiteCode=@SiteCode)
      AND t.TransactionAtUtc>=DATEADD(HOUR,-7,CONVERT(datetime2(3),@From))
      AND t.ReversalOfTransactionId IS NULL
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryTransaction x WHERE x.ReversalOfTransactionId=t.InventoryTransactionId)
    GROUP BY t.SiteCode,t.PartNo,CONVERT(date,DATEADD(HOUR,7,t.TransactionAtUtc));

    -- Lịch đủ ngày (ngày không xuất = 0), bắt đầu từ lần xuất đầu tiên của mã.
    ;WITH N AS (SELECT TOP (181) ROW_NUMBER() OVER(ORDER BY (SELECT NULL))-1 AS n FROM sys.all_objects),
    P AS
    (
        SELECT SiteCode,PartNo,MIN(D) AS FirstDay,SUM(CASE WHEN D<@Today THEN 1 ELSE 0 END) AS IssueDays
        FROM #Issue GROUP BY SiteCode,PartNo
    )
    SELECT P.SiteCode,P.PartNo,P.IssueDays,c.D,CAST(ISNULL(i.Qty,0) AS decimal(19,6)) AS Qty
    INTO #Daily
    FROM P
    CROSS JOIN N
    CROSS APPLY (SELECT DATEADD(DAY,n.n,@From) AS D) c
    LEFT JOIN #Issue i ON i.SiteCode=P.SiteCode AND i.PartNo=P.PartNo AND i.D=c.D
    WHERE c.D>=P.FirstDay AND c.D<=@Today;

    ;WITH W AS
    (
        SELECT SiteCode,PartNo,IssueDays,D,
          ROW_NUMBER() OVER(PARTITION BY SiteCode,PartNo ORDER BY D) AS rn,
          AVG(Qty) OVER(PARTITION BY SiteCode,PartNo ORDER BY D ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING) AS Avg7,
          AVG(Qty) OVER(PARTITION BY SiteCode,PartNo ORDER BY D ROWS BETWEEN 28 PRECEDING AND 1 PRECEDING) AS Avg28,
          AVG(Qty) OVER(PARTITION BY SiteCode,PartNo,DATEDIFF(DAY,0,D)%7 ORDER BY D ROWS BETWEEN 4 PRECEDING AND 1 PRECEDING) AS Dow4
        FROM #Daily
    )
    INSERT MES.FVN_AiForecast(SiteCode,PartNo,ForecastDate,Method,PredictedQty,IsBackfill)
    SELECT w.SiteCode,w.PartNo,w.D,m.Method,m.Qty,CASE WHEN w.D<@Today THEN 1 ELSE 0 END
    FROM W
    CROSS APPLY (VALUES('AVG7',w.Avg7),('AVG28',w.Avg28),('DOW4',w.Dow4)) m(Method,Qty)
    WHERE w.IssueDays>=10 AND w.rn>28 AND w.D>=DATEADD(DAY,-59,@Today)
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_AiForecast f
                     WHERE f.SiteCode=w.SiteCode AND f.PartNo=w.PartNo AND f.ForecastDate=w.D AND f.Method=m.Method);

    -- Chấm điểm bằng số thực tế (tính lại 14 ngày gần nhất để bắt chứng từ nhập trễ).
    UPDATE f SET ActualQty=d.Qty
    FROM MES.FVN_AiForecast f
    JOIN #Daily d ON d.SiteCode=f.SiteCode AND d.PartNo=f.PartNo AND d.D=f.ForecastDate
    WHERE d.D<@Today AND (f.ActualQty IS NULL OR d.D>=DATEADD(DAY,-14,@Today));

    -- Ghi lại cách được chọn cho hôm nay (một lần), để đo sai số thật về sau.
    UPDATE f SET IsChosen=1
    FROM MES.FVN_AiForecast f
    JOIN MES.vw_FVN_AiForecastAdvice a ON a.SiteCode=f.SiteCode AND a.PartNo=f.PartNo AND a.Method=f.Method
    WHERE f.ForecastDate=@Today AND (@SiteCode IS NULL OR f.SiteCode=@SiteCode)
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_AiForecast x
                     WHERE x.SiteCode=f.SiteCode AND x.PartNo=f.PartNo AND x.ForecastDate=@Today AND x.IsChosen=1);

    COMMIT TRANSACTION;
END
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='339')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('339',N'AI consumption forecast with self-scoring');
GO
