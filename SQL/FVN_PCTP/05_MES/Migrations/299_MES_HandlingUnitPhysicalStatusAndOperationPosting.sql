/*
 Migration 299: harden the physical HU status projection and SPLIT/MERGE posting.
 Depends on 297 + 298. SQL Server 2016 compatible; no CREATE OR ALTER.
 - Lifecycle remains the business source of truth.
 - VOID physical status is used to keep RETIRED / CONSUMED / VOID / HOLD HUs out of legacy SEALED-only readers.
 - SHIPPED remains SHIPPED; IN_STOCK is SEALED.
 - Direct attempts to re-seal a terminal/held HU are rejected.
 - MERGE must have exactly one output HU; SPLIT exactly one source and at least two outputs.
 - Posting is atomic, including all lifecycle transitions.
 This migration does not change stock balances or receipt/issue/delivery ledgers.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59900,N'Migration 299 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297')
    THROW 59901,N'Cần migration 297.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298')
    THROW 59902,N'Cần migration 298.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299')
    THROW 59903,N'Migration 299 đã được ghi nhận; không chạy lại.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycleEvent',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P') IS NULL
    THROW 59904,N'Thiếu đối tượng nền 297.',1;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'ShippedAtUtc') IS NULL
    THROW 59905,N'Thiếu MES.FVN_HandlingUnit.ShippedAtUtc (migration 156).',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;

    /* Repair the physical projection for already terminal/held HUs. This does not alter lifecycle or inventory. */
    UPDATE h
       SET HandlingUnitStatus=CASE WHEN l.LifecycleState='SHIPPED' THEN 'SHIPPED' ELSE 'VOID' END,
           ShippedAtUtc=CASE WHEN l.LifecycleState='SHIPPED' THEN ISNULL(h.ShippedAtUtc,SYSUTCDATETIME()) ELSE h.ShippedAtUtc END
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
    WHERE l.LifecycleState IN('RETIRED','CONSUMED','SHIPPED','VOID','HOLD')
      AND h.HandlingUnitStatus='SEALED';

    /* The lifecycle transition procedure sets SESSION_CONTEXT before changing state.
       This trigger mirrors the state into the legacy physical status in the same transaction. */
    IF OBJECT_ID(N'MES.tr_FVN_HULifecycle_SyncPhysicalStatus',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HULifecycle_SyncPhysicalStatus;
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HULifecycle_SyncPhysicalStatus
    ON MES.FVN_HandlingUnitLifecycle
    AFTER INSERT,UPDATE
    AS
    BEGIN
        SET NOCOUNT ON;
        IF ISNULL(TRY_CONVERT(int,SESSION_CONTEXT(N''FVN_HU_TRANSITION'')),0)<>1 RETURN;

        UPDATE h
           SET HandlingUnitStatus=
                 CASE WHEN i.LifecycleState=''SHIPPED'' THEN ''SHIPPED''
                      WHEN i.LifecycleState IN(''RETIRED'',''CONSUMED'',''VOID'',''HOLD'') THEN ''VOID''
                      WHEN i.LifecycleState=''IN_STOCK'' THEN ''SEALED''
                      ELSE h.HandlingUnitStatus END,
               ShippedAtUtc=CASE WHEN i.LifecycleState=''SHIPPED''
                                 THEN ISNULL(h.ShippedAtUtc,SYSUTCDATETIME())
                                 ELSE h.ShippedAtUtc END
        FROM MES.FVN_HandlingUnit h
        JOIN inserted i ON i.HandlingUnitId=h.HandlingUnitId
        WHERE i.LifecycleState IN(''SHIPPED'',''RETIRED'',''CONSUMED'',''VOID'',''HOLD'',''IN_STOCK'');
    END;');

    /* Old procedures commonly filter only HandlingUnitStatus='SEALED'.
       Prevent any legacy caller from re-sealing a terminal or held HU. */
    IF OBJECT_ID(N'MES.tr_FVN_HUPhysicalStatus_Guard',N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_HUPhysicalStatus_Guard;
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HUPhysicalStatus_Guard
    ON MES.FVN_HandlingUnit
    AFTER INSERT,UPDATE
    AS
    BEGIN
        SET NOCOUNT ON;
        IF EXISTS
        (
            SELECT 1
            FROM inserted h
            JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
            WHERE h.HandlingUnitStatus=''SEALED''
              AND l.LifecycleState IN(''RETIRED'',''CONSUMED'',''SHIPPED'',''VOID'',''HOLD'')
        )
            THROW 59910,N''HU đã RETIRED/CONSUMED/SHIPPED/VOID/HOLD; không được mở lại trạng thái SEALED qua luồng cũ.'',1;
    END;');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Rebuild the posting entry point with exact SPLIT/MERGE cardinality and atomic lifecycle changes. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_Post
    @OperationId bigint,
    @ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @OperationId IS NULL OR @OperationId<=0 OR @ActorCode IS NULL
        THROW 59920,N'OperationId và ActorCode hợp lệ là bắt buộc.',1;

    DECLARE @started bit=0,@savepoint bit=0,@type varchar(12),@status varchar(12),@site nvarchar(30);
    BEGIN TRY
        IF @@TRANCOUNT=0
        BEGIN
            BEGIN TRANSACTION;
            SET @started=1;
        END
        ELSE
        BEGIN
            SAVE TRANSACTION HUOperationPostSave;
            SET @savepoint=1;
        END;

        SELECT @type=OperationType,@status=OperationStatus,@site=SiteCode
        FROM MES.FVN_HandlingUnitOperation WITH(UPDLOCK,HOLDLOCK)
        WHERE OperationId=@OperationId;
        IF @type IS NULL THROW 59921,N'Không tìm thấy chứng từ HU.',1;
        IF @status='POSTED'
        BEGIN
            IF @started=1 COMMIT TRANSACTION;
            SELECT OperationId,OperationType,OperationStatus,PostedBy,PostedAtUtc
            FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
            RETURN;
        END;
        IF @status<>'DRAFT' THROW 59922,N'Chỉ ghi sổ chứng từ DRAFT.',1;
        IF @type NOT IN('SPLIT','MERGE')
            THROW 59923,N'Chỉ SPLIT/MERGE được phép POST ở Giai đoạn 1; RECEIVE/ISSUE/SHIP/VOID/RECONCILE chưa được triển khai.',1;

        DECLARE @sourceCount int,@outputCount int;
        SELECT @sourceCount=COUNT(DISTINCT HandlingUnitId)
        FROM MES.FVN_HandlingUnitOperationLine
        WHERE OperationId=@OperationId AND LineRole='SOURCE';
        SELECT @outputCount=COUNT(DISTINCT HandlingUnitId)
        FROM MES.FVN_HandlingUnitOperationLine
        WHERE OperationId=@OperationId AND LineRole='OUTPUT';

        IF @type='SPLIT' AND (@sourceCount<>1 OR @outputCount<2)
            THROW 59924,N'SPLIT cần đúng 1 HU nguồn và ít nhất 2 HU đầu ra.',1;
        IF @type='MERGE' AND (@sourceCount<2 OR @outputCount<>1)
            THROW 59925,N'MERGE cần ít nhất 2 HU nguồn và đúng 1 HU đầu ra.',1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
            WHERE l.OperationId=@OperationId AND (h.SiteCode<>@site OR l.PartNo IS NULL)
        )
            THROW 59926,N'Tất cả HU trong chứng từ phải thuộc cùng Site của chứng từ.',1;

        IF (SELECT COUNT(DISTINCT PartNo)
            FROM MES.FVN_HandlingUnitOperationLine
            WHERE OperationId=@OperationId)<>1
            THROW 59931,N'SPLIT/MERGE chỉ được thực hiện giữa các HU cùng một PartNo.',1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            LEFT JOIN MES.FVN_HandlingUnitContent c
              ON c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
            WHERE l.OperationId=@OperationId
              AND (c.HandlingUnitContentId IS NULL OR c.PartNo<>l.PartNo
                   OR c.PackedQty<>l.Quantity)
        )
            THROW 59927,N'Dòng chứng từ phải khớp chính xác PartNo, LOT và toàn bộ số lượng của HU; cần tách HU trước khi chia nhỏ.',1;

        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine s
            JOIN MES.FVN_HandlingUnitOperationLine o
              ON o.OperationId=s.OperationId AND o.HandlingUnitId=s.HandlingUnitId
             AND o.LineRole='OUTPUT'
            WHERE s.OperationId=@OperationId AND s.LineRole='SOURCE'
        )
            THROW 59928,N'HU đầu ra phải có định danh mới, không được trùng HU nguồn.',1;

        IF EXISTS
        (
            SELECT 1
            FROM
            (
                SELECT OperationId,MaterialLotId,
                       SUM(CASE WHEN LineRole='SOURCE' THEN Quantity ELSE -Quantity END) AS DifferenceQty
                FROM MES.FVN_HandlingUnitOperationLine
                WHERE OperationId=@OperationId
                GROUP BY OperationId,MaterialLotId
            ) q
            WHERE q.DifferenceQty<>0
        )
            THROW 59929,N'Tổng số lượng nguồn và đầu ra phải cân bằng theo từng LOT.',1;

        /* Output QR must have a successful latest print before the source HU is retired. */
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitOperationLine l
            OUTER APPLY
            (
                SELECT TOP(1) p.PrintStatus
                FROM MES.FVN_HandlingUnitLabelPrint p
                WHERE p.LabelSubjectType='HU' AND p.LabelSubjectId=l.HandlingUnitId
                ORDER BY p.LabelPrintId DESC
            ) latest
            WHERE l.OperationId=@OperationId AND l.LineRole='OUTPUT'
              AND ISNULL(latest.PrintStatus,'')<>'PRINTED'
        )
            THROW 59954,N'Tất cả HU đầu ra phải có lượt in tem mới nhất PRINTED trước khi ghi sổ SPLIT/MERGE.',1;

        /* The command guard in migration 300 allows this transition only from this posting API. */
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_POST',@value=1;
        UPDATE MES.FVN_HandlingUnitOperation
           SET OperationStatus='POSTED',PostedBy=@ActorCode,PostedAtUtc=SYSUTCDATETIME()
        WHERE OperationId=@OperationId AND OperationStatus='DRAFT';
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_POST',@value=0;
        IF @@ROWCOUNT<>1 THROW 59930,N'Chứng từ đã được người khác ghi sổ hoặc thay đổi.',1;

        DECLARE @hu bigint,@role varchar(8),@key nvarchar(180),@to varchar(24),@event varchar(32);
        DECLARE hu_cursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT DISTINCT HandlingUnitId,LineRole
            FROM MES.FVN_HandlingUnitOperationLine
            WHERE OperationId=@OperationId
            ORDER BY LineRole,HandlingUnitId;
        OPEN hu_cursor;
        FETCH NEXT FROM hu_cursor INTO @hu,@role;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @key=N'OP'+CONVERT(nvarchar(20),@OperationId)+N'-'+@role+N'-'+CONVERT(nvarchar(20),@hu);
            SET @to=CASE WHEN @role='SOURCE' THEN 'RETIRED' ELSE 'IN_STOCK' END;
            SET @event=CASE WHEN @role='SOURCE'
                            THEN CASE WHEN @type='SPLIT' THEN 'SPLIT_SOURCE_RETIRED' ELSE 'MERGE_SOURCE_RETIRED' END
                            ELSE CASE WHEN @type='SPLIT' THEN 'SPLIT_OUTPUT_CREATED' ELSE 'MERGE_OUTPUT_CREATED' END END;
            EXEC MES.usp_FVN_HandlingUnit_Transition
                @HandlingUnitId=@hu,@ToState=@to,@EventType=@event,
                @IdempotencyKey=@key,@ActorCode=@ActorCode,
                @OperationId=@OperationId,@OperationLineId=NULL,
                @SourceDocumentType=N'HU_OPERATION',@SourceDocumentId=@OperationId;
            FETCH NEXT FROM hu_cursor INTO @hu,@role;
        END;
        CLOSE hu_cursor;
        DEALLOCATE hu_cursor;

        IF @started=1 COMMIT TRANSACTION;
        SELECT OperationId,OperationType,OperationStatus,PostedBy,PostedAtUtc
        FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId;
        SELECT HandlingUnitId,LifecycleState,HandlingUnitStatus
        FROM MES.vw_FVN_HandlingUnitCurrent
        WHERE HandlingUnitId IN
        (
            SELECT HandlingUnitId FROM MES.FVN_HandlingUnitOperationLine
            WHERE OperationId=@OperationId
        )
        ORDER BY HandlingUnitId;
    END TRY
    BEGIN CATCH
        EXEC sys.sp_set_session_context @key=N'FVN_HU_OPERATION_POST',@value=0;
        IF CURSOR_STATUS('local','hu_cursor')>=0 CLOSE hu_cursor;
        IF CURSOR_STATUS('local','hu_cursor')>-3 DEALLOCATE hu_cursor;
        IF XACT_STATE()<>0
        BEGIN
            IF @started=1 ROLLBACK TRANSACTION;
            ELSE IF @savepoint=1 AND XACT_STATE()=1 ROLLBACK TRANSACTION HUOperationPostSave;
        END;
        THROW;
    END CATCH;
END;
GO

IF OBJECT_ID(N'MES.tr_FVN_HULifecycle_SyncPhysicalStatus',N'TR') IS NULL
   OR OBJECT_ID(N'MES.tr_FVN_HUPhysicalStatus_Guard',N'TR') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P') IS NULL
    THROW 59940,N'Thiếu trigger/procedure sau khi cài migration 299.',1;
IF EXISTS
(
    SELECT 1 FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
    WHERE l.LifecycleState IN('RETIRED','CONSUMED','SHIPPED','VOID','HOLD')
      AND h.HandlingUnitStatus='SEALED'
)
    THROW 59941,N'Còn HU terminal/hold ở trạng thái vật lý SEALED.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('299',N'Physical HU status projection and atomic SPLIT/MERGE posting hardening');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299';
GO
