/*
  Diagnostics/FgMultiLotCutoverReadiness_READONLY.sql  (READ-ONLY, SQL Server 2016 compatible, chạy trong FVN_PCTP)

  Trả lời một câu hỏi: "còn thiếu gì trước khi bật MULTILOT_HU_MODE = ALLOW_FG cho ghép / tách LOT thành phẩm?"
  Không đổi dữ liệu, không đổi cờ, không gọi Phase1Activate / SetMultiLotMode / MultiLotReaderSet.
  Đọc kết quả theo thứ tự: 1 (migration) -> 2 (cờ + Phase 1) -> 3 (reader chặn ALLOW_FG) -> 4 (dữ liệu còn chặn Phase 1) -> 5 (tổng).
  Gói điều kiện dữ liệu chi tiết nằm ở HandlingUnitPhase1ActivationReadiness.sql; file này chỉ nhắc lại số đếm chính.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61380,N'Chỉ chạy trong FVN_PCTP.',1;

/* 1. Migration cần có trong ledger */
SELECT v.MigrationVersion,
       CASE WHEN m.MigrationVersion IS NULL THEN 'MISSING' ELSE 'APPLIED' END AS LedgerStatus
FROM (VALUES('300'),('308'),('310'),('311'),('312'),('313'),('314')) v(MigrationVersion)
LEFT JOIN MES.FVN_SchemaMigration m ON m.MigrationVersion=v.MigrationVersion
ORDER BY v.MigrationVersion;

/* 2. Cờ hiện tại và Giai đoạn 1 */
SELECT FlagCode,FlagValue FROM MES.FVN_HandlingUnitFeatureFlag
WHERE FlagCode IN('LEGACY_HU_TRANSFORM_MODE','MULTILOT_HU_MODE') ORDER BY FlagCode;
SELECT ControlId,PhaseStatus FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;

/* 3. Reader còn chặn từng chế độ. ReaderScope có từ migration 313; thiếu cột -> lỗi rõ ràng thay vì đoán. */
IF COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotReader',N'ReaderScope') IS NULL
    SELECT N'Chưa áp migration 313: chưa có ReaderScope, chưa có chế độ ALLOW_FG.' AS Warning;
ELSE
BEGIN
    EXEC sys.sp_executesql N'
    SELECT ReaderScope,ReaderGroup,Status,COUNT(*) AS ReaderCount
    FROM MES.FVN_HandlingUnitMultiLotReader GROUP BY ReaderScope,ReaderGroup,Status ORDER BY ReaderScope,ReaderGroup,Status;
    SELECT N''BLOCKS_ALLOW_FG'' AS Impact,ReaderName,ReaderGroup,Status
    FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope=''FG'' AND Status IN(''GUARDED'',''REVIEW'') ORDER BY ReaderGroup,ReaderName;
    SELECT N''BLOCKS_ALLOW_ONLY'' AS Impact,ReaderName,ReaderGroup,Status
    FROM MES.FVN_HandlingUnitMultiLotReader WHERE ReaderScope<>''FG'' AND Status IN(''GUARDED'',''REVIEW'') ORDER BY ReaderGroup,ReaderName;
    SELECT N''READY_WITHOUT_EVIDENCE'' AS Impact,ReaderName,Status
    FROM MES.FVN_HandlingUnitMultiLotReader WHERE Status IN(''MULTILOT_READY'',''NOT_USED'') AND NULLIF(LTRIM(RTRIM(Evidence)),N'''') IS NULL;';
END;

/* 4. Dữ liệu còn chặn Phase1Activate (số đếm chính; chi tiết: HandlingUnitPhase1ActivationReadiness.sql) */
SELECT N'LEGACY_UNCLASSIFIED (60082)' AS Gate,COUNT_BIG(*) AS Violations FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED'
UNION ALL SELECT N'HU thiếu lifecycle (60081)',COUNT_BIG(*) FROM MES.FVN_HandlingUnit h WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle l WHERE l.HandlingUnitId=h.HandlingUnitId)
UNION ALL SELECT N'Chứng từ HU DRAFT (60084)',COUNT_BIG(*) FROM MES.FVN_HandlingUnitOperation WHERE OperationStatus='DRAFT'
UNION ALL SELECT N'Yêu cầu in REQUESTED (60085)',COUNT_BIG(*) FROM MES.FVN_HandlingUnitLabelPrint WHERE PrintStatus='REQUESTED'
UNION ALL SELECT N'Phiếu kiểu cũ OPEN: FgLotCombine (60086, phiếu 305)',COUNT_BIG(*) FROM MES.FVN_FgLotCombine WHERE Status='OPEN'
UNION ALL SELECT N'Phiếu kiểu cũ OPEN: SplitMerge + ComponentLotCombine (60086)',
       (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitSplitMerge WHERE Status='OPEN')+(SELECT COUNT_BIG(*) FROM MES.FVN_ComponentLotCombine WHERE Status='OPEN')
UNION ALL SELECT N'HU đã nhiều dòng nội dung (60083; phải 0 trước khi bật Phase 1)',COUNT_BIG(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitContent GROUP BY HandlingUnitId HAVING COUNT(*)>1) d;

/* 5. Tổng: chỉ kết luận được "sẵn sàng" khi cả bốn điều kiện đúng. */
SELECT CASE WHEN
        EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313')
    AND EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='314')
    AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus='ACTIVE')
    AND COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotReader',N'ReaderScope') IS NOT NULL
    AND NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitLifecycle WHERE LifecycleState='LEGACY_UNCLASSIFIED')
    THEN N'CHECK_READER_LIST_ABOVE' ELSE N'NOT_READY' END AS Result,
    N'Kết quả cuối vẫn do usp_FVN_HandlingUnit_SetMultiLotMode quyết định; script này không thay thế bước đó.' AS Note;
