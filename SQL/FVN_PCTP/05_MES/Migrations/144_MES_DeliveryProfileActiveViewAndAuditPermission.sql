/*
 Migration 144: harden delivery customer profile lookup and audit permissions.
 - Canonical profile view contains active profiles only (not LEFT JOIN placeholders).
 - OrderSource remains an explicit part of the profile key and lookup.
 - Deny ALTER on immutable audit table to public; TRUNCATE requires ALTER.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 58420,N'Migration 144 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 58421,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='143')
    THROW 58422,N'Phải chạy migration 143 trước migration 144.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryCustomerProfileAudit',N'U') IS NULL
    THROW 58423,N'Thiếu bảng profile audit migration 142.',1;
GO

IF OBJECT_ID(N'MES.vFVN_DeliveryCustomerProfile_Active',N'V') IS NOT NULL
    DROP VIEW MES.vFVN_DeliveryCustomerProfile_Active;
IF OBJECT_ID(N'MES.vFVN_DeliveryCustomerProfile',N'V') IS NOT NULL
    DROP VIEW MES.vFVN_DeliveryCustomerProfile;
GO
CREATE VIEW MES.vFVN_DeliveryCustomerProfile
AS
SELECT m.SiteCode,m.CustomerNo,m.ConfigKey,m.ShortName,
       p.DeliveryMode,p.OrderSource,p.PartMappingPolicy,p.LabelProfile,
       p.RequirePoRelease,p.RequireShipment,p.RequirePick,p.AllowGearGrouping,
       p.IsActive AS IsActive,p.UpdatedBy,p.UpdatedAtUtc,p.RowVersion
FROM MES.FVN_CustomerMap m
INNER JOIN MES.FVN_DeliveryCustomerProfile p
  ON p.SiteCode=m.SiteCode AND p.CustomerNo=m.CustomerNo
WHERE p.IsActive=1;
GO
CREATE VIEW MES.vFVN_DeliveryCustomerProfile_Active
AS
SELECT SiteCode,CustomerNo,DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
       RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,UpdatedBy,UpdatedAtUtc,RowVersion
FROM MES.vFVN_DeliveryCustomerProfile
WHERE IsActive=1;
GO

/* Prevent ordinary application/public principals from ALTER/TRUNCATE audit. */
DENY ALTER ON OBJECT::MES.FVN_DeliveryCustomerProfileAudit TO public;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='144')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('144',N'Active-only delivery profile view and immutable audit permissions');
GO
