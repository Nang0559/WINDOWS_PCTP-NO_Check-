/*
 Migration 312 (WP5): giao hàng thành phẩm đi qua chứng từ HU chung (MES.FVN_HandlingUnitOperation): tách thùng thiếu -> HU mới, ghép -> HU mới.
 Việc làm (không đổi dữ liệu nghiệp vụ hiện có; chỉ thêm đối tượng đọc + một bảng liên kết):
  1. usp_FVN_Delivery_FgCombinePicks: trả CHI TIẾT thùng cho từng dòng cần ghép (cùng thuật toán usp_FVN_FgCombine_Targets / _Pick của 291/304):
     HU, QR, SL thùng, SL cần lấy, hành động WHOLE | SPLIT | SHORT, SL đã quét của dòng, quy cách đóng gói. Chỉ đọc.
  2. MES.FVN_DeliveryLineHuMerge + usp_FVN_Delivery_RecordHuMerge: ghi nhận dòng giao nào đã được ghép bằng chứng từ MERGE (POSTED) nào,
     để kế hoạch không lập lại cho cùng dòng và không lấy nhầm tồn đã ghép.
  3. usp_FVN_FgCombine_Targets (304) được vá tại chỗ: bỏ khỏi nhu cầu các dòng đã có liên kết ghép HU.
  4. vw_FVN_FgCartonBalance.IsFree: thêm điều kiện thùng chỉ MỘT dòng nội dung (HU nhiều LOT không bao giờ là thùng "rảnh" để tách / chọn ghép).
  5. GIAO HU NHIỀU LOT (thùng sinh ra từ ghép khác LOT): usp_FVN_Delivery_ScanMultiLotHandlingUnit (quét: SL = tổng các LOT, giữ chỗ TỪNG LOT)
     và hai vá tại chỗ có điểm neo bắt buộc: (a) usp_FVN_Delivery_ScanAndAllocate chuyển HU nhiều LOT sang thủ tục trên; (b) trigger
     tr_FVN_DeliveryAllocation_HULifecycle (300) so SL scan / SL POSTED với TỔNG nội dung HU thay vì từng dòng nội dung (60071 / 60072).
     KHÔNG làm: cổng FIFO cấu hình của 240 không áp cho HU nhiều LOT (FIFO đã chỉ cảnh báo lúc ghép); ghi sổ giao dùng allocation theo LOT như cũ.
  SQL Server 2016 RTM. Chưa chạy thử trên SQL Server. Rollback: Rollback/312_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 62500,N'Migration 312 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='311') THROW 62501,N'Cần migration 311 (tra cứu / tem thùng nhiều LOT) trước 312.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='312') THROW 62502,N'Migration 312 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.usp_FVN_FgCombine_Targets',N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_FgCombine_Pick',N'P') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_FgCartonBalance',N'V') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL
    THROW 62503,N'Thiếu thủ tục kế hoạch ghép FG (291/304), view tồn thùng FG (290) hoặc chứng từ HU chung (293).',1;
GO

/* ==================== 1. Liên kết dòng giao -> chứng từ MERGE ==================== */
IF OBJECT_ID(N'MES.FVN_DeliveryLineHuMerge',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_DeliveryLineHuMerge
    (
        DeliveryLineHuMergeId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_DeliveryLineHuMerge PRIMARY KEY,
        DeliverySessionId uniqueidentifier NOT NULL,
        DeliverySessionLineId bigint NOT NULL,
        OperationId bigint NOT NULL,
        OutputHandlingUnitId bigint NOT NULL,
        Chain nvarchar(1000) NOT NULL,
        TotalQty decimal(19,6) NOT NULL,
        Status varchar(8) NOT NULL CONSTRAINT DF_FVN_DeliveryLineHuMerge_Status DEFAULT('ACTIVE'),
        CreatedBy nvarchar(128) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_DeliveryLineHuMerge_At DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT UQ_FVN_DeliveryLineHuMerge_Operation UNIQUE(OperationId),
        CONSTRAINT CK_FVN_DeliveryLineHuMerge_Status CHECK(Status IN('ACTIVE','VOID')),
        CONSTRAINT CK_FVN_DeliveryLineHuMerge_Qty CHECK(TotalQty>0),
        CONSTRAINT FK_FVN_DeliveryLineHuMerge_Line FOREIGN KEY(DeliverySessionLineId) REFERENCES MES.FVN_DeliverySessionLine(DeliverySessionLineId),
        CONSTRAINT FK_FVN_DeliveryLineHuMerge_Operation FOREIGN KEY(OperationId) REFERENCES MES.FVN_HandlingUnitOperation(OperationId),
        CONSTRAINT FK_FVN_DeliveryLineHuMerge_HU FOREIGN KEY(OutputHandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId)
    );
    CREATE UNIQUE INDEX UX_FVN_DeliveryLineHuMerge_ActiveLine ON MES.FVN_DeliveryLineHuMerge(DeliverySessionLineId) WHERE Status='ACTIVE';
END;
GO

/* ==================== 2. IsFree: chỉ thùng một LOT ==================== */
ALTER VIEW MES.vw_FVN_FgCartonBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.QrPayload,h.ContainerCode,h.HandlingUnitStatus,
       c.MaterialLotId,c.PartNo,c.InternalLotNo,c.ProductionLotCode,c.PackedQty,
       c.PackedQty-ISNULL(x.OutQty,0) AS EffectiveQty,
       pk.MinCloseQty,
       CASE WHEN pk.MinCloseQty>0 AND c.PackedQty-ISNULL(x.OutQty,0)<pk.MinCloseQty THEN 1 ELSE 0 END AS IsPartial,
       CASE WHEN h.HandlingUnitStatus='SEALED' AND h.ShippedAtUtc IS NULL AND ml.LotType='FG'
                 AND c.PackedQty-ISNULL(x.OutQty,0)>0
                 AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent n WHERE n.HandlingUnitId=h.HandlingUnitId)=1
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim k WHERE k.HandlingUnitId=h.HandlingUnitId AND k.ClaimStatus<>'RELEASED')
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombineLine y JOIN MES.FVN_FgLotCombine g ON g.FgLotCombineId=y.FgLotCombineId
                                WHERE y.HandlingUnitId=h.HandlingUnitId AND g.Status='OPEN')
                 AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputCarton ct WHERE ct.HandlingUnitId=h.HandlingUnitId AND ct.ReceivedQty<ct.PlannedQty)
            THEN 1 ELSE 0 END AS IsFree
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY (SELECT SUM(e.Quantity) AS OutQty FROM MES.FVN_HandlingUnitMaterialEvent e
             WHERE e.HandlingUnitId=h.HandlingUnitId AND e.EventType IN('SPLIT_OUT','MERGE_OUT')) x
