/*
 Migration 308 (WP2 core): nền cho HU NHIỀU LOT, mặc định TẮT (MULTILOT_HU_MODE = BLOCK) nên hành vi hiện tại không đổi.

 Quyết định nghiệp vụ đã chốt: ghép khác LOT = HU nhiều LOT; tách/ghép luôn ra HU mới, QR mới; tem nguồn RETIRED.
 Việc làm ở đây (chỉ phần đã đọc đủ định nghĩa trong repo):
  1. Cờ MES.FVN_HandlingUnitFeatureFlag 'MULTILOT_HU_MODE' ('BLOCK' | 'ALLOW'), mặc định BLOCK.
  2. Thay UQ_FVN_HandlingUnitContent_OneLot (UNIQUE(HandlingUnitId)) bằng UQ_FVN_HandlingUnitContent_HuLot (UNIQUE(HandlingUnitId, MaterialLotId)).
     Trigger tr_FVN_HUContent_Guard chỉ cho HU có >1 dòng nội dung khi cờ = ALLOW (ở BLOCK: vẫn lỗi 59714 như cũ). Vẫn một PartNo/HU.
  3. usp_FVN_HandlingUnitOperation_AddLine đọc đúng dòng nội dung của LOT được yêu cầu (trước đây phép gán vô hướng lấy dòng cuối).
  4. usp_FVN_HandlingUnitOperation_AddOutputLot: thêm LOT thứ 2, 3... vào HU đầu ra của chứng từ DRAFT (CreateOutput vẫn tạo HU + LOT đầu).
     Post / trigger chứng từ (297) đã cân bằng THEO TỪNG LOT và bắt buộc nguồn chuyển hết mọi LOT nên không cần sửa.
  5. Sổ đăng ký reader: MES.FVN_HandlingUnitMultiLotReader (A/B/C trong docs/HU_MULTILOT_READER_CATALOGUE.md). Trạng thái GUARDED/REVIEW
     chặn việc bật ALLOW. usp_FVN_HandlingUnit_SetMultiLotMode('ALLOW') chỉ chạy khi Phase 1 đã ACTIVE và mọi reader là MULTILOT_READY / NOT_USED.
     usp_FVN_HandlingUnit_MultiLotReaderSet ghi kết quả rà soát (bắt buộc có Evidence).
 CHƯA làm (cần định nghĩa thật trên DB, xem WP2b): ghi sổ xuất / tiêu thụ / nhận WIP / giao theo từng LOT cho HU nhiều LOT. Các thủ tục đó đang
 bị 307 chặn (lỗi 60710) nên HU nhiều LOT không thể bị ghi sai; vì vậy ALLOW bị khóa cho tới khi từng reader được nâng cấp và đánh dấu READY.
 THROW 60800-60899. SQL Server 2016 RTM (không CREATE OR ALTER). Chưa chạy thử trên SQL Server. Rollback: Rollback/308_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60800,N'Migration 308 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300') THROW 60801,N'Cần migration 300.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='307') THROW 60802,N'Cần migration 307 (guard reader HU nhiều LOT) trước 308.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308') THROW 60803,N'Migration 308 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 60804,N'Thiếu bảng cờ / điều khiển Phase 1 (298, 300).',1;
GO

/* 1+2. Cờ, ràng buộc và trigger nội dung HU */
BEGIN TRY
    BEGIN TRANSACTION;

    IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HUFeatureFlag_Mode' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag'))
        ALTER TABLE MES.FVN_HandlingUnitFeatureFlag DROP CONSTRAINT CK_FVN_HUFeatureFlag_Mode;
    IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HUFeatureFlag_Value' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag'))
        ALTER TABLE MES.FVN_HandlingUnitFeatureFlag ADD CONSTRAINT CK_FVN_HUFeatureFlag_Value CHECK
            ((FlagCode='LEGACY_HU_TRANSFORM_MODE' AND FlagValue IN('OFF','WARN','BLOCK'))
          OR (FlagCode='MULTILOT_HU_MODE' AND FlagValue IN('BLOCK','ALLOW'))
          OR FlagCode NOT IN('LEGACY_HU_TRANSFORM_MODE','MULTILOT_HU_MODE'));
    /* Các thủ tục AddLine/AddOutputLot ghi AddedBy; cột này do 300 thêm, đảm bảo có trước khi tạo thủ tục. */
    IF COL_LENGTH(N'MES.FVN_HandlingUnitOperationLine',N'AddedBy') IS NULL
        ALTER TABLE MES.FVN_HandlingUnitOperationLine ADD AddedBy nvarchar(128) NULL;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE')
        INSERT MES.FVN_HandlingUnitFeatureFlag(FlagCode,FlagValue,UpdatedBy) VALUES('MULTILOT_HU_MODE','BLOCK',N'MIGRATION-308');

    DECLARE @uq sysname=N'UQ_FVN_HandlingUnitContent_OneLot';
    IF EXISTS(SELECT 1 FROM sys.key_constraints k
              JOIN sys.foreign_keys fk ON fk.referenced_object_id=k.parent_object_id AND fk.key_index_id=k.unique_index_id
              WHERE k.name=@uq AND k.parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
        THROW 60805,N'Có khóa ngoại tham chiếu UQ_FVN_HandlingUnitContent_OneLot; không thể gỡ an toàn. Rà soát FK trước.',1;
    IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE name=@uq AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
        ALTER TABLE MES.FVN_HandlingUnitContent DROP CONSTRAINT UQ_FVN_HandlingUnitContent_OneLot;
    IF NOT EXISTS(SELECT 1 FROM sys.key_constraints WHERE name=N'UQ_FVN_HandlingUnitContent_HuLot' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
        ALTER TABLE MES.FVN_HandlingUnitContent ADD CONSTRAINT UQ_FVN_HandlingUnitContent_HuLot UNIQUE(HandlingUnitId,MaterialLotId);

    /* Trigger: cùng thân với 297, chỉ khác điều kiện 59714 (cho phép > 1 dòng khi MULTILOT_HU_MODE = ALLOW). */
    EXEC(N'ALTER TRIGGER MES.tr_FVN_HUContent_Guard ON MES.FVN_HandlingUnitContent AFTER INSERT,UPDATE,DELETE AS
    BEGIN
        SET NOCOUNT ON;
        DECLARE @hu TABLE(HandlingUnitId bigint PRIMARY KEY);
        INSERT @hu SELECT HandlingUnitId FROM inserted UNION SELECT HandlingUnitId FROM deleted;
        IF EXISTS(SELECT 1 FROM @hu h JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
                  WHERE l.LifecycleState=''RETIRED'')
            THROW 59712,N''HU đã RETIRED (tem nguồn bị thay thế); nội dung bị khóa.'',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c JOIN @hu h ON h.HandlingUnitId=c.HandlingUnitId
                  GROUP BY c.HandlingUnitId HAVING COUNT(DISTINCT c.PartNo)>1)
            THROW 59713,N''Một HU chỉ được chứa một PartNo.'',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c JOIN @hu h ON h.HandlingUnitId=c.HandlingUnitId
                  GROUP BY c.HandlingUnitId HAVING COUNT(*)>1)
           AND ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'')<>''ALLOW''
            THROW 59714,N''HU nhiều LOT chưa được bật (MULTILOT_HU_MODE=BLOCK); tách/gộp LOT phải tạo HU riêng.'',1;
    END;');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* 3. AddLine: đọc đúng dòng nội dung của LOT được yêu cầu */
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddLine
    @OperationId bigint,@LineNo int,@LineRole varchar(8),@HandlingUnitId bigint,
    @MaterialLotId bigint,@PartNo nvarchar(100),@Quantity decimal(19,6),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @LineRole=UPPER(NULLIF(LTRIM(RTRIM(@LineRole)),N''));
    SET @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @OperationId IS NULL OR @OperationId<=0 OR @LineNo IS NULL OR @LineNo<=0
       OR @LineRole IS NULL OR @LineRole NOT IN('SOURCE','OUTPUT')
       OR @HandlingUnitId IS NULL OR @HandlingUnitId<=0 OR @MaterialLotId IS NULL OR @MaterialLotId<=0
       OR @PartNo IS NULL OR @Quantity IS NULL OR @Quantity<=0 OR @ActorCode IS NULL
        THROW 60020,N'Thông tin dòng chứng từ HU không hợp lệ.',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@Status varchar(12),@HuSite nvarchar(30),@HuStatus varchar(16),
                @HuPart nvarchar(100),@HuLot bigint,@HuQty decimal(19,6),@Life varchar(24),@LotSite nvarchar(30),@LotPart nvarchar(100);
        SELECT @Site=SiteCode,@Status=OperationStatus
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60021,N'Không tìm thấy chứng từ HU.',1;
        IF @Status<>'DRAFT' THROW 60022,N'Chỉ được thêm dòng khi chứng từ còn DRAFT.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                  WHERE OperationId=@OperationId AND [LineNo]=@LineNo)
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                          WHERE OperationId=@OperationId AND [LineNo]=@LineNo AND LineRole=@LineRole
                            AND HandlingUnitId=@HandlingUnitId AND MaterialLotId=@MaterialLotId
                            AND PartNo=@PartNo AND Quantity=@Quantity)
                THROW 60023,N'LineNo đã được dùng cho dữ liệu khác.',1;
            COMMIT;
            SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo;
            RETURN;
        END;
        SELECT @HuSite=h.SiteCode,@HuStatus=h.HandlingUnitStatus,@HuPart=c.PartNo,
               @HuLot=c.MaterialLotId,@HuQty=c.PackedQty,@Life=l.LifecycleState
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK) ON c.HandlingUnitId=h.HandlingUnitId AND c.MaterialLotId=@MaterialLotId
        LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitId=@HandlingUnitId;
        SELECT @LotSite=SiteCode,@LotPart=PartNo FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId;
        IF @HuLot IS NULL THROW 60028,N'LOT không nằm trong nội dung của HU (HU nhiều LOT phải thêm từng dòng LOT).',1;
        IF @HuSite<>@Site OR @LotSite<>@Site OR @HuPart<>@PartNo OR @LotPart<>@PartNo OR @HuLot<>@MaterialLotId OR @HuQty<>@Quantity
            THROW 60024,N'Dòng phải khớp Site, PartNo, MaterialLot và toàn bộ số lượng của đúng một HU.',1;
        IF @HuStatus<>'SEALED'
            THROW 60025,N'HU nguồn/đầu ra phải SEALED trước khi đưa vào chứng từ.',1;
        IF @LineRole='SOURCE' AND ISNULL(@Life,'')<>'IN_STOCK'
            THROW 60026,N'HU nguồn phải ở lifecycle IN_STOCK; phải nhập kho trước khi tách/gộp.',1;
        IF @LineRole='OUTPUT' AND ISNULL(@Life,'')<>'CREATED'
            THROW 60027,N'HU đầu ra phải là HU mới ở lifecycle CREATED.',1;
        INSERT MES.FVN_HandlingUnitOperationLine
            (OperationId,[LineNo],LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity,AddedBy)
        VALUES(@OperationId,@LineNo,@LineRole,@HandlingUnitId,@MaterialLotId,@PartNo,@Quantity,@ActorCode);
        COMMIT;
        SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

