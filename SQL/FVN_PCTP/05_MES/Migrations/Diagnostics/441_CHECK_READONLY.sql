-- Chỉ đọc. Hệ thống đánh số bằng MAX+1 có applock (không dùng SEQUENCE).
SELECT
  DB_NAME() AS Db,
  (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion='441') AS Mig441,
  CASE WHEN CHARINDEX(N'/*M441*/', m.definition) > 0 THEN 1 ELSE 0 END AS SpTuSinhSo,
  CASE WHEN CHARINDEX(N'OrderNo is required', m.definition) > 0 THEN 1 ELSE 0 END AS SpConChanOrderNo,
  (SELECT COUNT(*) FROM sys.sql_modules x WHERE x.definition LIKE N'%OrderNo và người tạo%') AS SqlModuleCoGuardCu,
  (SELECT COUNT(*) FROM (SELECT SiteCode, OrderNo FROM MES.FVN_ProductionOrder
                         GROUP BY SiteCode, OrderNo HAVING COUNT(*) > 1) d) AS OrderNoTrung,
  (SELECT COUNT(*) FROM MES.FVN_ProductionOrder WHERE ProductionPlanLineId = 46) AS SoLenhDong46,
  (SELECT MAX(OrderNo) FROM MES.FVN_ProductionOrder WHERE ProductionPlanLineId = 46) AS OrderNoDong46,
  m.definition AS DinhNghiaSp
FROM sys.sql_modules m
WHERE m.object_id = OBJECT_ID(N'MES.usp_FVN_ProductionOrder_CreateFromPlan');
