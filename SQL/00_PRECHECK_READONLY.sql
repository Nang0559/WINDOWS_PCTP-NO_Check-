/* Chỉ đọc. Chạy được trên FVN_PCTP để biết hiện trạng trước khi áp 424-427. */
SET NOCOUNT ON;
SELECT DB_NAME() AS DbName,@@SERVERNAME AS ServerName;
SELECT MigrationVersion,MigrationName,AppliedAtUtc FROM MES.FVN_SchemaMigration
WHERE MigrationVersion IN('206','208','363','365','367','372','382','384','411','423','424','425','426','427') ORDER BY MigrationVersion;
SELECT v.n AS ObjectName,o.modify_date,
 CASE WHEN OBJECT_DEFINITION(o.object_id) LIKE N'%LOTPLAN-%-MERGE''%' THEN 1 ELSE 0 END AS OldMergeOnlyKey,
 CASE WHEN OBJECT_DEFINITION(o.object_id) LIKE N'%FVN[_]LotPlanResult%' THEN 1 ELSE 0 END AS UsesLotPlanResult
FROM (VALUES(N'MES.trg_FVN_HUOperationLine_LotPlanHold'),(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold'),
 (N'MES.vw_FVN_LotPlanHeldHu'),(N'MES.vw_FVN_LotPlanFreeHu')) v(n) LEFT JOIN sys.objects o ON o.object_id=OBJECT_ID(v.n);
/* Định nghĩa cần gửi lại để rà tiếp */
SELECT v.n AS ObjectName,OBJECT_DEFINITION(OBJECT_ID(v.n)) AS Definition
FROM (VALUES(N'MES.trg_FVN_HUMaterialEvent_LotPlanHold'),(N'MES.vw_FVN_LotPlanHeldHu'),(N'MES.usp_FVN_HandlingUnitOperation_Post'),
 (N'MES.fn_FVN_Stocktake_ResolveActor'),(N'MES.usp_FVN_Stocktake_Submit'),(N'MES.usp_FVN_Stocktake_Cancel'),
 (N'MES.usp_FVN_Stocktake_ApplyCounts'),(N'MES.usp_FVN_Stocktake_RequireFreeze')) v(n);
/* EmployeeCode trùng, hoặc trùng UserName của người khác */
SELECT LTRIM(RTRIM(EmployeeCode)) AS EmployeeCode,COUNT(*) AS Accounts FROM SEC.UserAccount
WHERE NULLIF(LTRIM(RTRIM(EmployeeCode)),N'') IS NOT NULL GROUP BY LTRIM(RTRIM(EmployeeCode)) HAVING COUNT(*)>1;
SELECT a.UserId AS UserIdByCode,b.UserId AS UserIdByName FROM SEC.UserAccount a
JOIN SEC.UserAccount b ON b.UserNameNormalized=UPPER(LTRIM(RTRIM(a.EmployeeCode))) AND a.UserId<>b.UserId;
