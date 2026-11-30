/*
 Migration 111: retire the legacy vNhapTP implementation and expose the FVN/MES worklist.
 Prerequisites: 094 (dbo.vFVN_NhapTP) and 110.
 The public compatibility view dbo.vNhapTP is sourced ONLY from dbo.vFVN_NhapTP.
 No B30AccDoc, vB20Item, Stocktp, or Bravo database references are used.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 52110, 'Migration 111 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='094')
    THROW 52111, 'Migration 094 must be applied before migration 111.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='110')
    THROW 52112, 'Migration 110 must be applied before migration 111.', 1;
IF OBJECT_ID(N'dbo.vFVN_NhapTP',N'V') IS NULL
    THROW 52113, 'dbo.vFVN_NhapTP is missing. Apply migration 094 first.', 1;
GO

IF OBJECT_ID(N'dbo.vNhapTP',N'V') IS NOT NULL
    DROP VIEW dbo.vNhapTP;
GO
EXEC(N'
CREATE VIEW dbo.vNhapTP
AS
SELECT
    STT,
    FIND,
    LOT_NO,
    MODEL,
    TEN_SAN_PHAM,
    MA_SAN_PHAM,
    CA_SAN_XUAT,
    NGAY_SAN_XUAT,
    SL_DA_SAN_XUAT,
    NGAY_NHAP,
    SL_DA_NHAP,
    SL_DA_TRA,
    LY_DO_TRA,
    TON_KHO_TP,
    SL_SE_NHAP,
    KET_THUC_LOT,
    SLSX_DA_LUU,
    SiteCode,
    OrderNo,
    ProductionLotId,
    MaterialLotId,
    GoodQty,
    NgQty,
    LotType,
    LotStatus
FROM dbo.vFVN_NhapTP;
');
GO

IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='111')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('111',N'Retire legacy vNhapTP and expose FVN MES receiving worklist');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='111';
GO
