using System;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.MesBom
{
    /// <summary>
    /// Reverse BOM (Where-Used) lookup on the synchronized IFS snapshot in FVN_PCTP.
    /// Starting from any part (raw component, semi-finished or finished good) it walks UP through every
    /// effective BOM that consumes it, until it reaches top-level structures (parts nobody consumes).
    ///
    /// Rules kept identical to the downward viewer (FormProductStructureGraphic.FindHeader):
    ///  - one effective header per (SiteCode, PartNo) at the As-of date: alternative '*' first,
    ///    then newest EffectiveInDate / EngChgLevel;
    ///  - component lines must be effective at the As-of date;
    ///  - read-only, nothing is written back to Oracle IFS.
    /// Several lines of the same component inside one parent BOM are collapsed into one row
    /// (QtyPerAssembly is summed, LineCount tells how many lines were merged).
    /// </summary>
    public static class BomWhereUsedQuery
    {
        private const string BuildEdgesSql = @"
IF OBJECT_ID('tempdb..#Edge') IS NOT NULL DROP TABLE #Edge;

;WITH Hdr AS (
    SELECT h.SiteCode, h.PartNo, h.EngChgLevel, h.BomTypeDb,
           ISNULL(a.AlternativeNo, N'*') AS AlternativeNo,
           ROW_NUMBER() OVER (PARTITION BY h.SiteCode, h.PartNo
                ORDER BY CASE WHEN a.AlternativeNo = '*' THEN 0 ELSE 1 END,
                         h.EffectiveInDate DESC, h.EngChgLevel DESC, a.AlternativeNo) AS rn
    FROM IFS.BomHeader h
    LEFT JOIN IFS.BomAlternative a
      ON a.SiteCode = h.SiteCode AND a.PartNo = h.PartNo
     AND a.EngChgLevel = h.EngChgLevel AND a.BomTypeDb = h.BomTypeDb
    WHERE h.EffectiveInDate <= @AsOf
      AND (h.EffectiveOutDate IS NULL OR h.EffectiveOutDate >= @AsOf)
)
SELECT c.SiteCode AS ParentSite, c.PartNo AS ParentPart, c.EngChgLevel, c.BomTypeDb, c.AlternativeNo,
       c.ComponentContract, c.ComponentPartNo,
       MIN(c.LineItemNo)          AS LineItemNo,
       COUNT(*)                   AS LineCount,
       SUM(c.QtyPerAssembly)      AS QtyPerAssembly,
       MIN(c.OperationNo)         AS OperationNo,
       MAX(c.ComponentScrap)      AS ComponentScrap,
       MIN(c.ConsumptionItem)     AS ConsumptionItem,
       MIN(c.PhantomConsume)      AS PhantomConsume,
       MIN(c.EffectiveInDate)     AS EffectiveInDate,
       CASE WHEN COUNT(c.EffectiveOutDate) < COUNT(*) THEN NULL ELSE MAX(c.EffectiveOutDate) END AS EffectiveOutDate
INTO #Edge
FROM IFS.BomComponent c
JOIN Hdr x
  ON x.SiteCode = c.SiteCode AND x.PartNo = c.PartNo AND x.EngChgLevel = c.EngChgLevel
 AND x.BomTypeDb = c.BomTypeDb AND x.AlternativeNo = c.AlternativeNo AND x.rn = 1
WHERE c.EffectiveInDate <= @AsOf
  AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate >= @AsOf)
GROUP BY c.SiteCode, c.PartNo, c.EngChgLevel, c.BomTypeDb, c.AlternativeNo, c.ComponentContract, c.ComponentPartNo;

CREATE CLUSTERED INDEX IX_Edge_Component ON #Edge(ComponentContract, ComponentPartNo, ParentSite, ParentPart);";

        // Path = '|Site:Root|Site:Parent1|Site:Parent2|' (root = the searched part) -> used to build the tree
        // and as a cycle guard (a part already in the path is never visited again).
        private const string WhereUsedSql = @"
;WITH Up AS (
    SELECT CAST(1 AS int) AS Lvl,
           e.ParentSite, e.ParentPart, e.EngChgLevel, e.BomTypeDb, e.AlternativeNo,
           e.LineItemNo, e.LineCount, e.ComponentContract, e.ComponentPartNo,
           e.QtyPerAssembly, e.OperationNo, e.ComponentScrap, e.ConsumptionItem, e.PhantomConsume,
           e.EffectiveInDate, e.EffectiveOutDate,
           CAST(N'|' + @Site + N':' + @Part + N'|' + e.ParentSite + N':' + e.ParentPart + N'|' AS nvarchar(4000)) AS Path
    FROM #Edge e
    WHERE e.ComponentContract = @Site AND e.ComponentPartNo = @Part
      AND NOT (e.ParentSite = @Site AND e.ParentPart = @Part)
    UNION ALL
    SELECT u.Lvl + 1,
           e.ParentSite, e.ParentPart, e.EngChgLevel, e.BomTypeDb, e.AlternativeNo,
           e.LineItemNo, e.LineCount, e.ComponentContract, e.ComponentPartNo,
           e.QtyPerAssembly, e.OperationNo, e.ComponentScrap, e.ConsumptionItem, e.PhantomConsume,
           e.EffectiveInDate, e.EffectiveOutDate,
           CAST(u.Path + e.ParentSite + N':' + e.ParentPart + N'|' AS nvarchar(4000))
    FROM Up u
    JOIN #Edge e ON e.ComponentContract = u.ParentSite AND e.ComponentPartNo = u.ParentPart
    WHERE u.Lvl < @MaxDepth
      AND CHARINDEX(N'|' + e.ParentSite + N':' + e.ParentPart + N'|', u.Path) = 0
)
SELECT TOP (@MaxRows)
       u.Lvl, u.ParentSite, u.ParentPart,
       ISNULL(pc.Description, ip.Description) AS ParentDescription,
       u.EngChgLevel, u.BomTypeDb, u.AlternativeNo,
       u.LineItemNo, u.LineCount, u.ComponentPartNo,
       ISNULL(cc.Description, ci.Description) AS ComponentDescription,
       ISNULL(ci.UnitMeas, cc.UnitCode) AS UnitMeas,
       u.QtyPerAssembly, u.OperationNo, u.ComponentScrap, u.ConsumptionItem, u.PhantomConsume,
       u.EffectiveInDate, u.EffectiveOutDate,
       CAST(CASE WHEN EXISTS (SELECT 1 FROM #Edge t
                              WHERE t.ComponentContract = u.ParentSite AND t.ComponentPartNo = u.ParentPart)
                 THEN 0 ELSE 1 END AS bit) AS IsTopLevel,
       u.Path
FROM Up u
LEFT JOIN IFS.PartCatalog pc ON pc.PartNo = u.ParentPart
LEFT JOIN IFS.InventoryPart ip ON ip.SiteCode = u.ParentSite AND ip.PartNo = u.ParentPart
LEFT JOIN IFS.PartCatalog cc ON cc.PartNo = u.ComponentPartNo
LEFT JOIN IFS.InventoryPart ci ON ci.SiteCode = u.ComponentContract AND ci.PartNo = u.ComponentPartNo
ORDER BY u.Lvl, u.ParentPart, u.LineItemNo
OPTION (MAXRECURSION 200);";

        /// <summary>Builds the root key used by Path: '|Site:Part|'.</summary>
        public static string RootPath(string site, string part)
        {
            return "|" + site + ":" + part + "|";
        }

        /// <summary>
        /// Returns the Path of the parent row (one segment shorter). For a level-1 row this is the root key.
        /// </summary>
        public static string ParentPathOf(string path)
        {
            if (string.IsNullOrEmpty(path) || path.Length < 3) return string.Empty;
            int cut = path.LastIndexOf('|', path.Length - 2);
            return cut < 0 ? string.Empty : path.Substring(0, cut + 1);
        }

        /// <param name="truncated">True when the row cap was hit and the result is incomplete.</param>
        public static DataTable Fetch(string connectionString, string site, string part, DateTime asOf,
            int maxDepth, int maxRows, out bool truncated)
        {
            if (string.IsNullOrWhiteSpace(connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Site là bắt buộc.", "site");
            if (string.IsNullOrWhiteSpace(part)) throw new ArgumentException("Part No là bắt buộc.", "part");

            var table = new DataTable();
            using (var connection = new SqlConnection(connectionString))
            {
                connection.Open();
                using (var build = new SqlCommand(BuildEdgesSql, connection) { CommandTimeout = 120 })
                {
                    build.Parameters.Add("@AsOf", SqlDbType.DateTime2).Value = asOf.Date;
                    build.ExecuteNonQuery();
                }
                using (var query = new SqlCommand(WhereUsedSql, connection) { CommandTimeout = 120 })
                {
                    query.Parameters.Add("@Site", SqlDbType.NVarChar, 20).Value = site;
                    query.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = part;
                    query.Parameters.Add("@MaxDepth", SqlDbType.Int).Value = maxDepth;
                    query.Parameters.Add("@MaxRows", SqlDbType.Int).Value = maxRows;
                    using (var adapter = new SqlDataAdapter(query)) adapter.Fill(table);
                }
            }
            truncated = table.Rows.Count >= maxRows;
            return table;
        }
    }
}