/* 4. AddOutputLot */
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddOutputLot AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_AddOutputLot
    @OperationId bigint,@LineNo int,@HandlingUnitId bigint,@MaterialLotId bigint,@Quantity decimal(19,6),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @OperationId IS NULL OR @OperationId<=0 OR @LineNo IS NULL OR @LineNo<=0 OR @HandlingUnitId IS NULL OR @HandlingUnitId<=0
       OR @MaterialLotId IS NULL OR @MaterialLotId<=0 OR @Quantity IS NULL OR @Quantity<=0 OR @ActorCode IS NULL
        THROW 60810,N'Thông tin thêm LOT vào HU đầu ra không hợp lệ.',1;
    IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE'),'BLOCK')<>'ALLOW'
        THROW 60811,N'HU nhiều LOT chưa được bật (MULTILOT_HU_MODE=BLOCK).',1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30),@Status varchar(12),@HuSite nvarchar(30),@HuStatus varchar(16),@HuPart nvarchar(100),@Life varchar(24),
                @LotSite nvarchar(30),@LotPart nvarchar(100),@LotNo nvarchar(120),@LotType varchar(12),@Registered nvarchar(120),@Business nvarchar(120);
        SELECT @Site=SiteCode,@Status=OperationStatus FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
        IF @Site IS NULL THROW 60812,N'Không tìm thấy chứng từ HU.',1;
        IF @Status<>'DRAFT' THROW 60813,N'Chỉ thêm LOT cho chứng từ DRAFT.',1;
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole='OUTPUT' AND HandlingUnitId=@HandlingUnitId)
            THROW 60814,N'HU không phải HU đầu ra của chứng từ này.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo)
        BEGIN
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                          WHERE OperationId=@OperationId AND [LineNo]=@LineNo AND LineRole='OUTPUT' AND HandlingUnitId=@HandlingUnitId
                            AND MaterialLotId=@MaterialLotId AND Quantity=@Quantity)
                THROW 60815,N'LineNo đã được dùng cho dữ liệu khác.',1;
            COMMIT;
            SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo;
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                  WHERE OperationId=@OperationId AND LineRole='OUTPUT' AND HandlingUnitId=@HandlingUnitId AND MaterialLotId=@MaterialLotId)
            THROW 60816,N'LOT này đã có trong HU đầu ra.',1;
        SELECT @HuSite=h.SiteCode,@HuStatus=h.HandlingUnitStatus,@Life=l.LifecycleState,
               @HuPart=(SELECT TOP(1) c.PartNo FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=h.HandlingUnitId)
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitId=@HandlingUnitId;
        IF @HuSite IS NULL OR @HuSite<>@Site THROW 60817,N'HU đầu ra không thuộc Site của chứng từ.',1;
        IF @HuStatus<>'SEALED' THROW 60818,N'HU đầu ra phải SEALED.',1;
        IF ISNULL(@Life,'')<>'CREATED' THROW 60819,N'Chỉ thêm LOT vào HU đầu ra còn ở lifecycle CREATED.',1;
        IF @HuPart IS NULL THROW 60820,N'HU đầu ra chưa có LOT đầu tiên (gọi CreateOutput trước).',1;
        SELECT @LotSite=SiteCode,@LotPart=PartNo,@LotNo=LotNo,@LotType=LotType FROM MES.FVN_MaterialLot WITH(UPDLOCK,HOLDLOCK) WHERE MaterialLotId=@MaterialLotId;
        IF @LotSite IS NULL OR @LotSite<>@Site OR @LotPart<>@HuPart THROW 60821,N'LOT phải cùng Site và cùng PartNo với HU đầu ra.',1;
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND LineRole='SOURCE' AND MaterialLotId=@MaterialLotId)
            THROW 60822,N'LOT không có trong các HU nguồn của chứng từ; tổng nguồn/đầu ra sẽ không cân.',1;
        SELECT @Registered=ProductionLotCode FROM MES.FVN_LotCodeRegistration WHERE MaterialLotId=@MaterialLotId;
        IF @LotType='FG' AND @Registered IS NULL THROW 60823,N'FG LOT chưa đăng ký ProductionLotCode; không thể phát hành tem HU.',1;
        SET @Business=(SELECT MAX(c.ProductionLotCode)
                       FROM MES.FVN_HandlingUnitOperationLine l
                       JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
                       WHERE l.OperationId=@OperationId AND l.LineRole='SOURCE' AND l.MaterialLotId=@MaterialLotId);
        SET @Business=CASE WHEN @LotType='FG' THEN @Registered ELSE COALESCE(@Business,@Registered) END;
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@HandlingUnitId,@MaterialLotId,@HuPart,@LotNo,@Business,@Quantity,@ActorCode);
        INSERT MES.FVN_HandlingUnitOperationLine(OperationId,[LineNo],LineRole,HandlingUnitId,MaterialLotId,PartNo,Quantity,AddedBy)
        VALUES(@OperationId,@LineNo,'OUTPUT',@HandlingUnitId,@MaterialLotId,@HuPart,@Quantity,@ActorCode);
        COMMIT;
        SELECT * FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId AND [LineNo]=@LineNo;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO

