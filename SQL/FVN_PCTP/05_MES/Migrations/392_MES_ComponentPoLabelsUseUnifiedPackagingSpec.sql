/* 392 - Cutover PO linh kiện sang master đóng gói thống nhất FVN v3.
   - Component PO chỉ resolve MES.FVN_PackagingSpec (LabelCategory=COMPONENT); không còn đọc MES.FVN_ComponentPackSpec.
   - UnitsPerCarton là bắt buộc; CartonsPerPallet/MaxCloseQty là tùy chọn và không ảnh hưởng việc phát hành CARTON.
   - Ghi PackageSpecCode/Version vào QR snapshot để truy vết quy cách đã dùng lúc phát hành.
   - Không thay đổi dữ liệu PO/LOT hiện hữu; idempotent theo PlanKey/LabelId hiện tại.
   Yêu cầu 381, 384, 385. Chạy sau 391. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67400,N'Migration 392 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='381')
    THROW 67401,N'Cần migration 381 trước 392.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='384')
    THROW 67402,N'Cần migration 384 trước 392.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='385')
    THROW 67403,N'Cần migration 385 backfill PackagingSpec trước 392.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='391')
    THROW 67406,N'Cần migration 391 trước 392 để đồng bộ chính sách pallet tùy chọn.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='387')
    THROW 67407,N'Cần migration 387 để truy vấn danh sách tem PO phục vụ in.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='388')
    THROW 67408,N'Cần migration 388 để in đủ Maker và ngày phát hành LOT trên tem PO.',1;
IF OBJECT_ID(N'MES.FVN_PackagingSpec',N'U') IS NULL
    THROW 67404,N'Thiếu MES.FVN_PackagingSpec.',1;
GO

/* Không cutover nếu còn quy cách linh kiện active chưa được backfill sang master chuẩn.
   Pallet fields không nằm trong điều kiện này: NULL là hợp lệ, CARTON vẫn phát hành bình thường. */
IF EXISTS
(
    SELECT 1
    FROM MES.FVN_ComponentPackSpec c
    WHERE c.IsActive=1 AND c.PackQty>0
      AND NOT EXISTS
      (
          SELECT 1
          FROM MES.FVN_PackagingSpec p
          WHERE p.SiteCode=c.SiteCode
            AND p.PartNo=c.PartNo
            AND p.LabelCategory='COMPONENT'
            AND p.SupplierCode=ISNULL(c.SupplierCode,N'')
            AND p.IsActive=1
            AND p.UnitsPerCarton>0
            AND p.UnitsPerCarton=ROUND(p.UnitsPerCarton,3)
            AND p.EffectiveFromUtc<=SYSUTCDATETIME()
            AND (p.EffectiveToUtc IS NULL OR p.EffectiveToUtc>SYSUTCDATETIME())
      )
)
    THROW 67405,N'Có quy cách linh kiện active chưa được backfill vào MES.FVN_PackagingSpec. Chạy đối soát migration 385 trước; không được fallback sang bảng cũ.',1;
GO

