/*
 Migration 364: dự báo tiêu hao chỉ tính ISSUE từ nguồn tiêu hao / giao hàng.
 Vá tại chỗ procedure dự báo của 339; không đụng view chấm điểm của 340.
 Thêm/bớt nguồn ở MES.FVN_AiDemandReference. Dự báo cũ tính theo cách khác nên bị xóa.
 Sau khi chạy: EXEC MES.usp_FVN_AI_ForecastRun;
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63980,N'Migration 364 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='364') RETURN;
DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_AI_ForecastRun',N'P'));
DECLARE @old nvarchar(200)=N'WHERE t.MovementType=''ISSUE''';
IF @def IS NULL OR CHARINDEX(@old,@def)=0 THROW 63981,N'Không khớp procedure dự báo (cần 339); chưa sửa gì.',1;
SET @def=REPLACE(@def,@old,
    N'WHERE EXISTS(SELECT 1 FROM MES.FVN_AiDemandReference k WHERE k.ReferenceType=t.ReferenceType) AND t.MovementType=''ISSUE''');
SET @def=N'ALTER '+SUBSTRING(@def,CHARINDEX(N'PROCEDURE',@def),LEN(@def));
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_AiDemandReference',N'U') IS NULL
    CREATE TABLE MES.FVN_AiDemandReference
    (ReferenceType varchar(30) NOT NULL CONSTRAINT PK_FVN_AiDemandReference PRIMARY KEY);
EXEC(N'INSERT MES.FVN_AiDemandReference(ReferenceType)
SELECT v.r FROM (VALUES(''DELIVERY''),(''PRODUCTION_CONSUME''),(''PRODUCTION_OPERATION''),
                       (''GIAOHANG_KHACH''),(''CNK_DELIVERY''),(''CNK_PICK'')) v(r)
WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_AiDemandReference x WHERE x.ReferenceType=v.r);');
EXEC sys.sp_executesql @def;
DELETE MES.FVN_AiForecast;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('364',N'AI forecast demand sources');
COMMIT;
GO
