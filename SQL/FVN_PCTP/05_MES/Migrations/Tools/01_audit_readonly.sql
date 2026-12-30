/* CHI DOC */
SET NOCOUNT ON;
SELECT i.name,i.is_unique,i.has_filter,STUFF((SELECT ','+c.name FROM sys.index_columns ic JOIN sys.columns c
   ON c.object_id=ic.object_id AND c.column_id=ic.column_id
   WHERE ic.object_id=i.object_id AND ic.index_id=i.index_id AND ic.is_included_column=0
   ORDER BY ic.key_ordinal FOR XML PATH('')),1,1,'') KeyColumns
FROM sys.indexes i WHERE i.object_id=OBJECT_ID(N'MES.FVN_ProductionOrder') AND i.name IS NOT NULL;
SELECT SiteCode,OrderNo,COUNT(*) Cnt FROM MES.FVN_ProductionOrder GROUP BY SiteCode,OrderNo HAVING COUNT(*)>1;
/* Ban SP LOT dang chay va rang buoc bang LOT */
SELECT OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionLot_Create')) LotCreateDefinition;
SELECT name,definition FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionLot');
/* Noi doc ProductionLot.GoodQty (se chua so luong du kien) */
SELECT OBJECT_SCHEMA_NAME(object_id) s,OBJECT_NAME(object_id) o FROM sys.sql_modules
WHERE definition LIKE N'%FVN[_]ProductionLot%' AND definition LIKE N'%GoodQty%';
