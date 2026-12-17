/*
 Migration 346: (1) sửa loại nhầm ngày hết hàng của mã FG/WIP; (2) một thủ tục chạy đêm cho toàn bộ dự báo và chấm điểm.
 Không đụng tồn kho, sổ kho hay chứng từ. SQL Server 2016.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64600,N'Migration 346 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(DISTINCT MigrationVersion) FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion IN('342','344','345'))<>3
    THROW 64601,N'Cần migrations 342, 344 và 345.',1;
GO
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

    /* Tồn khả dụng = mọi vị trí, trạng thái AVAILABLE/WIP/FG (cùng phạm vi với "tồn" trong view dự báo).
       Trước đây chỉ tính PART/AVAILABLE nên mã FG và linh kiện đã xuống WIP bị coi là hết hàng. */
    SELECT t.SiteCode,t.PartNo,t.InventoryTransactionId,t.TransactionAtUtc,
        CONVERT(date,DATEADD(HOUR,7,t.TransactionAtUtc)) AS D,
        CAST(
          CASE WHEN t.FromStockState IN('AVAILABLE','WIP','FG') THEN -t.Quantity ELSE 0 END
          + CASE WHEN t.ToStockState IN('AVAILABLE','WIP','FG') THEN t.Quantity ELSE 0 END
        AS decimal(19,6)) AS DeltaQty
    INTO #StockEvent
    FROM MES.FVN_InventoryTransaction t
    WHERE (@SiteCode IS NULL OR t.SiteCode=@SiteCode)
      AND t.TransactionAtUtc>=DATEADD(HOUR,-7,CONVERT(datetime2(3),@From))
      AND t.TransactionAtUtc<SYSUTCDATETIME()
      AND (t.FromStockState IN('AVAILABLE','WIP','FG') OR t.ToStockState IN('AVAILABLE','WIP','FG'));

    SELECT b.SiteCode,b.PartNo,SUM(b.OnHandQty) AS CurrentOnHand
    INTO #Current
    FROM MES.FVN_InventoryBalance b
    WHERE b.StockState IN('AVAILABLE','WIP','FG')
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
        CAST(ISNULL(cp.CurrentOnHand,0)
          - ISNULL(SUM(CASE WHEN e.D>=d.D THEN e.DeltaQty ELSE 0 END),0)
          AS decimal(19,6)) AS OpeningQty
    INTO #DailyOpening
    FROM #DailyRaw d
    LEFT JOIN #Current cp ON cp.SiteCode=d.SiteCode AND cp.PartNo=d.PartNo
    LEFT JOIN #StockEvent e ON e.SiteCode=d.SiteCode AND e.PartNo=d.PartNo
    GROUP BY d.SiteCode,d.PartNo,d.D,cp.CurrentOnHand;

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

IF OBJECT_ID(N'MES.usp_FVN_AI_Nightly',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_AI_Nightly AS RETURN 0;');
GO
/* Mỗi bước chạy độc lập: một bước lỗi không chặn bước khác, cuối cùng vẫn báo lỗi cho Agent. */
ALTER PROCEDURE MES.usp_FVN_AI_Nightly
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Errors nvarchar(2000)=N'';

    BEGIN TRY
        EXEC MES.usp_FVN_AI_ForecastRun;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
        SET @Errors=LEFT(@Errors+N'ForecastRun: '+ERROR_MESSAGE()+N'; ',2000);
    END CATCH;

    BEGIN TRY
        EXEC MES.usp_FVN_AI_Risk_Score;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
        SET @Errors=LEFT(@Errors+N'Risk_Score: '+ERROR_MESSAGE()+N'; ',2000);
    END CATCH;

    BEGIN TRY
        EXEC MES.usp_FVN_AI_NgRisk_Score;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
        SET @Errors=LEFT(@Errors+N'NgRisk_Score: '+ERROR_MESSAGE()+N'; ',2000);
    END CATCH;

    BEGIN TRY
        EXEC MES.usp_FVN_AI_DeliveryRisk_Generate;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
        SET @Errors=LEFT(@Errors+N'DeliveryRisk_Generate: '+ERROR_MESSAGE()+N'; ',2000);
    END CATCH;

    BEGIN TRY
        EXEC MES.usp_FVN_AI_NgRisk_Generate;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
        SET @Errors=LEFT(@Errors+N'NgRisk_Generate: '+ERROR_MESSAGE()+N'; ',2000);
    END CATCH;

    BEGIN TRY
        EXEC MES.usp_FVN_AI_InboundRisk_Generate @LookbackHours=48;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
        SET @Errors=LEFT(@Errors+N'InboundRisk_Generate: '+ERROR_MESSAGE()+N'; ',2000);
    END CATCH;

    IF @Errors<>N'' THROW 64602,@Errors,1;
END;
GO
/* Một lần: bỏ dự báo "dựng lại" tính trên dữ liệu bị loại nhầm, lần chạy sau sẽ dựng lại.
   Dự báo thật (IsBackfill=0) được giữ để không sửa lịch sử đã dự đoán. */
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='346')
BEGIN
    BEGIN TRANSACTION;
    DELETE MES.FVN_AiForecast WHERE IsBackfill=1;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('346',N'AI censoring by total available stock and nightly run');
    COMMIT TRANSACTION;
END
GO
