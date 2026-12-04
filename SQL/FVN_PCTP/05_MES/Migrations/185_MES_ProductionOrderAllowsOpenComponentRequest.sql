/*
 Migration 185: production order may be created while component request is open.
 Business rule:
   - FIRM still generates the BOM component demand (migration 038).
   - Production creates/sends the component request; warehouse 20-PART fulfils it.
   - A production order must not wait for 100% warehouse issue, because issue-to-WIP
     is downstream of the production request and may be partial/replenished.
   - Actual material consumption remains guarded by canonical WIP inventory posting.
 SQL Server 2016 compatible. Apply after migration 184.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME() <> N'FVN_PCTP'
    THROW 58500, 'Migration 185 may run only in FVN_PCTP.', 1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration', N'U') IS NULL
    THROW 58501, 'MES migration registry is missing.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '184')
    THROW 58502, 'Migration 184 must be applied before 185.', 1;
GO
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '185')
BEGIN
    /*
      Migration 048 installed this trigger to block ProductionOrder INSERT until
      every component line was fully issued. That rule conflicts with the actual
      workflow: production must be able to raise the request first, while 20-PART
      scans cartons and hands over available quantities in one or more rounds.
      Remove only this order-creation gate. Stock issue and consumption procedures
      continue to validate demand, source/destination area, LOT and available qty.
    */
    IF OBJECT_ID(N'MES.tr_FVN_ProductionOrder_RequireFulfilledDemand', N'TR') IS NOT NULL
        DROP TRIGGER MES.tr_FVN_ProductionOrder_RequireFulfilledDemand;

    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
    VALUES ('185', N'Allow production order with open component request; warehouse fulfils PART to WIP progressively');
END;
GO
SELECT MigrationVersion, MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion = '185';
GO
