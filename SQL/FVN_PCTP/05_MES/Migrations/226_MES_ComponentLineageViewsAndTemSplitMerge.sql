/*
 Migration 226: split / merge component cartons without moving canonical stock.

 Rules:
   - FVN_InventoryBalance and FVN_InventoryTransaction are not written by split/merge.
   - A HU can be split/merged only while its whole effective quantity is still in PART (never issued to WIP).
   - Merge accepts only the same SiteCode + PartNo + MaterialLotId.
   - Source quantities must equal target quantities; a posting trigger validates the persisted lines.
   - SPLIT_OUT / MERGE_OUT reduce the source HU's effective packed quantity; target HUs are born with their
     own PackedQty, while SPLIT_IN / MERGE_IN are immutable lineage evidence (not an extra quantity).
   - New carton QR: FVN1|<InternalLotNo>|<TemNo>. No composite LOT is created.
 Apply after 225 (which follows 224, 196 and 192). SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61200, 'Migration 226 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '225')
    THROW 61201, 'Migration 225 must be applied before 226.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '224')
    THROW 61202, 'Migration 224 must be applied before 226.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '196')
    THROW 61203, 'Migration 196 must be applied before 226.', 1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent', N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance', N'V') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnitContent', N'U') IS NULL
    THROW 61204, 'HandlingUnit material event / balance / content objects are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '226')
    THROW 61205, 'Migration 226 was already applied.', 1;
GO

/* ==================== 1. Header + lines: immutable lineage ==================== */
IF OBJECT_ID(N'MES.FVN_HandlingUnitSplitMerge', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_HandlingUnitSplitMerge
    (
        SplitMergeId       bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_HUSplitMerge PRIMARY KEY,
        SiteCode           nvarchar(30) NOT NULL,
        OperationType      varchar(8) NOT NULL,
        Status             varchar(8) NOT NULL CONSTRAINT DF_FVN_HUSplitMerge_Status DEFAULT('OPEN'),
        Reason             nvarchar(400) NOT NULL,
        ActorCode          nvarchar(128) NOT NULL,
        IdempotencyKey     nvarchar(180) NOT NULL,
        CreatedAtUtc       datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUSplitMerge_At DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT UQ_FVN_HUSplitMerge_Idempotency UNIQUE(IdempotencyKey),
        CONSTRAINT CK_FVN_HUSplitMerge_Type CHECK(OperationType IN('SPLIT','MERGE')),
        CONSTRAINT CK_FVN_HUSplitMerge_Status CHECK(Status IN('OPEN','POSTED')),
        CONSTRAINT FK_FVN_HUSplitMerge_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode)
    );
END;
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnitSplitMergeLine', N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_HandlingUnitSplitMergeLine
    (
        SplitMergeLineId   bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_HUSplitMergeLine PRIMARY KEY,
        SplitMergeId       bigint NOT NULL,
        LineSeq            int NOT NULL,
        LineRole           varchar(8) NOT NULL,
        HandlingUnitId     bigint NOT NULL,
        SiteCode           nvarchar(30) NOT NULL,
        PartNo             nvarchar(100) NOT NULL,
        MaterialLotId      bigint NOT NULL,
        Quantity           decimal(19,6) NOT NULL,
        CreatedAtUtc       datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUSplitMergeLine_At DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT UQ_FVN_HUSplitMergeLine_Seq UNIQUE(SplitMergeId, LineSeq),
        CONSTRAINT UQ_FVN_HUSplitMergeLine_HU UNIQUE(SplitMergeId, LineRole, HandlingUnitId),
        CONSTRAINT FK_FVN_HUSplitMergeLine_Header FOREIGN KEY(SplitMergeId) REFERENCES MES.FVN_HandlingUnitSplitMerge(SplitMergeId),
        CONSTRAINT FK_FVN_HUSplitMergeLine_HU FOREIGN KEY(HandlingUnitId) REFERENCES MES.FVN_HandlingUnit(HandlingUnitId),
        CONSTRAINT FK_FVN_HUSplitMergeLine_Lot FOREIGN KEY(MaterialLotId) REFERENCES MES.FVN_MaterialLot(MaterialLotId),
        CONSTRAINT CK_FVN_HUSplitMergeLine_Role CHECK(LineRole IN('SOURCE','TARGET')),
        CONSTRAINT CK_FVN_HUSplitMergeLine_Qty CHECK(Quantity > 0)
    );
    CREATE INDEX IX_FVN_HUSplitMergeLine_HU ON MES.FVN_HandlingUnitSplitMergeLine(HandlingUnitId, SplitMergeId)
        INCLUDE(LineRole, MaterialLotId, Quantity);
END;
GO
IF COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent', N'SplitMergeLineId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD SplitMergeLineId bigint NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_HU_MaterialEvent_SplitMergeLine')
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT FK_FVN_HU_MaterialEvent_SplitMergeLine
        FOREIGN KEY(SplitMergeLineId) REFERENCES MES.FVN_HandlingUnitSplitMergeLine(SplitMergeLineId);
GO

