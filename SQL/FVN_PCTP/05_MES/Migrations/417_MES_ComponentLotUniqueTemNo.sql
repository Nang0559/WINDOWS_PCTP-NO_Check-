/* 417 (A6) - Unique (SiteCode,LotNo,TemNo) trên FVN_ComponentLot. Dừng nếu còn trùng. Chạy lại được. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67110,N'Migration 417 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_ComponentLot WHERE TemNo IS NOT NULL GROUP BY SiteCode,LotNo,TemNo HAVING COUNT(*)>1)
    THROW 67111,N'Còn trùng (SiteCode,LotNo,TemNo); xử lý dữ liệu trước.',1;
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_ComponentLot_SiteLotTem' AND object_id=OBJECT_ID(N'MES.FVN_ComponentLot'))
    CREATE UNIQUE INDEX UX_FVN_ComponentLot_SiteLotTem ON MES.FVN_ComponentLot(SiteCode,LotNo,TemNo) WHERE TemNo IS NOT NULL;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='417')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('417',N'Unique tem number per site and lot');
GO
