/*
 Migration 310 - WP2b posting step 1: component issue from HU, allocated per LOT.
 SQL Server 2016 compatible. Uses separate CREATE/ALTER batches.

 - Keeps the public procedure name, parameters and result column contract.
 - Adds a private single-LOT worker copied from the live, post-300 definition.
 - Persists the request fingerprint and exact LOT allocation in migration-309 ledger.
 - Calls the worker once per LOT in one transaction; retry replays stored allocations.
 - Keeps MULTILOT_HU_MODE unchanged. Multi-LOT remains blocked until all readers are ready.
 - Legacy completed requests using the pre-310 base idempotency key are replayed as-is.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP' THROW 61000,N'Migration 310 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='309')
    THROW 61001,N'Cần migration 309 trước migration 310.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310')
    THROW 61002,N'Migration 310 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P') IS NULL
    THROW 61003,N'Thiếu usp_FVN_ComponentIssue_PostHandlingUnit.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPosting',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotPostingLine',N'U') IS NULL
    THROW 61004,N'Thiếu ledger multi-LOT của migration 309.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') IS NOT NULL
    THROW 61005,N'Worker SingleLot đã tồn tại nhưng migration 310 chưa được ghi nhận; dừng để kiểm tra.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    /* Migration 309's first view rewrite accidentally dropped the 306a public columns
       (EffectivePackedQty, split/merge quantities and state handling). Restore the full
       contract and add only the required (HU,LOT) event correlation. */
    EXEC sys.sp_executesql N'
ALTER VIEW MES.vw_FVN_HandlingUnitWipBalance
AS
SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,
       c.PartNo,c.MaterialLotId,ml.LotNo AS LotNo,c.PackedQty,
       ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
       ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
       ISNULL(x.ConsumedQty,0) AS ConsumedQty,
       CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
            THEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS WipRemainingQty,
       CASE WHEN c.PackedQty-ISNULL(x.SplitOutQty,0)-ISNULL(x.MergeOutQty,0)-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0
            THEN c.PackedQty-ISNULL(x.SplitOutQty,0)-ISNULL(x.MergeOutQty,0)-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS PartNotIssuedQty,
       CASE
         WHEN h.HandlingUnitStatus=''VOID'' THEN ''VOID''
         WHEN c.PackedQty-ISNULL(x.SplitOutQty,0)-ISNULL(x.MergeOutQty,0)-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''SPLIT_IN_USE'' ELSE ''SPLIT_PART_WIP'' END
         WHEN c.PackedQty-ISNULL(x.SplitOutQty,0)-ISNULL(x.MergeOutQty,0)-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0 THEN ''PART_AVAILABLE''
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''WIP_IN_USE'' ELSE ''WIP_AVAILABLE'' END
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN ''NG_RETURNED''
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN ''CONSUMED''
         ELSE ''NOT_ISSUED'' END AS CartonMaterialState,
       h.HandlingUnitStatus,
       ISNULL(x.NgReturnedQty,0) AS NgReturnedQty,
       ISNULL(x.DirectReturnedQty,0) AS DirectReturnedQty,
       c.PackedQty-ISNULL(x.SplitOutQty,0)-ISNULL(x.MergeOutQty,0) AS EffectivePackedQty,
       ISNULL(x.SplitOutQty,0) AS SplitOutQty,
       ISNULL(x.SplitInQty,0) AS SplitInQty,
       ISNULL(x.MergeOutQty,0) AS MergeOutQty,
       ISNULL(x.MergeInQty,0) AS MergeInQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
