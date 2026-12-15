/*
 Migration 298: Phase 1 closure for the shared Handling Unit.
   1. Evidence view + procedure to classify LEGACY_UNCLASSIFIED HUs (certain evidence automatically; the rest only with a named approver).
   2. One read-only history view over the new HU operations and the legacy split/merge/combine documents (226, 233, 290).
   3. Legacy transform guard (OFF / WARN / BLOCK, default WARN): flags every new legacy split/merge/combine document that keeps old QR semantics.
 No stock, receipt, issue or delivery data is changed. SQL Server 2016, no CREATE OR ALTER. Apply after 297.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59800,N'Migration 298 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297') THROW 59801,N'Cần migration 297.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298') THROW 59802,N'Migration 298 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Transition',N'P') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitSplitMerge',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentLotCombine',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_FgLotCombine',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_ProductionOutputReceipt',N'U') IS NULL
    THROW 59803,N'Thiếu đối tượng nền của 226/233/252/290/297.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NOT NULL THROW 59804,N'Đã có một phần migration 298; dừng để kiểm tra.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    CREATE TABLE MES.FVN_HandlingUnitFeatureFlag
    (
        FlagCode varchar(60) NOT NULL CONSTRAINT PK_FVN_HUFeatureFlag PRIMARY KEY,
        FlagValue varchar(12) NOT NULL,
        UpdatedBy nvarchar(128) NOT NULL,
        UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUFeatureFlag_At DEFAULT SYSUTCDATETIME(),
        CONSTRAINT CK_FVN_HUFeatureFlag_Mode CHECK(FlagCode<>'LEGACY_HU_TRANSFORM_MODE' OR FlagValue IN('OFF','WARN','BLOCK'))
    );
    INSERT MES.FVN_HandlingUnitFeatureFlag(FlagCode,FlagValue,UpdatedBy) VALUES('LEGACY_HU_TRANSFORM_MODE','WARN',N'MIGRATION-298');

    CREATE TABLE MES.FVN_HandlingUnitLegacyTransformAudit
    (
        AuditId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_HULegacyTransformAudit PRIMARY KEY,
        SourceTable varchar(60) NOT NULL, SourceId bigint NOT NULL, SiteCode nvarchar(30) NULL,
        LoginName nvarchar(128) NOT NULL, Mode varchar(12) NOT NULL,
        DetectedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HULegacyTransformAudit_At DEFAULT SYSUTCDATETIME()
    );

    CREATE TYPE MES.FVN_HandlingUnitStateAssignment AS TABLE
    (
        HandlingUnitId bigint NOT NULL PRIMARY KEY,
        ToState varchar(24) NOT NULL,
        ApprovedBy nvarchar(100) NOT NULL,
        EvidenceNote nvarchar(300) NULL
    );

    EXEC(N'CREATE TRIGGER MES.tr_FVN_HUSplitMerge_LegacyGuard ON MES.FVN_HandlingUnitSplitMerge AFTER INSERT AS
    BEGIN
        SET NOCOUNT ON;
        DECLARE @m varchar(12)=ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''LEGACY_HU_TRANSFORM_MODE''),''WARN'');
        IF @m=''OFF'' RETURN;
        IF @m=''BLOCK'' THROW 59820,N''Tách/ghép HU kiểu cũ đã bị chặn; dùng chứng từ MES.FVN_HandlingUnitOperation.'',1;
        INSERT MES.FVN_HandlingUnitLegacyTransformAudit(SourceTable,SourceId,SiteCode,LoginName,Mode)
        SELECT ''FVN_HandlingUnitSplitMerge'',SplitMergeId,SiteCode,ORIGINAL_LOGIN(),@m FROM inserted;
    END;');
    EXEC(N'CREATE TRIGGER MES.tr_FVN_ComponentLotCombine_LegacyGuard ON MES.FVN_ComponentLotCombine AFTER INSERT AS
    BEGIN
        SET NOCOUNT ON;
        DECLARE @m varchar(12)=ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''LEGACY_HU_TRANSFORM_MODE''),''WARN'');
        IF @m=''OFF'' RETURN;
        IF @m=''BLOCK'' THROW 59820,N''Ghép LOT linh kiện kiểu chứng từ giữ chỗ đã bị chặn; dùng chứng từ MERGE.'',1;
        INSERT MES.FVN_HandlingUnitLegacyTransformAudit(SourceTable,SourceId,SiteCode,LoginName,Mode)
        SELECT ''FVN_ComponentLotCombine'',ComponentLotCombineId,SiteCode,ORIGINAL_LOGIN(),@m FROM inserted;
    END;');
    EXEC(N'CREATE TRIGGER MES.tr_FVN_FgLotCombine_LegacyGuard ON MES.FVN_FgLotCombine AFTER INSERT AS
    BEGIN
        SET NOCOUNT ON;
        DECLARE @m varchar(12)=ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''LEGACY_HU_TRANSFORM_MODE''),''WARN'');
        IF @m=''OFF'' RETURN;
        IF @m=''BLOCK'' THROW 59820,N''Ghép LOT thành phẩm kiểu chứng từ giữ chỗ đã bị chặn; dùng chứng từ MERGE.'',1;
        INSERT MES.FVN_HandlingUnitLegacyTransformAudit(SourceTable,SourceId,SiteCode,LoginName,Mode)
        SELECT ''FVN_FgLotCombine'',FgLotCombineId,SiteCode,ORIGINAL_LOGIN(),@m FROM inserted;
    END;');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
IF OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NULL THROW 59805,N'Phần bảng/trigger của 298 chưa áp dụng.',1;
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitLegacyEvidence',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitLegacyEvidence AS SELECT 1 AS X;');
GO
/* Only objective evidence is CERTAIN: physical VOID/SHIPPED, and FG cartons with a posted/absent warehouse receipt. Everything else needs review. */
ALTER VIEW MES.vw_FVN_HandlingUnitLegacyEvidence
AS
WITH cq AS (SELECT HandlingUnitId,SUM(PackedQty) AS ContentQty FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId),
fg AS
(
    SELECT ct.HandlingUnitId,ct.CartonId,v.PackageStatus,d.Status AS DistributionStatus,
           ISNULL((SELECT SUM(r.Qty) FROM MES.FVN_ProductionOutputReceipt r WHERE r.CartonId=ct.CartonId AND r.ReceiptStatus='POSTED'),0) AS PostedQty,
           (SELECT COUNT(*) FROM MES.FVN_ProductionOutputReceipt r WHERE r.CartonId=ct.CartonId AND r.ReceiptStatus='PENDING') AS PendingCount
    FROM MES.FVN_ProductionOutputCarton ct
    JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
),
x AS
(
    SELECT h.HandlingUnitId,h.SiteCode,h.ContainerCode,h.QrPayload,h.HandlingUnitStatus,ISNULL(cq.ContentQty,0) AS ContentQty,
           CASE WHEN h.HandlingUnitStatus='VOID' THEN 'VOID'
                WHEN h.HandlingUnitStatus='SHIPPED' THEN 'SHIPPED'
                WHEN fg.CartonId IS NULL THEN NULL
                WHEN fg.PostedQty>=ISNULL(cq.ContentQty,0) AND ISNULL(cq.ContentQty,0)>0 AND h.HandlingUnitStatus='SEALED' THEN 'IN_STOCK'
                WHEN fg.PostedQty=0 AND fg.PendingCount=0 AND fg.PackageStatus<>'CANCELLED' AND fg.DistributionStatus='RECORDED'
                     AND h.HandlingUnitStatus='SEALED' THEN 'AWAITING_RECEIPT'
                ELSE NULL END AS SuggestedState,
           CASE WHEN h.HandlingUnitStatus IN('VOID','SHIPPED') THEN 'HU_STATUS'
                WHEN fg.CartonId IS NOT NULL THEN 'FG_RECEIPT_LEDGER' ELSE 'NONE' END AS EvidenceSource
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId AND l.LifecycleState='LEGACY_UNCLASSIFIED'
    LEFT JOIN cq ON cq.HandlingUnitId=h.HandlingUnitId
    LEFT JOIN fg ON fg.HandlingUnitId=h.HandlingUnitId
)
SELECT HandlingUnitId,SiteCode,ContainerCode,QrPayload,HandlingUnitStatus,ContentQty,SuggestedState,EvidenceSource,
       CASE WHEN SuggestedState IS NULL THEN 'NEEDS_REVIEW' ELSE 'CERTAIN' END AS Confidence
