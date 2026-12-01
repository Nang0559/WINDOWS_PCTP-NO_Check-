/*
 Migration 145: session picker query for the current Site/Customer scope.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58450,N'Migration 145 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='144')
    THROW 58451,N'Phải chạy migration 144 trước migration 145.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_DeliverySession_List',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliverySession_List AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliverySession_List
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @SessionDate date=NULL,
    @DeliveryMode varchar(20)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    IF @SiteCode=N'' OR @CustomerNo=N''
        THROW 58452,N'SiteCode và CustomerNo bắt buộc.',1;
    IF @DeliveryMode IS NOT NULL AND @DeliveryMode NOT IN('MP','SP')
        THROW 58453,N'DeliveryMode chỉ nhận MP hoặc SP.',1;

    SELECT TOP(200)
        s.DeliverySessionId,s.SiteCode,s.CustomerNo,s.SessionDate,s.DeliveryMode,
        s.OrderSource,s.DeliveryHour,s.SessionStatus,s.CreatedBy,s.CreatedAtUtc,
        ISNULL(l.LineCount,0) AS LineCount,ISNULL(q.ScanCount,0) AS ScanCount,
        ISNULL(l.RequiredQty,0) AS RequiredQty,ISNULL(l.AllocatedQty,0) AS AllocatedQty,
        ISNULL(l.ShortageQty,0) AS ShortageQty
    FROM MES.FVN_DeliverySession s
    OUTER APPLY
    (
        SELECT COUNT(*) AS LineCount,SUM(RequiredQty) AS RequiredQty,
               SUM(AllocatedQty) AS AllocatedQty,SUM(RequiredQty-AllocatedQty) AS ShortageQty
        FROM MES.FVN_DeliverySessionLine WHERE DeliverySessionId=s.DeliverySessionId
    ) l
    OUTER APPLY
    (
        SELECT COUNT(*) AS ScanCount
        FROM MES.FVN_DeliveryScan WHERE DeliverySessionId=s.DeliverySessionId
    ) q
    WHERE s.SiteCode=@SiteCode AND s.CustomerNo=@CustomerNo
      AND s.SessionStatus IN('OPEN','PREPARING')
      AND (@SessionDate IS NULL OR s.SessionDate=@SessionDate)
      AND (@DeliveryMode IS NULL OR s.DeliveryMode=@DeliveryMode)
    ORDER BY s.CreatedAtUtc DESC;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='145')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('145',N'Delivery session picker scoped to site/customer/date/mode');
GO
