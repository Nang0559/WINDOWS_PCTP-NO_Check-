using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Source-contract guards for migration 097 (IFS Sales Part + Sales Part Cross Reference) and its wiring in IfsSyncService.
    /// Text checks only: SQL/Oracle are not executed in this project.
    /// </summary>
    public sealed class IfsSalesPartSyncContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void StageConstraint_AcceptsSalesEntities_AndKeepsEveryExistingEntity()
        {
            string sql = Read("097_IfsSalesPart.source.sql");
            var ck = Regex.Match(sql, @"CK_IFS_Stage_Entity CHECK\s*\((?<body>.*?)\);", RegexOptions.Singleline);
            Assert.True(ck.Success);
            foreach (string e in new[] { "PART_CATALOG", "INVENTORY_PART", "BOM_HEADER", "BOM_ALTERNATIVE", "BOM_COMPONENT", "WAREHOUSE",
                "SUPPLIER", "PRODUCTION_LINE", "SITE", "WORK_CENTER", "INVENTORY_LOCATION", "CUSTOMER", "SALES_PART", "SALES_PART_CROSS_REF" })
                Assert.Contains("'" + e + "'", ck.Groups["body"].Value);
        }

        [Fact]
        public void Migration_KeepsSharedApplyUntouched_AndUsesSiteScopedKeys()
        {
            string sql = Read("097_IfsSalesPart.source.sql");
            Assert.DoesNotContain("ALTER PROCEDURE IFS.usp_ApplySyncBatch", sql);
            Assert.Contains("PRIMARY KEY (SiteCode, CatalogNo)", sql);
            Assert.Contains("PRIMARY KEY (SiteCode, CustomerNo, CatalogNo)", sql);
            Assert.Contains("sp_getapplock", sql);
            Assert.Contains("IsPresentInIfs = 0", sql);
            Assert.DoesNotContain("DELETE IFS.", sql);
        }

        [Fact]
        public void Resolver_NeverPicksTopOne_AndReportsAmbiguity()
        {
            string sql = Read("097_IfsSalesPart.source.sql");
            int start = sql.IndexOf("CREATE FUNCTION MES.fn_FVN_ResolveCustomerPart", StringComparison.Ordinal);
            int end = sql.IndexOf("GO", start, StringComparison.Ordinal);
            Assert.True(start >= 0 && end > start);
            string fn = sql.Substring(start, end - start);
            // Ignore explanatory comments; the migration documents "never TOP 1" in prose.
            fn = Regex.Replace(fn, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);
            Assert.DoesNotContain("TOP (1)", fn);
            Assert.DoesNotContain("TOP 1", fn);
            foreach (string status in new[] { "UNIQUE", "AMBIGUOUS", "NOT_FOUND" })
                Assert.Contains("'" + status + "'", fn);
        }

        [Fact]
        public void SyncService_ReadsBothViews_AndStoresCustomerNoInAlternativeNo()
        {
            string cs = Read("IfsSyncService.source.cs");
            Assert.Contains("IFSAPP.SALES_PART ORDER BY", cs);
            Assert.Contains("IFSAPP.SALES_PART_CROSS_REFERENCE", cs);
            Assert.Contains("IFS.usp_ApplySalesPartBatch", cs);
            Assert.Contains("alternativeNo = ReadString(reader, \"CUSTOMER_NO\")", cs);
            Assert.Contains("SalesPartCrossRefRows=@SalesPartCrossRefRows", cs);
        }

        [Fact]
        public void CrossReferenceSync_PreservesDistinctCustomerAliasesAndKeepsLegacyParentKey()
        {
            string sql = Read("277_IfsSalesPartCrossRefAliases.sql");
            string service = Read("IfsSyncService.source.cs");
            Assert.Contains("PRIMARY KEY (SiteCode, CustomerNo, CatalogNo, CustomerPartNo)", sql);
            Assert.Contains("IFS.FVN_SalesPartCrossReferenceAlias", sql);
            Assert.Contains("FK_FVN_LUU_CrossRef", sql);
            Assert.Contains("customerPartNo.TrimEnd()", service);
            Assert.DoesNotContain("warnings.Add(", service);
            Assert.Contains("conflicts.Add(", service);
        }

        [Fact]
        public void Migration278_RetargetsCustomerCodeConsumersToAliasTable()
        {
            string sql = Read("278_IfsCrossRefAliasConsumers.sql");
            foreach (string module in new[] { "usp_FVN_DeliveryLot_Resolve", "usp_FVN_ProductionOutput_CustomerCandidates",
                "usp_FVN_ProductionOutputDistribution_Save", "vw_FVN_DeliveryPartKeyCheck", "vw_FVN_PartCodeTriple",
                "vw_FVN_SalesPartCustomerCodes" })
                Assert.Contains(module, sql);
            Assert.Contains("VALUES ('278'", sql);
        }

        [Fact]
        public void Migration279_ConflictingAliasFactorsFailClosed()
        {
            string sql = Read("279_IfsAliasOverrideConversion.sql");
            Assert.Contains("MES_CONFLICT", sql);
            Assert.Contains("THROW 59356", sql);
            Assert.DoesNotContain("ISNULL(pr.ConvFactor", sql);
        }

        [Fact]
        public void Migration280_CoreApplyKeyIncludesCustomerPartNo()
        {
            string sql = Read("280_IfsApplySyncBatchAliasKey.sql");
            Assert.Contains("IFS.usp_ApplySyncBatch", sql);
            Assert.Contains("$.CUSTOMER_PART_NO", sql);
            Assert.Contains("VALUES ('280'", sql);
        }
    }
}
