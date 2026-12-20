/* 378 - Writer HU theo chuẩn tem duy nhất: LabelId + QR FVN v3 do C# phát hành, SQL chỉ KIỂM và LƯU (UNIFIED_LABEL_STANDARD §4, §11.3).
   Sau 374 (LabelId), 375/377 (độ rộng), 376 (cổng cutover). Không còn writer nào TỰ DỰNG QR trong SQL.
   1. MES.usp_FVN_HandlingUnit_Create: thêm @LabelId (bắt buộc); @QrPayload là INPUT/OUTPUT (QR v3); bỏ @MaterialLotId, không gọi
      usp_FVN_HandlingUnit_AllocateQr / Tem_NextTemNo / BuildTemQr, không còn "FVN-HU:<GUID>".
   2. MES.usp_FVN_HandlingUnitOperation_CreateOutput: thêm @LabelId (bắt buộc), @QrPayload INPUT/OUTPUT (QR v3); INSERT HU kèm LabelId;
      nhánh idempotent (đã có HU cho OperationId+LineNo) trả HU cũ, không dùng nhãn mới. Giữ nguyên toàn bộ kiểm tra LOT/ProductionLotCode của 300.
      MergedLotCode (350) không còn được ghi.
   3. Chỉ ĐỌC: liệt kê module SQL còn gọi hai writer cũ theo chữ ký cũ hoặc còn literal QR cũ => danh sách việc cho các writer khác
      (vd ProductionOutput_PackageBuild phải nhận danh sách LabelId/QR đã phát hành). Việc xóa kiến trúc cũ nằm ở 379 (fail-closed).
   Sao lưu định nghĩa cũ vào MES.FVN_Writer378Backup (Rollback/378_ROLLBACK.sql khôi phục).
   SQL Server 2016 RTM, không CREATE OR ALTER, chạy lại được. Yêu cầu 374, 376, 377. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66400,N'Migration 378 chỉ chạy trong FVN_PCTP.',1;
IF (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN('374','376','377'))<>3
    THROW 66409,N'Cần migrations 374, 376 và 377 trước 378.',1;
IF OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN') IS NULL THROW 66408,N'Thiếu MES.ufn_FVN_QrV3Check (376).',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P') IS NULL
    THROW 66407,N'Thiếu usp_FVN_HandlingUnit_Create hoặc usp_FVN_HandlingUnitOperation_CreateOutput.',1;
GO
IF OBJECT_ID(N'MES.FVN_Writer378Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_Writer378Backup
    (
        ObjectName nvarchar(300) NOT NULL CONSTRAINT PK_FVN_Writer378Backup PRIMARY KEY,
        DefinitionBefore nvarchar(max) NOT NULL,
        SavedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_Writer378Backup_At DEFAULT SYSUTCDATETIME()
    );
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_Writer378Backup WHERE ObjectName=N'MES.usp_FVN_HandlingUnit_Create')
    INSERT MES.FVN_Writer378Backup(ObjectName,DefinitionBefore)
    SELECT N'MES.usp_FVN_HandlingUnit_Create',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P'));
IF NOT EXISTS(SELECT 1 FROM MES.FVN_Writer378Backup WHERE ObjectName=N'MES.usp_FVN_HandlingUnitOperation_CreateOutput')
    INSERT MES.FVN_Writer378Backup(ObjectName,DefinitionBefore)
    SELECT N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',N'P'));
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Create
    @SiteCode nvarchar(30),@HandlingUnitType varchar(16)='BOX',@CreatedBy nvarchar(128),
    @LabelId varchar(36),@HandlingUnitId bigint OUTPUT,@QrPayload nvarchar(850) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @CreatedBy=NULLIF(LTRIM(RTRIM(@CreatedBy)),N'');
    SET @HandlingUnitType=UPPER(LTRIM(RTRIM(ISNULL(@HandlingUnitType,'BOX'))));
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');       /* vào: QR v3 do C# FvnLabelIssuer dựng; ra: cùng giá trị */
    IF @SiteCode=N'' OR @CreatedBy IS NULL OR @HandlingUnitType NOT IN('BOX','PALLET','RETURNABLE')
        THROW 55553,N'Site, user or container type is invalid.',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 55554,N'Site is inactive.',1;
    IF @LabelId IS NULL OR @QrPayload IS NULL OR MES.ufn_FVN_QrV3Check(@QrPayload,@LabelId)=0
        THROW 66401,N'Cần @LabelId (usp_FVN_Label_Allocate) và @QrPayload dạng QR FVN v3 mang đúng LabelId đó (UNIFIED_LABEL_STANDARD §4).',1;
    DECLARE @LblSite nvarchar(30),@LblType varchar(8);
    SELECT @LblSite=SiteCode,@LblType=LabelType FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId;
    IF @LblSite IS NULL THROW 66402,N'LabelId chưa được cấp qua usp_FVN_Label_Allocate.',1;
    IF @LblSite<>@SiteCode THROW 66403,N'LabelId thuộc Site khác.',1;
    IF @LblType<>CASE WHEN @HandlingUnitType='PALLET' THEN 'PALLET' ELSE 'CARTON' END
        THROW 66404,N'Loại LabelId (CARTON/PALLET) không khớp loại HU.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId=@LabelId)
        THROW 66405,N'LabelId đã gắn HU khác: mỗi lần phát hành tem chỉ có một HU.',1;
    DECLARE @Uid uniqueidentifier=NEWID(),@Code nvarchar(80);
    SET @Code=N'HU-'+REPLACE(CONVERT(nvarchar(36),@Uid),N'-',N'');
    INSERT MES.FVN_HandlingUnit(HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,CreatedBy)
    VALUES(@Uid,@SiteCode,@Code,@QrPayload,@LabelId,@HandlingUnitType,@CreatedBy);
    SET @HandlingUnitId=SCOPE_IDENTITY();
    SELECT @HandlingUnitId HandlingUnitId,@Code ContainerCode,@QrPayload QrPayload,@LabelId LabelId,'OPEN' HandlingUnitStatus;
