/* Chỉ đọc. Chạy trong FVN_PCTP trước migration 372: cho biết chuỗi migration và đối tượng nào còn thiếu. */
SET NOCOUNT ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 65290,N'Chạy trong FVN_PCTP.',1;

SELECT v.MigrationVersion,
       CASE WHEN m.MigrationVersion IS NULL THEN N'THIẾU' ELSE N'OK' END AS Status,
       v.Note
FROM (VALUES('300',N'Phase 1 / AddLine gốc'),('308',N'HU nhiều LOT'),('313',N'ALLOW_FG'),('314',N'FIFO giao hàng'),
            ('315',N'Guard nguồn MERGE (372 vá lên đây)'),('370',N'Allocator QR dùng chung'),('371',N'Allocator QR linh kiện'),
            ('372',N'Ghép cùng LOT chỉ thùng lẻ')) v(MigrationVersion,Note)
LEFT JOIN MES.FVN_SchemaMigration m ON m.MigrationVersion=v.MigrationVersion
ORDER BY v.MigrationVersion;

SELECT o.ObjectName,o.ObjectType,CASE WHEN OBJECT_ID(o.ObjectName,o.ObjectType) IS NULL THEN N'THIẾU' ELSE N'OK' END AS Status
FROM (VALUES(N'MES.usp_FVN_HandlingUnitOperation_AddLine','P'),(N'MES.FVN_HandlingUnitOperation','U'),(N'MES.FVN_HandlingUnitOperationLine','U'),
            (N'MES.FVN_HandlingUnitContent','U'),(N'MES.FVN_MaterialLot','U'),
            (N'MES.FVN_HandlingUnitMergeSourceGuardBackup','U'),
            (N'MES.tr_FVN_HUOperation_MergeSourceGuard','TR'),(N'MES.tr_FVN_HUOperation_MergePostGuard','TR'),
            (N'MES.FVN_HandlingUnitMergeSourceGuard372Backup','U')) o(ObjectName,ObjectType);

DECLARE @AddLine nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P'));
SELECT CASE WHEN @AddLine IS NULL THEN N'AddLine không tồn tại'
            WHEN CHARINDEX(N'/* 315 */',@AddLine)>0 THEN N'AddLine ĐÃ vá 315'
            ELSE N'AddLine CHƯA vá 315 (chạy 315 được)' END AS AddLineState;

SELECT CASE
  WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='372') THEN N'372 đã áp dụng.'
  WHEN NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='315')
       AND OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR') IS NULL
       THEN N'Chưa có 315: chạy 315 (cần 300, 308, 313, 314), rồi 372.'
  WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='315')
       AND (OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR') IS NULL OR OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard',N'TR') IS NULL
            OR OBJECT_ID(N'MES.FVN_HandlingUnitMergeSourceGuardBackup',N'U') IS NULL)
       THEN N'315 ghi nhận nhưng thiếu đối tượng: chạy Rollback/315_ROLLBACK.sql, 315, rồi 372.'
  ELSE N'Đủ điều kiện chạy 372.' END AS Verdict;
