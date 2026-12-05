/*
 Migration 204: MES stocktake for PART / WIP / FG.
 Prerequisites: 025 (canonical posting adapter), 127 (Site/Area/Warehouse), 129 (MaterialLotId), 135 (canonical balance views).
 SQL Server 2016 RTM, compatibility level 130. No CREATE OR ALTER.
 Stocktake quantities are evidence only. Approved variance posts ADJUST_IN/ADJUST_OUT
 through dbo.usp_FVN_PCTP_PostStockMovement; never write InventoryBalance directly.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58400,N'Migration 204 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 58401,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='025') THROW 58402,N'Cần migration 025.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='127') THROW 58403,N'Cần migration 127.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='129') THROW 58404,N'Cần migration 129.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='135') THROW 58405,N'Cần migration 135.',1;
IF OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement',N'P') IS NULL THROW 58406,N'Thiếu canonical posting adapter migration 025.',1;
IF OBJECT_ID(N'dbo.FVN_InventoryAreaSlot',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
 THROW 58407,N'Thiếu cấu hình Area/Slot/MES Location (migration 083/096).',1;
GO
IF OBJECT_ID(N'MES.FVN_StocktakeHeader',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_StocktakeHeader
 (
  StocktakeId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_StocktakeHeader PRIMARY KEY,
  SiteCode nvarchar(30) NOT NULL,
  StocktakeNo nvarchar(80) NOT NULL,
  AreaCode varchar(8) NOT NULL,
  WarehouseId int NULL,
  Status varchar(16) NOT NULL CONSTRAINT DF_FVN_Stocktake_Status DEFAULT('COUNTING'),
  SnapshotAtUtc datetime2(3) NOT NULL,
  CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_Stocktake_Created DEFAULT(SYSUTCDATETIME()),
  CreatedBy nvarchar(100) NOT NULL,
  SubmittedAtUtc datetime2(3) NULL,
  SubmittedBy nvarchar(100) NULL,
  ApprovedAtUtc datetime2(3) NULL,
  ApprovedBy nvarchar(100) NULL,
  PostedAtUtc datetime2(3) NULL,
  RejectedAtUtc datetime2(3) NULL,
  RejectedBy nvarchar(100) NULL,
  RejectionReason nvarchar(1000) NULL,
  CancelledAtUtc datetime2(3) NULL,
  CancelledBy nvarchar(100) NULL,
  CancelReason nvarchar(1000) NULL,
  CONSTRAINT UQ_FVN_StocktakeHeader_No UNIQUE(SiteCode,StocktakeNo),
  CONSTRAINT FK_FVN_StocktakeHeader_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
  CONSTRAINT FK_FVN_StocktakeHeader_Warehouse FOREIGN KEY(SiteCode,WarehouseId) REFERENCES dbo.FVN_Warehouse(SiteCode,WarehouseId),
  CONSTRAINT CK_FVN_StocktakeHeader_Area CHECK(AreaCode IN('PART','WIP','FG')),
  CONSTRAINT CK_FVN_StocktakeHeader_Status CHECK(Status IN('COUNTING','SUBMITTED','APPROVED','POSTED','REJECTED','CANCELLED'))
 );
END;
GO
IF OBJECT_ID(N'MES.FVN_StocktakeLine',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_StocktakeLine
 (
  StocktakeLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_StocktakeLine PRIMARY KEY,
  StocktakeId bigint NOT NULL,
  SiteCode nvarchar(30) NOT NULL,
  LocationNo nvarchar(100) NOT NULL,
  PostingSlotId int NOT NULL,
  PartNo nvarchar(100) NOT NULL,
  MaterialLotId bigint NOT NULL,
  LotNo nvarchar(120) NOT NULL,
  StockState varchar(16) NOT NULL,
  ExpectedQty decimal(19,6) NOT NULL,
  ReservedQty decimal(19,6) NOT NULL CONSTRAINT DF_FVN_StocktakeLine_Reserved DEFAULT(0),
  CountedQty decimal(19,6) NULL,
  CountedBy nvarchar(100) NULL,
  CountedAtUtc datetime2(3) NULL,
  VarianceQty AS (ISNULL(CountedQty,ExpectedQty)-ExpectedQty) PERSISTED,
  InventoryTransactionId bigint NULL,
  CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_StocktakeLine_Created DEFAULT(SYSUTCDATETIME()),
  CONSTRAINT FK_FVN_StocktakeLine_Header FOREIGN KEY(StocktakeId) REFERENCES MES.FVN_StocktakeHeader(StocktakeId),
  CONSTRAINT FK_FVN_StocktakeLine_Lot FOREIGN KEY(SiteCode,PartNo,MaterialLotId) REFERENCES MES.FVN_MaterialLot(SiteCode,PartNo,MaterialLotId),
  CONSTRAINT FK_FVN_StocktakeLine_Location FOREIGN KEY(SiteCode,LocationNo) REFERENCES MES.FVN_IfsInventoryLocation(SiteCode,LocationNo),
  CONSTRAINT FK_FVN_StocktakeLine_Slot FOREIGN KEY(SiteCode,PostingSlotId) REFERENCES dbo.FVN_Slot(SiteCode,SlotId),
  CONSTRAINT FK_FVN_StocktakeLine_Txn FOREIGN KEY(InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId),
  CONSTRAINT UQ_FVN_StocktakeLine_Identity UNIQUE(StocktakeId,LocationNo,PartNo,MaterialLotId,StockState),
  CONSTRAINT CK_FVN_StocktakeLine_Qty CHECK(ExpectedQty>=0 AND ReservedQty>=0 AND (CountedQty IS NULL OR CountedQty>=0)),
  CONSTRAINT CK_FVN_StocktakeLine_State CHECK(StockState IN('AVAILABLE','QUARANTINE','WIP','FG','BLOCKED'))
 );
 CREATE INDEX IX_FVN_StocktakeLine_Header ON MES.FVN_StocktakeLine(StocktakeId,CountedAtUtc,PartNo,LotNo);
END;
GO
IF OBJECT_ID(N'MES.FVN_StocktakeEvent',N'U') IS NULL
BEGIN
 CREATE TABLE MES.FVN_StocktakeEvent
 (
  StocktakeEventId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_StocktakeEvent PRIMARY KEY,
  StocktakeId bigint NOT NULL,
  StocktakeLineId bigint NULL,
  EventType varchar(20) NOT NULL,
  EventAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_StocktakeEvent_At DEFAULT(SYSUTCDATETIME()),
  ActorCode nvarchar(100) NOT NULL,
  PreviousCountedQty decimal(19,6) NULL,
  CountedQty decimal(19,6) NULL,
  Reason nvarchar(1000) NULL,
  InventoryTransactionId bigint NULL,
  CONSTRAINT FK_FVN_StocktakeEvent_Header FOREIGN KEY(StocktakeId) REFERENCES MES.FVN_StocktakeHeader(StocktakeId),
  CONSTRAINT FK_FVN_StocktakeEvent_Line FOREIGN KEY(StocktakeLineId) REFERENCES MES.FVN_StocktakeLine(StocktakeLineId),
  CONSTRAINT FK_FVN_StocktakeEvent_Txn FOREIGN KEY(InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId),
  CONSTRAINT CK_FVN_StocktakeEvent_Type CHECK(EventType IN('CREATED','COUNTED','SUBMITTED','REJECTED','REOPENED','APPROVED','POSTED','CANCELLED'))
 );
 CREATE INDEX IX_FVN_StocktakeEvent_Header ON MES.FVN_StocktakeEvent(StocktakeId,EventAtUtc);
END;
GO
-- Reconcile tables left by an earlier/partial run of this migration (CREATE above is skipped when the table exists).
IF COL_LENGTH(N'MES.FVN_StocktakeEvent',N'PreviousCountedQty') IS NULL ALTER TABLE MES.FVN_StocktakeEvent ADD PreviousCountedQty decimal(19,6) NULL;
IF COL_LENGTH(N'MES.FVN_StocktakeEvent',N'CountedQty') IS NULL ALTER TABLE MES.FVN_StocktakeEvent ADD CountedQty decimal(19,6) NULL;
IF COL_LENGTH(N'MES.FVN_StocktakeEvent',N'Reason') IS NULL ALTER TABLE MES.FVN_StocktakeEvent ADD Reason nvarchar(1000) NULL;
IF COL_LENGTH(N'MES.FVN_StocktakeEvent',N'InventoryTransactionId') IS NULL
BEGIN
 ALTER TABLE MES.FVN_StocktakeEvent ADD InventoryTransactionId bigint NULL;
 EXEC(N'ALTER TABLE MES.FVN_StocktakeEvent ADD CONSTRAINT FK_FVN_StocktakeEvent_Txn FOREIGN KEY(InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId);');
END;
GO
-- Fail early with a clear message if a pre-existing table still differs from the shape the procedures need.
DECLARE @Missing nvarchar(max)=N'',@Msg nvarchar(2048);
SELECT @Missing=@Missing+v.T+N'.'+v.C+N'; '
FROM (VALUES
 (N'MES.FVN_StocktakeHeader',N'StocktakeId'),(N'MES.FVN_StocktakeHeader',N'SiteCode'),(N'MES.FVN_StocktakeHeader',N'StocktakeNo'),
 (N'MES.FVN_StocktakeHeader',N'AreaCode'),(N'MES.FVN_StocktakeHeader',N'WarehouseId'),(N'MES.FVN_StocktakeHeader',N'Status'),
 (N'MES.FVN_StocktakeHeader',N'SnapshotAtUtc'),(N'MES.FVN_StocktakeHeader',N'CreatedAtUtc'),(N'MES.FVN_StocktakeHeader',N'CreatedBy'),
 (N'MES.FVN_StocktakeHeader',N'SubmittedAtUtc'),(N'MES.FVN_StocktakeHeader',N'SubmittedBy'),(N'MES.FVN_StocktakeHeader',N'ApprovedAtUtc'),
 (N'MES.FVN_StocktakeHeader',N'ApprovedBy'),(N'MES.FVN_StocktakeHeader',N'PostedAtUtc'),(N'MES.FVN_StocktakeHeader',N'RejectedAtUtc'),
 (N'MES.FVN_StocktakeHeader',N'RejectedBy'),(N'MES.FVN_StocktakeHeader',N'RejectionReason'),(N'MES.FVN_StocktakeHeader',N'CancelledAtUtc'),
 (N'MES.FVN_StocktakeHeader',N'CancelledBy'),(N'MES.FVN_StocktakeHeader',N'CancelReason'),
 (N'MES.FVN_StocktakeLine',N'StocktakeLineId'),(N'MES.FVN_StocktakeLine',N'StocktakeId'),(N'MES.FVN_StocktakeLine',N'SiteCode'),
 (N'MES.FVN_StocktakeLine',N'LocationNo'),(N'MES.FVN_StocktakeLine',N'PostingSlotId'),(N'MES.FVN_StocktakeLine',N'PartNo'),
 (N'MES.FVN_StocktakeLine',N'MaterialLotId'),(N'MES.FVN_StocktakeLine',N'LotNo'),(N'MES.FVN_StocktakeLine',N'StockState'),
 (N'MES.FVN_StocktakeLine',N'ExpectedQty'),(N'MES.FVN_StocktakeLine',N'ReservedQty'),(N'MES.FVN_StocktakeLine',N'CountedQty'),
 (N'MES.FVN_StocktakeLine',N'CountedBy'),(N'MES.FVN_StocktakeLine',N'CountedAtUtc'),(N'MES.FVN_StocktakeLine',N'VarianceQty'),
 (N'MES.FVN_StocktakeLine',N'InventoryTransactionId'),
 (N'MES.FVN_StocktakeEvent',N'StocktakeEventId'),(N'MES.FVN_StocktakeEvent',N'StocktakeId'),(N'MES.FVN_StocktakeEvent',N'StocktakeLineId'),
 (N'MES.FVN_StocktakeEvent',N'EventType'),(N'MES.FVN_StocktakeEvent',N'EventAtUtc'),(N'MES.FVN_StocktakeEvent',N'ActorCode')
) v(T,C)
WHERE COL_LENGTH(v.T,v.C) IS NULL;
IF @Missing<>N''
BEGIN
 SET @Msg=N'Bảng kiểm kê có sẵn thiếu cột: '+@Missing+N'Nếu chưa có dữ liệu, DROP 3 bảng MES.FVN_StocktakeEvent/Line/Header rồi chạy lại 204.';
 THROW 58419,@Msg,1;
END;
GO
IF OBJECT_ID(N'MES.vw_FVN_StocktakeSummary',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_StocktakeSummary AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_StocktakeSummary
AS
SELECT h.StocktakeId,h.SiteCode,h.StocktakeNo,h.AreaCode,h.WarehouseId,w.Name AS WarehouseName,
 h.Status,h.SnapshotAtUtc,h.CreatedAtUtc,h.CreatedBy,h.SubmittedAtUtc,h.SubmittedBy,h.ApprovedAtUtc,h.ApprovedBy,h.PostedAtUtc,
 COUNT(l.StocktakeLineId) AS LineCount,
 SUM(CASE WHEN l.CountedQty IS NOT NULL THEN 1 ELSE 0 END) AS CountedLineCount,
 SUM(CASE WHEN l.StocktakeLineId IS NOT NULL AND l.CountedQty IS NULL THEN 1 ELSE 0 END) AS PendingLineCount,
 SUM(CASE WHEN l.CountedQty IS NOT NULL AND l.VarianceQty<>0 THEN 1 ELSE 0 END) AS VarianceLineCount
FROM MES.FVN_StocktakeHeader h
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=h.SiteCode AND w.WarehouseId=h.WarehouseId
LEFT JOIN MES.FVN_StocktakeLine l ON l.StocktakeId=h.StocktakeId
GROUP BY h.StocktakeId,h.SiteCode,h.StocktakeNo,h.AreaCode,h.WarehouseId,w.Name,h.Status,h.SnapshotAtUtc,h.CreatedAtUtc,h.CreatedBy,
 h.SubmittedAtUtc,h.SubmittedBy,h.ApprovedAtUtc,h.ApprovedBy,h.PostedAtUtc;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Create',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Create AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Create
 @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int=NULL,@ActorCode nvarchar(100),@StocktakeId bigint OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @AreaCode=UPPER(LTRIM(RTRIM(ISNULL(@AreaCode,''))));
 IF @SiteCode=N'' OR @ActorCode IS NULL OR LTRIM(RTRIM(@ActorCode))=N'' THROW 58410,N'SiteCode và ActorCode là bắt buộc.',1;
 IF @AreaCode NOT IN('PART','WIP','FG') THROW 58411,N'AreaCode chỉ nhận PART, WIP hoặc FG.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1) THROW 58412,N'Site không hoạt động.',1;
 IF @WarehouseId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId AND IsActive=1 AND AreaCode=@AreaCode)
  THROW 58413,N'Kho không hoạt động hoặc không thuộc Area đã chọn.',1;
 IF @AreaCode IN('PART','WIP') AND NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode AND IsActive=1)
  THROW 58414,N'Area chưa có Slot vật lý được gán; không thể tạo đợt kiểm kê.',1;
 IF @AreaCode='FG' AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode=@SiteCode AND AreaCode='FG' AND IsActive=1)
  THROW 58416,N'Site chưa có Warehouse FG hoạt động.',1;

 BEGIN TRY
  BEGIN TRANSACTION;
  -- Serialize creation per Site/Area so two sessions cannot both pass the open-stocktake check.
  DECLARE @LockRes nvarchar(255)=N'STOCKTAKE:'+@SiteCode+N':'+@AreaCode,@LockRc int;
  EXEC @LockRc=sp_getapplock @Resource=@LockRes,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @LockRc<0 THROW 58417,N'Không khoá được Area để tạo đợt kiểm kê, thử lại sau.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader h
   WHERE h.SiteCode=@SiteCode AND h.AreaCode=@AreaCode AND h.Status IN('COUNTING','SUBMITTED','REJECTED','APPROVED')
    AND (@WarehouseId IS NULL OR h.WarehouseId IS NULL OR h.WarehouseId=@WarehouseId))
   THROW 58418,N'Đã có đợt kiểm kê đang mở cho Area/Kho này. Hoàn tất hoặc huỷ trước khi tạo đợt mới.',1;
  DECLARE @Now datetime2(3)=SYSUTCDATETIME(),@No nvarchar(80);
  INSERT MES.FVN_StocktakeHeader(SiteCode,StocktakeNo,AreaCode,WarehouseId,Status,SnapshotAtUtc,CreatedBy)
  VALUES(@SiteCode,N'PENDING',@AreaCode,@WarehouseId,'COUNTING',@Now,LTRIM(RTRIM(@ActorCode)));
  SET @StocktakeId=SCOPE_IDENTITY();
  SET @No=N'KK-'+@SiteCode+N'-'+CONVERT(nvarchar(20),@StocktakeId);
  UPDATE MES.FVN_StocktakeHeader SET StocktakeNo=@No WHERE StocktakeId=@StocktakeId;

  ;WITH LocationSlot AS
  (
   SELECT sm.SiteCode,sm.LocationNo,sm.SlotId,
    ROW_NUMBER() OVER(PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId) AS rn
   FROM dbo.FVN_SlotMesLocation sm
   JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
    AND w.AreaCode=@AreaCode AND (@AreaCode='FG' OR a.AreaCode=@AreaCode)
    AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
  )
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty)
  SELECT @StocktakeId,b.SiteCode,b.LocationNo,ls.SlotId,b.PartNo,b.MaterialLotId,ml.LotNo,b.StockState,b.OnHandQty,b.ReservedQty
  FROM MES.FVN_InventoryBalance b
  JOIN LocationSlot ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.rn=1
  JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
  WHERE b.SiteCode=@SiteCode AND (b.OnHandQty<>0 OR b.ReservedQty<>0);

  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId)
   THROW 58415,N'Không có tồn MES tại các Location đã map của Area/Warehouse. A0 ảo không thuộc kiểm kê vật lý.',1;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason)
  VALUES(@StocktakeId,'CREATED',LTRIM(RTRIM(@ActorCode)),N'Snapshot canonical MES inventory; A0 virtual slots excluded.');
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_SetCount',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_SetCount AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_SetCount
 @StocktakeId bigint,@StocktakeLineId bigint,@CountedQty decimal(19,6),@ActorCode nvarchar(100),@Reason nvarchar(1000)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 DECLARE @PreviousQty decimal(19,6);
 IF @CountedQty<0 OR @CountedQty IS NULL THROW 58420,N'Số lượng kiểm đếm phải >= 0.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58421,N'ActorCode là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
  BEGIN ROLLBACK TRANSACTION; THROW 58422,N'Đợt kiểm kê không ở trạng thái COUNTING.',1; END;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId AND InventoryTransactionId IS NULL)
  BEGIN ROLLBACK TRANSACTION; THROW 58423,N'Dòng kiểm kê không tồn tại hoặc đã được ghi sổ.',1; END;
 SELECT @PreviousQty=CountedQty FROM MES.FVN_StocktakeLine WITH(UPDLOCK,HOLDLOCK)
 WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId;
 UPDATE MES.FVN_StocktakeLine SET CountedQty=@CountedQty,CountedBy=LTRIM(RTRIM(@ActorCode)),CountedAtUtc=SYSUTCDATETIME()
 WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
 VALUES(@StocktakeId,@StocktakeLineId,'COUNTED',LTRIM(RTRIM(@ActorCode)),@PreviousQty,@CountedQty,@Reason);
 COMMIT TRANSACTION;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Submit',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Submit AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Submit
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
  BEGIN ROLLBACK TRANSACTION; THROW 58430,N'Đợt kiểm kê không ở trạng thái COUNTING.',1; END;
 IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
  BEGIN ROLLBACK TRANSACTION; THROW 58431,N'Còn dòng chưa kiểm đếm.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='SUBMITTED',SubmittedAtUtc=SYSUTCDATETIME(),SubmittedBy=@ActorCode WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode) VALUES(@StocktakeId,'SUBMITTED',@ActorCode);
 COMMIT TRANSACTION;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Reject',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Reject AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reject
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58440,N'Lý do từ chối là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='SUBMITTED')
  BEGIN ROLLBACK TRANSACTION; THROW 58441,N'Chỉ được từ chối đợt đã SUBMITTED.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='REJECTED',RejectedAtUtc=SYSUTCDATETIME(),RejectedBy=@ActorCode,RejectionReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'REJECTED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Reopen',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Reopen AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reopen
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58442,N'Lý do mở lại là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='REJECTED')
  BEGIN ROLLBACK TRANSACTION; THROW 58443,N'Chỉ được mở lại đợt REJECTED.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='COUNTING',SubmittedAtUtc=NULL,SubmittedBy=NULL,RejectedAtUtc=NULL,RejectedBy=NULL,RejectionReason=NULL
 WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'REOPENED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ApproveAndPost',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58450,N'ActorCode là bắt buộc.',1;
 DECLARE @Site nvarchar(30),@No nvarchar(80),@Status varchar(16),@Txn bigint,@LineId bigint,@Delta decimal(19,6),
  @Part nvarchar(100),@LotId bigint,@Slot int,@State varchar(16),@Qty decimal(19,6),@LineNo int,@Type varchar(20),
  @Idem nvarchar(180),@FromSlot int,@ToSlot int,@FromState varchar(16),@ToState varchar(16);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Site=SiteCode,@No=StocktakeNo,@Status=Status FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId;
  IF @Site IS NULL THROW 58451,N'Đợt kiểm kê không tồn tại.',1;
  IF @Status<>'SUBMITTED' THROW 58452,N'Đợt kiểm kê phải ở trạng thái SUBMITTED.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedBy=@ActorCode)
   THROW 58453,N'Người duyệt phải khác người đã kiểm đếm (four-eyes).',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
   THROW 58454,N'Còn dòng chưa kiểm đếm.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty<ReservedQty)
   THROW 58455,N'Số đếm thấp hơn lượng đã reserve. Phải xử lý reservation trước khi điều chỉnh giảm.',1;
  UPDATE MES.FVN_StocktakeHeader SET Status='APPROVED',ApprovedAtUtc=SYSUTCDATETIME(),ApprovedBy=@ActorCode WHERE StocktakeId=@StocktakeId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode) VALUES(@StocktakeId,'APPROVED',@ActorCode);

  DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
   SELECT StocktakeLineId,PartNo,MaterialLotId,PostingSlotId,StockState,VarianceQty
   FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND VarianceQty<>0 ORDER BY StocktakeLineId;
  OPEN cur;
  FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  WHILE @@FETCH_STATUS=0
  BEGIN
   SET @Qty=ABS(@Delta); SET @Txn=NULL;
   SET @Type=CASE WHEN @Delta>0 THEN 'ADJUST_IN' ELSE 'ADJUST_OUT' END;
   SET @LineNo=CONVERT(int,@LineId % 2147483647);
   SET @Idem=N'STOCKTAKE:'+@Site+N':'+CONVERT(nvarchar(20),@StocktakeId)+N':'+CONVERT(nvarchar(20),@LineId);
   -- T-SQL does not allow expressions (CASE) as EXEC arguments; resolve them into variables first.
   SET @FromSlot=CASE WHEN @Delta<0 THEN @Slot ELSE NULL END;
   SET @ToSlot=CASE WHEN @Delta>0 THEN @Slot ELSE NULL END;
   SET @FromState=CASE WHEN @Delta<0 THEN @State ELSE NULL END;
   SET @ToState=CASE WHEN @Delta>0 THEN @State ELSE NULL END;
   EXEC dbo.usp_FVN_PCTP_PostStockMovement
    @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@LotId,@MovementType=@Type,@Quantity=@Qty,
    @ReferenceType='STOCKTAKE',@IdempotencyKey=@Idem,
    @ActorCode=@ActorCode,@InventoryTransactionId=@Txn OUTPUT,
    @FromSlotId=@FromSlot,
    @ToSlotId=@ToSlot,
    @FromStockState=@FromState,
    @ToStockState=@ToState,
    @ReferenceNo=@No,@ReferenceLineNo=@LineNo,@TransactionAtUtc=NULL;
   UPDATE MES.FVN_StocktakeLine SET InventoryTransactionId=@Txn WHERE StocktakeLineId=@LineId;
   INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,Reason,InventoryTransactionId)
   VALUES(@StocktakeId,@LineId,'POSTED',@ActorCode,N'Approved stocktake variance '+CONVERT(nvarchar(60),@Delta),@Txn);
   FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  END;
  CLOSE cur; DEALLOCATE cur;
  UPDATE MES.FVN_StocktakeHeader SET Status='POSTED',PostedAtUtc=SYSUTCDATETIME() WHERE StocktakeId=@StocktakeId;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF CURSOR_STATUS('local','cur')>=0 CLOSE cur;
  IF CURSOR_STATUS('local','cur')>-3 DEALLOCATE cur;
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Cancel',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Cancel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Cancel
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58460,N'Lý do huỷ là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status IN('COUNTING','REJECTED','SUBMITTED'))
  BEGIN ROLLBACK TRANSACTION; THROW 58461,N'Không thể huỷ đợt đã duyệt/ghi sổ.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='CANCELLED',CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,CancelReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'CANCELLED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='204')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('204',N'MES stocktake for PART, WIP and FG with canonical ledger adjustments');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='204';
GO
