/*
 Migration 328: align the HU label reprint disposition lookup with the database constraint.
 The UI exposes LEGACY_UNKNOWN for pre-migration labels whose physical disposition cannot be proven.
 Keep all stored reason/disposition values as stable codes; Vietnamese descriptions remain presentation-only.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 62800,N'Migration 328 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296')
    THROW 62801,N'Cần migrations 293, 294 và 296 trước migration 328.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
 OR COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'PreviousLabelDisposition') IS NULL
 OR COL_LENGTH(N'MES.FVN_HandlingUnitLabelPrint',N'LegacySourceType') IS NULL
    THROW 62802,N'Thiếu bảng hoặc cột disposition của lịch sử in HU.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='328')
    THROW 62803,N'Migration 328 đã được ghi nhận; không chạy lại.',1;
GO

IF EXISTS
(
    SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
    WHERE PrintPurpose='REPRINT'
      AND (ReprintReason NOT IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
           OR NOT (PreviousLabelDisposition IN('REMOVED','DESTROYED','LOST','NOT_PRESENT')
                   OR (PreviousLabelDisposition='LEGACY_UNKNOWN' AND LegacySourceType IS NOT NULL)))
)
    THROW 62804,N'Có mã lý do hoặc disposition hiện hữu ngoài danh mục chuẩn; cần đối soát trước khi thay constraint.',1;
GO

ALTER TABLE MES.FVN_HandlingUnitLabelPrint
    DROP CONSTRAINT CK_FVN_HULabelPrint_Reason;
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint WITH CHECK
    ADD CONSTRAINT CK_FVN_HULabelPrint_Reason CHECK
    (
        (PrintPurpose='ORIGINAL' AND ReprintReason IS NULL AND PreviousLabelDisposition IS NULL)
        OR
        (PrintPurpose='REPRINT'
         AND ReprintReason IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
         AND (PreviousLabelDisposition IN('REMOVED','DESTROYED','LOST','NOT_PRESENT')
              OR (PreviousLabelDisposition='LEGACY_UNKNOWN' AND LegacySourceType IS NOT NULL)))
    );
GO
ALTER TABLE MES.FVN_HandlingUnitLabelPrint
    CHECK CONSTRAINT CK_FVN_HULabelPrint_Reason;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('328',N'Allow LEGACY_UNKNOWN disposition for HU label reprint audit');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='328';
GO