/* Rebuild the 192/196 event guards to include the four non-stock carton lineage events. */
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_HU_MaterialEvent_Type' AND parent_object_id = OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent'))
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Type;
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_HU_MaterialEvent_Reference' AND parent_object_id = OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent'))
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Reference;
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_HU_MaterialEvent_Slots' AND parent_object_id = OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent'))
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Slots;
GO
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Type
CHECK(EventType IN('ISSUE_TO_WIP','CONSUME_FROM_WIP','OPENING_WIP','NG_RETURN','REPLACEMENT_ISSUE',
                   'DIRECT_ISSUE','DIRECT_RETURN','SPLIT_OUT','SPLIT_IN','MERGE_OUT','MERGE_IN'));
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Reference CHECK(
      (EventType='ISSUE_TO_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NOT NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType='CONSUME_FROM_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NOT NULL AND ProductionLotId IS NOT NULL)
   OR (EventType='OPENING_WIP' AND InventoryTransactionId IS NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType='NG_RETURN' AND InventoryTransactionId IS NOT NULL AND NgReturnLineId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType='REPLACEMENT_ISSUE' AND InventoryTransactionId IS NOT NULL AND ComponentRequestLineId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType IN('DIRECT_ISSUE','DIRECT_RETURN') AND InventoryTransactionId IS NOT NULL AND WhVoucherPostingId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType IN('SPLIT_OUT','SPLIT_IN','MERGE_OUT','MERGE_IN')
       AND InventoryTransactionId IS NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL
       AND ComponentRequestLineId IS NULL AND NgReturnLineId IS NULL AND WhVoucherPostingId IS NULL AND SplitMergeLineId IS NOT NULL));
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Slots CHECK(
      (EventType='ISSUE_TO_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NOT NULL)
   OR (EventType='CONSUME_FROM_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NULL)
   OR (EventType='OPENING_WIP' AND FromSlotId IS NULL AND ToSlotId IS NOT NULL)
   OR (EventType IN('NG_RETURN','REPLACEMENT_ISSUE','DIRECT_ISSUE','DIRECT_RETURN') AND FromSlotId IS NOT NULL AND ToSlotId IS NOT NULL)
   OR (EventType IN('SPLIT_OUT','SPLIT_IN','MERGE_OUT','MERGE_IN') AND FromSlotId IS NULL AND ToSlotId IS NULL));
GO

IF OBJECT_ID(N'MES.tr_FVN_HUSplitMergeLine_AppendOnly', N'TR') IS NULL
EXEC(N'CREATE TRIGGER MES.tr_FVN_HUSplitMergeLine_AppendOnly
ON MES.FVN_HandlingUnitSplitMergeLine AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted i JOIN MES.FVN_HandlingUnitSplitMerge h ON h.SplitMergeId=i.SplitMergeId WHERE h.Status<>''OPEN'')
        THROW 61206, N''Cannot append a line to a non-open HandlingUnit split/merge.'', 1;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM MES.FVN_HandlingUnitSplitMerge h
            JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=i.HandlingUnitId
            JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=hu.HandlingUnitId
            WHERE h.SplitMergeId=i.SplitMergeId AND h.SiteCode=i.SiteCode
              AND hu.SiteCode=i.SiteCode AND c.PartNo=i.PartNo AND c.MaterialLotId=i.MaterialLotId
        )
    )
        THROW 61206, N''Split/merge line must match its header, carton, PartNo and MaterialLotId.'', 1;
    IF EXISTS(SELECT 1 FROM deleted)
        THROW 61206, N''HandlingUnit split/merge lines are immutable.'', 1;
END');
GO
IF OBJECT_ID(N'MES.tr_FVN_HUSplitMerge_HeaderImmutable', N'TR') IS NULL
EXEC(N'CREATE TRIGGER MES.tr_FVN_HUSplitMerge_HeaderImmutable
ON MES.FVN_HandlingUnitSplitMerge AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted i LEFT JOIN deleted d ON d.SplitMergeId=i.SplitMergeId WHERE d.SplitMergeId IS NULL AND i.Status<>''OPEN'')
        THROW 61207, N''A HandlingUnit split/merge must be created OPEN.'', 1;
    IF EXISTS(SELECT 1 FROM deleted WHERE Status = ''POSTED'')
        THROW 61207, N''A posted HandlingUnit split/merge is immutable.'', 1;
END');
GO
IF OBJECT_ID(N'MES.tr_FVN_HU_MaterialEvent_SplitMergeValidate', N'TR') IS NULL
EXEC(N'CREATE TRIGGER MES.tr_FVN_HU_MaterialEvent_SplitMergeValidate
ON MES.FVN_HandlingUnitMaterialEvent AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted e
        LEFT JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.SplitMergeLineId=e.SplitMergeLineId
        LEFT JOIN MES.FVN_HandlingUnitSplitMerge h ON h.SplitMergeId=l.SplitMergeId
        WHERE e.EventType IN (''SPLIT_OUT'',''SPLIT_IN'',''MERGE_OUT'',''MERGE_IN'')
          AND
          (
              l.SplitMergeLineId IS NULL OR h.Status<>''OPEN''
              OR e.HandlingUnitId<>l.HandlingUnitId OR e.SiteCode<>l.SiteCode
              OR e.PartNo<>l.PartNo OR e.MaterialLotId<>l.MaterialLotId OR e.Quantity<>l.Quantity
              OR (e.EventType IN (''SPLIT_OUT'',''MERGE_OUT'') AND l.LineRole<>''SOURCE'')
              OR (e.EventType IN (''SPLIT_IN'',''MERGE_IN'') AND l.LineRole<>''TARGET'')
              OR (e.EventType IN (''SPLIT_OUT'',''SPLIT_IN'') AND h.OperationType<>''SPLIT'')
              OR (e.EventType IN (''MERGE_OUT'',''MERGE_IN'') AND h.OperationType<>''MERGE'')
          )
    )
        THROW 61227, N''HandlingUnit split/merge event does not match its open operation line.'', 1;
