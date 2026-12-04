/*
 Rollback of migration 183: removes the component-request trigger, procedures and tables. Refuses to run while a request that was
 already (partly) issued exists, because that history would be lost. Run in FVN_PCTP.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 54130, 'Rollback 183 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '183') RETURN;
IF OBJECT_ID(N'MES.FVN_ComponentRequest', N'U') IS NOT NULL
   AND EXISTS (SELECT 1 FROM MES.FVN_ComponentRequest WHERE Status IN ('PARTIAL','ISSUED'))
    THROW 54131, 'Cannot roll back 183: some component requests were already (partly) issued.', 1;
GO
IF OBJECT_ID(N'MES.tr_FVN_ComponentIssueLine_AllocateRequest', N'TR') IS NOT NULL DROP TRIGGER MES.tr_FVN_ComponentIssueLine_AllocateRequest;
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_Create;
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_List', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_List;
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Lines', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_Lines;
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_ByPlanLine', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_ByPlanLine;
IF OBJECT_ID(N'MES.usp_FVN_ComponentRequest_Cancel', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentRequest_Cancel;
IF OBJECT_ID(N'MES.FVN_ComponentRequestLine', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentRequestLine;
IF OBJECT_ID(N'MES.FVN_ComponentRequest', N'U') IS NOT NULL DROP TABLE MES.FVN_ComponentRequest;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '183';
GO
