/*
 Migration 340: chấm điểm dự báo theo tổng 7 ngày thay vì từng ngày. SQL Server 2016.
 - Chấm từng ngày (MAE) có lợi cho cách đoán gần 0 với mã xuất ngắt quãng, làm "số ngày còn lại" quá lạc quan.
 - AVG7/AVG28: dự báo ngày d x 7. DOW4: cộng dự báo d..d+6 (đều chỉ dùng dữ liệu trước ngày d).
 - Chỉ sửa view, không đổi bảng. Muốn quay lại: chạy lại phần CREATE VIEW của migration 339.
*/
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64000,N'Migration 340 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.vw_FVN_AiForecastAdvice',N'V') IS NULL THROW 64001,N'Chạy migration 339 trước.',1;
GO
ALTER VIEW MES.vw_FVN_AiForecastAdvice
AS
WITH T AS (SELECT CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME())) AS Today),
W AS
(
    SELECT SiteCode,PartNo,Method,ForecastDate,IsChosen,IsBackfill,PredictedQty,
        SUM(PredictedQty) OVER(PARTITION BY SiteCode,PartNo,Method ORDER BY ForecastDate ROWS BETWEEN CURRENT ROW AND 6 FOLLOWING) AS Sum7,
        SUM(ActualQty) OVER(PARTITION BY SiteCode,PartNo,Method ORDER BY ForecastDate ROWS BETWEEN CURRENT ROW AND 6 FOLLOWING) AS Actual7,
        COUNT(ActualQty) OVER(PARTITION BY SiteCode,PartNo,Method ORDER BY ForecastDate ROWS BETWEEN CURRENT ROW AND 6 FOLLOWING) AS Days7,
        MAX(ForecastDate) OVER(PARTITION BY SiteCode,PartNo,Method ORDER BY ForecastDate ROWS BETWEEN CURRENT ROW AND 6 FOLLOWING) AS LastDay
    FROM MES.FVN_AiForecast
),
H AS  -- chỉ lấy cửa sổ đủ 7 ngày liên tục đã có số thực tế
(
    SELECT W.SiteCode,W.PartNo,W.Method,W.IsChosen,W.IsBackfill,W.Actual7,
        CASE WHEN W.Method='DOW4' THEN W.Sum7 ELSE W.PredictedQty*7 END AS Predicted7
    FROM W CROSS JOIN T
    WHERE W.Days7=7 AND DATEDIFF(DAY,W.ForecastDate,W.LastDay)=6 AND W.ForecastDate>=DATEADD(DAY,-34,T.Today)
),
Score AS
(
    SELECT SiteCode,PartNo,Method,
        AVG(ABS(Predicted7-Actual7)) AS Mae,
        ABS(SUM(Predicted7-Actual7)) AS Bias,
        SUM(ABS(Predicted7-Actual7))/NULLIF(SUM(Actual7),0)*100 AS ErrorPct
    FROM H
    GROUP BY SiteCode,PartNo,Method
    HAVING COUNT(*)>=14
),
Best AS
(
    SELECT *,ROW_NUMBER() OVER(PARTITION BY SiteCode,PartNo ORDER BY Mae,Bias,Method) AS rn FROM Score
),
Rate AS
(
    SELECT f.SiteCode,f.PartNo,f.Method,AVG(f.PredictedQty) AS DailyRate,MAX(f.ForecastDate) AS LastForecastDate
    FROM MES.FVN_AiForecast f CROSS JOIN T
    WHERE f.ForecastDate>DATEADD(DAY,-7,T.Today)
    GROUP BY f.SiteCode,f.PartNo,f.Method
),
Live AS  -- sai số thật của cách được chọn tại thời điểm dự báo
(
    SELECT SiteCode,PartNo,COUNT(*) AS LiveDays,
        SUM(ABS(Predicted7-Actual7))/NULLIF(SUM(Actual7),0)*100 AS LiveErrorPct
    FROM H
    WHERE IsChosen=1 AND IsBackfill=0
    GROUP BY SiteCode,PartNo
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='340')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('340',N'AI forecast scored on 7-day totals');
GO
