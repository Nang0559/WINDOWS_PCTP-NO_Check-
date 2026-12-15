/*
 Migration 186: carton-level component issue/consumption trace.
 Keeps MES.FVN_InventoryBalance and InventoryTransaction as the only quantity ledger.
 This table is a handling-unit trace subledger: it attributes posted inventory movements
 to the individual sealed carton QR; it never adds stock quantities to the balance.
 Requires 155 (HandlingUnit), 156, 183, 184 and 185. SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58600,N'Migration 186 may run only in FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 58601,N'MES migration registry is missing.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='155')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='156')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='183')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='184')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='185')
 THROW 58602,N'Migrations 155, 156 and 183..185 must be applied before 186.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentIssueLine',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_MaterialExecutionEvent',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionOrderMaterial',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_FinishedLotGenealogy',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentDemandLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentDemandHeader',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionOrder',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionPlanLine',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ProductionPlan',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentRequest',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_ComponentRequestLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_InventoryBalance',N'U') IS NULL OR OBJECT_ID(N'MES.vw_FVN_LocationArea',N'V') IS NULL
 OR OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance',N'V') IS NULL
 OR OBJECT_ID(N'dbo.FVN_InventoryAreaSlot',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_SlotMesLocation',N'U') IS NULL
 OR OBJECT_ID(N'dbo.FVN_Slot',N'U') IS NULL OR OBJECT_ID(N'dbo.FVN_Rack',N'U') IS NULL
 OR OBJECT_ID(N'dbo.FVN_Warehouse',N'U') IS NULL OR OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NULL
 THROW 58603,N'Canonical component, production, inventory, rack and HandlingUnit tables/views are required.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_Post',N'P') IS NULL
 THROW 58604,N'Existing component issue posting procedure is required.',1;
IF OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume',N'P') IS NULL
 THROW 58605,N'Existing production material consumption procedure is required.',1;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='186')
BEGIN
 BEGIN TRY
  BEGIN TRANSACTION;

  IF OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent',N'U') IS NULL
  BEGIN
   CREATE TABLE MES.FVN_HandlingUnitMaterialEvent
   (
    HandlingUnitMaterialEventId bigint IDENTITY(1,1) NOT NULL
      CONSTRAINT PK_FVN_HandlingUnitMaterialEvent PRIMARY KEY,
    HandlingUnitId bigint NOT NULL,
    SiteCode nvarchar(30) NOT NULL,
    PartNo nvarchar(100) NOT NULL,
    MaterialLotId bigint NOT NULL,
    EventType varchar(24) NOT NULL,
    Quantity decimal(19,6) NOT NULL,
    FromSlotId int NULL,
    ToSlotId int NULL,
    ComponentIssueLineId bigint NULL,
    MaterialExecutionEventId bigint NULL,
    InventoryTransactionId bigint NULL,
    ProductionLotId bigint NULL,
    ReferenceNo nvarchar(80) NULL,
    IdempotencyKey nvarchar(180) NOT NULL,
    ActorCode nvarchar(128) NOT NULL,
    EventAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HU_MaterialEvent_At DEFAULT(SYSUTCDATETIME()),
    CONSTRAINT UQ_FVN_HU_MaterialEvent_Idempotency UNIQUE(IdempotencyKey),
    CONSTRAINT FK_FVN_HU_MaterialEvent_HU FOREIGN KEY(HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
    CONSTRAINT FK_FVN_HU_MaterialEvent_Lot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId),
    CONSTRAINT FK_FVN_HU_MaterialEvent_IssueLine FOREIGN KEY(ComponentIssueLineId) REFERENCES MES.FVN_ComponentIssueLine(ComponentIssueLineId),
    CONSTRAINT FK_FVN_HU_MaterialEvent_Execution FOREIGN KEY(MaterialExecutionEventId) REFERENCES MES.FVN_MaterialExecutionEvent(MaterialExecutionEventId),
    CONSTRAINT FK_FVN_HU_MaterialEvent_Txn FOREIGN KEY(InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction(InventoryTransactionId),
    CONSTRAINT FK_FVN_HU_MaterialEvent_ProductionLot FOREIGN KEY(ProductionLotId) REFERENCES MES.FVN_ProductionLot(ProductionLotId),
    CONSTRAINT CK_FVN_HU_MaterialEvent_Type CHECK(EventType IN('ISSUE_TO_WIP','CONSUME_FROM_WIP','OPENING_WIP')),
    CONSTRAINT CK_FVN_HU_MaterialEvent_Reference CHECK(
      (EventType='ISSUE_TO_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NOT NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
      OR (EventType='CONSUME_FROM_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NOT NULL AND ProductionLotId IS NOT NULL)
      OR (EventType='OPENING_WIP' AND InventoryTransactionId IS NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
    ),
    CONSTRAINT CK_FVN_HU_MaterialEvent_Slots CHECK(
      (EventType='ISSUE_TO_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NOT NULL)
      OR (EventType='CONSUME_FROM_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NULL)
      OR (EventType='OPENING_WIP' AND FromSlotId IS NULL AND ToSlotId IS NOT NULL)
    ),
    CONSTRAINT CK_FVN_HU_MaterialEvent_Qty CHECK(Quantity>0)
   );
   CREATE INDEX IX_FVN_HU_MaterialEvent_HU
    ON MES.FVN_HandlingUnitMaterialEvent(HandlingUnitId,EventType,EventAtUtc)
    INCLUDE(Quantity,MaterialLotId,FromSlotId,ToSlotId,ReferenceNo);
   CREATE INDEX IX_FVN_HU_MaterialEvent_Lot
    ON MES.FVN_HandlingUnitMaterialEvent(SiteCode,MaterialLotId,EventType)
    INCLUDE(HandlingUnitId,Quantity);
  END;

  /* Repair a pre-existing partial/older trace table before compiling dependent procedures. */
  IF COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent',N'HandlingUnitMaterialEventId') IS NULL
  BEGIN
   ALTER TABLE MES.FVN_HandlingUnitMaterialEvent
    ADD HandlingUnitMaterialEventId bigint IDENTITY(1,1) NOT NULL;
  END;

  IF OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_AppendOnly',N'TR') IS NULL
   EXEC(N'
    CREATE TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_AppendOnly
    ON MES.FVN_HandlingUnitMaterialEvent
    AFTER UPDATE,DELETE
    AS
    BEGIN
      SET NOCOUNT ON;
      THROW 58640,N''HandlingUnitMaterialEvent is append-only; post a correcting event instead of editing history.'',1;
    END');

  IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NOT NULL DROP VIEW MES.vw_FVN_HandlingUnitWipBalance;
  EXEC(N'
   CREATE VIEW MES.vw_FVN_HandlingUnitWipBalance
   AS
   SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,
          c.PartNo,c.MaterialLotId,ml.LotNo AS LotNo,c.PackedQty,
          ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
          ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
          ISNULL(x.ConsumedQty,0) AS ConsumedQty,
          CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)>0
               THEN x.OpeningWipQty+x.IssuedToWipQty-x.ConsumedQty ELSE 0 END AS WipRemainingQty,
          CASE WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
               THEN c.PackedQty-x.OpeningWipQty-x.IssuedToWipQty ELSE 0 END AS PartNotIssuedQty,
          CASE
            WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0
             AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)>0
             THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''SPLIT_IN_USE'' ELSE ''SPLIT_PART_WIP'' END
            WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)>0 THEN ''PART_AVAILABLE''
            WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)>0
             THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''WIP_IN_USE'' ELSE ''WIP_AVAILABLE'' END
            WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''CONSUMED''
            ELSE ''NOT_ISSUED'' END AS CartonMaterialState,
          h.HandlingUnitStatus
   FROM MES.FVN_HandlingUnit h
   JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
   JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
   OUTER APPLY
   (
    SELECT SUM(CASE WHEN e.EventType=''OPENING_WIP'' THEN e.Quantity ELSE 0 END) OpeningWipQty,
           SUM(CASE WHEN e.EventType=''ISSUE_TO_WIP'' THEN e.Quantity ELSE 0 END) IssuedToWipQty,
           SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END) ConsumedQty
    FROM MES.FVN_HandlingUnitMaterialEvent e
    WHERE e.HandlingUnitId=h.HandlingUnitId
   ) x;');

  IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_ResolveHandlingUnit',N'P') IS NOT NULL
   DROP PROCEDURE MES.usp_FVN_ComponentIssue_ResolveHandlingUnit;
  EXEC(N'
   CREATE PROCEDURE MES.usp_FVN_ComponentIssue_ResolveHandlingUnit
    @SiteCode nvarchar(30),@HandlingUnitQrPayload nvarchar(120)
   AS
   BEGIN
    SET NOCOUNT ON;
    DECLARE @Found int=0;
    SELECT h.HandlingUnitId,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,
           c.PartNo,ip.Description AS PartDescription,c.MaterialLotId,b.LotNo,c.PackedQty,
           b.PartNotIssuedQty,b.WipRemainingQty,b.CartonMaterialState,
           ib.OnHandQty-ib.ReservedQty AS AvailableQty,
           sm.SlotId AS FromSlotId,sm.LocationNo,w.Name AS WarehouseName,
           r.RackName,s.SlotNumber,
           CONCAT(b.LotNo,N'' | '',w.Name,N'' / '',r.RackName,N'' / Slot '',s.SlotNumber,
                  N'' | thùng '',h.ContainerCode,N'' | còn tại PART '',CONVERT(nvarchar(40),ib.OnHandQty-ib.ReservedQty)) AS SourceDisplay
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
    JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=h.SiteCode AND ip.PartNo=c.PartNo
    JOIN MES.FVN_InventoryBalance ib ON ib.SiteCode=h.SiteCode AND ib.PartNo=c.PartNo
       AND ib.MaterialLotId=c.MaterialLotId AND ib.StockState=''AVAILABLE''
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=ib.SiteCode AND la.LocationNo=ib.LocationNo
       AND la.AreaCount=1 AND la.AreaCode=''PART''
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=la.SiteCode AND sm.LocationNo=ib.LocationNo
       AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
    JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
    JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
    WHERE h.SiteCode=@SiteCode AND h.QrPayload=@HandlingUnitQrPayload
      AND h.HandlingUnitStatus=''SEALED''
      AND b.PartNotIssuedQty>0 AND ib.OnHandQty>ib.ReservedQty
    ORDER BY ib.OnHandQty-ib.ReservedQty DESC,sm.SlotId;
    SET @Found=@@ROWCOUNT;
    IF @Found=0
    BEGIN
      IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE SiteCode=@SiteCode AND QrPayload=@HandlingUnitQrPayload)
       THROW 58610,N''QR thùng không tồn tại tại Site này.'',1;
      THROW 58611,N''Thùng không còn số lượng chưa cấp tại khu vực PART hoặc chưa được niêm phong.'',1;
    END
   END');

  IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_GetMaterialBalance',N'P') IS NOT NULL
   DROP PROCEDURE MES.usp_FVN_HandlingUnit_GetMaterialBalance;
  EXEC(N'
   CREATE PROCEDURE MES.usp_FVN_HandlingUnit_GetMaterialBalance
    @SiteCode nvarchar(30),@HandlingUnitQrPayload nvarchar(120)
   AS
   BEGIN
    SET NOCOUNT ON;
    SELECT b.HandlingUnitId,b.SiteCode,b.ContainerCode,b.QrPayload,b.PartNo,
           ip.Description AS PartDescription,b.MaterialLotId,b.LotNo,b.PackedQty,
           b.OpeningWipQty,b.IssuedToWipQty,b.ConsumedQty,b.WipRemainingQty,
           b.PartNotIssuedQty,b.CartonMaterialState,b.HandlingUnitStatus,
           ISNULL(p.PartAvailableQty,0) AS PartAvailableQty
    FROM MES.vw_FVN_HandlingUnitWipBalance b
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=b.SiteCode AND ip.PartNo=b.PartNo
    OUTER APPLY
    (
      SELECT SUM(ib.OnHandQty-ib.ReservedQty) AS PartAvailableQty
      FROM MES.FVN_InventoryBalance ib
      JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=ib.SiteCode AND la.LocationNo=ib.LocationNo
       AND la.AreaCount=1 AND la.AreaCode=''PART''
      WHERE ib.SiteCode=b.SiteCode AND ib.PartNo=b.PartNo
       AND ib.MaterialLotId=b.MaterialLotId AND ib.StockState=''AVAILABLE''
       AND ib.OnHandQty>ib.ReservedQty
    ) p
    WHERE b.SiteCode=@SiteCode AND b.QrPayload=@HandlingUnitQrPayload;
   END');

  IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P') IS NOT NULL
   DROP PROCEDURE MES.usp_FVN_ComponentIssue_PostHandlingUnit;
  EXEC(N'
   CREATE PROCEDURE MES.usp_FVN_ComponentIssue_PostHandlingUnit
    @SiteCode nvarchar(30),@IssueNo nvarchar(80),@ComponentDemandLineId bigint,
    @HandlingUnitQrPayload nvarchar(120),@FromSlotId int,@ToSlotId int,
    @Quantity decimal(19,6),@IssuedBy nvarchar(100),@IdempotencyKey nvarchar(180)
   AS
   BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@HandlingUnitQrPayload)),N'''') IS NULL
      THROW 58612,N''QR thùng và số lượng dương là bắt buộc.'',1;
    BEGIN TRY
     BEGIN TRANSACTION;
     DECLARE @HuId bigint,@LotId bigint,@PartNo nvarchar(100),@PackedQty decimal(19,6),
             @IssuedQty decimal(19,6),@LineId bigint,@TxnId bigint,@DemandPlanLineId bigint,
             @CandidateFifoAtUtc datetime2(3),@CandidateLotNo nvarchar(120);
     SELECT @HuId=h.HandlingUnitId,@LotId=c.MaterialLotId,@PartNo=c.PartNo,@PackedQty=c.PackedQty
     FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
     JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
     WHERE h.SiteCode=@SiteCode AND h.QrPayload=@HandlingUnitQrPayload
       AND h.HandlingUnitStatus=''SEALED'';
     IF @HuId IS NULL THROW 58613,N''Thùng không tồn tại, khác Site hoặc chưa SEALED.'',1;
     SELECT @DemandPlanLineId=dh.ProductionPlanLineId
     FROM MES.FVN_ComponentDemandLine dl
     JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
     WHERE dl.ComponentDemandLineId=@ComponentDemandLineId AND dl.SiteCode=@SiteCode AND dl.ComponentPartNo=@PartNo;
     IF @DemandPlanLineId IS NULL
      THROW 58619,N''Thùng không khớp PartNo/Site của dòng yêu cầu sản xuất.'',1;
     IF EXISTS
     (
      SELECT 1
      FROM MES.FVN_HandlingUnitMaterialEvent e
      JOIN MES.FVN_ComponentIssueLine il ON il.ComponentIssueLineId=e.ComponentIssueLineId
      JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=il.ComponentDemandLineId
      JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
      WHERE e.HandlingUnitId=@HuId AND e.EventType=''ISSUE_TO_WIP''
        AND dh.ProductionPlanLineId<>@DemandPlanLineId
     )
      THROW 58636,N''Thùng đã được cấp cho lệnh sản xuất khác; không thể chuyển tiếp sang lệnh này.'',1;
     SELECT @IssuedQty=ISNULL(SUM(Quantity),0)
     FROM MES.FVN_HandlingUnitMaterialEvent WITH(UPDLOCK,HOLDLOCK)
     WHERE HandlingUnitId=@HuId AND EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'');
     IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey)
     BEGIN
      IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent
        WHERE IdempotencyKey=@IdempotencyKey AND HandlingUnitId=@HuId AND EventType=''ISSUE_TO_WIP''
         AND Quantity=@Quantity AND FromSlotId=@FromSlotId AND ToSlotId=@ToSlotId AND ReferenceNo=@IssueNo)
       THROW 58616,N''IdempotencyKey đã được dùng cho dữ liệu xuất thùng khác.'',1;
      SELECT HandlingUnitMaterialEventId,ComponentIssueLineId,InventoryTransactionId,Quantity
      FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey;
      COMMIT; RETURN;
     END;
     IF @Quantity>@PackedQty-@IssuedQty
      THROW 58614,N''Số lượng xuất vượt số lượng còn lại của chính thùng này.'',1;

     /* Enforce the canonical FIFO key at the SQL posting boundary, not only in the UI.
        The FIFO timestamp is the one defined by vw_FVN_InventoryLotBalance (migration 135/136). */
     SELECT @CandidateFifoAtUtc=FifoAtUtc,@CandidateLotNo=LotNo
     FROM MES.vw_FVN_InventoryLotBalance
     WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
     IF @CandidateFifoAtUtc IS NULL
      THROW 58617,N''Không xác định được khóa FIFO của LOT trên thùng.'',1;
     IF EXISTS
     (
      SELECT 1
      FROM MES.FVN_InventoryBalance b
      JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo
       AND la.AreaCount=1 AND la.AreaCode=''PART''
      JOIN MES.vw_FVN_InventoryLotBalance fifo ON fifo.SiteCode=b.SiteCode
       AND fifo.PartNo=b.PartNo AND fifo.MaterialLotId=b.MaterialLotId
      WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo AND b.StockState=''AVAILABLE''
       AND b.OnHandQty>b.ReservedQty
       AND (fifo.FifoAtUtc<@CandidateFifoAtUtc OR
            (fifo.FifoAtUtc=@CandidateFifoAtUtc AND
             (fifo.LotNo<@CandidateLotNo OR (fifo.LotNo=@CandidateLotNo AND fifo.MaterialLotId<@LotId))))
     )
      THROW 58618,N''Vi phạm FIFO: còn LOT cũ hơn khả dụng tại 20-PART. Hãy quét thùng thuộc LOT cũ nhất trước.'',1;

     DECLARE @IssueResult TABLE(ResultId bigint,InventoryTransactionId bigint,Quantity decimal(19,6));
     INSERT @IssueResult EXEC MES.usp_FVN_ComponentIssue_Post
      @SiteCode=@SiteCode,@IssueNo=@IssueNo,@ComponentDemandLineId=@ComponentDemandLineId,
      @MaterialLotId=@LotId,@FromSlotId=@FromSlotId,@ToSlotId=@ToSlotId,
      @Quantity=@Quantity,@IssuedBy=@IssuedBy,@IdempotencyKey=@IdempotencyKey;
     SELECT @LineId=ComponentIssueLineId,@TxnId=InventoryTransactionId
     FROM MES.FVN_ComponentIssueLine WHERE IdempotencyKey=@IdempotencyKey;
     IF @LineId IS NULL OR @TxnId IS NULL THROW 58615,N''Không tìm thấy dòng giao dịch xuất kho sau khi ghi sổ.'',1;
     INSERT MES.FVN_HandlingUnitMaterialEvent
      (HandlingUnitId,SiteCode,PartNo,MaterialLotId,EventType,Quantity,FromSlotId,ToSlotId,
       ComponentIssueLineId,InventoryTransactionId,ReferenceNo,IdempotencyKey,ActorCode)
     VALUES(@HuId,@SiteCode,@PartNo,@LotId,''ISSUE_TO_WIP'',@Quantity,@FromSlotId,@ToSlotId,
       @LineId,@TxnId,@IssueNo,@IdempotencyKey,@IssuedBy);
     COMMIT;
     SELECT @LineId ComponentIssueLineId,@TxnId InventoryTransactionId,@Quantity IssuedQty,
            @HuId HandlingUnitId,@LotId MaterialLotId;
    END TRY
    BEGIN CATCH
     IF XACT_STATE()<>0 ROLLBACK;
     THROW;
    END CATCH
   END');

  IF OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit',N'P') IS NOT NULL
   DROP PROCEDURE MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit;
  EXEC(N'
   CREATE PROCEDURE MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit
    @ProductionOrderMaterialId bigint,@ProductionLotId bigint,@HandlingUnitQrPayload nvarchar(120),
    @FromSlotId int,@Quantity decimal(19,6),@OperatorCode nvarchar(100),@IdempotencyKey nvarchar(180)
   AS
   BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@HandlingUnitQrPayload)),N'''') IS NULL
      THROW 58620,N''QR thùng và số lượng tiêu hao dương là bắt buộc.'',1;
    BEGIN TRY
     BEGIN TRANSACTION;
     DECLARE @HuId bigint,@LotId bigint,@PartNo nvarchar(100),@Site nvarchar(30),
             @WipIssued decimal(19,6),@WipConsumed decimal(19,6),@Area varchar(8),
             @EventId bigint,@TxnId bigint,@OrderId bigint,@PlanLineId bigint,
             @CandidateFifoAtUtc datetime2(3),@CandidateLotNo nvarchar(120);
     SELECT @HuId=h.HandlingUnitId,@LotId=c.MaterialLotId,@PartNo=c.PartNo,@Site=h.SiteCode
     FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
     JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
     WHERE h.QrPayload=@HandlingUnitQrPayload AND h.HandlingUnitStatus=''SEALED'';
     IF @HuId IS NULL THROW 58621,N''Không tìm thấy thùng SEALED theo QR.'',1;
     SELECT @OrderId=m.ProductionOrderId,@PlanLineId=o.ProductionPlanLineId
     FROM MES.FVN_ProductionOrderMaterial m
     JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=m.ProductionOrderId
     WHERE m.ProductionOrderMaterialId=@ProductionOrderMaterialId AND m.SiteCode=@Site;
     IF @OrderId IS NULL OR @PlanLineId IS NULL
      THROW 58634,N''Không xác định được lệnh sản xuất/plan line của dòng tiêu hao.'',1;
     IF EXISTS
     (
      SELECT 1
      FROM MES.FVN_HandlingUnitMaterialEvent e
      JOIN MES.FVN_ComponentIssueLine il ON il.ComponentIssueLineId=e.ComponentIssueLineId
      JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=il.ComponentDemandLineId
      JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
      WHERE e.HandlingUnitId=@HuId AND e.EventType=''ISSUE_TO_WIP''
        AND dh.ProductionPlanLineId<>@PlanLineId
     )
      THROW 58635,N''Thùng đã được bàn giao cho lệnh sản xuất khác; không thể tiêu hao ở lệnh này.'',1;
     SELECT @Area=AreaCode FROM dbo.FVN_InventoryAreaSlot
     WHERE SiteCode=@Site AND SlotId=@FromSlotId AND IsActive=1;
     IF @Area IS NULL OR @Area<>''WIP'' THROW 58622,N''Chỉ được ghi nhận tiêu hao từ khu vực 30-WIP.'',1;
     /* Carton balance is attributed per WIP destination slot, not only per LOT aggregate. */
     SELECT @WipIssued=ISNULL(SUM(CASE WHEN EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'') THEN Quantity ELSE 0 END),0),
            @WipConsumed=ISNULL(SUM(CASE WHEN EventType=''CONSUME_FROM_WIP'' THEN Quantity ELSE 0 END),0)
     FROM MES.FVN_HandlingUnitMaterialEvent WITH(UPDLOCK,HOLDLOCK)
     WHERE HandlingUnitId=@HuId
       AND ((EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'') AND ToSlotId=@FromSlotId)
         OR (EventType=''CONSUME_FROM_WIP'' AND FromSlotId=@FromSlotId));
     IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey)
     BEGIN
      IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent
        WHERE IdempotencyKey=@IdempotencyKey AND HandlingUnitId=@HuId AND EventType=''CONSUME_FROM_WIP''
         AND Quantity=@Quantity AND FromSlotId=@FromSlotId AND ProductionLotId=@ProductionLotId AND ActorCode=@OperatorCode)
       THROW 58625,N''IdempotencyKey đã được dùng cho dữ liệu tiêu hao thùng khác.'',1;
      SELECT @EventId=MaterialExecutionEventId,@TxnId=InventoryTransactionId
      FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey;
      SELECT @EventId AS MaterialExecutionEventId,@TxnId AS InventoryTransactionId,
             @HuId AS HandlingUnitId,@LotId AS ComponentLotId,@Quantity AS ConsumedQty,
             ISNULL((SELECT WipRemainingQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId=@HuId),0) AS WipRemainingQty,
             ISNULL((SELECT SUM(CASE WHEN EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'') THEN Quantity ELSE -Quantity END)
                     FROM MES.FVN_HandlingUnitMaterialEvent
                     WHERE HandlingUnitId=@HuId AND
                      ((EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'') AND ToSlotId=@FromSlotId)
                        OR (EventType=''CONSUME_FROM_WIP'' AND FromSlotId=@FromSlotId))),0) AS WipRemainingAtSlotQty;
      COMMIT; RETURN;
     END;
     IF @Quantity>@WipIssued-@WipConsumed
      THROW 58623,N''Số lượng tiêu hao vượt số lượng còn lại của thùng tại WIP.'',1;

     /* FIFO also applies at actual production consumption: older eligible WIP LOTs
        must be consumed before a newer carton can be used. */
     SELECT @CandidateFifoAtUtc=FifoAtUtc,@CandidateLotNo=LotNo
     FROM MES.vw_FVN_InventoryLotBalance
     WHERE SiteCode=@Site AND PartNo=@PartNo AND MaterialLotId=@LotId;
     IF @CandidateFifoAtUtc IS NULL
      THROW 58637,N''Không xác định được khóa FIFO của LOT trên thùng tại WIP.'',1;
     IF EXISTS
     (
      SELECT 1
      FROM MES.FVN_InventoryBalance b
      JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo
       AND la.AreaCount=1 AND la.AreaCode=''WIP''
      JOIN MES.vw_FVN_InventoryLotBalance fifo ON fifo.SiteCode=b.SiteCode
       AND fifo.PartNo=b.PartNo AND fifo.MaterialLotId=b.MaterialLotId
      WHERE b.SiteCode=@Site AND b.PartNo=@PartNo AND b.StockState=''WIP''
       AND b.OnHandQty>b.ReservedQty
       AND (fifo.FifoAtUtc<@CandidateFifoAtUtc OR
            (fifo.FifoAtUtc=@CandidateFifoAtUtc AND
             (fifo.LotNo<@CandidateLotNo OR (fifo.LotNo=@CandidateLotNo AND fifo.MaterialLotId<@LotId))))
     )
      THROW 58638,N''Vi phạm FIFO tại 30-WIP: còn LOT cũ hơn khả dụng. Hãy tiêu hao LOT cũ nhất trước.'',1;

     DECLARE @ConsumeResult TABLE(MaterialExecutionEventId bigint,InventoryTransactionId bigint,FinishedLotId bigint,ComponentLotId bigint,ConsumedQty decimal(19,6));
     INSERT @ConsumeResult EXEC MES.usp_FVN_ProductionMaterial_Consume
      @ProductionOrderMaterialId=@ProductionOrderMaterialId,@ProductionLotId=@ProductionLotId,
      @MaterialLotId=@LotId,@FromSlotId=@FromSlotId,@Quantity=@Quantity,
      @OperatorCode=@OperatorCode,@IdempotencyKey=@IdempotencyKey,@QrRawValue=@HandlingUnitQrPayload;
     SELECT @EventId=e.MaterialExecutionEventId,@TxnId=e.InventoryTransactionId
     FROM MES.FVN_MaterialExecutionEvent e
     JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=e.InventoryTransactionId
     WHERE e.IdempotencyKey=@IdempotencyKey;
     IF @EventId IS NULL OR @TxnId IS NULL THROW 58624,N''Không tìm thấy sự kiện tiêu hao sau khi ghi sổ.'',1;
     INSERT MES.FVN_HandlingUnitMaterialEvent
      (HandlingUnitId,SiteCode,PartNo,MaterialLotId,EventType,Quantity,FromSlotId,
       MaterialExecutionEventId,InventoryTransactionId,ProductionLotId,ReferenceNo,IdempotencyKey,ActorCode)
     VALUES(@HuId,@Site,@PartNo,@LotId,''CONSUME_FROM_WIP'',@Quantity,@FromSlotId,
       @EventId,@TxnId,@ProductionLotId,CONVERT(nvarchar(80),@ProductionLotId),@IdempotencyKey,@OperatorCode);
     COMMIT;
     SELECT @EventId MaterialExecutionEventId,@TxnId InventoryTransactionId,
            @HuId HandlingUnitId,@LotId ComponentLotId,@Quantity ConsumedQty,
            ISNULL((SELECT WipRemainingQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId=@HuId),0) AS WipRemainingQty,
            ISNULL((SELECT SUM(CASE WHEN EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'') THEN Quantity ELSE -Quantity END)
                    FROM MES.FVN_HandlingUnitMaterialEvent
                    WHERE HandlingUnitId=@HuId AND
                     ((EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'') AND ToSlotId=@FromSlotId)
                       OR (EventType=''CONSUME_FROM_WIP'' AND FromSlotId=@FromSlotId))),0) AS WipRemainingAtSlotQty;
    END TRY
    BEGIN CATCH
     IF XACT_STATE()<>0 ROLLBACK;
     THROW;
    END CATCH
   END');

  IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_WipOpeningBalance',N'P') IS NOT NULL
   DROP PROCEDURE MES.usp_FVN_HandlingUnit_WipOpeningBalance;
  EXEC(N'
   CREATE PROCEDURE MES.usp_FVN_HandlingUnit_WipOpeningBalance
    @SiteCode nvarchar(30),@HandlingUnitQrPayload nvarchar(120),@WipSlotId int,
    @Quantity decimal(19,6),@ConfirmedBy nvarchar(100),@IdempotencyKey nvarchar(180)
   AS
   BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@ConfirmedBy)),N'''') IS NULL
       OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''') IS NULL
       OR NULLIF(LTRIM(RTRIM(@HandlingUnitQrPayload)),N'''') IS NULL
       OR NULLIF(LTRIM(RTRIM(@SiteCode)),N'''') IS NULL OR @WipSlotId<=0
      THROW 58626,N''Số lượng, Site, QR thùng, Slot WIP, người xác nhận và IdempotencyKey là bắt buộc.'',1;
    BEGIN TRY
     BEGIN TRANSACTION;
     DECLARE @HuId bigint,@LotId bigint,@PartNo nvarchar(100),@PackedQty decimal(19,6),
             @PreviouslyAttributed decimal(19,6),@BalanceQty decimal(19,6),@AlreadyAttributed decimal(19,6),
             @EventId bigint;
     SELECT @HuId=h.HandlingUnitId,@LotId=c.MaterialLotId,@PartNo=c.PartNo,@PackedQty=c.PackedQty
     FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
     JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
     WHERE h.SiteCode=@SiteCode AND h.QrPayload=@HandlingUnitQrPayload AND h.HandlingUnitStatus=''SEALED'';
     IF @HuId IS NULL THROW 58627,N''Không tìm thấy thùng SEALED của Site để đối chiếu tồn WIP.'',1;
     IF NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode=@SiteCode AND SlotId=@WipSlotId AND AreaCode=''WIP'' AND IsActive=1)
      THROW 58628,N''Slot đối chiếu không thuộc khu vực 30-WIP.'',1;
     IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey)
     BEGIN
      IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent
       WHERE IdempotencyKey=@IdempotencyKey AND HandlingUnitId=@HuId AND EventType=''OPENING_WIP''
        AND ToSlotId=@WipSlotId AND Quantity=@Quantity)
       THROW 58629,N''IdempotencyKey đã được dùng cho dữ liệu mở tồn thùng khác.'',1;
      /* Resolve the identity at execution time to avoid SQL Server 2016
         binding a just-created table column during procedure compilation. */
      EXEC sys.sp_executesql
       N''SELECT HandlingUnitMaterialEventId,HandlingUnitId,Quantity,ToSlotId
         FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@K;'',
       N''@K nvarchar(180)'',@K=@IdempotencyKey;
      COMMIT; RETURN;
     END;
     SELECT @PreviouslyAttributed=ISNULL(SUM(Quantity),0)
     FROM MES.FVN_HandlingUnitMaterialEvent WITH(UPDLOCK,HOLDLOCK)
     WHERE HandlingUnitId=@HuId AND EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'');
     IF @Quantity>@PackedQty-@PreviouslyAttributed
      THROW 58631,N''Số lượng mở tồn vượt số lượng đóng gói chưa được ghi nhận ở WIP.'',1;

     SELECT @BalanceQty=ISNULL(SUM(b.OnHandQty-b.ReservedQty),0)
     FROM MES.FVN_InventoryBalance b WITH(UPDLOCK,HOLDLOCK)
     JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=b.SiteCode AND sm.LocationNo=b.LocationNo
      AND sm.SlotId=@WipSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
     WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo AND b.MaterialLotId=@LotId AND b.StockState=''WIP'';
     SELECT @AlreadyAttributed=ISNULL(SUM(CASE WHEN e.EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'') THEN e.Quantity ELSE -e.Quantity END),0)
     FROM MES.FVN_HandlingUnitMaterialEvent e
     JOIN MES.FVN_HandlingUnitContent c2 ON c2.HandlingUnitId=e.HandlingUnitId
     WHERE e.SiteCode=@SiteCode AND e.PartNo=@PartNo AND e.MaterialLotId=@LotId
       AND ((e.EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'') AND e.ToSlotId=@WipSlotId)
         OR (e.EventType=''CONSUME_FROM_WIP'' AND e.FromSlotId=@WipSlotId));
     IF @Quantity>@BalanceQty-@AlreadyAttributed
      THROW 58632,N''Số lượng quét mở tồn vượt tồn WIP chuẩn còn chưa được gán cho thùng khác.'',1;
     INSERT MES.FVN_HandlingUnitMaterialEvent
      (HandlingUnitId,SiteCode,PartNo,MaterialLotId,EventType,Quantity,ToSlotId,
       ReferenceNo,IdempotencyKey,ActorCode)
     VALUES(@HuId,@SiteCode,@PartNo,@LotId,''OPENING_WIP'',@Quantity,@WipSlotId,
       N''WIP_OPENING_CUTOVER'',@IdempotencyKey,@ConfirmedBy);
     SET @EventId=CONVERT(bigint,SCOPE_IDENTITY());
     COMMIT;
     SELECT @EventId AS HandlingUnitMaterialEventId,HandlingUnitId,Quantity,ToSlotId,
       (SELECT WipRemainingQty FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId=@HuId) AS WipRemainingQty
     FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey;
    END TRY
    BEGIN CATCH
     IF XACT_STATE()<>0 ROLLBACK;
     THROW;
    END CATCH
   END');

  IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PrintHandoverSlip',N'P') IS NOT NULL
   DROP PROCEDURE MES.usp_FVN_ComponentIssue_PrintHandoverSlip;
  EXEC(N'
   CREATE PROCEDURE MES.usp_FVN_ComponentIssue_PrintHandoverSlip
    @SiteCode nvarchar(30),@IssueNo nvarchar(80)
   AS
   BEGIN
    SET NOCOUNT ON;
    DECLARE @Found int=0;
    SELECT i.ComponentIssueId,i.IssueNo,i.SiteCode,i.ComponentDemandId,
           STUFF((SELECT N'', ''+r.RequestNo
                  FROM MES.FVN_ComponentRequest r
                  WHERE r.ComponentDemandId=i.ComponentDemandId
                   AND (r.Status<>''CANCELLED'' OR EXISTS
                   (
                    SELECT 1 FROM MES.FVN_ComponentRequestLine rl
                    JOIN MES.FVN_ComponentDemandLine dlr ON dlr.ComponentDemandLineId=rl.ComponentDemandLineId
                    WHERE rl.ComponentRequestId=r.ComponentRequestId
                      AND dlr.ComponentDemandId=i.ComponentDemandId AND rl.IssuedQty>0
                   ))
                  ORDER BY r.RequestedAtUtc,r.ComponentRequestId
                  FOR XML PATH(N''''),TYPE).value(N''.'',N''nvarchar(max)''),1,2,N'''') AS RequestNos,
           h.ProductionPlanLineId,p.PlanNo,pl.ProductPartNo,pl.PlannedQty,
           i.IssuedAtUtc,i.IssuedBy,
           il.ComponentIssueLineId,il.ComponentDemandLineId,il.PartNo,
           dl.RequiredQty AS BomRequiredQty,dl.NetRequiredQty AS RequiredQty,dl.IssuedQty AS TotalIssuedQty,
           CASE WHEN dl.NetRequiredQty>dl.IssuedQty THEN dl.NetRequiredQty-dl.IssuedQty ELSE 0 END AS RemainingQty,
           lot.LotNo,hu.ContainerCode,hu.QrPayload,ev.Quantity AS DeliveredQty,
           ev.FromSlotId,ev.ToSlotId,ev.EventAtUtc AS DeliveredAtUtc,ev.ActorCode AS DeliveredBy,
           il.InventoryTransactionId,
           fslot.SlotDisplay AS FromSlotDisplay,tslot.SlotDisplay AS ToSlotDisplay,
           ROW_NUMBER() OVER(PARTITION BY hu.HandlingUnitId ORDER BY ev.EventAtUtc,ev.HandlingUnitMaterialEventId) AS DeliveryRound
    FROM MES.FVN_ComponentIssue i
    JOIN MES.FVN_ComponentIssueLine il ON il.ComponentIssueId=i.ComponentIssueId
    JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandLineId=il.ComponentDemandLineId
    JOIN MES.FVN_ComponentDemandHeader h ON h.ComponentDemandId=i.ComponentDemandId
    JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId=h.ProductionPlanLineId
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=pl.ProductionPlanId
    JOIN MES.FVN_MaterialLot lot ON lot.MaterialLotId=il.MaterialLotId
    JOIN MES.FVN_HandlingUnitMaterialEvent ev ON ev.ComponentIssueLineId=il.ComponentIssueLineId AND ev.EventType=''ISSUE_TO_WIP''
    JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ev.HandlingUnitId
    OUTER APPLY
    (
      SELECT TOP(1) CONCAT(w.Name,N'' / '',r.RackName,N'' / Slot '',sl.SlotNumber,N'' / '',sm.LocationNo) AS SlotDisplay
      FROM dbo.FVN_SlotMesLocation sm
      JOIN dbo.FVN_Slot sl ON sl.SiteCode=sm.SiteCode AND sl.SlotId=sm.SlotId
      JOIN dbo.FVN_Rack r ON r.SiteCode=sl.SiteCode AND r.RackId=sl.RackId
      JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
      WHERE sm.SiteCode=i.SiteCode AND sm.SlotId=ev.FromSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
    ) fslot
    OUTER APPLY
    (
      SELECT TOP(1) CONCAT(w.Name,N'' / '',r.RackName,N'' / Slot '',sl.SlotNumber,N'' / '',sm.LocationNo) AS SlotDisplay
      FROM dbo.FVN_SlotMesLocation sm
      JOIN dbo.FVN_Slot sl ON sl.SiteCode=sm.SiteCode AND sl.SlotId=sm.SlotId
      JOIN dbo.FVN_Rack r ON r.SiteCode=sl.SiteCode AND r.RackId=sl.RackId
      JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
      WHERE sm.SiteCode=i.SiteCode AND sm.SlotId=ev.ToSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
    ) tslot
    WHERE i.SiteCode=@SiteCode AND i.IssueNo=@IssueNo AND i.Status=''POSTED''
    ORDER BY il.ComponentIssueLineId,ev.EventAtUtc,ev.HandlingUnitMaterialEventId;
    SET @Found=@@ROWCOUNT;
    IF @Found=0 THROW 58630,N''Không có dữ liệu bàn giao đã ghi sổ cho số phiếu này.'',1;
   END');

  INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
  VALUES('186',N'Handling unit component issue and production consumption trace with one handover slip');
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='186';
GO