/* 5. Sổ đăng ký reader + công tắc có điều kiện */
IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotReader',N'U') IS NULL
    CREATE TABLE MES.FVN_HandlingUnitMultiLotReader
    (
        ReaderName nvarchar(200) NOT NULL CONSTRAINT PK_FVN_HUMultiLotReader PRIMARY KEY,
        ReaderGroup char(1) NOT NULL,
        Status varchar(14) NOT NULL,
        Evidence nvarchar(400) NULL,
        UpdatedBy nvarchar(128) NOT NULL,
        UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUMultiLotReader_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_FVN_HUMultiLotReader_Group CHECK(ReaderGroup IN('A','B','C')),
        CONSTRAINT CK_FVN_HUMultiLotReader_Status CHECK(Status IN('GUARDED','REVIEW','MULTILOT_READY','NOT_USED')),
        CONSTRAINT CK_FVN_HUMultiLotReader_Evidence CHECK(Status IN('GUARDED','REVIEW') OR NULLIF(LTRIM(RTRIM(Evidence)),N'') IS NOT NULL)
    );
GO
INSERT MES.FVN_HandlingUnitMultiLotReader(ReaderName,ReaderGroup,Status,Evidence,UpdatedBy)
SELECT v.ReaderName,v.ReaderGroup,v.Status,v.Evidence,N'MIGRATION-308'
FROM (VALUES
 (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit','A','GUARDED',NULL),
 (N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit','A','GUARDED',NULL),
 (N'MES.usp_FVN_HandlingUnit_WipOpeningBalance','A','GUARDED',NULL),
 (N'MES.usp_FVN_ComponentNgReturn_ReceiveWip','A','GUARDED',NULL),
 (N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit','A','GUARDED',NULL),
 (N'MES.usp_FVN_WhVoucher_PostCarton','A','GUARDED',NULL),
 (N'MES.usp_FVN_ComponentIssue_ResolveHandlingUnit','B','REVIEW',NULL),
 (N'MES.vw_FVN_HandlingUnitLabel','B','REVIEW',NULL),
 (N'MES.vw_FVN_ProductionOutputPackagePrint','B','REVIEW',NULL),
 (N'MES.vw_FVN_FgCartonBalance','B','REVIEW',NULL),
 (N'MES.vw_FVN_ProductionOutputReceiptStatus','B','REVIEW',NULL),
 (N'MES.usp_FVN_ProductionOutput_ReceiptClaim','B','REVIEW',NULL),
 (N'MES.usp_FVN_Delivery_Confirm','B','REVIEW',NULL),
 (N'PCTP.Modules.MesPlanning.UI.FormHandlingUnitPacking (C#)','B','REVIEW',NULL),
 (N'MES.tr_FVN_HUContent_Guard','C','MULTILOT_READY',N'Migration 308: cho >1 dòng nội dung chỉ khi MULTILOT_HU_MODE=ALLOW; vẫn một PartNo/HU.'),
 (N'MES.usp_FVN_HandlingUnitOperation_AddLine','C','MULTILOT_READY',N'Migration 308: đọc đúng dòng nội dung theo MaterialLotId.'),
 (N'MES.usp_FVN_HandlingUnitOperation_CreateOutput','C','MULTILOT_READY',N'Tạo HU + LOT đầu; LOT tiếp theo qua AddOutputLot (308).'),
 (N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot','C','MULTILOT_READY',N'Migration 308.'),
 (N'MES.usp_FVN_HandlingUnitOperation_Post','C','MULTILOT_READY',N'Đọc 302: cân bằng, khớp nội dung và kiểm tra tem PRINTED theo từng (HU, LOT); không cần sửa.'),
 (N'MES.usp_FVN_HandlingUnitOperation_Cancel','C','MULTILOT_READY',N'Đọc 300: xử lý theo HU đầu ra, không phụ thuộc số LOT.'),
 (N'MES.usp_FVN_HandlingUnit_Phase1Activate','C','REVIEW',NULL),
 (N'MES.usp_FVN_HandlingUnit_Transition','C','REVIEW',NULL),
 (N'MES.vw_FVN_HandlingUnitInventoryReconciliation','C','REVIEW',NULL),
 (N'MES.vw_FVN_HandlingUnitWipBalance','C','REVIEW',NULL),
 (N'MES.vw_FVN_HandlingUnitLegacyEvidence','C','REVIEW',NULL),
 (N'MES.usp_FVN_ComponentLot_SyncTemHandlingUnit','C','REVIEW',NULL),
 (N'MES.usp_FVN_ComponentLot_BackfillLegacyTemHandlingUnit','C','REVIEW',NULL)
) v(ReaderName,ReaderGroup,Status,Evidence)
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotReader r WHERE r.ReaderName=v.ReaderName);
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_MultiLotReaderSet',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_MultiLotReaderSet AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_MultiLotReaderSet @ReaderName nvarchar(200),@Status varchar(14),@Evidence nvarchar(400),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ReaderName=NULLIF(LTRIM(RTRIM(@ReaderName)),N''); SET @Evidence=NULLIF(LTRIM(RTRIM(@Evidence)),N''); SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @ReaderName IS NULL OR @ActorCode IS NULL OR @Status NOT IN('GUARDED','REVIEW','MULTILOT_READY','NOT_USED')
        THROW 60830,N'ReaderName, ActorCode và Status hợp lệ là bắt buộc.',1;
    IF @Status IN('MULTILOT_READY','NOT_USED') AND @Evidence IS NULL
        THROW 60831,N'Đánh dấu READY / NOT_USED phải có Evidence (kết quả kiểm thử hoặc chứng cứ không dùng).',1;
    UPDATE MES.FVN_HandlingUnitMultiLotReader SET Status=@Status,Evidence=@Evidence,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
    WHERE ReaderName=@ReaderName;
    IF @@ROWCOUNT<>1 THROW 60832,N'Không tìm thấy reader trong sổ đăng ký.',1;
    SELECT ReaderName,ReaderGroup,Status,Evidence,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderName=@ReaderName;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_SetMultiLotMode',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_SetMultiLotMode AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_SetMultiLotMode @Mode varchar(12),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @Mode NOT IN('BLOCK','ALLOW') THROW 60840,N'Mode chỉ nhận BLOCK hoặc ALLOW.',1;
    IF @ActorCode IS NULL THROW 60841,N'ActorCode là bắt buộc.',1;
    IF @Mode='ALLOW'
    BEGIN
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus='ACTIVE')
            THROW 60842,N'Phải kích hoạt Giai đoạn 1 (PhaseStatus=ACTIVE) trước khi bật HU nhiều LOT.',1;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotReader WHERE Status IN('GUARDED','REVIEW'))
        BEGIN
            SELECT ReaderName,ReaderGroup,Status FROM MES.FVN_HandlingUnitMultiLotReader WHERE Status IN('GUARDED','REVIEW') ORDER BY ReaderGroup,ReaderName;
            THROW 60843,N'Còn reader chưa sẵn sàng cho HU nhiều LOT (GUARDED/REVIEW). Danh sách ở result set trước.',1;
        END;
    END;
    UPDATE MES.FVN_HandlingUnitFeatureFlag SET FlagValue=@Mode,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME() WHERE FlagCode='MULTILOT_HU_MODE';
    IF @@ROWCOUNT<>1 THROW 60844,N'Thiếu cờ MULTILOT_HU_MODE.',1;
    SELECT FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE';
END;
GO
IF ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot')),N'') NOT LIKE N'%MULTILOT_HU_MODE%'
   OR ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine')),N'') NOT LIKE N'%60028%'
   OR ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_SetMultiLotMode')),N'')=N''
    THROW 60806,N'Các thủ tục 308 chưa tạo đủ; không ghi nhận migration. Sửa lỗi ở các batch trên rồi chạy lại cả file.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('308',N'HU multi-LOT core (gated BLOCK): unique per HU+LOT, guarded content trigger, AddLine per-LOT read, AddOutputLot, reader registry');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308';
GO