/*
 Migration 146: enforce active delivery profile in the SQL session-create boundary.
 Application preflight is useful for message quality; SQL is authoritative.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58460,N'Migration 146 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='145')
    THROW 58461,N'Phải chạy migration 145 trước migration 146.',1;
GO
ALTER PROCEDURE MES.usp_FVN_DeliverySession_Create
    @SiteCode nvarchar(30),
    @CustomerNo nvarchar(30),
    @DeliveryMode varchar(20),
    @OrderSource varchar(20),
    @SessionDate date,
    @CreatedBy nvarchar(128),
    @DeliveryHour nvarchar(100)=NULL,
    @DeliverySessionId uniqueidentifier OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
    SET @CustomerNo=LTRIM(RTRIM(ISNULL(@CustomerNo,N'')));
    SET @CreatedBy=LTRIM(RTRIM(ISNULL(@CreatedBy,N'')));
    IF @SiteCode=N'' OR @CustomerNo=N'' OR @CreatedBy=N'' OR @SessionDate IS NULL
        THROW 58462,N'Thiếu Site, khách hàng, ngày giao hoặc người tạo phiên.',1;
    IF @DeliveryMode NOT IN('MP','SP')
        THROW 58463,N'DeliveryMode không hợp lệ.',1;
    IF @OrderSource NOT IN('IFS','TABLE_ORDER','GIAODB','UPLOAD')
        THROW 58464,N'OrderSource không hợp lệ.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 58465,N'Site không hoạt động.',1;
    IF NOT EXISTS
    (
        SELECT 1 FROM MES.vFVN_DeliveryCustomerProfile_Active
        WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
          AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource
    )
        THROW 58466,N'Không có Delivery Profile active đúng Site/Customer/MP-SP/OrderSource; session creation bị từ chối.',1;

    SET @DeliverySessionId=NEWID();
    INSERT MES.FVN_DeliverySession
      (DeliverySessionId,SiteCode,CustomerNo,DeliveryMode,OrderSource,SessionDate,DeliveryHour,CreatedBy)
    VALUES
      (@DeliverySessionId,@SiteCode,@CustomerNo,@DeliveryMode,@OrderSource,@SessionDate,NULLIF(@DeliveryHour,N''),@CreatedBy);
    SELECT @DeliverySessionId AS DeliverySessionId;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='146')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('146',N'Enforce active customer delivery profile in session create procedure');
GO