/* Core chỉ đọc master FVN_PackagingSpec. Không kiểm tra CartonsPerPallet hoặc MaxCloseQty. */
ALTER PROCEDURE MES.usp_FVN_ComponentPoLine_LabelPlanCore
    @PurchaseOrderLineId bigint,
    @SupplierId5 char(5),
    @LotIssueDate date
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Site nvarchar(30),@Part nvarchar(100),@Supplier nvarchar(60),
            @OrderQty decimal(18,3),@Short decimal(18,3),@Pack decimal(18,3),
            @PackageSpecCode nvarchar(40),@PackageSpecVersion nvarchar(40);

    SELECT @Site=l.SiteCode,@Part=l.PartNo,@OrderQty=l.OrderQty,
           @Short=ISNULL(l.ShortClosedQty,0),@Supplier=po.SupplierCode
    FROM MES.FVN_ComponentPurchaseOrderLine l
    JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
    WHERE l.PurchaseOrderLineId=@PurchaseOrderLineId;

    IF @Site IS NULL THROW 66510,N'Không tìm thấy dòng PO.',1;

    DECLARE @Remaining decimal(18,3)=@OrderQty-@Short-ISNULL
    (
        (SELECT SUM(IssuedQty)
         FROM MES.FVN_ComponentLot
         WHERE PurchaseOrderLineId=@PurchaseOrderLineId AND Status<>'CANCELLED'),0
    );
    IF @Remaining<=0 RETURN;

    SELECT TOP(1) @Pack=CONVERT(decimal(18,3),s.UnitsPerCarton),
                   @PackageSpecCode=s.SpecCode,@PackageSpecVersion=s.SpecVersion
    FROM MES.FVN_PackagingSpec s
    WHERE s.SiteCode=@Site
      AND s.PartNo=@Part
      AND s.LabelCategory='COMPONENT'
      AND s.IsActive=1
      AND s.SupplierCode IN(ISNULL(@Supplier,N''),N'')
      AND s.EffectiveFromUtc<=SYSUTCDATETIME()
      AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME())
    ORDER BY CASE WHEN s.SupplierCode=ISNULL(@Supplier,N'') AND s.SupplierCode<>N'' THEN 2 ELSE 0 END DESC,
             s.EffectiveFromUtc DESC,s.PackagingSpecId DESC;

    IF @Pack IS NULL OR @Pack<=0
        THROW 67410,N'Không tìm thấy MES.FVN_PackagingSpec hiệu lực/hợp lệ cho Site/PartNo/Supplier. UnitsPerCarton bắt buộc và tối đa 3 chữ số thập phân; CartonsPerPallet không bắt buộc.',1;

    DECLARE @Count int=CONVERT(int,CEILING(@Remaining/@Pack));
    IF @Count>5000 THROW 66512,N'Quy cách đóng gói quá nhỏ so với số lượng cần in: vượt 5000 tem cho một dòng.',1;

    DECLARE @ItemId5 char(5);
    EXEC MES.usp_FVN_AllocateItemId5 @SiteCode=@Site,@PartNo=@Part,@ItemId5=@ItemId5 OUTPUT;
    DECLARE @BaseLot nvarchar(120)=CONVERT(char(6),@LotIssueDate,12)+@SupplierId5+@ItemId5;
    DECLARE @Used int=(SELECT COUNT(*) FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId=@PurchaseOrderLineId);
    DECLARE @K int=1;
    WHILE @K<=@Count
    BEGIN
        INSERT #Plan(PurchaseOrderLineId,Seq,TemOrdinal,LotNo,Qty,PackageSpecCode,PackageSpecVersion)
        VALUES(@PurchaseOrderLineId,@K,@Used+@K,@BaseLot,
               CASE WHEN @K<@Count THEN @Pack ELSE @Remaining-@Pack*(@Count-1) END,
               @PackageSpecCode,@PackageSpecVersion);
        SET @K+=1;
    END;
END;
GO

