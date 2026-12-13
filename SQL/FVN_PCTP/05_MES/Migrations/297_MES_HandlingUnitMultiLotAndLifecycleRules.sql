/*
 Migration 297: Phase 1 data rules for the shared Handling Unit.
   1. One HU may hold several MaterialLots (one PartNo); multi-LOT only as output of SPLIT/MERGE.
   2. Lifecycle changes go only through usp_FVN_HandlingUnit_Transition (transition matrix, idempotent, evented).
   3. New state RETIRED = source tem replaced by a split/merge; its QR is never reused; content frozen.
   4. SPLIT/MERGE operations are validated when POSTED; posted operations and their lines are immutable.
   5. usp_FVN_HandlingUnit_ResolveQr resolves HU / FG voucher / FG pallet / other labelled identities.
 Existing QR, stock, receipt, issue and delivery tables are not rewritten. SQL Server 2016, no CREATE OR ALTER.
 Apply after 296 and Diagnostics/297_PRECHECK_READONLY.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59700,N'Migration 297 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296') THROW 59701,N'Cần migration 296.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297') THROW 59702,N'Migration 297 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
    THROW 59703,N'Thiếu bảng nền 155/293.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleTransition',N'U') IS NOT NULL THROW 59704,N'Đã có một phần migration 297; dừng để kiểm tra.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(DISTINCT PartNo)>1)
    THROW 59705,N'Có HU chứa nhiều PartNo; xử lý trước khi áp quy tắc một PartNo.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    /* 1. Multi-LOT content. */
    ALTER TABLE MES.FVN_HandlingUnitContent DROP CONSTRAINT UQ_FVN_HandlingUnitContent_OneLot;
    ALTER TABLE MES.FVN_HandlingUnitContent ADD CONSTRAINT UQ_FVN_HUContent_HuLot UNIQUE(HandlingUnitId,MaterialLotId);

    /* 3. RETIRED state. */
    ALTER TABLE MES.FVN_HandlingUnitLifecycle DROP CONSTRAINT CK_FVN_HULifecycle_State;
    ALTER TABLE MES.FVN_HandlingUnitLifecycle ADD CONSTRAINT CK_FVN_HULifecycle_State CHECK(LifecycleState IN
        ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD','VOID','RETIRED'));
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent DROP CONSTRAINT CK_FVN_HULifecycleEvent_FromState;
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent DROP CONSTRAINT CK_FVN_HULifecycleEvent_ToState;
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent ADD CONSTRAINT CK_FVN_HULifecycleEvent_FromState CHECK(FromState IS NULL OR FromState IN
        ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD','VOID','RETIRED'));
    ALTER TABLE MES.FVN_HandlingUnitLifecycleEvent ADD CONSTRAINT CK_FVN_HULifecycleEvent_ToState CHECK(ToState IN
        ('LEGACY_UNCLASSIFIED','CREATED','AWAITING_RECEIPT','IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD','VOID','RETIRED'));

    /* 2. Transition matrix. FromState NONE = HU has no lifecycle row yet. */
    CREATE TABLE MES.FVN_HandlingUnitLifecycleTransition
    (
        FromState varchar(24) NOT NULL, ToState varchar(24) NOT NULL, EventType varchar(32) NOT NULL,
        CONSTRAINT PK_FVN_HULifecycleTransition PRIMARY KEY(FromState,ToState,EventType)
    );
    INSERT MES.FVN_HandlingUnitLifecycleTransition(FromState,ToState,EventType) VALUES
     ('NONE','CREATED','HU_CREATED'),('NONE','AWAITING_RECEIPT','HU_CREATED'),
     ('NONE','IN_STOCK','SPLIT_OUTPUT_CREATED'),('NONE','IN_STOCK','MERGE_OUTPUT_CREATED'),
     ('CREATED','AWAITING_RECEIPT','PRODUCTION_RELEASED'),('CREATED','IN_STOCK','RECEIVED_INTO_STOCK'),
     ('CREATED','IN_STOCK','SPLIT_OUTPUT_CREATED'),('CREATED','IN_STOCK','MERGE_OUTPUT_CREATED'),
     ('AWAITING_RECEIPT','IN_STOCK','RECEIVED_INTO_STOCK'),
     ('IN_STOCK','RESERVED','RESERVED'),('RESERVED','IN_STOCK','RESERVATION_RELEASED'),
     ('IN_STOCK','CONSUMED','ISSUED_TO_PRODUCTION'),('RESERVED','CONSUMED','ISSUED_TO_PRODUCTION'),
     ('IN_STOCK','SHIPPED','SHIPPED'),('RESERVED','SHIPPED','SHIPPED'),
     ('IN_STOCK','RETIRED','SPLIT_SOURCE_RETIRED'),('IN_STOCK','RETIRED','MERGE_SOURCE_RETIRED'),
     ('IN_STOCK','HOLD','HOLD'),('RESERVED','HOLD','HOLD'),('HOLD','IN_STOCK','RELEASED_FROM_HOLD'),
     ('CREATED','VOID','VOIDED'),('AWAITING_RECEIPT','VOID','VOIDED'),('IN_STOCK','VOID','VOIDED'),('HOLD','VOID','VOIDED'),
     ('LEGACY_UNCLASSIFIED','AWAITING_RECEIPT','STATUS_CORRECTED'),('LEGACY_UNCLASSIFIED','IN_STOCK','STATUS_CORRECTED'),
     ('LEGACY_UNCLASSIFIED','RESERVED','STATUS_CORRECTED'),('LEGACY_UNCLASSIFIED','CONSUMED','STATUS_CORRECTED'),
     ('LEGACY_UNCLASSIFIED','SHIPPED','STATUS_CORRECTED'),('LEGACY_UNCLASSIFIED','HOLD','STATUS_CORRECTED'),
     ('LEGACY_UNCLASSIFIED','VOID','STATUS_CORRECTED');

    /* Direct writes to lifecycle state are blocked; the procedure sets a session flag. */
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HULifecycle_Guard ON MES.FVN_HandlingUnitLifecycle AFTER INSERT,UPDATE,DELETE AS
    BEGIN
        SET NOCOUNT ON;
        IF ISNULL(CONVERT(int,SESSION_CONTEXT(N''FVN_HU_TRANSITION'')),0)=1 RETURN;
        IF EXISTS(SELECT 1 FROM deleted)
            THROW 59710,N''Lifecycle chỉ đổi qua MES.usp_FVN_HandlingUnit_Transition.'',1;
        IF EXISTS(SELECT 1 FROM inserted WHERE LifecycleState NOT IN(''LEGACY_UNCLASSIFIED'',''CREATED'',''AWAITING_RECEIPT''))
            THROW 59711,N''Trạng thái khởi tạo chỉ được là LEGACY_UNCLASSIFIED, CREATED hoặc AWAITING_RECEIPT.'',1;
    END;');

    /* Content rules: one PartNo per HU, RETIRED frozen, several LOTs only for SPLIT/MERGE output. */
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HUContent_Guard ON MES.FVN_HandlingUnitContent AFTER INSERT,UPDATE,DELETE AS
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
                  GROUP BY c.HandlingUnitId HAVING COUNT(*)>1
                     AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperationLine ol
                         JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=ol.OperationId
                         WHERE ol.HandlingUnitId=c.HandlingUnitId AND ol.LineRole=''OUTPUT''
                           AND o.OperationType IN(''SPLIT'',''MERGE'') AND o.OperationStatus IN(''DRAFT'',''POSTED'')))
            THROW 59714,N''HU nhiều LOT chỉ được là đầu ra của chứng từ SPLIT/MERGE.'',1;
    END;');

    /* 4. Operation lines are editable only while the operation is DRAFT. */
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HUOperationLine_Guard ON MES.FVN_HandlingUnitOperationLine AFTER INSERT,UPDATE,DELETE AS
    BEGIN
        SET NOCOUNT ON;
        IF EXISTS(SELECT 1 FROM (SELECT OperationId FROM inserted UNION SELECT OperationId FROM deleted) x
                  JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=x.OperationId WHERE o.OperationStatus<>''DRAFT'')
            THROW 59720,N''Chứng từ đã POSTED/CANCELLED; không sửa dòng.'',1;
    END;');

    /* Posted/cancelled operations are immutable; DRAFT->POSTED is validated here so no caller can bypass it. */
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HUOperation_Guard ON MES.FVN_HandlingUnitOperation AFTER UPDATE,DELETE AS
    BEGIN
        SET NOCOUNT ON;
        IF EXISTS(SELECT 1 FROM deleted WHERE OperationStatus IN(''POSTED'',''CANCELLED''))
            THROW 59721,N''Chứng từ đã POSTED/CANCELLED là bất biến.'',1;
        IF EXISTS(SELECT 1 FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
                  WHERE d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
                    AND i.OperationType NOT IN(''SPLIT'',''MERGE''))
            THROW 59752,N''Loại chứng từ này chưa có nghiệp vụ ghi sổ; không được POSTED.'',1;
        DECLARE @p TABLE(OperationId bigint PRIMARY KEY,OperationType varchar(12));
        INSERT @p SELECT i.OperationId,i.OperationType FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
                  WHERE d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED'' AND i.OperationType IN(''SPLIT'',''MERGE'');
        IF NOT EXISTS(SELECT 1 FROM @p) RETURN;
        IF EXISTS(SELECT 1 FROM @p p WHERE
             (SELECT COUNT(DISTINCT HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=p.OperationId AND LineRole=''SOURCE'')
                 <> CASE p.OperationType WHEN ''SPLIT'' THEN 1 ELSE (SELECT COUNT(DISTINCT HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=p.OperationId AND LineRole=''SOURCE'') END
          OR (SELECT COUNT(DISTINCT HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=p.OperationId AND LineRole=''SOURCE'')
                 < CASE p.OperationType WHEN ''SPLIT'' THEN 1 ELSE 2 END
          OR (SELECT COUNT(DISTINCT HandlingUnitId) FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=p.OperationId AND LineRole=''OUTPUT'')
                 < CASE p.OperationType WHEN ''SPLIT'' THEN 2 ELSE 1 END)
            THROW 59722,N''SPLIT cần đúng 1 HU nguồn và từ 2 HU đầu ra; MERGE cần từ 2 HU nguồn và 1 HU đầu ra trở lên.'',1;
        IF EXISTS(SELECT 1 FROM @p p JOIN MES.FVN_HandlingUnitOperationLine s ON s.OperationId=p.OperationId AND s.LineRole=''SOURCE''
                  JOIN MES.FVN_HandlingUnitOperationLine o ON o.OperationId=p.OperationId AND o.LineRole=''OUTPUT'' AND o.HandlingUnitId=s.HandlingUnitId)
            THROW 59723,N''HU đầu ra không được trùng HU nguồn; tem nguồn không dùng lại cho số lượng khác.'',1;
        IF EXISTS(SELECT 1 FROM @p p JOIN (SELECT OperationId,MaterialLotId,SUM(CASE LineRole WHEN ''SOURCE'' THEN Quantity ELSE -Quantity END) Diff
                  FROM MES.FVN_HandlingUnitOperationLine GROUP BY OperationId,MaterialLotId) x ON x.OperationId=p.OperationId WHERE x.Diff<>0)
            THROW 59724,N''Tổng nguồn và đầu ra không cân theo từng LOT.'',1;
        IF EXISTS(SELECT 1 FROM @p p JOIN MES.FVN_HandlingUnitOperationLine s ON s.OperationId=p.OperationId AND s.LineRole=''SOURCE''
                  LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=s.HandlingUnitId AND c.MaterialLotId=s.MaterialLotId
                  LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=s.HandlingUnitId
                  WHERE c.PackedQty IS NULL OR c.PackedQty<>s.Quantity OR ISNULL(l.LifecycleState,'''')<>''IN_STOCK'')
            THROW 59725,N''HU nguồn phải IN_STOCK và chuyển hết số lượng từng LOT (phần còn lại phải thành HU đầu ra mới).'',1;
        IF EXISTS(SELECT 1 FROM @p p JOIN (SELECT OperationId,HandlingUnitId,COUNT(*) n FROM MES.FVN_HandlingUnitOperationLine WHERE LineRole=''SOURCE'' GROUP BY OperationId,HandlingUnitId) s ON s.OperationId=p.OperationId
                  JOIN (SELECT HandlingUnitId,COUNT(*) n FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId) c ON c.HandlingUnitId=s.HandlingUnitId WHERE s.n<>c.n)
            THROW 59726,N''HU nguồn còn LOT chưa nằm trong chứng từ.'',1;
        IF EXISTS(SELECT 1 FROM @p p JOIN MES.FVN_HandlingUnitOperationLine o ON o.OperationId=p.OperationId AND o.LineRole=''OUTPUT''
                  LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=o.HandlingUnitId AND c.MaterialLotId=o.MaterialLotId
                  LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=o.HandlingUnitId
                  WHERE c.PackedQty IS NULL OR c.PackedQty<>o.Quantity OR ISNULL(l.LifecycleState,''CREATED'')<>''CREATED'')
            THROW 59727,N''HU đầu ra phải là HU mới (chưa có vòng đời hoặc CREATED) và nội dung phải khớp dòng chứng từ.'',1;
        IF EXISTS(SELECT 1 FROM @p p JOIN (SELECT OperationId,HandlingUnitId,COUNT(*) n FROM MES.FVN_HandlingUnitOperationLine WHERE LineRole=''OUTPUT'' GROUP BY OperationId,HandlingUnitId) o ON o.OperationId=p.OperationId
                  JOIN (SELECT HandlingUnitId,COUNT(*) n FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId) c ON c.HandlingUnitId=o.HandlingUnitId WHERE o.n<>c.n)
            THROW 59728,N''HU đầu ra có LOT không nằm trong chứng từ.'',1;
        IF EXISTS(SELECT 1 FROM @p p JOIN MES.FVN_HandlingUnitOperationLine a ON a.OperationId=p.OperationId
                  JOIN MES.FVN_HandlingUnitOperationLine b ON b.HandlingUnitId=a.HandlingUnitId AND b.OperationId<>a.OperationId
                  JOIN MES.FVN_HandlingUnitOperation ob ON ob.OperationId=b.OperationId AND ob.OperationStatus=''POSTED''
                  WHERE (a.LineRole=''SOURCE'' AND b.LineRole=''SOURCE'') OR a.LineRole=''OUTPUT'')
            THROW 59729,N''HU đã tham gia chứng từ POSTED khác.'',1;
    END;');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleTransition',N'U') IS NULL THROW 59730,N'Phần bảng/trigger của 297 chưa áp dụng.',1;
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitCurrent',N'V') IS NULL
    EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitCurrent AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_HandlingUnitCurrent
AS
SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,h.HandlingUnitType,h.HandlingUnitStatus,
       ISNULL(l.LifecycleState,'LEGACY_UNCLASSIFIED') AS LifecycleState,l.StateChangedAtUtc,
       MIN(c.PartNo) AS PartNo,COUNT(c.HandlingUnitContentId) AS LotCount,
       CONVERT(decimal(19,6),ISNULL(SUM(c.PackedQty),0)) AS ContentQty,
       CONVERT(decimal(19,6),CASE WHEN l.LifecycleState IN('RETIRED','CONSUMED','SHIPPED','VOID') THEN 0 ELSE ISNULL(SUM(c.PackedQty),0) END) AS EffectiveQty
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
GROUP BY h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,h.HandlingUnitType,h.HandlingUnitStatus,l.LifecycleState,l.StateChangedAtUtc;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_Transition AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Transition
    @HandlingUnitId bigint,@ToState varchar(24),@EventType varchar(32),@IdempotencyKey nvarchar(180),@ActorCode nvarchar(128),
    @OperationId bigint=NULL,@OperationLineId bigint=NULL,@SourceDocumentType nvarchar(60)=NULL,@SourceDocumentId bigint=NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 59740,N'IdempotencyKey và ActorCode là bắt buộc.',1;
    DECLARE @own bit=CASE WHEN @@TRANCOUNT=0 THEN 1 ELSE 0 END;
    IF @own=1 BEGIN TRAN;
    BEGIN TRY
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE HandlingUnitId=@HandlingUnitId) THROW 59741,N'Không tìm thấy HU.',1;
        DECLARE @ev bigint,@evHu bigint,@evTo varchar(24),@evType varchar(32);
        SELECT @ev=LifecycleEventId,@evHu=HandlingUnitId,@evTo=ToState,@evType=EventType
        FROM MES.FVN_HandlingUnitLifecycleEvent WITH(UPDLOCK,HOLDLOCK) WHERE IdempotencyKey=@IdempotencyKey;
        IF @ev IS NOT NULL
        BEGIN
            IF @evHu<>@HandlingUnitId OR @evTo<>@ToState OR @evType<>@EventType
                THROW 59742,N'IdempotencyKey đã dùng cho thao tác khác.',1;
        END
        ELSE
        BEGIN
            DECLARE @from varchar(24)=(SELECT LifecycleState FROM MES.FVN_HandlingUnitLifecycle WITH(UPDLOCK,HOLDLOCK) WHERE HandlingUnitId=@HandlingUnitId);
            IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycleTransition
                          WHERE FromState=ISNULL(@from,'NONE') AND ToState=@ToState AND EventType=@EventType)
                THROW 59743,N'Chuyển trạng thái HU không hợp lệ theo ma trận vòng đời.',1;
            DECLARE @before decimal(19,6)=(SELECT SUM(PackedQty) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HandlingUnitId);
            DECLARE @after decimal(19,6)=CASE WHEN @ToState IN('RETIRED','CONSUMED','SHIPPED','VOID') THEN 0 ELSE @before END;
            EXEC sys.sp_set_session_context @key=N'FVN_HU_TRANSITION',@value=1;
            IF @from IS NULL
                INSERT MES.FVN_HandlingUnitLifecycle(HandlingUnitId,LifecycleState,StateChangedAtUtc,StateChangedBy)
                VALUES(@HandlingUnitId,@ToState,SYSUTCDATETIME(),@ActorCode);
            ELSE
                UPDATE MES.FVN_HandlingUnitLifecycle SET LifecycleState=@ToState,StateChangedAtUtc=SYSUTCDATETIME(),StateChangedBy=@ActorCode
                WHERE HandlingUnitId=@HandlingUnitId;
            EXEC sys.sp_set_session_context @key=N'FVN_HU_TRANSITION',@value=0;
            INSERT MES.FVN_HandlingUnitLifecycleEvent(HandlingUnitId,EventType,FromState,ToState,QuantityBefore,QuantityAfter,
                OperationId,OperationLineId,SourceDocumentType,SourceDocumentId,IdempotencyKey,ActorCode)
            VALUES(@HandlingUnitId,@EventType,@from,@ToState,@before,@after,@OperationId,@OperationLineId,@SourceDocumentType,@SourceDocumentId,@IdempotencyKey,@ActorCode);
        END;
        IF @own=1 COMMIT;
        SELECT HandlingUnitId,LifecycleState,StateChangedAtUtc FROM MES.FVN_HandlingUnitLifecycle WHERE HandlingUnitId=@HandlingUnitId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_HU_TRANSITION',@value=0;
        IF @own=1 AND XACT_STATE()<>0 ROLLBACK;
        THROW;
    END CATCH;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnitOperation_Post AS RETURN 0;');
GO
/* Post a SPLIT/MERGE: the trigger validates; then sources are RETIRED and outputs enter IN_STOCK. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_Post @OperationId bigint,@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRAN;
    DECLARE @type varchar(12),@status varchar(12);
    SELECT @type=OperationType,@status=OperationStatus FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK) WHERE OperationId=@OperationId;
    IF @type IS NULL THROW 59750,N'Không tìm thấy chứng từ HU.',1;
    IF @status='POSTED' BEGIN COMMIT; RETURN; END;
    IF @status<>'DRAFT' THROW 59751,N'Chỉ ghi sổ chứng từ DRAFT.',1;
    IF @type NOT IN('SPLIT','MERGE')
        THROW 59752,N'Loại chứng từ này chưa có nghiệp vụ ghi sổ; không được POSTED.',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 59753,N'ActorCode là bắt buộc khi ghi sổ chứng từ HU.',1;
    UPDATE MES.FVN_HandlingUnitOperation SET OperationStatus='POSTED',PostedBy=@ActorCode,PostedAtUtc=SYSUTCDATETIME() WHERE OperationId=@OperationId;
    IF @type IN('SPLIT','MERGE')
    BEGIN
        DECLARE @hu bigint,@k nvarchar(180),@role varchar(8),@to varchar(24),@ev varchar(32);
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT HandlingUnitId,LineRole FROM MES.FVN_HandlingUnitOperationLine WHERE OperationId=@OperationId;
        OPEN c; FETCH NEXT FROM c INTO @hu,@role;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @k=N'OP'+CONVERT(nvarchar(20),@OperationId)+N'-'+@role+N'-'+CONVERT(nvarchar(20),@hu);
            SET @to=CASE WHEN @role='SOURCE' THEN 'RETIRED' ELSE 'IN_STOCK' END;
            SET @ev=CASE WHEN @role='SOURCE' THEN CASE WHEN @type='SPLIT' THEN 'SPLIT_SOURCE_RETIRED' ELSE 'MERGE_SOURCE_RETIRED' END
                         ELSE CASE WHEN @type='SPLIT' THEN 'SPLIT_OUTPUT_CREATED' ELSE 'MERGE_OUTPUT_CREATED' END END;
            EXEC MES.usp_FVN_HandlingUnit_Transition @hu,@to,@ev,@k,@ActorCode,@OperationId,NULL,N'HU_OPERATION',@OperationId;
            FETCH NEXT FROM c INTO @hu,@role;
        END;
        CLOSE c; DEALLOCATE c;
    END;
    COMMIT;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_ResolveQr',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr AS RETURN 0;');
GO
/* One entry point for scans: HU (any existing QR format), FG voucher / FG pallet (expanded to cartons), other labelled identities. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_ResolveQr @QrPayload nvarchar(500),@SiteCode nvarchar(30)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    IF @QrPayload IS NULL THROW 59760,N'QR là bắt buộc.',1;
    DECLARE @r TABLE(MatchKind varchar(24),SubjectType varchar(32),SubjectId bigint,HandlingUnitId bigint NULL,QrPayload nvarchar(500),
                     PartNo nvarchar(100) NULL,EffectiveQty decimal(19,6) NULL,LifecycleState varchar(24) NULL,HandlingUnitStatus varchar(16) NULL);
    INSERT @r SELECT 'HU','HU',v.HandlingUnitId,v.HandlingUnitId,v.QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus
              FROM MES.vw_FVN_HandlingUnitCurrent v WHERE v.QrPayload=@QrPayload AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
    IF NOT EXISTS(SELECT 1 FROM @r) AND LEN(@QrPayload)<=120
        INSERT @r SELECT CASE WHEN vo.QrPayload=@QrPayload THEN 'FG_VOUCHER' ELSE 'FG_PALLET' END,
                         CASE WHEN vo.QrPayload=@QrPayload THEN 'FG_OUTPUT_VOUCHER' ELSE 'FG_OUTPUT_PALLET' END,
                         CASE WHEN vo.QrPayload=@QrPayload THEN vo.VoucherId ELSE p.PalletId END,
                         v.HandlingUnitId,@QrPayload,v.PartNo,v.EffectiveQty,v.LifecycleState,v.HandlingUnitStatus
                  FROM MES.FVN_ProductionOutputPalletVoucher vo
                  JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=vo.VoucherId
                  JOIN MES.FVN_ProductionOutputCarton ct ON ct.PalletId=p.PalletId
                  JOIN MES.vw_FVN_HandlingUnitCurrent v ON v.HandlingUnitId=ct.HandlingUnitId
                  WHERE (vo.QrPayload=@QrPayload OR p.QrPayload=@QrPayload) AND (@SiteCode IS NULL OR v.SiteCode=@SiteCode);
    IF NOT EXISTS(SELECT 1 FROM @r)
    BEGIN
        DECLARE @h binary(32)=CONVERT(binary(32),HASHBYTES('SHA2_256',CONVERT(varbinary(1000),@QrPayload)));
        INSERT @r(MatchKind,SubjectType,SubjectId,HandlingUnitId,QrPayload)
        SELECT DISTINCT 'LABEL_SUBJECT',LabelSubjectType,LabelSubjectId,HandlingUnitId,@QrPayload
        FROM MES.FVN_HandlingUnitLabelPrint WHERE QrPayloadHash=@h AND QrPayloadSnapshot=@QrPayload;
    END;
    SELECT * FROM @r ORDER BY HandlingUnitId;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('297',N'HU multi-LOT content, lifecycle transition rules, RETIRED state, SPLIT/MERGE posting rules, QR resolver');
GO