OUTER APPLY (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic
             WHERE ic.SiteCode=h.SiteCode AND ic.Code=c.PartNo) pk;
GO

/* ==================== 3. Vá Targets: bỏ dòng đã ghép bằng chứng từ HU khỏi nhu cầu ==================== */
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgCombine_Targets',N'P')),
            @Anchor nvarchar(400)=N'AND NOT EXISTS(SELECT 1 FROM MES.FVN_FgLotCombine g WHERE g.DeliverySessionLineId=l.DeliverySessionLineId AND g.Status<>''VOID'')',
            @Add nvarchar(400)=N'
              AND NOT EXISTS(SELECT 1 FROM MES.FVN_DeliveryLineHuMerge m WHERE m.DeliverySessionLineId=l.DeliverySessionLineId AND m.Status=''ACTIVE'') /* 312 */';
    IF @Def IS NULL THROW 62404,N'Không đọc được định nghĩa usp_FVN_FgCombine_Targets.',1;
    IF CHARINDEX(N'/* 312 */',@Def)>0 THROW 62405,N'usp_FVN_FgCombine_Targets đã được vá bởi 312.',1;
    IF LEN(@Def)-LEN(REPLACE(@Def,@Anchor,N''))<>LEN(@Anchor) THROW 62406,N'Không tìm thấy đúng một điểm neo trong usp_FVN_FgCombine_Targets (bản 304).',1;
    SET @Def=REPLACE(@Def,@Anchor,@Anchor+@Add);
    DECLARE @Hdr_Def int=PATINDEX(N'%CREATE%PROC%%',LEFT(@Def,400));
    IF @Hdr_Def>0 SET @Def=STUFF(@Def,@Hdr_Def,6,N'ALTER');
    ELSE IF PATINDEX(N'%ALTER%PROC%%',LEFT(@Def,400))=0 THROW 62530,N'Không xác định được CREATE/ALTER PROCEDURE của định nghĩa cần vá.',1;
    EXEC sys.sp_executesql @Def;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* ==================== 4. Chi tiết thùng của kế hoạch ghép (chỉ đọc) ==================== */