END');
GO
IF OBJECT_ID(N'MES.tr_FVN_HUSplitMerge_ValidatePost', N'TR') IS NULL
EXEC(N'CREATE TRIGGER MES.tr_FVN_HUSplitMerge_ValidatePost
ON MES.FVN_HandlingUnitSplitMerge AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN deleted d ON d.SplitMergeId = i.SplitMergeId
        WHERE d.Status = ''OPEN'' AND i.Status = ''POSTED''
          AND
          (
              (SELECT ISNULL(SUM(l.Quantity),0) FROM MES.FVN_HandlingUnitSplitMergeLine l WHERE l.SplitMergeId=i.SplitMergeId AND l.LineRole=''SOURCE'')
              <>
              (SELECT ISNULL(SUM(l.Quantity),0) FROM MES.FVN_HandlingUnitSplitMergeLine l WHERE l.SplitMergeId=i.SplitMergeId AND l.LineRole=''TARGET'')
              OR (i.OperationType=''SPLIT'' AND
                  ((SELECT COUNT(*) FROM MES.FVN_HandlingUnitSplitMergeLine l WHERE l.SplitMergeId=i.SplitMergeId AND l.LineRole=''SOURCE'')<>1
                   OR (SELECT COUNT(*) FROM MES.FVN_HandlingUnitSplitMergeLine l WHERE l.SplitMergeId=i.SplitMergeId AND l.LineRole=''TARGET'')<>1))
              OR (i.OperationType=''MERGE'' AND
                  ((SELECT COUNT(*) FROM MES.FVN_HandlingUnitSplitMergeLine l WHERE l.SplitMergeId=i.SplitMergeId AND l.LineRole=''SOURCE'')<2
                   OR (SELECT COUNT(*) FROM MES.FVN_HandlingUnitSplitMergeLine l WHERE l.SplitMergeId=i.SplitMergeId AND l.LineRole=''TARGET'')<>1))
              OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine l WHERE l.SplitMergeId=i.SplitMergeId AND l.SiteCode<>i.SiteCode)
              OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine l
                        WHERE l.SplitMergeId=i.SplitMergeId
                          AND (l.PartNo<>(SELECT TOP(1) x.PartNo FROM MES.FVN_HandlingUnitSplitMergeLine x WHERE x.SplitMergeId=i.SplitMergeId)
                            OR l.MaterialLotId<>(SELECT TOP(1) x.MaterialLotId FROM MES.FVN_HandlingUnitSplitMergeLine x WHERE x.SplitMergeId=i.SplitMergeId)))
              OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine s
                        JOIN MES.FVN_HandlingUnitSplitMergeLine t ON t.SplitMergeId=s.SplitMergeId
                        WHERE s.SplitMergeId=i.SplitMergeId AND s.LineRole=''SOURCE'' AND t.LineRole=''TARGET''
                          AND s.HandlingUnitId=t.HandlingUnitId)
              OR EXISTS
                 (
                    SELECT l.SplitMergeLineId
                    FROM MES.FVN_HandlingUnitSplitMergeLine l
                    LEFT JOIN MES.FVN_HandlingUnitMaterialEvent e ON e.SplitMergeLineId=l.SplitMergeLineId
                    WHERE l.SplitMergeId=i.SplitMergeId
                    GROUP BY l.SplitMergeLineId
                    HAVING COUNT(e.HandlingUnitMaterialEventId)<>1
                 )
          )
    )
        THROW 61208, N''Source and target carton quantities / line roles do not balance.'', 1;
END');
GO

/* ==================== 2. Canonical per-carton balance ==================== */
GO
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
         WHEN h.HandlingUnitStatus='VOID' THEN 'VOID'
         WHEN c.PackedQty-ISNULL(x.SplitOutQty,0)-ISNULL(x.MergeOutQty,0)-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'SPLIT_IN_USE' ELSE 'SPLIT_PART_WIP' END
         WHEN c.PackedQty-ISNULL(x.SplitOutQty,0)-ISNULL(x.MergeOutQty,0)-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)>0 THEN 'PART_AVAILABLE'
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)>0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'WIP_IN_USE' ELSE 'WIP_AVAILABLE' END
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN 'NG_RETURNED'
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'CONSUMED'
         ELSE 'NOT_ISSUED' END AS CartonMaterialState,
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
        SUM(CASE WHEN e.EventType='OPENING_WIP' THEN e.Quantity ELSE 0 END) AS OpeningWipQty,
        SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','DIRECT_ISSUE') THEN e.Quantity ELSE 0 END) AS IssuedToWipQty,
        SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) AS ConsumedQty,
        SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) AS NgReturnedQty,
        SUM(CASE WHEN e.EventType='DIRECT_RETURN' THEN e.Quantity ELSE 0 END) AS DirectReturnedQty,
        SUM(CASE WHEN e.EventType='SPLIT_OUT' THEN e.Quantity ELSE 0 END) AS SplitOutQty,
        SUM(CASE WHEN e.EventType='SPLIT_IN' THEN e.Quantity ELSE 0 END) AS SplitInQty,
        SUM(CASE WHEN e.EventType='MERGE_OUT' THEN e.Quantity ELSE 0 END) AS MergeOutQty,
        SUM(CASE WHEN e.EventType='MERGE_IN' THEN e.Quantity ELSE 0 END) AS MergeInQty
    FROM MES.FVN_HandlingUnitMaterialEvent e
    WHERE e.HandlingUnitId=h.HandlingUnitId
) x;
GO

/* The original 186/196 post proc checked content.PackedQty and ignored carton split/merge outs.
   Rebind its physical cap to EffectivePackedQty so a split source cannot issue more than its remainder. */
