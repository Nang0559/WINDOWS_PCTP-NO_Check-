using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract tests for IFS per-part default putaway location synchronization.</summary>
    public sealed class IfsInventoryPartDefaultLocationSyncContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_AddsTheEntityWithoutDroppingExistingStageEntities()
        {
            string sql = Read("243_IFS_InventoryPartDefaultLocationSync.source.sql");
            Assert.Contains("MigrationVersion='084'", sql);
            Assert.Contains("MigrationVersion='127'", sql);
            var ck = Regex.Match(sql, @"CK_IFS_Stage_Entity CHECK\s*\((?<body>.*?)\);", RegexOptions.Singleline);
            Assert.True(ck.Success);
            foreach (string entity in new[] { "PART_CATALOG", "INVENTORY_PART", "BOM_HEADER", "BOM_ALTERNATIVE",
                "BOM_COMPONENT", "WAREHOUSE", "SUPPLIER", "PRODUCTION_LINE", "SITE", "WORK_CENTER",
                "INVENTORY_LOCATION", "CUSTOMER", "SALES_PART", "SALES_PART_CROSS_REF",
                "PRODUCTION_LINE_PART", "INVENTORY_PART_DEF_LOC" })
                Assert.Contains("'" + entity + "'", ck.Groups["body"].Value);
            Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void ApplyStoresOneDefaultLocationPerSiteAndPart_AndRetainsSourcePayload()
        {
            string sql = Read("243_IFS_InventoryPartDefaultLocationSync.source.sql");
            Assert.Contains("PRIMARY KEY(SiteCode,PartNo)", sql);
            Assert.Contains("JSON_VALUE(s.PayloadJson,''$.LOCATION_NO'')", sql);
            Assert.Contains("MERGE IFS.FVN_InventoryPartDefaultLocation", sql);
            Assert.Contains("SourcePayloadJson", sql);
            Assert.Contains("IsActive=0", sql);
            Assert.DoesNotContain("DELETE FROM IFS.FVN_InventoryPartDefaultLocation", sql);
        }

        [Fact]
        public void PutawayResolverRequiresActiveIfsLocationAndMappedFgWarehouse()
        {
            string sql = Read("243_IFS_InventoryPartDefaultLocationSync.source.sql");
            Assert.Contains("MES.vw_FVN_InventoryPartDefaultPutaway", sql);
            Assert.Contains("LOCATION_NOT_SYNCED", sql);
            Assert.Contains("WAREHOUSE_NOT_MAPPED", sql);
            Assert.Contains("WAREHOUSE_AREA_NOT_FG", sql);
            Assert.Contains("ELSE ''READY''", sql);
            // Sync must not silently rewrite the administrator-owned warehouse AreaCode.
            Assert.DoesNotContain("UPDATE dbo.FVN_Warehouse", sql);
            Assert.DoesNotContain("SET AreaCode=", sql);
        }

        [Fact]
        public void SyncServiceReadsTheOracleEntityAndAppliesAfterBaseAndLocationMaster()
        {
            string svc = Read("IfsSyncService.source.cs");
            Assert.Contains("SELECT * FROM IFSAPP.INVENTORY_PART_DEF_LOC ORDER BY CONTRACT, PART_NO", svc);
            Assert.Contains("InventoryPartDefaultLocationRows=@InventoryPartDefaultLocationRows", svc);
            Assert.Contains("IFS.usp_ApplyInventoryPartDefaultLocationBatch", svc);
            Assert.Contains("InventoryPartDefaultLocationRows = GetCount(counts, \"INVENTORY_PART_DEF_LOC\")", svc);
        }

        [Fact]
        public void SelectingDefaultLocationAlsoStagesItsLocationAndWarehouseMasters()
        {
            string svc = Read("IfsSyncService.source.cs");
            Assert.Contains("if (selected.Contains(\"INVENTORY_PART_DEF_LOC\"))\n                selected.Add(\"INVENTORY_LOCATION\");", svc);
            Assert.Contains("if (selected.Contains(\"INVENTORY_LOCATION\"))\n                selected.Add(\"WAREHOUSE");", svc);
        }

        [Fact]
        public void SyncFormExposesTheEntityAndItsResolvedSnapshot()
        {
            string form = Read("FormIfsSync.source.cs");
            Assert.Contains("\"INVENTORY_PART_DEF_LOC\"", form);
            Assert.Contains("InventoryPartDefaultLocationRows", form);
            Assert.Contains("IFS.FVN_InventoryPartDefaultLocation", form);
            Assert.Contains("243", form);
        }
    }
}