END;
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput
    @OperationId bigint,@LineNo int,@MaterialLotId bigint,@Quantity decimal(19,6),
    @ActorCode nvarchar(128),@LabelTemplateCode nvarchar(80),@LabelTemplateVersion nvarchar(40),
    @LabelId varchar(36),@HandlingUnitId bigint OUTPUT,@QrPayload nvarchar(850) OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @HandlingUnitId=NULL; SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    DECLARE @IssuedQr nvarchar(850)=@QrPayload;      /* QR v3 do C# FvnLabelIssuer dựng; SQL chỉ kiểm và lưu */
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    IF @OperationId IS NULL OR @OperationId<=0 OR @LineNo IS NULL OR @LineNo<=0
       OR @MaterialLotId IS NULL OR @MaterialLotId<=0 OR @Quantity IS NULL OR @Quantity<=0
       OR @ActorCode IS NULL OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
        THROW 60030,N'Thông tin tạo HU đầu ra không hợp lệ.',1;
    IF @LabelId IS NULL OR @IssuedQr IS NULL OR MES.ufn_FVN_QrV3Check(@IssuedQr,@LabelId)=0
        THROW 66410,N'Cần @LabelId (usp_FVN_Label_Allocate) và @QrPayload dạng QR FVN v3 mang đúng LabelId đó (UNIFIED_LABEL_STANDARD §4).',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@OpStatus varchar(12),@Part nvarchar(100),@LotSite nvarchar(30),
                @LotNo nvarchar(120),@LotType varchar(12),@RegisteredBusinessCode nvarchar(120),@BusinessCode nvarchar(120),
                @Uid uniqueidentifier,@ContainerCode nvarchar(80),@Life varchar(24),@PrintKey nvarchar(180);
        SELECT @Site=SiteCode,@OpStatus=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60031,N'Không tìm thấy chứng từ HU.',1;
        IF @OpStatus<>'DRAFT' THROW 60032,N'Chỉ tạo HU đầu ra cho chứng từ DRAFT.',1;
        DECLARE @LblSite nvarchar(30),@LblType varchar(8);
        SELECT @LblSite=SiteCode,@LblType=LabelType FROM MES.FVN_LabelIdentity WHERE LabelId=@LabelId;
        IF @LblSite IS NULL OR @LblSite<>@Site THROW 66411,N'LabelId chưa được cấp hoặc thuộc Site khác chứng từ.',1;
        IF @LblType<>'CARTON' THROW 66412,N'HU đầu ra của chứng từ phải dùng LabelId loại CARTON.',1;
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
        SET @QrPayload=@IssuedQr;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId=@LabelId)
            THROW 66413,N'LabelId đã gắn HU khác: mỗi lần phát hành tem chỉ có một HU.',1;
        INSERT MES.FVN_HandlingUnit
            (HandlingUnitUid,SiteCode,ContainerCode,QrPayload,LabelId,HandlingUnitType,HandlingUnitStatus,
             CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@Uid,@Site,@ContainerCode,@QrPayload,@LabelId,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='378')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('378',N'FVN v3 writers: LabelId + issued QR (HandlingUnit_Create, CreateOutput)');
GO
/* ---------- 3. Chỉ đọc: việc còn lại của các writer/reader khác ---------- */
SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ModuleName,o.type_desc AS ModuleType,
       CASE WHEN m.definition LIKE N'%usp_FVN_HandlingUnit_Create%' THEN 1 ELSE 0 END AS CallsHandlingUnitCreate,
       CASE WHEN m.definition LIKE N'%usp_FVN_HandlingUnitOperation_CreateOutput%' THEN 1 ELSE 0 END AS CallsCreateOutput,
       CASE WHEN m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNFG|%' OR m.definition LIKE N'%FVNWIP|%' THEN 1 ELSE 0 END AS HasLegacyQrLiteral
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
WHERE o.is_ms_shipped=0
  AND o.name NOT IN(N'usp_FVN_HandlingUnit_Create',N'usp_FVN_HandlingUnitOperation_CreateOutput',N'usp_FVN_QrCutover_Readiness',N'usp_FVN_QrCutover_SetEnforcement')
  AND (m.definition LIKE N'%usp_FVN_HandlingUnit_Create%' OR m.definition LIKE N'%usp_FVN_HandlingUnitOperation_CreateOutput%'
       OR m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNFG|%' OR m.definition LIKE N'%FVNWIP|%')
ORDER BY ModuleName;
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='378';
GO
