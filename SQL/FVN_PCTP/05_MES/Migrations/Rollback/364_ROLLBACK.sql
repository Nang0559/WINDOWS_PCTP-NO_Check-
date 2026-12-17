-- Gỡ đúng điều kiện 364 đã chèn.
SET NOCOUNT ON;
SET XACT_ABORT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63982,N'Chỉ chạy trong FVN_PCTP.',1;
DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_AI_ForecastRun',N'P'));
DECLARE @add nvarchar(200)=N'EXISTS(SELECT 1 FROM MES.FVN_AiDemandReference k WHERE k.ReferenceType=t.ReferenceType) AND ';
IF @def IS NULL OR CHARINDEX(@add,@def)=0 THROW 63983,N'Không thấy điều kiện 364.',1;
SET @def=REPLACE(@def,@add,N'');
SET @def=N'ALTER '+SUBSTRING(@def,CHARINDEX(N'PROCEDURE',@def),LEN(@def));
BEGIN TRANSACTION;
EXEC sys.sp_executesql @def;
DROP TABLE MES.FVN_AiDemandReference;
DELETE MES.FVN_AiForecast;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='364';
COMMIT;
