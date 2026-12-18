/*
 Migration 368: Phase 1 ACTIVE thì LEGACY_HU_TRANSFORM_MODE không được hạ khỏi BLOCK.
 Đường tách/ghép cũ (FVN_HandlingUnitSplitMerge, FVN_FgLotCombine, FVN_ComponentLotCombine) giữ QR gốc cho phần 1 và không RETIRED nguồn,
 chỉ bị chặn bởi cờ này (trigger 298). Cờ có thể bị đặt lại WARN/OFF bằng usp_FVN_HandlingUnit_SetLegacyTransformMode sau khi Phase 1 ACTIVE
 => đường cũ mở lại âm thầm. Trigger mới chặn việc hạ cờ khi Phase 1 ACTIVE. Không đổi dữ liệu, không đụng chứng từ cũ (vẫn đọc / hủy / xuất được).
 Cần 300 (Phase1Control) và 298 (feature flag). Chạy thử DB57 trước khi promote.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64800,N'Migration 368 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='368') RETURN;
IF OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_HandlingUnitPhase1Control',N'U') IS NULL
    THROW 64801,N'Thiếu MES.FVN_HandlingUnitFeatureFlag / FVN_HandlingUnitPhase1Control (migration 298/300).',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.tr_FVN_HUFeatureFlag_LegacyModeLocked',N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_HUFeatureFlag_LegacyModeLocked;
EXEC(N'CREATE TRIGGER MES.tr_FVN_HUFeatureFlag_LegacyModeLocked ON MES.FVN_HandlingUnitFeatureFlag AFTER UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS(SELECT 1 FROM inserted WHERE FlagCode=''LEGACY_HU_TRANSFORM_MODE'' AND FlagValue<>''BLOCK'')
       AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus=''ACTIVE'')
        THROW 64802,N''Giai đoạn 1 đã ACTIVE: LEGACY_HU_TRANSFORM_MODE phải giữ BLOCK, không được mở lại đường tách/ghép kiểu cũ.'',1;
END');
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('368',N'Lock legacy HU transform mode at BLOCK while Phase 1 is ACTIVE');
COMMIT TRANSACTION;
GO
SELECT p.PhaseStatus,f.FlagValue AS LegacyTransformMode,
       CASE WHEN p.PhaseStatus='ACTIVE' AND f.FlagValue<>'BLOCK' THEN N'CẢNH BÁO: Phase 1 ACTIVE nhưng cờ legacy chưa BLOCK; đặt BLOCK bằng usp_FVN_HandlingUnit_SetLegacyTransformMode.' ELSE N'OK' END AS Check368
FROM MES.FVN_HandlingUnitPhase1Control p CROSS JOIN MES.FVN_HandlingUnitFeatureFlag f
WHERE p.ControlId=1 AND f.FlagCode='LEGACY_HU_TRANSFORM_MODE';
GO
