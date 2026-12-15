/*
 Migration 330: prevent printing/reprinting a terminal HU identity.
 A HU that is VOID (PO cancelled/closed), RETIRED (split/merge source), CONSUMED or SHIPPED
 must never receive a new physical label with its old QR. Existing print history is preserved.
 HOLD remains printable for identification/recovery; non-HU label subjects are unchanged.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 63000,N'Migration 330 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='296')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='297')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='299')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='327')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='329')
    THROW 63001,N'Cần migrations 296, 297, 299, 327 và 329 trước migration 330.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitLifecycle',N'U') IS NULL
    THROW 63002,N'Thiếu bảng lịch sử in HU hoặc vòng đời HU.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='330')
    THROW 63003,N'Migration 330 đã được ghi nhận; không chạy lại.',1;
GO

IF OBJECT_ID(N'MES.tr_FVN_HULabelPrint_TerminalGuard',N'TR') IS NOT NULL
    DROP TRIGGER MES.tr_FVN_HULabelPrint_TerminalGuard;
GO
CREATE TRIGGER MES.tr_FVN_HULabelPrint_TerminalGuard
ON MES.FVN_HandlingUnitLabelPrint
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1
        FROM inserted p
        JOIN MES.FVN_HandlingUnit h
          ON p.LabelSubjectType='HU' AND h.HandlingUnitId=p.LabelSubjectId
         AND h.QrPayload=p.QrPayloadSnapshot
        JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
        WHERE l.LifecycleState IN('VOID','RETIRED','CONSUMED','SHIPPED')
    )
        THROW 63010,N'HU đã VOID/RETIRED/CONSUMED/SHIPPED; không được in hoặc in lại QR cũ. Hãy dùng HU hợp lệ khác.',1;
END;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('330',N'Block new HU labels for VOID/RETIRED/CONSUMED/SHIPPED lifecycle states');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='330';
GO
