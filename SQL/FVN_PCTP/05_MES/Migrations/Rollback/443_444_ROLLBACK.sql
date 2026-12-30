/* Trả client cũ TRƯỚC. Giữ lại bảng dữ liệu/History/log và các dòng quy cách đã khai. */
IF OBJECT_ID(N'MES.usp_FVN_ConsumeBypass_Log',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ConsumeBypass_Log;
IF OBJECT_ID(N'MES.usp_FVN_ConsumeScanPolicy_Save',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ConsumeScanPolicy_Save;
IF OBJECT_ID(N'MES.usp_FVN_ConsumeScanPolicy_GetForLot',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ConsumeScanPolicy_GetForLot;
IF OBJECT_ID(N'MES.usp_FVN_ProductionPackSpec_Save',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ProductionPackSpec_Save;
IF OBJECT_ID(N'MES.usp_FVN_ProductionPackSpec_GetForLot',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ProductionPackSpec_GetForLot;
DELETE MES.FVN_SchemaMigration WHERE (MigrationVersion='443' AND MigrationName=N'ProductionPackSpec save')
 OR (MigrationVersion='444' AND MigrationName=N'ConsumeScanPolicy');