OUTER APPLY
(
    SELECT
        SUM(CASE WHEN e.EventType=''OPENING_WIP'' THEN e.Quantity ELSE 0 END) AS OpeningWipQty,
        SUM(CASE WHEN e.EventType IN(''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''DIRECT_ISSUE'') THEN e.Quantity ELSE 0 END) AS IssuedToWipQty,
        SUM(CASE WHEN e.EventType=''CONSUME_FROM_WIP'' THEN e.Quantity ELSE 0 END) AS ConsumedQty,
        SUM(CASE WHEN e.EventType=''NG_RETURN'' THEN e.Quantity ELSE 0 END) AS NgReturnedQty,
        SUM(CASE WHEN e.EventType=''DIRECT_RETURN'' THEN e.Quantity ELSE 0 END) AS DirectReturnedQty,
        SUM(CASE WHEN e.EventType=''SPLIT_OUT'' THEN e.Quantity ELSE 0 END) AS SplitOutQty,
        SUM(CASE WHEN e.EventType=''SPLIT_IN'' THEN e.Quantity ELSE 0 END) AS SplitInQty,
        SUM(CASE WHEN e.EventType=''MERGE_OUT'' THEN e.Quantity ELSE 0 END) AS MergeOutQty,
        SUM(CASE WHEN e.EventType=''MERGE_IN'' THEN e.Quantity ELSE 0 END) AS MergeInQty
    FROM MES.FVN_HandlingUnitMaterialEvent e
    WHERE e.HandlingUnitId=h.HandlingUnitId
      AND e.MaterialLotId=c.MaterialLotId
) x;';
    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V')) NOT LIKE N'%e.MaterialLotId=c.MaterialLotId%'
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'EffectivePackedQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'SplitOutQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'SplitInQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'MergeOutQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'MergeInQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'DirectReturnedQty') IS NULL
        THROW 61023,N'View WIP per-LOT chưa giữ đủ public columns của 306a.',1;

    DECLARE @Original nvarchar(max),@Worker nvarchar(max),@p int,@e int;
    SELECT @Original=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P'));
    IF @Original IS NULL THROW 61006,N'Không đọc được định nghĩa thủ tục ComponentIssue hiện tại.',1;
    IF CHARINDEX(N'THROW 60710',@Original)=0
        THROW 61007,N'Thủ tục hiện tại không còn guard 60710 như audit; cần rà soát định nghĩa live trước khi vá.',1;
    IF CHARINDEX(N'@IdempotencyKey nvarchar(180)',@Original)=0
        THROW 61008,N'Không khớp chữ ký @IdempotencyKey của thủ tục hiện tại.',1;
    IF CHARINDEX(N'@PackedQty=b.EffectivePackedQty',@Original)=0
        THROW 61009,N'Định nghĩa live đã khác anchor EffectivePackedQty; dừng để rà soát thay vì vá mù.',1;

    IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotProcedureBackup',N'U') IS NULL
    BEGIN
        CREATE TABLE MES.FVN_HandlingUnitMultiLotProcedureBackup
        (
            ProcedureName sysname NOT NULL CONSTRAINT PK_FVN_HUMultiLotProcBackup PRIMARY KEY,
            OriginalDefinition nvarchar(max) NOT NULL,
            CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUMultiLotProcBackup_At DEFAULT(SYSUTCDATETIME())
        );
    END;
    IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotProcedureBackup
              WHERE ProcedureName=N'MES.usp_FVN_ComponentIssue_PostHandlingUnit')
        THROW 61010,N'Đã có bản backup định nghĩa ComponentIssue; dừng để tránh ghi đè backup.',1;
    INSERT MES.FVN_HandlingUnitMultiLotProcedureBackup(ProcedureName,OriginalDefinition)
    VALUES(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',@Original);

    /* Build a private worker from the exact live definition so prior business rules remain intact. */
    SET @Worker=REPLACE(@Original,
        N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',
        N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot');
    SET @Worker=REPLACE(@Worker,
        N'@IdempotencyKey nvarchar(180)',
        N'@IdempotencyKey nvarchar(180),@MaterialLotId bigint,@SuppressResult bit=0');
    SET @Worker=REPLACE(@Worker,
        N'AND h.HandlingUnitStatus=''SEALED'';',
        N'AND h.HandlingUnitStatus=''SEALED'' AND c.MaterialLotId=@MaterialLotId;');
    SET @Worker=REPLACE(@Worker,
        N'JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId',
        N'JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId AND b.MaterialLotId=c.MaterialLotId');
    IF CHARINDEX(N'c.MaterialLotId=@MaterialLotId',@Worker)=0
       OR CHARINDEX(N'b.MaterialLotId=c.MaterialLotId',@Worker)=0
        THROW 61011,N'Không gắn được bộ lọc MaterialLotId vào worker và balance view.',1;

    SET @p=CHARINDEX(N'IF (SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId)>1 THROW 60710',@Worker);
    IF @p=0 THROW 61012,N'Không tìm thấy guard 60710 để chuyển sang worker theo LOT.',1;
    /* The guard message itself contains ';' ("theo từng LOT; dùng chứng từ HU."), so ending at the first ';'
       leaves a dangling string fragment in the worker. End at the statement terminator ",1;" of the message instead. */
    SET @e=CHARINDEX(N'HU.'',1;',@Worker,@p);
    IF @e=0 THROW 61013,N'Không tìm thấy điểm kết thúc guard 60710.',1;
    SET @e=@e+LEN(N'HU.'',1;')-1;
    SET @Worker=STUFF(@Worker,@p,@e-@p+1,N'');
    IF CHARINDEX(N'THROW 60710',@Worker)>0 OR CHARINDEX(N'dùng chứng từ HU',@Worker)>0
        THROW 61025,N'Guard 60710 chưa được gỡ sạch khỏi worker.',1;
    SET @Worker=REPLACE(@Worker,
        N'SET NOCOUNT ON; SET XACT_ABORT ON;',
        N'SET NOCOUNT ON; SET XACT_ABORT ON; IF @MaterialLotId IS NULL THROW 61014,N''Worker bắt buộc MaterialLotId.'',1;');
    SET @Worker=REPLACE(@Worker,
        N'WHERE HandlingUnitId=@HuId AND EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'',''DIRECT_ISSUE'',''DIRECT_RETURN'');',
        N'WHERE HandlingUnitId=@HuId AND MaterialLotId=@LotId AND EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'',''DIRECT_ISSUE'',''DIRECT_RETURN'');');
    /* Match only the SELECT prefix so CRLF/LF formatting in OBJECT_DEFINITION is irrelevant. */
    SET @Worker=REPLACE(@Worker,
        N'SELECT HandlingUnitMaterialEventId,ComponentIssueLineId,InventoryTransactionId,Quantity',
        N'IF @SuppressResult=0 SELECT HandlingUnitMaterialEventId,ComponentIssueLineId,InventoryTransactionId,Quantity');
    SET @Worker=REPLACE(@Worker,
        N'SELECT @LineId ComponentIssueLineId,@TxnId InventoryTransactionId,@Quantity IssuedQty,',
        N'IF @SuppressResult=0 SELECT @LineId ComponentIssueLineId,@TxnId InventoryTransactionId,@Quantity IssuedQty,');
    IF CHARINDEX(N'@SuppressResult=0 SELECT',@Worker)=0
       OR CHARINDEX(N'MaterialLotId=@LotId AND EventType IN',@Worker)=0
       OR CHARINDEX(N'@PackedQty=b.EffectivePackedQty',@Worker)=0
        THROW 61015,N'Worker chưa được vá đầy đủ bộ lọc LOT/suppress result/PackedQty.',1;

    EXEC sys.sp_executesql @Worker;

    DECLARE @Wrapper nvarchar(max)=N'
ALTER PROCEDURE MES.usp_FVN_ComponentIssue_PostHandlingUnit
    @SiteCode nvarchar(30),@IssueNo nvarchar(80),@ComponentDemandLineId bigint,
    @HandlingUnitQrPayload nvarchar(120),@FromSlotId int,@ToSlotId int,
    @Quantity decimal(19,6),@IssuedBy nvarchar(100),@IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity<=0 OR NULLIF(LTRIM(RTRIM(@HandlingUnitQrPayload)),N'''') IS NULL
       OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'''') IS NULL
       OR NULLIF(LTRIM(RTRIM(@IssuedBy)),N'''') IS NULL
        THROW 58612,N''QR thùng, số lượng dương, người xuất và IdempotencyKey là bắt buộc.'',1;
    BEGIN TRY
      BEGIN TRANSACTION;
      DECLARE @HuId bigint,@PartNo nvarchar(100),@LotCount int,@DemandPlanLineId bigint,
              @Mode varchar(8),@Fingerprint varbinary(32),@PostId bigint,
              @Remaining decimal(19,6),@Available decimal(19,6),@Take decimal(19,6),
              @LotId bigint,@LineNo int,@ChildKey nvarchar(180),@WorkerLineId bigint,
              @WorkerTxnId bigint,@Expected int,@Actual int,@LockResult int;
      SELECT @HuId=h.HandlingUnitId
      FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
      WHERE h.SiteCode=@SiteCode AND h.QrPayload=@HandlingUnitQrPayload AND h.HandlingUnitStatus=''SEALED'';
      IF @HuId IS NULL THROW 58613,N''Thùng không tồn tại, khác Site hoặc chưa SEALED.'',1;

      SELECT @PartNo=MIN(c.PartNo),@LotCount=COUNT(*)
      FROM MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK)
      WHERE c.HandlingUnitId=@HuId;
      IF ISNULL(@LotCount,0)=0 THROW 61016,N''HU chưa có dòng nội dung LOT.'',1;
      IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HuId GROUP BY PartNo HAVING COUNT(*)>0 AND PartNo<>@PartNo)
          THROW 61017,N''HU chứa nhiều PartNo; không thể cấp linh kiện theo một dòng yêu cầu.'',1;
      SELECT @Mode=FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE'';
       IF @LotCount>1 AND ISNULL(@Mode,''BLOCK'')<>''ALLOW''
          AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotPosting
                         WHERE OperationCode=''COMPONENT_ISSUE'' AND IdempotencyKey=@IdempotencyKey)
           THROW 60710,N''HU nhiều LOT chưa được mở; MULTILOT_HU_MODE vẫn BLOCK.'',1;

      SELECT @DemandPlanLineId=dh.ProductionPlanLineId
      FROM MES.FVN_ComponentDemandLine dl
      JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId=dl.ComponentDemandId
      WHERE dl.ComponentDemandLineId=@ComponentDemandLineId AND dl.SiteCode=@SiteCode
        AND dl.ComponentPartNo=@PartNo;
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

      /* Replay a completed pre-310 single-LOT request with its original key. */
      IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey)
         AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotPosting
                        WHERE OperationCode=''COMPONENT_ISSUE'' AND IdempotencyKey=@IdempotencyKey)
      BEGIN
        IF NOT EXISTS
        (
          SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent e
          WHERE e.IdempotencyKey=@IdempotencyKey AND e.HandlingUnitId=@HuId
            AND e.SiteCode=@SiteCode
            AND e.EventType=''ISSUE_TO_WIP'' AND e.Quantity=@Quantity
            AND e.FromSlotId=@FromSlotId AND e.ToSlotId=@ToSlotId AND e.ReferenceNo=@IssueNo
            AND EXISTS(SELECT 1 FROM MES.FVN_ComponentIssueLine il
                       WHERE il.ComponentIssueLineId=e.ComponentIssueLineId
                         AND il.ComponentDemandLineId=@ComponentDemandLineId)
        )
            THROW 58616,N''IdempotencyKey đã được dùng cho dữ liệu xuất thùng khác.'',1;
        SELECT ComponentIssueLineId,InventoryTransactionId,Quantity AS IssuedQty,
               HandlingUnitId,MaterialLotId
        FROM MES.FVN_HandlingUnitMaterialEvent WHERE IdempotencyKey=@IdempotencyKey;
        COMMIT; RETURN;
      END;

      SET @Fingerprint=HASHBYTES(''SHA2_256'',CONVERT(varbinary(8000),
          CONCAT(N''SITE='',@SiteCode,N''|ISSUE='',@IssueNo,N''|DEMAND='',@ComponentDemandLineId,
                 N''|QR='',@HandlingUnitQrPayload,N''|FROM='',@FromSlotId,N''|TO='',@ToSlotId,
                 N''|QTY='',CONVERT(nvarchar(50),@Quantity))));
      SELECT @PostId=MultiLotPostId
      FROM MES.FVN_HandlingUnitMultiLotPosting WITH(UPDLOCK,HOLDLOCK)
      WHERE OperationCode=''COMPONENT_ISSUE'' AND IdempotencyKey=@IdempotencyKey;
      IF @PostId IS NOT NULL
      BEGIN
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotPosting
                      WHERE MultiLotPostId=@PostId AND RequestFingerprint=@Fingerprint
                        AND HandlingUnitId=@HuId AND SiteCode=@SiteCode AND RequestedQty=@Quantity)
            THROW 61018,N''IdempotencyKey đã được dùng cho yêu cầu cấp linh kiện khác.'',1;
        IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotPostingLine WHERE MultiLotPostId=@PostId)
            THROW 61019,N''Ledger phân bổ LOT bị thiếu dòng; cần đối soát, không tự phân bổ lại.'',1;
      END
      ELSE
      BEGIN
        INSERT MES.FVN_HandlingUnitMultiLotPosting
            (OperationCode,IdempotencyKey,RequestFingerprint,HandlingUnitId,SiteCode,RequestedQty,CreatedBy)
        VALUES(''COMPONENT_ISSUE'',@IdempotencyKey,@Fingerprint,@HuId,@SiteCode,@Quantity,@IssuedBy);
        SET @PostId=CONVERT(bigint,SCOPE_IDENTITY());

        IF EXISTS
        (
          SELECT 1 FROM MES.FVN_HandlingUnitContent c
          LEFT JOIN MES.vw_FVN_InventoryLotBalance f
            ON f.SiteCode=@SiteCode AND f.PartNo=c.PartNo AND f.MaterialLotId=c.MaterialLotId
          WHERE c.HandlingUnitId=@HuId AND f.MaterialLotId IS NULL
        )
            THROW 58617,N''Không xác định được khóa FIFO của một LOT trên thùng.'',1;

        SET @Remaining=@Quantity; SET @LineNo=0;
        DECLARE lot_cursor CURSOR LOCAL FAST_FORWARD FOR
          SELECT c.MaterialLotId,
                 b.EffectivePackedQty-ISNULL(x.AttributedQty,0) AS RemainingHuQty
          FROM MES.FVN_HandlingUnitContent c
          JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
          JOIN MES.vw_FVN_HandlingUnitWipBalance b
            ON b.HandlingUnitId=c.HandlingUnitId AND b.MaterialLotId=c.MaterialLotId
          JOIN MES.vw_FVN_InventoryLotBalance f
            ON f.SiteCode=@SiteCode AND f.PartNo=c.PartNo AND f.MaterialLotId=c.MaterialLotId
          OUTER APPLY
          (
            SELECT SUM(CASE WHEN e.EventType=''DIRECT_RETURN'' THEN -e.Quantity ELSE e.Quantity END) AS AttributedQty
            FROM MES.FVN_HandlingUnitMaterialEvent e
            WHERE e.HandlingUnitId=c.HandlingUnitId AND e.MaterialLotId=c.MaterialLotId
              AND e.EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'',''DIRECT_ISSUE'',''DIRECT_RETURN'')
          ) x
          WHERE c.HandlingUnitId=@HuId
          ORDER BY MES.ufn_FVN_ComponentLotFifoDate(ml.LotNo,f.FifoAtUtc),ml.LotNo,c.MaterialLotId;
        OPEN lot_cursor;
        FETCH NEXT FROM lot_cursor INTO @LotId,@Available;
        WHILE @@FETCH_STATUS=0 AND @Remaining>0
        BEGIN
          IF ISNULL(@Available,0)>0
          BEGIN
            SET @Take=CASE WHEN @Available<@Remaining THEN @Available ELSE @Remaining END;
            SET @LineNo=@LineNo+1;
            /* Preserve the legacy key for one-LOT HU: NO_TRACK_ISSUE voucher and existing
               callers resolve ComponentIssueLine by the public idempotency key. */
            SET @ChildKey=CASE WHEN @LotCount=1 THEN @IdempotencyKey
                ELSE N''ML:''+CONVERT(nvarchar(64),HASHBYTES(''SHA2_256'',
                    CONVERT(varbinary(8000),N''COMPONENT_ISSUE|''+@IdempotencyKey+N''|''+CONVERT(nvarchar(20),@LotId))),2) END;
            INSERT MES.FVN_HandlingUnitMultiLotPostingLine
                (MultiLotPostId,[LineNo],MaterialLotId,AllocatedQty,ChildIdempotencyKey)
            VALUES(@PostId,@LineNo,@LotId,@Take,@ChildKey);
            SET @Remaining=@Remaining-@Take;
          END;
          FETCH NEXT FROM lot_cursor INTO @LotId,@Available;
        END;
        CLOSE lot_cursor; DEALLOCATE lot_cursor;
        IF @Remaining>0
            THROW 58614,N''Số lượng yêu cầu vượt số lượng còn lại của HU theo từng LOT.'',1;
      END;

      DECLARE child_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT MaterialLotId,AllocatedQty,ChildIdempotencyKey
        FROM MES.FVN_HandlingUnitMultiLotPostingLine
        WHERE MultiLotPostId=@PostId ORDER BY [LineNo];
      OPEN child_cursor;
      FETCH NEXT FROM child_cursor INTO @LotId,@Take,@ChildKey;
      WHILE @@FETCH_STATUS=0
      BEGIN
        EXEC MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot
            @SiteCode=@SiteCode,@IssueNo=@IssueNo,@ComponentDemandLineId=@ComponentDemandLineId,
            @HandlingUnitQrPayload=@HandlingUnitQrPayload,@FromSlotId=@FromSlotId,@ToSlotId=@ToSlotId,
            @Quantity=@Take,@IssuedBy=@IssuedBy,@IdempotencyKey=@ChildKey,
            @MaterialLotId=@LotId,@SuppressResult=1;
        FETCH NEXT FROM child_cursor INTO @LotId,@Take,@ChildKey;
      END;
      CLOSE child_cursor; DEALLOCATE child_cursor;

      DECLARE @Result TABLE
      (
        [LineNo] int NOT NULL,
        ComponentIssueLineId bigint NOT NULL,
        InventoryTransactionId bigint NOT NULL,
        IssuedQty decimal(19,6) NOT NULL,
        HandlingUnitId bigint NOT NULL,
        MaterialLotId bigint NOT NULL
      );
      INSERT @Result([LineNo],ComponentIssueLineId,InventoryTransactionId,IssuedQty,HandlingUnitId,MaterialLotId)
      SELECT l.[LineNo],e.ComponentIssueLineId,e.InventoryTransactionId,e.Quantity,e.HandlingUnitId,e.MaterialLotId
      FROM MES.FVN_HandlingUnitMultiLotPostingLine l
      JOIN MES.FVN_HandlingUnitMaterialEvent e ON e.IdempotencyKey=l.ChildIdempotencyKey
        AND e.HandlingUnitId=@HuId AND e.EventType=''ISSUE_TO_WIP''
      WHERE l.MultiLotPostId=@PostId;
      SELECT @Expected=COUNT(*) FROM MES.FVN_HandlingUnitMultiLotPostingLine WHERE MultiLotPostId=@PostId;
      SELECT @Actual=COUNT(*) FROM @Result;
      IF @Actual<>@Expected
          THROW 61020,N''Thiếu event/InventoryTransaction của một LOT sau khi cấp; rollback toàn bộ.'',1;

      COMMIT;
      SELECT ComponentIssueLineId,InventoryTransactionId,IssuedQty,HandlingUnitId,MaterialLotId
      FROM @Result ORDER BY [LineNo];
    END TRY
    BEGIN CATCH
      IF XACT_STATE()<>0 ROLLBACK;
      THROW;
    END CATCH
END;';
    EXEC sys.sp_executesql @Wrapper;

    IF OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) LIKE N'%HU nhiều LOT: thủ tục này chưa ghi sổ theo từng LOT%'
        THROW 61021,N'Public ComponentIssue vẫn còn guard 60710 cũ.',1;
    IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') IS NULL
        THROW 61022,N'Thiếu worker SingleLot sau khi tạo.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('310',N'WP2b step 1: atomic per-LOT component issue posting with persisted idempotent allocation');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

/* Read-only postcheck. Multi-LOT mode remains BLOCK; reader registry is not promoted. */
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='310';
SELECT
    OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P') AS PublicProcedureObjectId,
    OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot',N'P') AS SingleLotWorkerObjectId,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit',N'P')) NOT LIKE N'%HU nhiều LOT: thủ tục này chưa ghi sổ theo từng LOT%' THEN 1 ELSE 0 END AS PublicIssuePerLotWrapperInstalled,
    CASE WHEN OBJECT_DEFINITION(OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V')) LIKE N'%e.MaterialLotId=c.MaterialLotId%' THEN 1 ELSE 0 END AS WipBalancePerLot,
    COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'EffectivePackedQty') AS EffectivePackedQtyColumnLength,
    (SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE') AS MultiLotMode,
    (SELECT Status FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderName=N'MES.usp_FVN_ComponentIssue_PostHandlingUnit') AS ReaderRegistryStatus;
GO
