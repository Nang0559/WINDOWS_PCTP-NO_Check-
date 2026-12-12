/* Rollback 258: gỡ lời gọi tự động; rule AUTO-258 được tắt (giữ lại vì phiếu đã lưu tham chiếu). */
SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58860,N'Chỉ chạy trong FVN_PCTP.',1;
DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutput_DestinationCandidates'));
SET @d=REPLACE(@d,N' EXEC MES.usp_FVN_ProductionOutput_AutoDestination @Site,@CustomerNo; /*G258*/',N'');
SET @d=STUFF(@d,CHARINDEX(N'CREATE',@d),6,N'ALTER');
EXEC(@d);
UPDATE MES.FVN_ProductionOutputDestinationRule SET IsActive=0 WHERE CreatedBy=N'AUTO-258';
DROP PROCEDURE MES.usp_FVN_ProductionOutput_AutoDestination;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='258';
GO
