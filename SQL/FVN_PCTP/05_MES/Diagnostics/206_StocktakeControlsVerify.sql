/* Diagnostic for migration 206 (read-only). Run in FVN_PCTP. */
SET NOCOUNT ON;
SELECT N'migration' AS Item,MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='206';
SELECT N'objects' AS Item,v.Name,CASE WHEN OBJECT_ID(v.Name) IS NULL THEN N'MISSING' ELSE N'ok' END AS State
FROM (VALUES(N'MES.TR_FVN_InventoryTransaction_StocktakeFreeze'),(N'MES.usp_FVN_Stocktake_Freeze'),(N'MES.usp_FVN_Stocktake_Unfreeze'),
 (N'MES.usp_FVN_Stocktake_ImportCounts'),(N'MES.usp_FVN_Stocktake_ConfirmMatch'),(N'MES.usp_FVN_Stocktake_SetVarianceReason'),
 (N'MES.usp_FVN_Stocktake_SetPolicy'),(N'MES.vw_FVN_StocktakeLineControl'),(N'MES.vw_FVN_StocktakeFrozenLocation')) v(Name);
SELECT N'trigger enabled' AS Item,t.name,CASE WHEN t.is_disabled=0 THEN N'enabled' ELSE N'DISABLED' END AS State
FROM sys.triggers t WHERE t.name=N'TR_FVN_InventoryTransaction_StocktakeFreeze';
SELECT N'policy' AS Item,* FROM MES.FVN_StocktakePolicy ORDER BY SiteCode,AreaCode;
SELECT N'active freezes' AS Item,f.FreezeId,f.StocktakeId,h.StocktakeNo,h.Status,f.AreaCode,f.WarehouseId,f.FrozenAtUtc,f.FrozenBy,
 (SELECT COUNT(*) FROM MES.vw_FVN_StocktakeFrozenLocation z WHERE z.StocktakeId=f.StocktakeId) AS FrozenLocations
FROM MES.FVN_StocktakeFreeze f JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=f.StocktakeId WHERE f.UnfrozenAtUtc IS NULL;
SELECT N'open stocktakes without freeze' AS Item,h.StocktakeId,h.StocktakeNo,h.Status,h.AreaCode
FROM MES.FVN_StocktakeHeader h
WHERE h.Status IN('COUNTING','SUBMITTED','REJECTED')
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeFreeze f WHERE f.StocktakeId=h.StocktakeId AND f.UnfrozenAtUtc IS NULL);
SELECT N'recount / reason backlog' AS Item,c.StocktakeId,SUM(CONVERT(int,c.RecountRequired)) AS RecountRequiredLines,SUM(CONVERT(int,c.ReasonMissing)) AS ReasonMissingLines
FROM MES.vw_FVN_StocktakeLineControl c JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=c.StocktakeId
WHERE h.Status IN('COUNTING','SUBMITTED','REJECTED') GROUP BY c.StocktakeId;
SELECT N'accounts with duplicate ActorCode (SQL permission check refuses these)' AS Item,x.Code,x.N
FROM (SELECT COALESCE(NULLIF(LTRIM(RTRIM(EmployeeCode)),N''),UserNameNormalized) AS Code,COUNT(*) AS N FROM SEC.UserAccount WHERE IsActive=1
      GROUP BY COALESCE(NULLIF(LTRIM(RTRIM(EmployeeCode)),N''),UserNameNormalized)) x WHERE x.N>1;
/* Manual trigger test on a copy (inside a transaction, then ROLLBACK): freeze a stocktake, then post any MOVE at one of its Locations
   through dbo.usp_FVN_PCTP_PostStockMovement; it must fail with 58500. After MES.usp_FVN_Stocktake_Unfreeze the same call must succeed. */
