/*
 Migration 347 - forward repair: MES.usp_FVN_HandlingUnitOperation_CreateOutput.
 Triệu chứng: tách tem / tạo HU đầu ra báo
   "Procedure usp_FVN_HandlingUnitOperation_CreateOutput has no parameters and arguments were supplied."
 Nguyên nhân: DB còn proc rỗng "AS RETURN 0" do migration 300 chạy dở (bước CREATE stub đã chạy, ALTER thì chưa).
 Script chỉ ALTER lại proc đúng định nghĩa của migration 300; không đụng dữ liệu, tồn kho, HU, lifecycle.
 Chạy lại nhiều lần an toàn (idempotent). Chạy Diagnostics/347_STUB_PROCEDURE_CHECK_READONLY.sql trước/sau để đối chiếu.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 64700,N'Migration 347 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
    THROW 64701,N'Cần migration 300 (ledger) trước migration 347.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_LotCodeRegistration',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_LabelPrintRequest',N'P') IS NULL
    THROW 64702,N'Thiếu bảng/proc nền của HU Operation; dừng trước khi thay đổi.',1;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput
    @OperationId bigint,@LineNo int,@MaterialLotId bigint,@Quantity decimal(19,6),
    @ActorCode nvarchar(128),@LabelTemplateCode nvarchar(80),@LabelTemplateVersion nvarchar(40),
    @HandlingUnitId bigint OUTPUT,@QrPayload nvarchar(120) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @HandlingUnitId=NULL; SET @QrPayload=NULL;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    IF @OperationId IS NULL OR @OperationId<=0 OR @LineNo IS NULL OR @LineNo<=0
       OR @MaterialLotId IS NULL OR @MaterialLotId<=0 OR @Quantity IS NULL OR @Quantity<=0
       OR @ActorCode IS NULL OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
        THROW 60030,N'Thông tin tạo HU đầu ra không hợp lệ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@OpStatus varchar(12),@Part nvarchar(100),@LotSite nvarchar(30),
                @LotNo nvarchar(120),@LotType varchar(12),@RegisteredBusinessCode nvarchar(120),@BusinessCode nvarchar(120),
                @Uid uniqueidentifier,@ContainerCode nvarchar(80),@Life varchar(24),@PrintKey nvarchar(180);
        SELECT @Site=SiteCode,@OpStatus=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60031,N'Không tìm thấy chứng từ HU.',1;
        IF @OpStatus<>'DRAFT' THROW 60032,N'Chỉ tạo HU đầu ra cho chứng từ DRAFT.',1;
        SELECT @LotSite=SiteCode,@Part=PartNo,@LotNo=LotNo,@LotType=LotType
        FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId;
        IF @LotSite<>@Site OR @Part IS NULL THROW 60033,N'MaterialLot không thuộc Site của chứng từ.',1;
        SELECT @RegisteredBusinessCode=ProductionLotCode
        FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
        IF @LotType='FG' AND @RegisteredBusinessCode IS NULL
            THROW 60034,N'FG LOT chưa đăng ký ProductionLotCode; không thể phát hành tem HU.',1;
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
            WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE' AND l.MaterialLotId=@MaterialLotId
            GROUP BY l.MaterialLotId
            HAVING COUNT(DISTINCT ISNULL(c.ProductionLotCode,N''))>1
        )
            THROW 60035,N'Các HU nguồn cùng LOT có ProductionLotCode không thống nhất.',1;
        IF @LotType='FG' AND EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
            WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE' AND l.MaterialLotId=@MaterialLotId
              AND ISNULL(c.ProductionLotCode,N'')<>ISNULL(@RegisteredBusinessCode,N'')
        )
            THROW 60036,N'ProductionLotCode trên HU nguồn không khớp đăng ký LOT FG.',1;
        SELECT @BusinessCode=CASE WHEN @LotType='FG' THEN @RegisteredBusinessCode
                                  ELSE COALESCE(MAX(c.ProductionLotCode),@RegisteredBusinessCode) END
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
        WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE' AND l.MaterialLotId=@MaterialLotId;
        SELECT @HandlingUnitId=l.HandlingUnitId,@QrPayload=h.QrPayload
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
        WHERE l.OperationId=@OperationId AND l.[LineNo]=@LineNo AND l.LineRole='OUTPUT'
          AND l.MaterialLotId=@MaterialLotId AND l.PartNo=@Part AND l.Quantity=@Quantity;
        IF @HandlingUnitId IS NOT NULL
        BEGIN
            COMMIT;
            SELECT @HandlingUnitId AS HandlingUnitId,@QrPayload AS QrPayload;
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo)
            THROW 60035,N'LineNo đã tồn tại nhưng không khớp HU đầu ra yêu cầu.',1;
        SET @Uid=NEWID();
        SET @ContainerCode=N'HU-'+REPLACE(CONVERT(nvarchar(36),@Uid),N'-',N'');
        SET @QrPayload=N'FVN-HU:'+CONVERT(nvarchar(36),@Uid);
        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,
             CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Uid,@Site,@ContainerCode,@QrPayload,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
        SET @HandlingUnitId=CONVERT(bigint,SCOPE_IDENTITY());
        INSERT MES.FVN_HandlingUnitContent
            (HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HandlingUnitId,@MaterialLotId,@Part,@LotNo,@BusinessCode,@Quantity,@ActorCode);
        SELECT @Life=LifecycleState FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HandlingUnitId;
        IF ISNULL(@Life,'')<>'CREATED'
            THROW 60036,N'HU mới phải được trigger baseline ghi nhận ở lifecycle CREATED.',1;
        INSERT MES.FVN_HandlingUnitOperationLine
            (OperationId,[LineNo],LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity,AddedBy)
        VALUES(@OperationId,@LineNo,'OUTPUT',@HandlingUnitId,@MaterialLotId,@Part,@Quantity,@ActorCode);
        SET @PrintKey=N'M300-HU-ORIGINAL-'+CONVERT(nvarchar(20),@OperationId)+N'-'+CONVERT(nvarchar(12),@LineNo);
        EXEC MES.usp_FVN_HandlingUnit_LabelPrintRequest
            @QrPayload=@QrPayload,@PrintPurpose='ORIGINAL',
            @LabelTemplateCode=@LabelTemplateCode,@LabelTemplateVersion=@LabelTemplateVersion,
            @CopyCount=1,@RequestedBy=@ActorCode,@IdempotencyKey=@PrintKey;
        COMMIT;
        SELECT @HandlingUnitId AS HandlingUnitId,@ContainerCode AS ContainerCode,@QrPayload AS QrPayload,
               @Part AS PartNo,@LotNo AS InternalLotNo,@Quantity AS PackedQty,'SEALED' AS HandlingUnitStatus;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO
IF NOT EXISTS(SELECT 1 FROM sys.parameters
              WHERE object_id=OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') AND name=N'@LabelTemplateVersion')
    THROW 64703,N'CreateOutput vẫn chưa có tham số sau khi ALTER; kiểm tra lỗi biên dịch ở batch trên.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='347')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('347',N'Forward repair usp_FVN_HandlingUnitOperation_CreateOutput stub');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='347';
GO
