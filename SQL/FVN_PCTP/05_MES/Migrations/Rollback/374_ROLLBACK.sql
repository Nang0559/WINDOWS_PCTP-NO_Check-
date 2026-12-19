/* Rollback 374: chỉ cho phép khi CHƯA có LabelId nào được cấp/gắn (sổ định danh phải bất biến, không xóa dữ liệu đã phát hành). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66130,N'Rollback 374 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='374')
    THROW 66131,N'Migration 374 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_LabelIdentity',N'U') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_LabelIdentity)
    THROW 66132,N'ROLLBACK BLOCKED: đã có LabelId được cấp. LabelId không được xóa hoặc tái sử dụng; dùng forward-fix.',1;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'LabelId') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE LabelId IS NOT NULL)
    THROW 66133,N'ROLLBACK BLOCKED: HU đã mang LabelId.',1;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AssignLabelId',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_AssignLabelId;
    IF OBJECT_ID(N'MES.usp_FVN_Label_Allocate',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Label_Allocate;
    IF EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_HandlingUnit_LabelId' AND object_id=OBJECT_ID(N'MES.FVN_HandlingUnit'))
        DROP INDEX UX_FVN_HandlingUnit_LabelId ON MES.FVN_HandlingUnit;
    IF EXISTS(SELECT 1 FROM sys.foreign_keys WHERE name=N'FK_FVN_HandlingUnit_LabelIdentity')
        ALTER TABLE MES.FVN_HandlingUnit DROP CONSTRAINT FK_FVN_HandlingUnit_LabelIdentity;
    IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'LabelId') IS NOT NULL ALTER TABLE MES.FVN_HandlingUnit DROP COLUMN LabelId;
    IF OBJECT_ID(N'MES.FVN_LabelIdentity',N'U') IS NOT NULL DROP TABLE MES.FVN_LabelIdentity;
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='374';
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
