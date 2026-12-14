/*
 Migration 306a: restore MES.vw_FVN_HandlingUnitWipBalance to the definition of migration 226 (a strict superset of the 300 version).

 Problem found when running migration 307:
     Msg 207, Level 16, State 1, Procedure usp_FVN_ComponentIssue_PostHandlingUnit, Line 16: Invalid column name 'EffectivePackedQty'.
 Cause: migration 300 re-issued ALTER VIEW MES.vw_FVN_HandlingUnitWipBalance from an older (pre-226) text and so DROPPED six columns that
 migrations 226..236 added and that other objects still read:
     EffectivePackedQty, SplitOutQty, SplitInQty, MergeOutQty, MergeInQty, DirectReturnedQty
 It also lost the DIRECT_ISSUE / DIRECT_RETURN event handling and the 'VOID' carton state. ALTER VIEW does not re-validate dependants, so
 migration 300 applied without error; usp_FVN_ComponentIssue_PostHandlingUnit (live text reads b.EffectivePackedQty), ComponentHU_ListIssueCandidates,
 vw_FVN_ComponentTemStatus and the legacy ComponentHU_* procedures have failed at run time ever since. Migration 307 re-compiles
 PostHandlingUnit with ALTER, which is the first moment the error became visible.
 Only this view lost columns in 293..308 (checked by comparing each redefinition with its predecessor).

 Fix: re-issue the 226 definition (identical text), then refresh the 18 known dependants so a missing column fails this migration, not production.
 The 226 columns are a superset of the 300 columns, so nothing that works today changes. For HU created by the unified operation
 (Phase 1) SplitOut/MergeOut are 0 and EffectivePackedQty = PackedQty.
 Must run BEFORE 307 (the file name sorts between 306 and 307 in Run-MigrationChain.ps1).
 Idempotent: when the ledger already has 306a every batch is skipped (SET NOEXEC), so a later chain re-run cannot revert a newer view.
 SQL Server 2016, no CREATE OR ALTER. Not executed on SQL Server by the author. Then run Diagnostics/306a_POSTCHECK_READONLY.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 60690,N'Migration 306a chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300') THROW 60691,N'Cần migration 300 trước migration 306a.',1;
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance',N'V') IS NULL THROW 60692,N'Thiếu view MES.vw_FVN_HandlingUnitWipBalance.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='306a') SET NOEXEC ON;
GO
BEGIN TRANSACTION;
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
BEGIN TRY
    IF COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'EffectivePackedQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'DirectReturnedQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'SplitOutQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'SplitInQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'MergeOutQty') IS NULL
       OR COL_LENGTH(N'MES.vw_FVN_HandlingUnitWipBalance',N'MergeInQty') IS NULL
        THROW 60693,N'View vẫn thiếu cột sau khi khôi phục.',1;

    /* Refresh every known dependant: a column that still does not resolve raises here and aborts the migration. */
    DECLARE @Failures TABLE(ObjectName nvarchar(300) NOT NULL, ErrorMessage nvarchar(2000) NOT NULL);
    DECLARE @Name nvarchar(300), @Type char(2);
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT v.ObjectName, o.type
        FROM (VALUES
        (N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'),
        (N'MES.usp_FVN_ComponentIssue_ResolveHandlingUnit'),
        (N'MES.usp_FVN_HandlingUnit_GetMaterialBalance'),
        (N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit'),
        (N'MES.usp_FVN_HandlingUnit_WipOpeningBalance'),
        (N'MES.usp_FVN_ComponentNgReturn_ReceiveWip'),
        (N'MES.usp_FVN_ComponentReplacement_IssueHandlingUnit'),
        (N'MES.usp_FVN_ComponentReplacement_AutoCloseDepleted'),
        (N'MES.usp_FVN_ComponentHU_Split'),
        (N'MES.usp_FVN_ComponentHU_Merge'),
        (N'MES.usp_FVN_ComponentHU_SplitMulti'),
        (N'MES.usp_FVN_ComponentHU_LabelData'),
        (N'MES.usp_FVN_ComponentHU_ListIssueCandidates'),
        (N'MES.usp_FVN_ComponentLotCombine_Get'),
        (N'MES.usp_FVN_ComponentLotCombine_Create'),
        (N'MES.vw_FVN_ComponentTemStatus'),
        (N'MES.tr_FVN_HandlingUnitMaterialEvent_AppendOnly'),
        (N'MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold')
        ) v(ObjectName)
        INNER JOIN sys.objects AS o ON o.object_id = OBJECT_ID(v.ObjectName);
    OPEN c;
    FETCH NEXT FROM c INTO @Name, @Type;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        BEGIN TRY
            IF @Type = 'V' EXEC sys.sp_refreshview @Name;
            ELSE EXEC sys.sp_refreshsqlmodule @Name;
        END TRY
        BEGIN CATCH
            INSERT @Failures(ObjectName,ErrorMessage) VALUES(@Name, LEFT(ERROR_MESSAGE(),2000));
        END CATCH;
        FETCH NEXT FROM c INTO @Name, @Type;
    END;
    CLOSE c; DEALLOCATE c;

    IF EXISTS(SELECT 1 FROM @Failures)
        SELECT N'REFRESH_WARNING' AS Level, ObjectName, ErrorMessage FROM @Failures ORDER BY ObjectName;

    /* Only a failure caused by the restored columns aborts the migration; an unrelated legacy compile problem is reported, not hidden. */
    IF EXISTS(SELECT 1 FROM @Failures
              WHERE ErrorMessage LIKE N'%EffectivePackedQty%' OR ErrorMessage LIKE N'%SplitOutQty%' OR ErrorMessage LIKE N'%SplitInQty%'
                 OR ErrorMessage LIKE N'%MergeOutQty%' OR ErrorMessage LIKE N'%MergeInQty%' OR ErrorMessage LIKE N'%DirectReturnedQty%')
        THROW 60694,N'Còn đối tượng phụ thuộc vẫn không thấy cột đã khôi phục (xem danh sách REFRESH_WARNING).',1;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('306a',N'Restore vw_FVN_HandlingUnitWipBalance columns dropped by migration 300');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SET NOEXEC OFF;
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion IN ('300','306a','307') ORDER BY MigrationVersion;
GO