FROM x;
GO
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitOperationHistory',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_HandlingUnitOperationHistory AS SELECT 1 AS X;');
GO
/* One read-only history over the new operations and the legacy documents; legacy tables stay as history. */
ALTER VIEW MES.vw_FVN_HandlingUnitOperationHistory
AS
SELECT CONVERT(varchar(30),'HU_OPERATION') AS Source,o.OperationId AS DocumentId,o.SiteCode,CONVERT(varchar(12),o.OperationType) AS OperationType,
       CONVERT(varchar(12),o.OperationStatus) AS Status,o.CreatedAtUtc,CONVERT(varchar(8),l.LineRole) AS LineRole,l.HandlingUnitId,l.MaterialLotId,l.Quantity
FROM MES.FVN_HandlingUnitOperation o JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=o.OperationId
UNION ALL
SELECT 'LEGACY_SPLIT_MERGE',m.SplitMergeId,m.SiteCode,m.OperationType,m.Status,m.CreatedAtUtc,
       CASE l.LineRole WHEN 'TARGET' THEN 'OUTPUT' ELSE l.LineRole END,l.HandlingUnitId,l.MaterialLotId,l.Quantity
FROM MES.FVN_HandlingUnitSplitMerge m JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.SplitMergeId=m.SplitMergeId
UNION ALL
SELECT 'LEGACY_COMPONENT_COMBINE',c.ComponentLotCombineId,c.SiteCode,'COMBINE',c.Status,c.CreatedAtUtc,'SOURCE',l.HandlingUnitId,l.MaterialLotId,l.Quantity
FROM MES.FVN_ComponentLotCombine c JOIN MES.FVN_ComponentLotCombineLine l ON l.ComponentLotCombineId=c.ComponentLotCombineId
UNION ALL
SELECT 'LEGACY_FG_COMBINE',c.FgLotCombineId,c.SiteCode,'COMBINE',c.Status,c.CreatedAtUtc,'SOURCE',l.HandlingUnitId,l.MaterialLotId,l.Qty
FROM MES.FVN_FgLotCombine c JOIN MES.FVN_FgLotCombineLine l ON l.FgLotCombineId=c.FgLotCombineId;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_ReclassifyLegacy',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_ReclassifyLegacy AS RETURN 0;');
GO
/* @ApplyCertain=1 applies the objective evidence. @Assignments are supervisor-attested rows (named approver); they may not contradict CERTAIN evidence. */
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_ReclassifyLegacy
    @ActorCode nvarchar(128),@ApplyCertain bit=1,@Assignments MES.FVN_HandlingUnitStateAssignment READONLY
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 59810,N'ActorCode là bắt buộc.',1;
    IF EXISTS(SELECT 1 FROM @Assignments a WHERE a.ToState NOT IN('AWAITING_RECEIPT','IN_STOCK','RESERVED','CONSUMED','SHIPPED','HOLD','VOID'))
        THROW 59811,N'Trạng thái gán tay không nằm trong ma trận từ LEGACY_UNCLASSIFIED.',1;
    IF EXISTS(SELECT 1 FROM @Assignments a LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=a.HandlingUnitId
              WHERE ISNULL(l.LifecycleState,'')<>'LEGACY_UNCLASSIFIED')
        THROW 59812,N'Có HU không còn ở LEGACY_UNCLASSIFIED.',1;
    IF EXISTS(SELECT 1 FROM @Assignments a JOIN MES.vw_FVN_HandlingUnitLegacyEvidence e ON e.HandlingUnitId=a.HandlingUnitId
              WHERE e.Confidence='CERTAIN' AND e.SuggestedState<>a.ToState)
        THROW 59813,N'Gán tay mâu thuẫn với bằng chứng CERTAIN; sửa dữ liệu nguồn trước.',1;
    CREATE TABLE #todo(HandlingUnitId bigint PRIMARY KEY,ToState varchar(24) NOT NULL,Kind varchar(8) NOT NULL,Src nvarchar(60) NOT NULL);
    INSERT #todo SELECT HandlingUnitId,ToState,'MANUAL',LEFT(N'M298_MANUAL:'+ApprovedBy,60) FROM @Assignments;
    IF @ApplyCertain=1
        INSERT #todo SELECT e.HandlingUnitId,e.SuggestedState,'CERTAIN',N'M298_LEGACY_EVIDENCE'
        FROM MES.vw_FVN_HandlingUnitLegacyEvidence e
        WHERE e.Confidence='CERTAIN' AND NOT EXISTS(SELECT 1 FROM #todo t WHERE t.HandlingUnitId=e.HandlingUnitId);
    BEGIN TRAN;
    DECLARE @hu bigint,@to varchar(24),@kind varchar(8),@src nvarchar(60),@k nvarchar(180);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT HandlingUnitId,ToState,Kind,Src FROM #todo ORDER BY HandlingUnitId;
    OPEN c; FETCH NEXT FROM c INTO @hu,@to,@kind,@src;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @k=N'M298-RECLASS-'+CONVERT(nvarchar(20),@hu);
        EXEC MES.usp_FVN_HandlingUnit_Transition @hu,@to,'STATUS_CORRECTED',@k,@ActorCode,NULL,NULL,@src,@hu;
        FETCH NEXT FROM c INTO @hu,@to,@kind,@src;
    END;
    CLOSE c; DEALLOCATE c;
    COMMIT;
    SELECT Kind,ToState,COUNT_BIG(*) AS HuCount FROM #todo GROUP BY Kind,ToState ORDER BY Kind,ToState;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_SetLegacyTransformMode',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_SetLegacyTransformMode AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_SetLegacyTransformMode @Mode varchar(12),@ActorCode nvarchar(128)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Mode NOT IN('OFF','WARN','BLOCK') THROW 59830,N'Mode chỉ nhận OFF, WARN hoặc BLOCK.',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 59831,N'ActorCode là bắt buộc.',1;
    UPDATE MES.FVN_HandlingUnitFeatureFlag SET FlagValue=@Mode,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
    WHERE FlagCode='LEGACY_HU_TRANSFORM_MODE';
    SELECT FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='LEGACY_HU_TRANSFORM_MODE';
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='298')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('298',N'HU legacy classification evidence, unified operation history, legacy transform guard');
GO