DECLARE @huPostDef nvarchar(max),@huPostNew nvarchar(max),@huPostAt int;
SET @huPostDef=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
IF @huPostDef IS NULL THROW 61217,'usp_FVN_ComponentIssue_PostHandlingUnit is missing.',1;
IF CHARINDEX(N'@PackedQty=c.PackedQty',@huPostDef)>0
BEGIN
    SET @huPostNew=REPLACE(@huPostDef,N'@PackedQty=c.PackedQty',N'@PackedQty=b.EffectivePackedQty');
    SET @huPostNew=REPLACE(@huPostNew,
        N'JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId',
        N'JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
     JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId');
    IF CHARINDEX(N'@PackedQty=b.EffectivePackedQty',@huPostNew)=0
       OR CHARINDEX(N'vw_FVN_HandlingUnitWipBalance b',@huPostNew)=0
        THROW 61218,'PostHandlingUnit definition did not match the expected split-balance anchors.',1;
    SET @huPostAt=CHARINDEX(N'CREATE',@huPostNew);
    IF @huPostAt=0 THROW 61219,'Cannot locate CREATE in PostHandlingUnit definition.',1;
    SET @huPostNew=STUFF(@huPostNew,@huPostAt,6,N'ALTER');
    EXEC(@huPostNew);
END
ELSE IF CHARINDEX(N'@PackedQty=b.EffectivePackedQty',@huPostDef)=0
     OR CHARINDEX(N'vw_FVN_HandlingUnitWipBalance b',@huPostDef)=0
    THROW 61219,'PostHandlingUnit is missing the effective carton quantity or its balance-view join.',1;
GO

/* ==================== 3. Non-cross-joined ticket-level replacement lots ==================== */
IF OBJECT_ID(N'MES.vw_FVN_LotReplacementTicketLot', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_LotReplacementTicketLot;
GO
CREATE VIEW MES.vw_FVN_LotReplacementTicketLot
AS
WITH TicketMeta AS
(
    SELECT h.SiteCode,h.PhieuKhachTraId AS ReturnTicketId,h.PartNo,
           MAX(h.NgayGiao) AS NgayGiao,MAX(h.DinhDanhPhieuGiao) AS DinhDanhPhieuGiao
    FROM dbo.FVN_HangChoGiao h
    WHERE h.PhieuKhachTraId IS NOT NULL AND h.MaterialLotId IS NOT NULL
    GROUP BY h.SiteCode,h.PhieuKhachTraId,h.PartNo
),
Originals AS
(
    SELECT ct.SiteCode,ct.PhieuTraHangId AS ReturnTicketId,ct.PartNo,
           CAST('ORIGINAL' AS varchar(12)) AS LinkRole,ct.MaterialLotId,ml.LotNo,
           SUM(CONVERT(decimal(19,6),ct.SoLuong)) AS Quantity,
           tm.NgayGiao,tm.DinhDanhPhieuGiao
    FROM dbo.FVN_PhieuTraHangCT ct
    JOIN TicketMeta tm
      ON tm.SiteCode=ct.SiteCode AND tm.ReturnTicketId=ct.PhieuTraHangId AND tm.PartNo=ct.PartNo
    JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode=ct.SiteCode AND ml.PartNo=ct.PartNo AND ml.MaterialLotId=ct.MaterialLotId
    WHERE ct.MaterialLotId IS NOT NULL
    GROUP BY ct.SiteCode,ct.PhieuTraHangId,ct.PartNo,ct.MaterialLotId,ml.LotNo,tm.NgayGiao,tm.DinhDanhPhieuGiao
),
Replacements AS
(
    SELECT h.SiteCode,h.PhieuKhachTraId AS ReturnTicketId,h.PartNo,
           CAST('REPLACEMENT' AS varchar(12)) AS LinkRole,h.MaterialLotId,ml.LotNo,
           SUM(CONVERT(decimal(19,6),h.SoLuong)) AS Quantity,
           MAX(h.NgayGiao) AS NgayGiao,MAX(h.DinhDanhPhieuGiao) AS DinhDanhPhieuGiao
    FROM dbo.FVN_HangChoGiao h
    JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode=h.SiteCode AND ml.PartNo=h.PartNo AND ml.MaterialLotId=h.MaterialLotId
    WHERE h.PhieuKhachTraId IS NOT NULL AND h.MaterialLotId IS NOT NULL
      AND EXISTS (SELECT 1 FROM dbo.FVN_PhieuTraHangCT ct
                  WHERE ct.SiteCode=h.SiteCode AND ct.PhieuTraHangId=h.PhieuKhachTraId
                    AND ct.PartNo=h.PartNo AND ct.MaterialLotId IS NOT NULL)
    GROUP BY h.SiteCode,h.PhieuKhachTraId,h.PartNo,h.MaterialLotId,ml.LotNo
)
SELECT SiteCode,ReturnTicketId,PartNo,LinkRole,MaterialLotId,LotNo,Quantity,NgayGiao,DinhDanhPhieuGiao FROM Originals
UNION ALL
SELECT SiteCode,ReturnTicketId,PartNo,LinkRole,MaterialLotId,LotNo,Quantity,NgayGiao,DinhDanhPhieuGiao FROM Replacements;
GO

/* Existing composite return LOT rows remain untouched. New rows / changed LOT values must be one LOT per line. */
IF OBJECT_ID(N'dbo.tr_FVN_PhieuTraHangCT_SingleLotGuard', N'TR') IS NULL
EXEC(N'
CREATE TRIGGER dbo.tr_FVN_PhieuTraHangCT_SingleLotGuard
ON dbo.FVN_PhieuTraHangCT
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        LEFT JOIN deleted d ON d.Id=i.Id
        WHERE CHARINDEX(N'','',ISNULL(i.LotNo,N''''))>0
          AND (d.Id IS NULL OR ISNULL(d.LotNo,N'''')<>ISNULL(i.LotNo,N''''))
    )
        THROW 61209, N''Mỗi dòng phiếu trả chỉ được chứa một LOT; hãy tạo mỗi LOT thành một dòng riêng.'', 1;
END');
GO

/* ==================== 4. Shared validation helpers ==================== */
IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_Split', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_Split;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentHU_Split
    @SiteCode nvarchar(30), @SourceQrPayload nvarchar(120), @SplitQty decimal(19,6),
    @Reason nvarchar(400), @ActorCode nvarchar(128), @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @SourceQrPayload=NULLIF(LTRIM(RTRIM(@SourceQrPayload)),N'');
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @SiteCode=N'' OR @SourceQrPayload IS NULL OR @SplitQty IS NULL OR @SplitQty<=0
       OR @Reason IS NULL OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 61210, 'Site, source QR, positive split quantity, reason, actor and idempotency key are required.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @ExistingId bigint;
        SELECT @ExistingId=SplitMergeId FROM MES.FVN_HandlingUnitSplitMerge WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey AND OperationType='SPLIT';
        IF @ExistingId IS NOT NULL
        BEGIN
            IF NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine l
                JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
                WHERE l.SplitMergeId=@ExistingId AND l.LineRole='SOURCE'
                  AND h.QrPayload=@SourceQrPayload AND l.Quantity=@SplitQty
            )
                THROW 61228, 'Split idempotency key was reused with a different source QR or quantity.', 1;
            COMMIT TRANSACTION;
            SELECT h.HandlingUnitId,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,
                   l.Quantity AS SplitQty,@ExistingId AS SplitMergeId
            FROM MES.FVN_HandlingUnitSplitMergeLine l
            JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
            WHERE l.SplitMergeId=@ExistingId AND l.LineRole='TARGET';
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WHERE IdempotencyKey=@IdempotencyKey)
            THROW 61229, 'Split idempotency key belongs to another operation type.', 1;

        DECLARE @Lock int,@Resource nvarchar(255)=N'FVN_HU_SPLITMERGE:'+@SourceQrPayload;
        EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
        IF @Lock<0 THROW 61211, 'Cannot lock source carton for split.', 1;

        DECLARE @HuId bigint,@PartNo nvarchar(100),@LotId bigint,@LotNo nvarchar(120),
                @ProductionLotCode nvarchar(120),@EffectiveQty decimal(19,6),@PartQty decimal(19,6),
                @WipQty decimal(19,6),@IssuedQty decimal(19,6),@OpeningQty decimal(19,6),
                @ConsumedQty decimal(19,6),@NgQty decimal(19,6),@DirectReturnQty decimal(19,6),
                @Status varchar(16),@ShippedAt datetime2(3);
        SELECT @HuId=h.HandlingUnitId,@Status=h.HandlingUnitStatus,@ShippedAt=h.ShippedAtUtc,
               @PartNo=c.PartNo,@LotId=c.MaterialLotId,@ProductionLotCode=c.ProductionLotCode
        FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK) ON c.HandlingUnitId=h.HandlingUnitId
        WHERE h.SiteCode=@SiteCode AND h.QrPayload=@SourceQrPayload;
        IF @HuId IS NULL THROW 61212, 'Source carton QR was not found in this Site.', 1;

        SELECT @LotNo=LotNo FROM MES.FVN_MaterialLot WHERE MaterialLotId=@LotId AND SiteCode=@SiteCode AND PartNo=@PartNo;
        SELECT @EffectiveQty=EffectivePackedQty,@PartQty=PartNotIssuedQty,@WipQty=WipRemainingQty,
               @IssuedQty=IssuedToWipQty,@OpeningQty=OpeningWipQty,@ConsumedQty=ConsumedQty,
               @NgQty=NgReturnedQty,@DirectReturnQty=DirectReturnedQty
        FROM MES.vw_FVN_HandlingUnitWipBalance WHERE HandlingUnitId=@HuId;
        IF @Status<>'SEALED' OR @ShippedAt IS NOT NULL OR ISNULL(@LotNo,N'')=N''
           OR @EffectiveQty IS NULL OR @PartQty<>@EffectiveQty OR @WipQty<>0
           OR @IssuedQty<>0 OR @OpeningQty<>0 OR @ConsumedQty<>0 OR @NgQty<>0 OR @DirectReturnQty<>0
            THROW 61213, 'Only an unissued sealed carton wholly in PART can be split.', 1;
        IF @SplitQty>=@PartQty
            THROW 61214, 'Split quantity must be smaller than the remaining PART quantity; the source carton must retain a positive balance.', 1;

        DECLARE @Prefix nvarchar(140)=N'FVN1|'+@LotNo+N'|',@NextTemNo int,@TargetQr nvarchar(120),@TargetCode nvarchar(80);
        IF LEN(@Prefix)+10>120 THROW 61215, 'LOT is too long to create a FVN1 tem QR.', 1;
        SELECT @NextTemNo=ISNULL(MAX(TRY_CONVERT(int,RIGHT(h.QrPayload,CHARINDEX(N'|',REVERSE(h.QrPayload))-1))),0)+1
        FROM MES.FVN_HandlingUnit h
        WHERE LEFT(h.QrPayload,LEN(@Prefix))=@Prefix;
        SET @NextTemNo=ISNULL(@NextTemNo,1);
        DECLARE @ExistingComponentTemNo int;
        SELECT @ExistingComponentTemNo=ISNULL(MAX(TRY_CONVERT(int,TemNo)),0)
        FROM MES.FVN_ComponentLot
        WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
        IF @ExistingComponentTemNo>=@NextTemNo SET @NextTemNo=@ExistingComponentTemNo+1;
        SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);
        WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload=@TargetQr)
           OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload=@TargetQr)
        BEGIN
            SET @NextTemNo+=1;
            SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);
        END;
        IF LEN(@TargetQr)>120 THROW 61216, 'Generated tem QR exceeds 120 characters.', 1;
        SET @TargetCode=N'TEM-'+REPLACE(CONVERT(nvarchar(36),NEWID()),N'-',N'');

        INSERT MES.FVN_HandlingUnitSplitMerge(SiteCode,OperationType,Reason,ActorCode,IdempotencyKey)
        VALUES(@SiteCode,'SPLIT',@Reason,@ActorCode,@IdempotencyKey);
        DECLARE @OperationId bigint=SCOPE_IDENTITY(),@SourceLineId bigint,@TargetHuId bigint,@TargetLineId bigint;
        INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId,LineSeq,LineRole,HandlingUnitId,SiteCode,PartNo,MaterialLotId,Quantity)
        VALUES(@OperationId,1,'SOURCE',@HuId,@SiteCode,@PartNo,@LotId,@SplitQty);
        SET @SourceLineId=SCOPE_IDENTITY();

        INSERT MES.FVN_HandlingUnit(SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@SiteCode,@TargetCode,@TargetQr,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
        SET @TargetHuId=SCOPE_IDENTITY();
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@TargetHuId,@LotId,@PartNo,@LotNo,@ProductionLotCode,@SplitQty,@ActorCode);

        INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId,LineSeq,LineRole,HandlingUnitId,SiteCode,PartNo,MaterialLotId,Quantity)
        VALUES(@OperationId,2,'TARGET',@TargetHuId,@SiteCode,@PartNo,@LotId,@SplitQty);
        SET @TargetLineId=SCOPE_IDENTITY();

        INSERT MES.FVN_HandlingUnitMaterialEvent
            (HandlingUnitId,SiteCode,PartNo,MaterialLotId,EventType,Quantity,ReferenceNo,IdempotencyKey,ActorCode,SplitMergeLineId)
        VALUES
            (@HuId,@SiteCode,@PartNo,@LotId,'SPLIT_OUT',@SplitQty,CONVERT(nvarchar(80),@OperationId),
             N'SM:'+CONVERT(nvarchar(20),@OperationId)+N':'+CONVERT(nvarchar(20),@SourceLineId)+N':SPLIT_OUT',@ActorCode,@SourceLineId),
            (@TargetHuId,@SiteCode,@PartNo,@LotId,'SPLIT_IN',@SplitQty,CONVERT(nvarchar(80),@OperationId),
             N'SM:'+CONVERT(nvarchar(20),@OperationId)+N':'+CONVERT(nvarchar(20),@TargetLineId)+N':SPLIT_IN',@ActorCode,@TargetLineId);

        UPDATE MES.FVN_HandlingUnitSplitMerge SET Status='POSTED' WHERE SplitMergeId=@OperationId;
        COMMIT TRANSACTION;
        SELECT h.HandlingUnitId,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,
               @SplitQty AS SplitQty,@OperationId AS SplitMergeId,
               @PartQty-@SplitQty AS SourceRemainingQty
        FROM MES.FVN_HandlingUnit h WHERE h.HandlingUnitId=@TargetHuId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_Merge', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_Merge;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentHU_Merge
    @SiteCode nvarchar(30), @SourceQrList nvarchar(max),
    @Reason nvarchar(400), @ActorCode nvarchar(128), @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
    SET @SourceQrList=NULLIF(LTRIM(RTRIM(@SourceQrList)),N'');
    SET @Reason=NULLIF(LTRIM(RTRIM(@Reason)),N'');
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    IF @SiteCode=N'' OR @SourceQrList IS NULL OR @Reason IS NULL OR @ActorCode IS NULL OR @IdempotencyKey IS NULL
        THROW 61220, 'Site, source QR list, reason, actor and idempotency key are required.', 1;

    DECLARE @Xml xml;
    SET @Xml=CONVERT(xml,N'<r><i>'+REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@SourceQrList,N'&',N'&amp;'),N'<',N'&lt;'),N'>',N'&gt;'),N';',N'</i><i>'),N'"',N'&quot;')+N'</i></r>');
    DECLARE @Qr TABLE(QrPayload nvarchar(120) NOT NULL PRIMARY KEY);
    INSERT @Qr(QrPayload)
    SELECT DISTINCT LTRIM(RTRIM(T.C.value('.','nvarchar(120)')))
    FROM @Xml.nodes('/r/i') T(C)
    WHERE NULLIF(LTRIM(RTRIM(T.C.value('.','nvarchar(120)'))),N'') IS NOT NULL;
    IF (SELECT COUNT(*) FROM @Qr)<2 THROW 61221, 'Merge requires at least two distinct source carton QR values separated by semicolons.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @ExistingId bigint;
        SELECT @ExistingId=SplitMergeId FROM MES.FVN_HandlingUnitSplitMerge WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey AND OperationType='MERGE';
        IF @ExistingId IS NOT NULL
        BEGIN
            IF (SELECT COUNT(*) FROM @Qr)<>
               (SELECT COUNT(*) FROM MES.FVN_HandlingUnitSplitMergeLine WHERE SplitMergeId=@ExistingId AND LineRole='SOURCE')
               OR EXISTS(SELECT 1 FROM @Qr q WHERE NOT EXISTS
                   (SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine l JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
                    WHERE l.SplitMergeId=@ExistingId AND l.LineRole='SOURCE' AND h.QrPayload=q.QrPayload))
               OR EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMergeLine l JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
                   WHERE l.SplitMergeId=@ExistingId AND l.LineRole='SOURCE' AND NOT EXISTS(SELECT 1 FROM @Qr q WHERE q.QrPayload=h.QrPayload))
                THROW 61230, 'Merge idempotency key was reused with a different source QR set.', 1;
            COMMIT TRANSACTION;
            SELECT h.HandlingUnitId,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,
                   l.Quantity AS MergedQty,@ExistingId AS SplitMergeId
            FROM MES.FVN_HandlingUnitSplitMergeLine l
            JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=l.HandlingUnitId
            WHERE l.SplitMergeId=@ExistingId AND l.LineRole='TARGET';
            RETURN;
        END;
        IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitSplitMerge WHERE IdempotencyKey=@IdempotencyKey)
            THROW 61231, 'Merge idempotency key belongs to another operation type.', 1;

        CREATE TABLE #Source
        (
            HandlingUnitId bigint NOT NULL PRIMARY KEY,
            QrPayload nvarchar(120) NOT NULL,
            PartNo nvarchar(100) NOT NULL,
            MaterialLotId bigint NOT NULL,
            InternalLotNo nvarchar(120) NOT NULL,
            ProductionLotCode nvarchar(120) NULL,
            Quantity decimal(19,6) NOT NULL
        );

        -- Acquire application locks in QR order before row locks to avoid overlapping-merge deadlocks.
        DECLARE @Lock int,@LockQr nvarchar(120),@Resource nvarchar(255);
        DECLARE lock_cursor CURSOR LOCAL FAST_FORWARD FOR SELECT QrPayload FROM @Qr ORDER BY QrPayload;
        OPEN lock_cursor;
        FETCH NEXT FROM lock_cursor INTO @LockQr;
        WHILE @@FETCH_STATUS=0
        BEGIN
            SET @Resource=N'FVN_HU_SPLITMERGE:'+@LockQr;
            EXEC @Lock=sys.sp_getapplock @Resource=@Resource,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=15000;
            IF @Lock<0
            BEGIN
                CLOSE lock_cursor; DEALLOCATE lock_cursor;
                THROW 61224, 'Cannot lock one of the source cartons for merge.', 1;
            END;
            FETCH NEXT FROM lock_cursor INTO @LockQr;
        END;
        CLOSE lock_cursor; DEALLOCATE lock_cursor;

        INSERT #Source(HandlingUnitId,QrPayload,PartNo,MaterialLotId,InternalLotNo,ProductionLotCode,Quantity)
        SELECT h.HandlingUnitId,h.QrPayload,c.PartNo,c.MaterialLotId,c.InternalLotNo,c.ProductionLotCode,b.PartNotIssuedQty
        FROM @Qr q
        JOIN MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK) ON h.SiteCode=@SiteCode AND h.QrPayload=q.QrPayload
        JOIN MES.FVN_HandlingUnitContent c WITH(UPDLOCK,HOLDLOCK) ON c.HandlingUnitId=h.HandlingUnitId
        JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId
        WHERE h.HandlingUnitStatus='SEALED' AND h.ShippedAtUtc IS NULL
          AND b.PartNotIssuedQty>0 AND b.PartNotIssuedQty=b.EffectivePackedQty
          AND b.WipRemainingQty=0 AND b.IssuedToWipQty=0 AND b.OpeningWipQty=0
          AND b.ConsumedQty=0 AND b.NgReturnedQty=0 AND b.DirectReturnedQty=0;
        IF (SELECT COUNT(*) FROM #Source)<>(SELECT COUNT(*) FROM @Qr)
            THROW 61222, 'One or more source cartons are missing, shipped, not SEALED, or not wholly available in PART.', 1;
        IF EXISTS(SELECT 1 FROM #Source WHERE PartNo<>(SELECT TOP(1) PartNo FROM #Source)
                                  OR MaterialLotId<>(SELECT TOP(1) MaterialLotId FROM #Source))
            THROW 61223, 'Merge is allowed only for the same PartNo and the same MaterialLotId.', 1;

        DECLARE @PartNo nvarchar(100),@LotId bigint,@LotNo nvarchar(120),@ProductionLotCode nvarchar(120),
                @TotalQty decimal(19,6),@Prefix nvarchar(140),@NextTemNo int,@TargetQr nvarchar(120),
                @TargetCode nvarchar(80),@TargetHuId bigint,@OperationId bigint;
        SELECT TOP(1) @PartNo=PartNo,@LotId=MaterialLotId,@LotNo=InternalLotNo,@ProductionLotCode=ProductionLotCode FROM #Source;
        SELECT @TotalQty=SUM(Quantity) FROM #Source;
        SET @Prefix=N'FVN1|'+@LotNo+N'|';
        IF LEN(@Prefix)+10>120 THROW 61225, 'LOT is too long to create a FVN1 tem QR.', 1;
        SELECT @NextTemNo=ISNULL(MAX(TRY_CONVERT(int,RIGHT(h.QrPayload,CHARINDEX(N'|',REVERSE(h.QrPayload))-1))),0)+1
        FROM MES.FVN_HandlingUnit h
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
        WHERE c.MaterialLotId=@LotId AND LEFT(h.QrPayload,LEN(@Prefix))=@Prefix;
        SET @NextTemNo=ISNULL(@NextTemNo,1);
        DECLARE @ExistingComponentTemNo int;
        SELECT @ExistingComponentTemNo=ISNULL(MAX(TRY_CONVERT(int,TemNo)),0)
        FROM MES.FVN_ComponentLot
        WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND MaterialLotId=@LotId;
        IF @ExistingComponentTemNo>=@NextTemNo SET @NextTemNo=@ExistingComponentTemNo+1;
        SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);
        WHILE EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload=@TargetQr)
           OR EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE QrPayload=@TargetQr)
        BEGIN
            SET @NextTemNo+=1;
            SET @TargetQr=@Prefix+CONVERT(nvarchar(10),@NextTemNo);
        END;
        IF LEN(@TargetQr)>120 THROW 61226, 'Generated tem QR exceeds 120 characters.', 1;
        SET @TargetCode=N'TEM-'+REPLACE(CONVERT(nvarchar(36),NEWID()),N'-',N'');

        INSERT MES.FVN_HandlingUnitSplitMerge(SiteCode,OperationType,Reason,ActorCode,IdempotencyKey)
        VALUES(@SiteCode,'MERGE',@Reason,@ActorCode,@IdempotencyKey);
        SET @OperationId=SCOPE_IDENTITY();

        CREATE TABLE #LineMap(HandlingUnitId bigint NOT NULL PRIMARY KEY,SplitMergeLineId bigint NOT NULL);
        INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId,LineSeq,LineRole,HandlingUnitId,SiteCode,PartNo,MaterialLotId,Quantity)
        OUTPUT inserted.HandlingUnitId,inserted.SplitMergeLineId INTO #LineMap(HandlingUnitId,SplitMergeLineId)
        SELECT @OperationId,ROW_NUMBER() OVER(ORDER BY HandlingUnitId),'SOURCE',HandlingUnitId,@SiteCode,PartNo,MaterialLotId,Quantity
        FROM #Source;

        INSERT MES.FVN_HandlingUnitMaterialEvent
            (HandlingUnitId,SiteCode,PartNo,MaterialLotId,EventType,Quantity,ReferenceNo,IdempotencyKey,ActorCode,SplitMergeLineId)
        SELECT s.HandlingUnitId,@SiteCode,s.PartNo,s.MaterialLotId,'MERGE_OUT',s.Quantity,
               CONVERT(nvarchar(80),@OperationId),
               N'SM:'+CONVERT(nvarchar(20),@OperationId)+N':'+CONVERT(nvarchar(20),m.SplitMergeLineId)+N':MERGE_OUT',
               @ActorCode,m.SplitMergeLineId
        FROM #Source s JOIN #LineMap m ON m.HandlingUnitId=s.HandlingUnitId;

        INSERT MES.FVN_HandlingUnit(SiteCode,ContainerCode,QrPayload,HandlingUnitType,HandlingUnitStatus,CreatedBy,SealedBy,SealedAtUtc)
        VALUES(@SiteCode,@TargetCode,@TargetQr,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());
        SET @TargetHuId=SCOPE_IDENTITY();
        INSERT MES.FVN_HandlingUnitContent(HandlingUnitId,MaterialLotId,PartNo,InternalLotNo,ProductionLotCode,PackedQty,AddedBy)
        VALUES(@TargetHuId,@LotId,@PartNo,@LotNo,@ProductionLotCode,@TotalQty,@ActorCode);

        DECLARE @TargetLineId bigint;
        INSERT MES.FVN_HandlingUnitSplitMergeLine(SplitMergeId,LineSeq,LineRole,HandlingUnitId,SiteCode,PartNo,MaterialLotId,Quantity)
        VALUES(@OperationId,CONVERT(int,(SELECT COUNT(*) FROM #Source))+1,'TARGET',@TargetHuId,@SiteCode,@PartNo,@LotId,@TotalQty);
        SET @TargetLineId=SCOPE_IDENTITY();
        INSERT MES.FVN_HandlingUnitMaterialEvent
            (HandlingUnitId,SiteCode,PartNo,MaterialLotId,EventType,Quantity,ReferenceNo,IdempotencyKey,ActorCode,SplitMergeLineId)
        VALUES(@TargetHuId,@SiteCode,@PartNo,@LotId,'MERGE_IN',@TotalQty,CONVERT(nvarchar(80),@OperationId),
               N'SM:'+CONVERT(nvarchar(20),@OperationId)+N':'+CONVERT(nvarchar(20),@TargetLineId)+N':MERGE_IN',
               @ActorCode,@TargetLineId);

        UPDATE h SET HandlingUnitStatus='VOID'
        FROM MES.FVN_HandlingUnit h JOIN #Source s ON s.HandlingUnitId=h.HandlingUnitId;
        UPDATE MES.FVN_HandlingUnitSplitMerge SET Status='POSTED' WHERE SplitMergeId=@OperationId;
        COMMIT TRANSACTION;
        SELECT h.HandlingUnitId,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,
               @TotalQty AS MergedQty,@OperationId AS SplitMergeId
        FROM MES.FVN_HandlingUnit h WHERE h.HandlingUnitId=@TargetHuId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local','lock_cursor')>=0 CLOSE lock_cursor;
        IF CURSOR_STATUS('local','lock_cursor')>-3 DEALLOCATE lock_cursor;
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_ListIssueCandidates', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentHU_ListIssueCandidates;
GO
CREATE PROCEDURE MES.usp_FVN_ComponentHU_ListIssueCandidates
    @SiteCode nvarchar(30), @PartNo nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.HandlingUnitId,b.SiteCode,b.ContainerCode,b.QrPayload,b.PartNo,b.MaterialLotId,b.LotNo,
           b.EffectivePackedQty,b.PartNotIssuedQty,b.WipRemainingQty,b.CartonMaterialState,
           ISNULL(pack.StandardPackQty,b.EffectivePackedQty) AS StandardPackQty,
           CASE WHEN b.EffectivePackedQty < ISNULL(pack.StandardPackQty,b.EffectivePackedQty)
                     OR b.PartNotIssuedQty < b.EffectivePackedQty THEN 0 ELSE 1 END AS PartialPriority,
           CASE WHEN b.PartNotIssuedQty=b.EffectivePackedQty AND b.WipRemainingQty=0
                     AND b.IssuedToWipQty=0 AND b.OpeningWipQty=0 AND b.ConsumedQty=0
                     AND b.NgReturnedQty=0 AND b.DirectReturnedQty=0 THEN 1 ELSE 0 END AS CanSplit,
           lotFifo.FifoAtUtc AS FirstReceiptAtUtc
    FROM MES.vw_FVN_HandlingUnitWipBalance b
    OUTER APPLY
    (
        SELECT MAX(CONVERT(decimal(19,6),cl.IssuedQty)) AS StandardPackQty
        FROM MES.FVN_ComponentLot cl
        WHERE cl.SiteCode=b.SiteCode AND cl.PartNo=b.PartNo AND cl.MaterialLotId=b.MaterialLotId
    ) pack
    OUTER APPLY
    (
        SELECT TOP (1) f.FifoAtUtc
        FROM MES.vw_FVN_InventoryLotBalance f
        WHERE f.SiteCode=b.SiteCode AND f.PartNo=b.PartNo AND f.MaterialLotId=b.MaterialLotId
    ) lotFifo
    WHERE b.SiteCode=@SiteCode AND b.PartNo=@PartNo
      AND b.HandlingUnitStatus='SEALED' AND b.PartNotIssuedQty>0
      AND EXISTS
      (
          SELECT 1
          FROM MES.FVN_InventoryBalance ib
          JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=ib.SiteCode AND la.LocationNo=ib.LocationNo
             AND la.AreaCount=1 AND la.AreaCode='PART'
          WHERE ib.SiteCode=b.SiteCode AND ib.PartNo=b.PartNo AND ib.MaterialLotId=b.MaterialLotId
            AND ib.StockState='AVAILABLE' AND ib.OnHandQty>ib.ReservedQty
      )
    -- First establish LOT FIFO; only within the same LOT prefer partial cartons, then intact cartons.
    ORDER BY CASE WHEN lotFifo.FifoAtUtc IS NULL THEN 1 ELSE 0 END,
             lotFifo.FifoAtUtc,b.LotNo,b.MaterialLotId,PartialPriority,b.PartNotIssuedQty,b.HandlingUnitId;
END;
GO

IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentHU_Split TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentHU_Merge TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_ComponentHU_ListIssueCandidates TO MES_Operator;
END;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='226')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('226',N'Component handling-unit split/merge lineage with quantity conservation');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='226';
GO
