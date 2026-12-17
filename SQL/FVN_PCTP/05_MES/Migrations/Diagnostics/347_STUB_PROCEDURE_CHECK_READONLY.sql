/* 347 - Chẩn đoán READ-ONLY: liệt kê proc MES.usp_FVN_HandlingUnitOperation_* còn là stub (0 tham số). */
SELECT p.name AS ProcedureName,
       (SELECT COUNT(*) FROM sys.parameters x WHERE x.object_id=p.object_id) AS ParameterCount,
       CASE WHEN (SELECT COUNT(*) FROM sys.parameters x WHERE x.object_id=p.object_id)=0 THEN N'STUB - cần repair' ELSE N'OK' END AS State,
       p.modify_date
FROM sys.procedures p
WHERE SCHEMA_NAME(p.schema_id)=N'MES' AND p.name LIKE N'usp[_]FVN[_]HandlingUnitOperation[_]%'
ORDER BY p.name;
