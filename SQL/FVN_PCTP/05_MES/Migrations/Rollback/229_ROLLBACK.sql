/* Rollback 229: removes readers and the RBAC function; restores the 228 trigger/FIFO bodies by re-running their 228 definitions. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61510, 'Rollback 229 may run only in FVN_PCTP.', 1;
GO
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_GetBatch', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_GetBatch;
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_ListCandidateReceipts', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_ListCandidateReceipts;
IF OBJECT_ID(N'MES.usp_FVN_ComponentSupplierReplacement_ListDebt', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentSupplierReplacement_ListDebt;
IF OBJECT_ID(N'SEC.FunctionCatalog', N'U') IS NOT NULL
   AND NOT EXISTS (SELECT 1 FROM SEC.RoleFunctionPermission WHERE FunctionCode = 'MES.COMPONENT_SUPPLIER_REPLACEMENT')
   AND NOT EXISTS (SELECT 1 FROM SEC.UserFunctionOverride WHERE FunctionCode = 'MES.COMPONENT_SUPPLIER_REPLACEMENT')
    DELETE SEC.FunctionCatalog WHERE FunctionCode = 'MES.COMPONENT_SUPPLIER_REPLACEMENT';
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '229';
GO
PRINT N'Re-run the TRIGGER and AllocateFifo sections of 228 to restore the pre-229 bodies (supplier guard removed).';
GO
