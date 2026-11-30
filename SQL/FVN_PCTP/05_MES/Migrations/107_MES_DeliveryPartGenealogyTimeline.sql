/*
 Migration 107: delivery timeline follows the actual factory Inventory Part and delivered LOT.
 Requires 106. Does not infer a variant from planned BOM or customer code.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 55700,N'Migration 107 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 55701,N'MES migration registry is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='106')
 THROW 55702,N'Migration 106 must be applied before 107.',1;
IF OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG_Lot',N'U') IS NULL
 THROW 55703,N'Delivery LOT detail from migration 095 is required.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='107') RETURN;
GO

IF OBJECT_ID(N'MES.usp_FVN_DeliveryGenealogy_Timeline',N'P') IS NULL
 EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryGenealogy_Timeline AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_DeliveryGenealogy_Timeline
 @DeliveryRowId bigint,
 @SiteCode nvarchar(30)
AS
BEGIN
 SET NOCOUNT ON;
 SET XACT_ABORT ON;
 SET @SiteCode=LTRIM(RTRIM(ISNULL(@SiteCode,N'')));
 IF @DeliveryRowId<=0 OR @SiteCode=N'' THROW 55704,N'DeliveryRowId and SiteCode are required.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG WHERE SiteCode=@SiteCode AND DeliveryRowId=@DeliveryRowId)
  THROW 55705,N'Delivery row was not found in the requested Site.',1;

 /* Actual factory PartNo is persisted by 106 from the scanned StockTP LOT.
    Refuse a row whose detail and header factory key disagree. */
 IF EXISTS(
  SELECT 1 FROM dbo.FVN_LUUPHIEUGIAOHANG u
  JOIN dbo.FVN_LUUPHIEUGIAOHANG_Lot d ON d.SiteCode=u.SiteCode AND d.DeliveryRowId=u.DeliveryRowId
  WHERE u.SiteCode=@SiteCode AND u.DeliveryRowId=@DeliveryRowId
    AND d.PartNo IS NOT NULL AND u.PartNo IS NOT NULL
    AND d.PartNo<>u.PartNo)
  THROW 55706,N'Delivery header PartNo does not match the actual PartNo of its LOT detail.',1;

 ;WITH DeliveryRoots AS
 (
  SELECT u.SiteCode,u.DeliveryRowId,u.MAHANG AS CustomerPartNo,u.CatalogNo,
         COALESCE(d.PartNo,u.PartNo) AS DeliveryPartNo,
         d.LotNo AS DeliveredLotNo,d.Quantity AS DeliveredQty,
         d.MaterialLotId,d.ResolveStatus,d.DeliveryLotId,
         u.NGAYGIAO AS DeliveredAt
  FROM dbo.FVN_LUUPHIEUGIAOHANG u
  JOIN dbo.FVN_LUUPHIEUGIAOHANG_Lot d ON d.SiteCode=u.SiteCode AND d.DeliveryRowId=u.DeliveryRowId
  WHERE u.SiteCode=@SiteCode AND u.DeliveryRowId=@DeliveryRowId
 ),
 Trace AS
 (
  SELECT 0 AS LevelNo,r.SiteCode,r.DeliveryRowId,r.DeliveryLotId,r.CustomerPartNo,r.CatalogNo,
         r.DeliveryPartNo,r.DeliveredLotNo,r.DeliveredQty,r.MaterialLotId AS RootLotId,
         r.MaterialLotId AS TraceLotId,CAST(NULL AS bigint) AS ParentLotId,
         CAST(NULL AS decimal(19,6)) AS ConsumedQty,CAST(NULL AS bigint) AS MaterialExecutionEventId,
         r.ResolveStatus,r.DeliveredAt,
         CAST('|' + ISNULL(CONVERT(varchar(30),r.MaterialLotId),'NOLOT') + '|' AS varchar(max)) AS Path
  FROM DeliveryRoots r
  UNION ALL
  SELECT t.LevelNo+1,t.SiteCode,t.DeliveryRowId,t.DeliveryLotId,t.CustomerPartNo,t.CatalogNo,
         t.DeliveryPartNo,t.DeliveredLotNo,t.DeliveredQty,t.RootLotId,
         g.ComponentLotId,t.TraceLotId,g.ConsumedQty,g.MaterialExecutionEventId,CAST('RESOLVED' AS varchar(20)),t.DeliveredAt,
         CAST(t.Path+CONVERT(varchar(30),g.ComponentLotId)+'|' AS varchar(max))
  FROM Trace t
  JOIN MES.FVN_FinishedLotGenealogy g ON g.FinishedLotId=t.TraceLotId
  WHERE t.TraceLotId IS NOT NULL AND t.LevelNo<50
    AND CHARINDEX('|' + CONVERT(varchar(30),g.ComponentLotId) + '|',t.Path)=0
 )
 SELECT
  CASE WHEN t.LevelNo=0 THEN t.DeliveryLotId ELSE -ISNULL(t.MaterialExecutionEventId,t.TraceLotId) END AS WorkflowEventId,
  CAST('DELIVERY' AS varchar(20)) AS EntityType,t.DeliveryRowId AS EntityId,
  t.TraceLotId AS RelatedId,CAST('MES_DELIVERY_GENEALOGY' AS varchar(40)) AS ProcessCode,
  CAST(NULL AS int) AS FromStatus,CAST(NULL AS int) AS ToStatus,
  CAST(CASE WHEN t.LevelNo=0 THEN 'DELIVERED_LOT' ELSE 'CONSUMED_COMPONENT' END AS nvarchar(80)) AS ActionName,
  CAST(CONCAT(N'CustomerPartNo=',ISNULL(t.CustomerPartNo,N''),N'; CatalogNo=',ISNULL(t.CatalogNo,N''),
       N'; Delivery PartNo=',ISNULL(t.DeliveryPartNo,N''),N'; LOT=',ISNULL(t.DeliveredLotNo,N''),
       N'; Trace PartNo=',ISNULL(ml.PartNo,N''),N'; Trace LOT=',ISNULL(ml.LotNo,N''),
       N'; Status=',CASE WHEN t.TraceLotId IS NULL THEN t.ResolveStatus ELSE 'GENEALOGY' END) AS nvarchar(500)) AS Reason,
  CAST('DELIVERY' AS nvarchar(100)) AS ActorCode,
  CAST(t.DeliveredAt AS datetime2(3)) AS OccurredAtUtc,
  CAST(NULL AS uniqueidentifier) AS CorrelationId,
  t.CustomerPartNo,t.CatalogNo,t.DeliveryPartNo,
  ml.PartNo AS LotPartNo,t.DeliveredLotNo,ml.LotNo AS TraceLotNo,
  ml.PartNo AS TracePartNo,t.LevelNo,t.ConsumedQty,
  CAST(CASE WHEN t.TraceLotId IS NULL THEN t.ResolveStatus ELSE 'GENEALOGY' END AS varchar(30)) AS TraceStatus
 FROM Trace t
 LEFT JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=t.SiteCode AND ml.MaterialLotId=t.TraceLotId
 WHERE t.LevelNo=0 OR t.TraceLotId IS NOT NULL
 ORDER BY t.DeliveredLotNo,t.LevelNo,t.TraceLotId
 OPTION(MAXRECURSION 50);
END;
GO

IF NOT EXISTS
(
    SELECT 1
    FROM MES.FVN_SchemaMigration
    WHERE MigrationVersion = '107'
)
BEGIN
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('107',N'Delivery timeline resolves actual factory PartNo and follows delivered LOT genealogy');
END;
GO
