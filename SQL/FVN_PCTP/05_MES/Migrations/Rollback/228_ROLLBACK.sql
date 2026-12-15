/* Rollback 228. Refuses to run once allocation data exists (no silent data loss). */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61460, 'Rollback 228 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementBatch', N'U') IS NOT NULL
   AND EXISTS (SELECT 1 FROM MES.FVN_ComponentSupplierReplacementBatch)
    THROW 61461, 'Supplier make-up data exists; archive it before rolling back 228.', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_Void', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_Void;
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_AllocateFifo', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_AllocateFifo;
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_Allocate', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_Allocate;
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_RegisterReceipt', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_RegisterReceipt;
IF OBJECT_ID(N'MES.vw_FVN_ComponentSupplierReplacementLink', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComponentSupplierReplacementLink;
IF OBJECT_ID(N'MES.vw_FVN_ComponentSupplierReplacementDebt', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComponentSupplierReplacementDebt;
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementAllocation', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentSupplierReplacementAllocation;
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementReceipt', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentSupplierReplacementReceipt;
IF OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementBatch', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentSupplierReplacementBatch;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '228';
GO
