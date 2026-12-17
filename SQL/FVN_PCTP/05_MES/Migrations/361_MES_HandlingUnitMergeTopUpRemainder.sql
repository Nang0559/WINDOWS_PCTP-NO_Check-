/*
 Migration 361: chứng từ MERGE được có thêm MỘT HU đầu ra là phần còn lại (ghép bù thùng lẻ khác LOT).
   - Vẫn cho MERGE 1 đầu ra như cũ.
   - 2 đầu ra chỉ khi: đúng 2 HU nguồn khác LOT, và đúng 1 HU đầu ra chứa một LOT (thùng còn lại).
   - Cân bằng số lượng theo từng LOT và yêu cầu in tem trước khi POST không đổi.
 Không đổi dữ liệu và không đổi cờ MULTILOT_HU_MODE. Chạy sau 302, cùng bản ứng dụng mới.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63950,N'Migration 361 chỉ chạy trên FVN_PCTP.',1;
DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post',N'P'));
IF @def IS NULL THROW 63951,N'Thiếu usp_FVN_HandlingUnitOperation_Post.',1;
IF CHARINDEX(N'@outputCount>2',@def)=0
BEGIN
    DECLARE @old nvarchar(400)=N'IF @type=''MERGE'' AND (@sourceCount<2 OR @outputCount<>1)';
    DECLARE @new nvarchar(max)=N'IF @type=''MERGE'' AND (@sourceCount<2 OR @outputCount<1 OR @outputCount>2
            OR (@outputCount=2 AND (@sourceCount<>2
                OR (SELECT COUNT(DISTINCT MaterialLotId) FROM MES.FVN_HandlingUnitOperationLine
                    WHERE OperationId=@OperationId AND LineRole=''SOURCE'')<>2
                OR (SELECT COUNT(*) FROM (SELECT HandlingUnitId FROM MES.FVN_HandlingUnitOperationLine
                        WHERE OperationId=@OperationId AND LineRole=''OUTPUT''
                        GROUP BY HandlingUnitId HAVING COUNT(DISTINCT MaterialLotId)=1) x)<>1)))';
    IF CHARINDEX(@old,@def)=0 THROW 63952,N'Không tìm thấy điều kiện MERGE trong proc Post; dừng để kiểm tra.',1;
    SET @def=REPLACE(@def,@old,@new);
    SET @def=N'ALTER '+SUBSTRING(@def,CHARINDEX(N'PROCEDURE',@def),LEN(@def));
    EXEC sys.sp_executesql @def;
END;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='361')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('361',N'HU merge top-up with remainder output');
GO
