/* Migration 258: tự xác định kho nhận theo Country của khách (IFS). Chạy sau 257. SQL Server 2016. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58850,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='257') THROW 58851,N'Cần chạy 257 trước.',1;
GO
CREATE PROCEDURE MES.usp_FVN_ProductionOutput_AutoDestination @Site nvarchar(30),@CustomerNo nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @CustomerNo=NULLIF(LTRIM(RTRIM(@CustomerNo)),N'');
    DECLARE @Country nvarchar(80)=(SELECT NULLIF(LTRIM(RTRIM(Country)),N'') FROM IFS.FVN_Customer WHERE CustomerNo=@CustomerNo);
    DECLARE @Prefix nvarchar(10)=CASE
        WHEN @CustomerNo IS NULL THEN N'40-FG'
        WHEN @Country IS NULL THEN NULL
        WHEN REPLACE(@Country,N' ',N'') COLLATE Latin1_General_CI_AI IN(N'VN',N'VIETNAM') THEN N'40-FG'
        ELSE N'60-FG' END;
    DECLARE @Slot int,@Locations int;
    SELECT @Slot=MIN(sm.SlotId),@Locations=COUNT(DISTINCT sm.LocationNo)
    FROM dbo.FVN_SlotMesLocation sm
    JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId AND a.IsActive=1 AND a.AreaCode='FG'
    WHERE sm.SiteCode=@Site AND sm.IsPrimary=1 AND sm.IsActive=1 AND sm.LocationNo LIKE @Prefix+N'%';
    IF @Locations<>1 SET @Slot=NULL;

    BEGIN TRAN;
    DECLARE @Manual bit=CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDestinationRule WITH(UPDLOCK,HOLDLOCK)
        WHERE SiteCode=@Site AND PartNo IS NULL AND ISNULL(CustomerNo,N'')=ISNULL(@CustomerNo,N'')
          AND IsActive=1 AND CreatedBy<>N'AUTO-258') THEN 1 ELSE 0 END;
    UPDATE MES.FVN_ProductionOutputDestinationRule
       SET DestinationSlotId=ISNULL(@Slot,DestinationSlotId),
           IsActive=CASE WHEN @Slot IS NULL OR @Manual=1 THEN 0 ELSE 1 END
     WHERE SiteCode=@Site AND PartNo IS NULL AND ISNULL(CustomerNo,N'')=ISNULL(@CustomerNo,N'') AND CreatedBy=N'AUTO-258';
    IF @@ROWCOUNT=0 AND @Slot IS NOT NULL AND @Manual=0
        INSERT MES.FVN_ProductionOutputDestinationRule(SiteCode,PartNo,CustomerNo,DestinationSlotId,CreatedBy)
        VALUES(@Site,NULL,@CustomerNo,@Slot,N'AUTO-258');
    COMMIT;
END;
GO
DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_DestinationCandidates'));
DECLARE @a nvarchar(200)=N'IF @Site IS NULL THROW 58272, ''Production LOT not found.'', 1;';
IF @d NOT LIKE N'%G258%'
BEGIN
    IF CHARINDEX(@a,@d)=0 THROW 58852,N'Không tìm thấy điểm sửa trong DestinationCandidates.',1;
    SET @d=REPLACE(@d,@a,@a+N' EXEC MES.usp_FVN_ProductionOutput_AutoDestination @Site,@CustomerNo; /*G258*/');
    SET @d=STUFF(@d,CHARINDEX(N'CREATE',@d),6,N'ALTER');
    EXEC(@d);
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='258')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('258',N'Production output: automatic destination by customer country');
GO
