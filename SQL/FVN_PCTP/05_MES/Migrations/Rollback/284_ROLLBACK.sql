/* Rollback 284: chỉ gỡ khi chưa có hold ACTIVE (hold là bằng chứng pháp lý/chất lượng). */
IF OBJECT_ID(N'MES.FVN_DataHold',N'U') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_DataHold WHERE HoldStatus='ACTIVE')
    THROW 63729,N'Còn data hold ACTIVE: gỡ hold (usp_FVN_DataHold_Release) hoặc lưu bản sao trước khi rollback 284.',1;
DELETE FROM SEC.RoleFunctionPermission WHERE FunctionCode IN('SYSTEM.DATA_HISTORY','SYSTEM.DATA_LIFECYCLE');
DELETE FROM SEC.FunctionCatalog WHERE FunctionCode IN('SYSTEM.DATA_HISTORY','SYSTEM.DATA_LIFECYCLE');
DROP PROCEDURE IF EXISTS MES.usp_FVN_DataRetentionPolicy_SetZones;
DROP PROCEDURE IF EXISTS MES.usp_FVN_DataHold_Release;
DROP PROCEDURE IF EXISTS MES.usp_FVN_DataHold_Place;
DROP TABLE IF EXISTS MES.FVN_DataLifecycleAudit;
DROP TABLE IF EXISTS MES.FVN_DataHold;
DROP TABLE IF EXISTS MES.FVN_DataRetentionPolicy;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='284';
