/*
 Read-only verification for migrations 163, 164, 166, 167 and 165.
 Run in FVN_PCTP after applying the repair sequence: 163 -> 164 (partial ledger) -> 166 -> 167 -> 165.
 No rows are changed.
*/
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 55720,N'Run this diagnostic in FVN_PCTP.',1;

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('163','164','165','166','167')
ORDER BY TRY_CONVERT(int,MigrationVersion);

SELECT l.SiteCode,l.LotType,l.VersionNo,l.LayoutMode,l.LayoutStatus,l.EffectiveFrom,
       COUNT(s.LayoutSegmentId) SegmentCount,
       SUM(CONVERT(int,s.SegmentLength)) TotalSegmentLength,
       l.MaxLotLength
FROM MES.FVN_LotNoLayout l
LEFT JOIN MES.FVN_LotNoLayoutSegment s ON s.LayoutId=l.LayoutId
GROUP BY l.SiteCode,l.LotType,l.VersionNo,l.LayoutMode,l.LayoutStatus,l.EffectiveFrom,l.MaxLotLength
ORDER BY l.SiteCode,l.LotType,l.VersionNo;

SELECT ml.SiteCode,ml.LotType,
       COUNT_BIG(*) LotCount,
       SUM(CASE WHEN ml.LotLayoutId IS NULL THEN 1 ELSE 0 END) MissingLayoutId,
       SUM(CASE WHEN ml.GearCode IS NULL AND ml.LotType IN('WIP','FG') THEN 1 ELSE 0 END) MissingGearCode,
       SUM(CASE WHEN l.LayoutId IS NULL OR l.SiteCode<>ml.SiteCode OR l.LotType<>ml.LotType THEN 1 ELSE 0 END) LayoutScopeMismatch
FROM MES.FVN_MaterialLot ml
LEFT JOIN MES.FVN_LotNoLayout l ON l.LayoutId=ml.LotLayoutId
GROUP BY ml.SiteCode,ml.LotType
ORDER BY ml.SiteCode,ml.LotType;

SELECT TOP(500)
       ml.MaterialLotId,ml.SiteCode,ml.PartNo,ml.LotNo,ml.LotType,ml.LotLayoutId,ml.GearCode,
       l.VersionNo,l.LayoutMode,
       p.DateCode,p.ItemCode,p.ShiftCode,p.GearCode ParsedGearCode,p.LineCode,p.MachineCode,p.PlantCode,
       CASE WHEN l.LayoutMode='GENERATED' AND LEN(ml.LotNo)<>(
             SELECT SUM(CONVERT(int,s.SegmentLength)) FROM MES.FVN_LotNoLayoutSegment s WHERE s.LayoutId=l.LayoutId)
            THEN 'LOT_LENGTH_MISMATCH'
            WHEN ISNULL(ml.GearCode,N'')<>ISNULL(p.GearCode,N'') THEN 'GEAR_SNAPSHOT_MISMATCH'
            WHEN l.SiteCode<>ml.SiteCode OR l.LotType<>ml.LotType THEN 'LAYOUT_SCOPE_MISMATCH'
            ELSE 'OK' END ValidationStatus
FROM MES.FVN_MaterialLot ml
JOIN MES.FVN_LotNoLayout l ON l.LayoutId=ml.LotLayoutId
OUTER APPLY MES.ufn_FVN_LotNo_Read(ml.LotLayoutId,ml.LotNo) p
WHERE l.LayoutMode='GENERATED'
  AND
  (
    LEN(ml.LotNo)<>(SELECT SUM(CONVERT(int,s.SegmentLength)) FROM MES.FVN_LotNoLayoutSegment s WHERE s.LayoutId=l.LayoutId)
    OR ISNULL(ml.GearCode,N'')<>ISNULL(p.GearCode,N'')
    OR l.SiteCode<>ml.SiteCode OR l.LotType<>ml.LotType
  )
ORDER BY ml.SiteCode,ml.LotType,ml.MaterialLotId DESC;

/* Acceptance criterion 163: V1 parser must match every historical SUBSTRING offset exactly. */
SELECT TOP(500)
       ml.MaterialLotId,ml.SiteCode,ml.PartNo,ml.LotNo,
       p.DateCode,p.ItemCode,p.ShiftCode,p.GearCode,p.LineCode,p.MachineCode,
       SUBSTRING(ml.LotNo,1,6) LegacyDate,
       SUBSTRING(ml.LotNo,7,5) LegacyItem,
       SUBSTRING(ml.LotNo,12,1) LegacyShift,
       SUBSTRING(ml.LotNo,13,1) LegacyGear,
       SUBSTRING(ml.LotNo,14,3) LegacyLine,
       SUBSTRING(ml.LotNo,17,4) LegacyMachine
FROM MES.FVN_MaterialLot ml
JOIN MES.FVN_LotNoLayout l ON l.LayoutId=ml.LotLayoutId
OUTER APPLY MES.ufn_FVN_LotNo_Read(ml.LotLayoutId,ml.LotNo) p
WHERE l.VersionNo=1 AND l.LayoutMode='GENERATED'
  AND
  (
    LEN(ml.LotNo)<>20
    OR ISNULL(p.DateCode,N'')<>SUBSTRING(ml.LotNo,1,6)
    OR ISNULL(p.ItemCode,N'')<>SUBSTRING(ml.LotNo,7,5)
    OR ISNULL(p.ShiftCode,N'')<>SUBSTRING(ml.LotNo,12,1)
    OR ISNULL(p.GearCode,N'')<>SUBSTRING(ml.LotNo,13,1)
    OR ISNULL(p.LineCode,N'')<>SUBSTRING(ml.LotNo,14,3)
    OR ISNULL(p.MachineCode,N'')<>SUBSTRING(ml.LotNo,17,4)
  )
ORDER BY ml.MaterialLotId DESC;

SELECT TOP(500)
       pl.ProductionLotId,pl.MaterialLotId,ml.LotNo,
       pl.LotLayoutId ProductionLotLayoutId,ml.LotLayoutId MaterialLotLayoutId,
       pl.GearCode ProductionLotGearCode,ml.GearCode MaterialLotGearCode
FROM MES.FVN_ProductionLot pl
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=pl.MaterialLotId
WHERE ISNULL(pl.LotLayoutId,-1)<>ISNULL(ml.LotLayoutId,-1)
   OR ISNULL(pl.GearCode,N'')<>ISNULL(ml.GearCode,N'')
ORDER BY pl.ProductionLotId DESC;

SELECT TOP(100)
       LabelKind,COUNT_BIG(*) LabelCount,
       MAX(LEN(LabelNo)) MaxLabelNoLength,
       SUM(CASE WHEN LEN(LabelNo)<9 THEN 1 ELSE 0 END) InvalidLabelNoLength
FROM MES.FVN_ProductionOrderLabel
GROUP BY LabelKind;
GO
