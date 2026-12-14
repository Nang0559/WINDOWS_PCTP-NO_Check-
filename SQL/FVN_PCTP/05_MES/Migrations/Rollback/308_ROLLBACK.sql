/* Rollback 308: trả lại quy tắc một LOT / HU. Từ chối nếu đã có HU nhiều LOT (phải xử lý dữ liệu trước, không tự gộp / xóa). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1)
    THROW 60890,N'Đã có HU nhiều LOT; không rollback 308 khi chưa xử lý các HU đó.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM sys.key_constraints WHERE name=N'UQ_FVN_HandlingUnitContent_HuLot' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
        ALTER TABLE MES.FVN_HandlingUnitContent DROP CONSTRAINT UQ_FVN_HandlingUnitContent_HuLot;
    IF NOT EXISTS(SELECT 1 FROM sys.key_constraints WHERE name=N'UQ_FVN_HandlingUnitContent_OneLot' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
        ALTER TABLE MES.FVN_HandlingUnitContent ADD CONSTRAINT UQ_FVN_HandlingUnitContent_OneLot UNIQUE(HandlingUnitId);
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
            THROW 59714,N''Giai đoạn 1: mỗi HU chỉ chứa đúng một MaterialLot; tách/gộp LOT phải tạo HU riêng.'',1;
    END;');
    DELETE MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE';
    IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HUFeatureFlag_Value' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag'))
        ALTER TABLE MES.FVN_HandlingUnitFeatureFlag DROP CONSTRAINT CK_FVN_HUFeatureFlag_Value;
    IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HUFeatureFlag_Mode' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag'))
        ALTER TABLE MES.FVN_HandlingUnitFeatureFlag ADD CONSTRAINT CK_FVN_HUFeatureFlag_Mode CHECK(FlagCode<>'LEGACY_HU_TRANSFORM_MODE' OR FlagValue IN('OFF','WARN','BLOCK'));
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='308';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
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
        JOIN MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK) ON c.HandlingUnitId=h.HandlingUnitId
        LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitId=@HandlingUnitId;
        SELECT @LotSite=SiteCode,@LotPart=PartNo FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId;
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
DROP PROCEDURE IF EXISTS MES.usp_FVN_HandlingUnitOperation_AddOutputLot;
DROP PROCEDURE IF EXISTS MES.usp_FVN_HandlingUnit_SetMultiLotMode;
DROP PROCEDURE IF EXISTS MES.usp_FVN_HandlingUnit_MultiLotReaderSet;
DROP TABLE IF EXISTS MES.FVN_HandlingUnitMultiLotReader;
GO
