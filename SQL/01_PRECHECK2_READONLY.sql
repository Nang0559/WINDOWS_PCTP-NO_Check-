/* Chỉ đọc. N-08: policy đóng kho. N-13: đối tượng nào ghi / kiểm SPLIT_OUT, MERGE_OUT. */
SET NOCOUNT ON;
SELECT h.SiteCode,h.AreaCode,p.RequireFreeze,p.RecountByDifferentPerson
FROM (SELECT DISTINCT SiteCode,AreaCode FROM MES.FVN_StocktakeHeader) h
CROSS APPLY MES.fn_FVN_StocktakePolicy(h.SiteCode,h.AreaCode) p;
SELECT OBJECT_SCHEMA_NAME(m.object_id)+N'.'+OBJECT_NAME(m.object_id) AS ObjectName,o.type_desc,o.modify_date,
 CASE WHEN m.definition LIKE N'%SPLIT[_]OUT%' THEN 1 ELSE 0 END AS HasSplitOut,
 CASE WHEN m.definition LIKE N'%SOURCE[_]RETIRED%' THEN 1 ELSE 0 END AS HasSourceRetired
FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
WHERE m.definition LIKE N'%SPLIT[_]OUT%' OR m.definition LIKE N'%SOURCE[_]RETIRED%';
SELECT name,is_disabled,modify_date FROM sys.triggers WHERE name LIKE N'%LotPlanHold%' OR name LIKE N'%CorqGuard%' OR name LIKE N'%CorqSplitMerge%';
