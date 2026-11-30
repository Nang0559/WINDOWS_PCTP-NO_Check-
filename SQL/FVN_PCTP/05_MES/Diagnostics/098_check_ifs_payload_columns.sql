/* Read only. After the first IFS sync of SALES_PART / SALES_PART_CROSS_REF: which keys does the IFS payload really have,
   and which of the keys migration 097 reads are missing (those columns stay NULL). Run in FVN_PCTP. */
SET NOCOUNT ON;

SELECT 'SALES_PART' AS Entity, k.[key] AS PayloadKey, COUNT(*) AS RowsWithKey
FROM IFS.FVN_SalesPart AS s CROSS APPLY OPENJSON(s.SourcePayloadJson) AS k
GROUP BY k.[key]
UNION ALL
SELECT 'SALES_PART_CROSS_REF', k.[key], COUNT(*)
FROM IFS.FVN_SalesPartCrossReference AS s CROSS APPLY OPENJSON(s.SourcePayloadJson) AS k
GROUP BY k.[key]
ORDER BY Entity, PayloadKey;

;WITH expected(Entity, PayloadKey) AS
(
    SELECT 'SALES_PART', v FROM (VALUES ('PART_NO'),('CATALOG_DESC'),('DESCRIPTION'),('SALES_UNIT_MEAS'),('PRICE_UNIT_MEAS'),('CONV_FACTOR'),
        ('INVERTED_CONV_FACTOR'),('CATALOG_TYPE_DB'),('CATALOG_TYPE'),('ACTIVEIND_DB'),('ACTIVEIND'),('SALES_PART_STATUS_DB'),('SALES_PART_STATUS')) AS t(v)
    UNION ALL
    SELECT 'SALES_PART_CROSS_REF', v FROM (VALUES ('CUSTOMER_PART_NO'),('CUSTOMER_UNIT_MEAS'),('CONV_FACTOR'),('INVERTED_CONV_FACTOR'),
        ('DESCRIPTION'),('CATALOG_DESC')) AS t(v)
)
SELECT e.Entity, e.PayloadKey AS KeyReadByMigration097,
       CASE WHEN EXISTS (SELECT 1 FROM IFS.FVN_SalesPart s CROSS APPLY OPENJSON(s.SourcePayloadJson) k WHERE e.Entity = 'SALES_PART' AND k.[key] = e.PayloadKey)
              OR EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference s CROSS APPLY OPENJSON(s.SourcePayloadJson) k WHERE e.Entity = 'SALES_PART_CROSS_REF' AND k.[key] = e.PayloadKey)
            THEN 'PRESENT' ELSE 'MISSING' END AS KeyStatus
FROM expected AS e
ORDER BY e.Entity, KeyStatus DESC, e.PayloadKey;

/* Rows where the key columns that matter ended up NULL. */
SELECT (SELECT COUNT(*) FROM IFS.FVN_SalesPart) AS SalesPartRows,
       (SELECT COUNT(*) FROM IFS.FVN_SalesPart WHERE InventoryPartNo IS NULL) AS SalesPartNoInventoryPart,
       (SELECT COUNT(*) FROM IFS.FVN_SalesPartCrossReference) AS CrossRefRows,
       (SELECT COUNT(*) FROM IFS.FVN_SalesPartCrossReference WHERE CustomerPartNo IS NULL) AS CrossRefNoCustomerPart;
