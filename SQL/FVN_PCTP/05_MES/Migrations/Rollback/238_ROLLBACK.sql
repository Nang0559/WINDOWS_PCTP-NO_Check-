/*
 Rollback 238: only unregisters the migration. The CREATE / EDIT / DELETE grants are left in place: the previous
 application reads only VIEW and ADMIN, and removing them could delete grants an administrator set by hand.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61690, 'Migration 238 may run only in FVN_PCTP.', 1;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '238';
GO