/* Bổ sung snapshot quy cách vào result set mà không thay đổi schema TVP hay #Plan. */
ALTER PROCEDURE MES.usp_FVN_ComponentPO_PlanLabels
    @PurchaseOrderId bigint,
    @ActorCode nvarchar(128),
    @LotIssueDate date=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId<=0 OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 66520,N'PurchaseOrderId và ActorCode là bắt buộc.',1;
    SET @LotIssueDate=ISNULL(@LotIssueDate,CONVERT(date,GETDATE()));

    DECLARE @Status varchar(20),@Supplier nvarchar(60),@Site nvarchar(30);
    SELECT @Status=Status,@Supplier=SupplierCode,@Site=SiteCode
    FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId=@PurchaseOrderId;
    IF @Status IS NULL THROW 66521,N'Không tìm thấy PO.',1;
    IF @Status NOT IN('RELEASED','PARTIALLY_RECEIVED')
        THROW 66522,N'Chỉ PO đã phát hành (RELEASED/PARTIALLY_RECEIVED) mới in tem.',1;

    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    CREATE TABLE #Plan
    (
        PurchaseOrderLineId bigint NOT NULL,
        Seq int NOT NULL,
        TemOrdinal int NOT NULL,
        LotNo nvarchar(120) NOT NULL,
        Qty decimal(18,3) NOT NULL,
        PackageSpecCode nvarchar(40) NOT NULL,
        PackageSpecVersion nvarchar(40) NOT NULL
    );
    BEGIN TRY
        IF @own=1 BEGIN TRANSACTION;
        DECLARE @Sup5 char(5),@Line bigint;
        EXEC MES.usp_FVN_AllocateSupplierId5 @SupplierCode=@Supplier,@SupplierId5=@Sup5 OUTPUT;
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR
            SELECT PurchaseOrderLineId
            FROM MES.FVN_ComponentPurchaseOrderLine
            WHERE PurchaseOrderId=@PurchaseOrderId
            ORDER BY [LineNo];
        OPEN c;
        FETCH NEXT FROM c INTO @Line;
        WHILE @@FETCH_STATUS=0
        BEGIN
            EXEC MES.usp_FVN_ComponentPoLine_LabelPlanCore
                @PurchaseOrderLineId=@Line,@SupplierId5=@Sup5,@LotIssueDate=@LotIssueDate;
            FETCH NEXT FROM c INTO @Line;
        END;
        CLOSE c; DEALLOCATE c;

        CREATE TABLE #Out(PurchaseOrderLineId bigint,Seq int,PlanKey nvarchar(180),LabelId varchar(36));
        DECLARE @L bigint,@S int,@O int,@Key nvarchar(180),@Id varchar(36);
        DECLARE d CURSOR LOCAL FAST_FORWARD FOR
            SELECT PurchaseOrderLineId,Seq,TemOrdinal FROM #Plan ORDER BY PurchaseOrderLineId,Seq;
        OPEN d;
        FETCH NEXT FROM d INTO @L,@S,@O;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @Key=N'COMPPO-LINE:'+CONVERT(nvarchar(20),@L)+N':'+CONVERT(nvarchar(10),@O);
            EXEC MES.usp_FVN_Label_Allocate
                @SiteCode=@Site,@LabelCategory='COMPONENT',@LabelType='CARTON',
                @IdempotencyKey=@Key,@ActorCode=@ActorCode,@LabelId=@Id OUTPUT;
            INSERT #Out VALUES(@L,@S,@Key,@Id);
            FETCH NEXT FROM d INTO @L,@S,@O;
        END;
        CLOSE d; DEALLOCATE d;
        IF @own=1 COMMIT TRANSACTION;

        SELECT p.PurchaseOrderLineId,l.[LineNo],p.Seq,p.TemOrdinal AS TemNo,
               o.PlanKey,o.LabelId,@Site AS SiteCode,l.PartNo,p.LotNo,p.Qty,
               ISNULL(NULLIF(LTRIM(RTRIM(l.UnitCode)),N''),N'PCS') AS Uom,
               @Supplier AS SupplierCode,@LotIssueDate AS LotIssueDate,
               p.PackageSpecCode,p.PackageSpecVersion
        FROM #Plan p
        JOIN #Out o ON o.PurchaseOrderLineId=p.PurchaseOrderLineId AND o.Seq=p.Seq
        JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=p.PurchaseOrderLineId
        ORDER BY l.[LineNo],p.Seq;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','c')>=0 CLOSE c;
        IF CURSOR_STATUS('local','c')>-3 DEALLOCATE c;
        IF CURSOR_STATUS('local','d')>=0 CLOSE d;
        IF CURSOR_STATUS('local','d')>-3 DEALLOCATE d;
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPoLine_LabelPlanCore TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentPO_PlanLabels TO MES_Operator;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='392')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('392',N'Component PO label planning cutover to unified FVN_PackagingSpec; pallet spec optional; QR spec snapshot');
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='392';
GO