IF OBJECT_ID(N'MES.usp_FVN_Delivery_FgCombinePicks',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_FgCombinePicks AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_FgCombinePicks @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30)=(SELECT SiteCode FROM MES.FVN_DeliverySession WHERE DeliverySessionId=@DeliverySessionId);
    IF @Site IS NULL THROW 62407,N'Không tìm thấy phiên giao hàng.',1;

    CREATE TABLE #Lot(LineId bigint NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,LotNo nvarchar(120) NOT NULL,
                      NeedQty decimal(19,6) NOT NULL,FreeQty decimal(19,6) NOT NULL,PRIMARY KEY(LineId,MaterialLotId));
    CREATE TABLE #Target(LineId bigint NOT NULL PRIMARY KEY,PartNo nvarchar(100) NOT NULL,Mh nvarchar(100) NOT NULL,Chain nvarchar(1000) NOT NULL);
    CREATE TABLE #Pick(LineId bigint NOT NULL,MaterialLotId bigint NOT NULL,Seq int NOT NULL,HandlingUnitId bigint NULL,QrPayload nvarchar(120) NULL,
                       Eff decimal(19,6) NOT NULL,TakeQty decimal(19,6) NOT NULL,Action varchar(5) NOT NULL);
    EXEC MES.usp_FVN_FgCombine_Targets @DeliverySessionId=@DeliverySessionId;

    DECLARE @LineId bigint,@LotId bigint,@Free decimal(19,6);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT l.LineId,l.MaterialLotId,l.FreeQty FROM #Lot l JOIN #Target t ON t.LineId=l.LineId
        WHERE l.FreeQty>0 AND l.MaterialLotId>0 ORDER BY l.LineId,l.LotNo;
    OPEN c; FETCH NEXT FROM c INTO @LineId,@LotId,@Free;
    WHILE @@FETCH_STATUS=0
    BEGIN
        EXEC MES.usp_FVN_FgCombine_Pick @Site=@Site,@LineId=@LineId,@LotId=@LotId,@Need=@Free;
        FETCH NEXT FROM c INTO @LineId,@LotId,@Free;
    END;
    CLOSE c; DEALLOCATE c;
    /* LOT giả (THIẾU TỒN) của 304 (MaterialLotId âm): báo thiếu để không dòng nào bị bỏ sót. */
    INSERT #Pick(LineId,MaterialLotId,Seq,HandlingUnitId,QrPayload,Eff,TakeQty,Action)
    SELECT l.LineId,l.MaterialLotId,1,NULL,NULL,0,l.FreeQty,'SHORT' FROM #Lot l JOIN #Target t ON t.LineId=l.LineId WHERE l.MaterialLotId<0;

    SELECT t.LineId AS DeliverySessionLineId,t.Mh AS MH,t.Chain AS LG,t.PartNo,
           p.MaterialLotId,ISNULL(lt.LotNo,N'') AS LotNo,p.Seq,p.HandlingUnitId,p.QrPayload,p.Eff,p.TakeQty,p.Action,
           ISNULL(sc.ScannedQty,0) AS ScannedQty,
           (SELECT TOP (1) ic.MinCloseQty FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=@Site AND ic.Code=t.PartNo) AS PackQty
    FROM #Pick p
    JOIN #Target t ON t.LineId=p.LineId
    LEFT JOIN #Lot lt ON lt.LineId=p.LineId AND lt.MaterialLotId=p.MaterialLotId
    OUTER APPLY(SELECT SUM(x.NeedQty-x.FreeQty) AS ScannedQty FROM #Lot x WHERE x.LineId=t.LineId) sc
    ORDER BY t.LineId,lt.LotNo,p.Seq;
END;
GO

/* ==================== 5. Ghi nhận dòng giao đã ghép bằng chứng từ MERGE ==================== */
IF OBJECT_ID(N'MES.usp_FVN_Delivery_RecordHuMerge',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_RecordHuMerge AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_RecordHuMerge
    @DeliverySessionId uniqueidentifier,@DeliverySessionLineId bigint,@OperationId bigint,@Chain nvarchar(1000),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @DeliverySessionId IS NULL OR @DeliverySessionLineId IS NULL OR @OperationId IS NULL OR NULLIF(LTRIM(RTRIM(@Chain)),N'') IS NULL OR @ActorCode IS NULL
        THROW 62408,N'Phiên, dòng giao, chứng từ, chuỗi LOT và người thao tác là bắt buộc.',1;
    DECLARE @Site nvarchar(30)=(SELECT SiteCode FROM MES.FVN_DeliverySession WHERE DeliverySessionId=@DeliverySessionId);
    IF @Site IS NULL THROW 62409,N'Không tìm thấy phiên giao hàng.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_DeliverySessionLine WHERE DeliverySessionId=@DeliverySessionId AND DeliverySessionLineId=@DeliverySessionLineId)
        THROW 62410,N'Dòng giao không thuộc phiên.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId AND SiteCode=@Site AND OperationType='MERGE' AND OperationStatus='POSTED')
        THROW 62411,N'Chứng từ phải là MERGE đã ghi sổ (POSTED) cùng Site.',1;

    DECLARE @Hu bigint,@Qty decimal(19,6);
    SELECT @Hu=MIN(HandlingUnitId),@Qty=SUM(Quantity) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole='OUTPUT';
    IF (SELECT COUNT(DISTINCT HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole='OUTPUT')<>1
        THROW 62412,N'Chứng từ ghép phải có đúng một HU đầu ra.',1;

    IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryLineHuMerge WHERE OperationId=@OperationId)
    BEGIN
        SELECT * FROM MES.FVN_DeliveryLineHuMerge WHERE OperationId=@OperationId;
        RETURN;
    END;
    INSERT MES.FVN_DeliveryLineHuMerge(DeliverySessionId,DeliverySessionLineId,OperationId,OutputHandlingUnitId,Chain,TotalQty,CreatedBy)
    VALUES(@DeliverySessionId,@DeliverySessionLineId,@OperationId,@Hu,LEFT(@Chain,1000),@Qty,@ActorCode);
    SELECT * FROM MES.FVN_DeliveryLineHuMerge WHERE OperationId=@OperationId;
END;
GO
/* ==================== 6. Quét giao HU NHIỀU LOT: giữ chỗ từng LOT ==================== */
IF OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit
    @DeliverySessionId uniqueidentifier,
    @DeliverySessionLineId bigint,
    @QrPayload nvarchar(1000),
    @ScanQty decimal(19,6),
    @ScannedBy nvarchar(128),
    @ScannerStationCode nvarchar(100)=NULL,
    @DeliveryScanId bigint OUTPUT,
    @ParsedPartNo nvarchar(100)=NULL,
    @ParsedLotNo nvarchar(120)=NULL,
    @ParsedOrderNo nvarchar(100)=NULL,
    @Pairing varchar(20)=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @DeliverySessionId IS NULL OR @DeliverySessionLineId IS NULL OR NULLIF(LTRIM(RTRIM(@QrPayload)),N'') IS NULL
       OR @ScanQty IS NULL OR @ScanQty<=0 OR NULLIF(LTRIM(RTRIM(@ScannedBy)),N'') IS NULL
        THROW 62510,N'Phiên, dòng đơn, QR, số lượng dương và người quét là bắt buộc.',1;
    DECLARE @QrHash binary(32)=HASHBYTES('SHA2_256',CONVERT(varbinary(max),@QrPayload));
    DECLARE @Site nvarchar(30),@SessionStatus varchar(20),@Hu bigint,@HuSite nvarchar(30),@HuStatus varchar(16),@Uid uniqueidentifier,
            @Total decimal(19,6),@Lots int,@HuPart nvarchar(100),@Parts int,@LinePart nvarchar(100),@Required decimal(19,6),
            @Allocated decimal(19,6),@Shipped decimal(19,6),@Remaining decimal(19,6),@ExistingScan bigint,@ExistingQty decimal(19,6),
            @ExistingLine bigint,@RowsPicked int=0,@LotId bigint,@LotQty decimal(19,6),@Need decimal(19,6),@Pick decimal(19,6),
            @Loc nvarchar(100),@State varchar(16),@Avail decimal(19,6);
    BEGIN TRY
        BEGIN TRANSACTION;
        SELECT @Site=SiteCode,@SessionStatus=SessionStatus FROM MES.FVN_DeliverySession WITH(UPDLOCK,HOLDLOCK) WHERE DeliverySessionId=@DeliverySessionId;
        IF @Site IS NULL THROW 58321,N'Delivery session was not found.',1;
        IF @SessionStatus NOT IN('OPEN','PREPARING') THROW 58322,N'Delivery session is not open for scanning.',1;

        SET @Uid=TRY_CONVERT(uniqueidentifier,SUBSTRING(@QrPayload,8,36));
        IF LEFT(@QrPayload,7)<>N'FVN-HU:' OR @Uid IS NULL THROW 58340,N'Handling unit QR format is invalid.',1;
        SELECT @Hu=h.HandlingUnitId,@HuSite=h.SiteCode,@HuStatus=h.HandlingUnitStatus FROM MES.FVN_HandlingUnit h
        WHERE h.HandlingUnitUid=@Uid AND h.QrPayload=@QrPayload;
        IF @Hu IS NULL THROW 58341,N'Handling unit QR is not registered.',1;
        IF @HuSite<>@Site THROW 58342,N'Handling unit belongs to another Site.',1;
        IF @HuStatus<>'SEALED' THROW 58343,N'Only a SEALED handling unit can be scanned for delivery.',1;
        SELECT @Total=SUM(PackedQty),@Lots=COUNT(*),@Parts=COUNT(DISTINCT PartNo),@HuPart=MIN(PartNo) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@Hu;
        IF @Lots<2 THROW 62511,N'HU này không phải HU nhiều LOT; dùng usp_FVN_Delivery_ScanAndAllocate.',1;
        IF @Parts<>1 THROW 62512,N'HU nhiều LOT phải có đúng một mã hàng.',1;
        IF @ScanQty<>@Total THROW 58344,N'Scan quantity must equal the sealed container label quantity.',1;

        SELECT @ExistingScan=DeliveryScanId,@ExistingQty=ScanQty FROM MES.FVN_DeliveryScan WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId AND QrHash=@QrHash;
        IF @ExistingScan IS NOT NULL
        BEGIN
            SELECT @ExistingLine=DeliverySessionLineId FROM MES.FVN_DeliveryAllocation WHERE DeliverySessionId=@DeliverySessionId AND DeliveryScanId=@ExistingScan;
            IF ISNULL(@ExistingLine,-1)<>@DeliverySessionLineId OR ISNULL(@ExistingQty,-1)<>@ScanQty
                THROW 58326,N'This QR was already processed with a different order line or quantity.',1;
            SELECT @DeliveryScanId=@ExistingScan;
            COMMIT TRANSACTION;
            SELECT s.DeliveryScanId,s.ScanStatus,s.ScanQty,a.DeliveryAllocationId,a.MaterialLotId,a.LocationNo,a.StockState,a.AllocatedQty
            FROM MES.FVN_DeliveryScan s LEFT JOIN MES.FVN_DeliveryAllocation a ON a.DeliverySessionId=s.DeliverySessionId AND a.DeliveryScanId=s.DeliveryScanId
            WHERE s.DeliveryScanId=@ExistingScan ORDER BY a.DeliveryAllocationId;
            RETURN;
        END;

        SELECT @LinePart=NULLIF(LTRIM(RTRIM(FactoryPartNo)),N''),@Required=RequiredQty,@Allocated=AllocatedQty,@Shipped=ShippedQty
        FROM MES.FVN_DeliverySessionLine WITH(UPDLOCK,HOLDLOCK)
        WHERE DeliverySessionId=@DeliverySessionId AND DeliverySessionLineId=@DeliverySessionLineId AND LineStatus IN('OPEN','ALLOCATED','PARTIAL');
        IF @LinePart IS NULL THROW 58323,N'Order line not found, not active, or FactoryPartNo is not resolved.',1;
        IF @HuPart<>@LinePart THROW 58345,N'Handling unit PartNo does not match the selected delivery order line.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@Hu AND ClaimStatus<>'RELEASED')
            THROW 58346,N'This handling unit has already been claimed by another delivery scan/session.',1;
        SET @Remaining=@Required-@Allocated-@Shipped;
        IF @Remaining<=0 OR @ScanQty>@Remaining THROW 58324,N'Scan quantity exceeds the unallocated order-line quantity.',1;

        INSERT MES.FVN_DeliveryScan(DeliverySessionId,DeliverySessionLineId,QrHash,QrPayload,FactoryPartNo,ScanQty,ScanStatus,ScannerStationCode,ScannedBy,HandlingUnitId,ProductionLotCode)
        VALUES(@DeliverySessionId,@DeliverySessionLineId,@QrHash,@QrPayload,@LinePart,@ScanQty,'RECEIVED',NULLIF(@ScannerStationCode,N''),@ScannedBy,@Hu,NULL);
        SET @DeliveryScanId=SCOPE_IDENTITY();
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitDeliveryClaim WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@Hu AND ClaimStatus='RELEASED')
            UPDATE MES.FVN_HandlingUnitDeliveryClaim SET DeliverySessionId=@DeliverySessionId,DeliveryScanId=@DeliveryScanId,ClaimStatus='RESERVED',
                   ClaimedBy=@ScannedBy,ClaimedAtUtc=SYSUTCDATETIME(),ShippedAtUtc=NULL WHERE HandlingUnitId=@Hu AND ClaimStatus='RELEASED';
        ELSE
            INSERT MES.FVN_HandlingUnitDeliveryClaim(HandlingUnitId,DeliverySessionId,DeliveryScanId,ClaimStatus,ClaimedBy) VALUES(@Hu,@DeliverySessionId,@DeliveryScanId,'RESERVED',@ScannedBy);

        /* Giữ chỗ ĐÚNG số lượng từng LOT của HU (không dồn sang LOT khác). Khóa LOT theo thứ tự cố định. */
        DECLARE lotc CURSOR LOCAL FAST_FORWARD FOR SELECT MaterialLotId,PackedQty FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@Hu ORDER BY MaterialLotId;
        OPEN lotc; FETCH NEXT FROM lotc INTO @LotId,@LotQty;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @Need=@LotQty;
            DECLARE balc CURSOR LOCAL FAST_FORWARD FOR
                SELECT b.LocationNo,b.StockState FROM MES.FVN_InventoryBalance b WITH(UPDLOCK,HOLDLOCK)
                JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=b.SiteCode AND loc.LocationNo=b.LocationNo AND loc.IsActive=1
                WHERE b.SiteCode=@Site AND b.PartNo=@HuPart AND b.MaterialLotId=@LotId AND b.StockState IN('AVAILABLE','FG') AND b.OnHandQty>b.ReservedQty
                ORDER BY b.LocationNo,b.StockState;
            OPEN balc; FETCH NEXT FROM balc INTO @Loc,@State;
            WHILE @@FETCH_STATUS=0 AND @Need>0
            BEGIN
                SELECT @Avail=OnHandQty-ReservedQty FROM MES.FVN_InventoryBalance WITH(UPDLOCK,HOLDLOCK)
                WHERE SiteCode=@Site AND PartNo=@HuPart AND MaterialLotId=@LotId AND LocationNo=@Loc AND StockState=@State;
                IF @Avail>0
                BEGIN
                    SET @Pick=CASE WHEN @Avail>=@Need THEN @Need ELSE @Avail END;
                    UPDATE MES.FVN_InventoryBalance SET ReservedQty=ReservedQty+@Pick,UpdatedAtUtc=SYSUTCDATETIME()
                    WHERE SiteCode=@Site AND PartNo=@HuPart AND MaterialLotId=@LotId AND LocationNo=@Loc AND StockState=@State AND OnHandQty-ReservedQty>=@Pick;
                    IF @@ROWCOUNT=1
                    BEGIN
                        INSERT MES.FVN_DeliveryAllocation(DeliverySessionId,DeliverySessionLineId,DeliveryScanId,SiteCode,PartNo,MaterialLotId,LocationNo,StockState,AllocatedQty,AllocationStatus,CreatedBy)
                        VALUES(@DeliverySessionId,@DeliverySessionLineId,@DeliveryScanId,@Site,@HuPart,@LotId,@Loc,@State,@Pick,'ALLOCATED',@ScannedBy);
                        SET @Need-=@Pick; SET @RowsPicked+=1;
                    END;
                END;
                FETCH NEXT FROM balc INTO @Loc,@State;
            END;
            CLOSE balc; DEALLOCATE balc;
            IF @Need>0 THROW 58325,N'Canonical inventory is insufficient for a LOT of the multi-LOT handling unit; reservation rolled back.',1;
            FETCH NEXT FROM lotc INTO @LotId,@LotQty;
        END;
        CLOSE lotc; DEALLOCATE lotc;

        UPDATE MES.FVN_DeliveryScan SET ScanStatus='ALLOCATED',ValidationCode='OK',ValidationMessage=NULL WHERE DeliveryScanId=@DeliveryScanId;
        UPDATE MES.FVN_DeliverySessionLine SET AllocatedQty=AllocatedQty+@ScanQty,
               LineStatus=CASE WHEN AllocatedQty+@ScanQty>=RequiredQty THEN 'ALLOCATED' ELSE 'PARTIAL' END
        WHERE DeliverySessionId=@DeliverySessionId AND DeliverySessionLineId=@DeliverySessionLineId;
        UPDATE MES.FVN_DeliverySession SET SessionStatus='PREPARING' WHERE DeliverySessionId=@DeliverySessionId AND SessionStatus='OPEN';
        COMMIT TRANSACTION;
        SELECT @DeliveryScanId AS DeliveryScanId,'ALLOCATED' AS ScanStatus,@ScanQty AS ScanQty,@RowsPicked AS AllocationCount;
        SELECT DeliveryAllocationId,MaterialLotId,LocationNo,StockState,AllocatedQty FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND DeliveryScanId=@DeliveryScanId ORDER BY DeliveryAllocationId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','balc')>=0 CLOSE balc;
        IF CURSOR_STATUS('local','balc')>-3 DEALLOCATE balc;
        IF CURSOR_STATUS('local','lotc')>=0 CLOSE lotc;
        IF CURSOR_STATUS('local','lotc')>-3 DEALLOCATE lotc;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

/* ==================== 7+8. Vá tại chỗ: chuyển HU nhiều LOT sang thủ tục mới; trigger giao so với TỔNG nội dung HU ==================== */
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Scan nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')),
            @ScanAnchor nvarchar(200)=N'DECLARE @QrHash binary(32)=HASHBYTES(''SHA2_256'',CONVERT(varbinary(max),@QrPayload));',
            @Delegate nvarchar(max)=N'/* 312 */
    IF LEFT(@QrPayload,7)=N''FVN-HU:'' AND (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent mlc JOIN MES.FVN_HandlingUnit mlh ON mlh.HandlingUnitId=mlc.HandlingUnitId WHERE mlh.QrPayload=@QrPayload)>1
    BEGIN
        EXEC MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit @DeliverySessionId=@DeliverySessionId,@DeliverySessionLineId=@DeliverySessionLineId,
             @QrPayload=@QrPayload,@ScanQty=@ScanQty,@ScannedBy=@ScannedBy,@ScannerStationCode=@ScannerStationCode,
             @DeliveryScanId=@DeliveryScanId OUTPUT,@ParsedPartNo=@ParsedPartNo,@ParsedLotNo=@ParsedLotNo,@ParsedOrderNo=@ParsedOrderNo,@Pairing=@Pairing;
        RETURN;
    END;
    ';
    IF @Scan IS NULL THROW 62513,N'Không đọc được định nghĩa usp_FVN_Delivery_ScanAndAllocate.',1;
    IF CHARINDEX(N'/* 312 */',@Scan)>0 THROW 62514,N'usp_FVN_Delivery_ScanAndAllocate đã được vá bởi 312.',1;
    IF LEN(@Scan)-LEN(REPLACE(@Scan,@ScanAnchor,N''))<>LEN(@ScanAnchor) THROW 62515,N'Không tìm thấy đúng một điểm neo (DECLARE @QrHash ...) trong usp_FVN_Delivery_ScanAndAllocate.',1;
    SET @Scan=REPLACE(@Scan,@ScanAnchor,@Delegate+@ScanAnchor);
    DECLARE @Hdr_Scan int=PATINDEX(N'%CREATE%PROC%%',LEFT(@Scan,400));
    IF @Hdr_Scan>0 SET @Scan=STUFF(@Scan,@Hdr_Scan,6,N'ALTER');
    ELSE IF PATINDEX(N'%ALTER%PROC%%',LEFT(@Scan,400))=0 THROW 62531,N'Không xác định được CREATE/ALTER PROCEDURE của định nghĩa cần vá.',1;
    EXEC sys.sp_executesql @Scan;

    DECLARE @Trg nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'TR')),
            @A1 nvarchar(200)=N's.ScanQty<>c.PackedQty',
            @B1 nvarchar(300)=N's.ScanQty<>(SELECT SUM(c2.PackedQty) FROM MES.FVN_HandlingUnitContent c2 WHERE c2.HandlingUnitId=s.HandlingUnitId) /* 312 */',
            @A2 nvarchar(200)=N'a.AllocationStatus=''POSTED''),0)<>c.PackedQty',
            @B2 nvarchar(300)=N'a.AllocationStatus=''POSTED''),0)<>(SELECT SUM(c3.PackedQty) FROM MES.FVN_HandlingUnitContent c3 WHERE c3.HandlingUnitId=s.HandlingUnitId) /* 312 */';
    IF @Trg IS NULL THROW 62516,N'Không đọc được định nghĩa tr_FVN_DeliveryAllocation_HULifecycle (300).',1;
    IF CHARINDEX(N'/* 312 */',@Trg)>0 THROW 62517,N'Trigger đã được vá bởi 312.',1;
    IF LEN(@Trg)-LEN(REPLACE(@Trg,@A1,N''))<>LEN(@A1) OR LEN(@Trg)-LEN(REPLACE(@Trg,@A2,N''))<>LEN(@A2)
        THROW 62518,N'Không tìm thấy đúng một điểm neo 60071 / 60072 trong tr_FVN_DeliveryAllocation_HULifecycle.',1;
    SET @Trg=REPLACE(REPLACE(@Trg,@A1,@B1),@A2,@B2);
    DECLARE @Hdr_Trg int=PATINDEX(N'%CREATE%TRIGGER%%',LEFT(@Trg,400));
    IF @Hdr_Trg>0 SET @Trg=STUFF(@Trg,@Hdr_Trg,6,N'ALTER');
    ELSE IF PATINDEX(N'%ALTER%TRIGGER%%',LEFT(@Trg,400))=0 THROW 62532,N'Không xác định được CREATE/ALTER TRIGGER của định nghĩa cần vá.',1;
    EXEC sys.sp_executesql @Trg;
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('312',N'WP5 delivery: FG combine picks, line->HU merge link, Targets patch, IsFree single-lot, multi-LOT HU delivery scan');
GO
