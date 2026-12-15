/* Chỉ đọc: trạng thái cổng HU nhiều LOT. Chạy trước/sau mỗi migration 309-316 và trước khi bật ALLOW_FG. */
SET NOCOUNT ON;
SELECT FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode IN('MULTILOT_HU_MODE','LEGACY_HU_TRANSFORM_MODE');
SELECT N'PHASE1' AS Item,PhaseStatus FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1;
SELECT ReaderScope,Status,COUNT_BIG(*) AS ReaderCount FROM MES.FVN_HandlingUnitMultiLotReader GROUP BY ReaderScope,Status ORDER BY ReaderScope,Status;
/* Reader đang chặn ALLOW_FG (phạm vi FG còn GUARDED/REVIEW) */
SELECT N'BLOCKS_ALLOW_FG' AS Item,ReaderName,ReaderGroup,Status,Evidence FROM MES.FVN_HandlingUnitMultiLotReader
WHERE ReaderScope='FG' AND Status IN('GUARDED','REVIEW') ORDER BY ReaderGroup,ReaderName;
/* Reader chỉ chặn ALLOW đầy đủ */
SELECT N'BLOCKS_ALLOW_ONLY' AS Item,ReaderName,ReaderGroup,Status FROM MES.FVN_HandlingUnitMultiLotReader
WHERE ReaderScope<>'FG' AND Status IN('GUARDED','REVIEW') ORDER BY ReaderGroup,ReaderName;
SELECT N'RECORDED_MIGRATIONS' AS Item,MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion BETWEEN '308' AND '316' ORDER BY MigrationVersion;
