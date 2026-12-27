using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Source/SQL contract for migration 234: shared tem numbering, split/merge guards against OPEN combine tems,
    /// carton-based tem status for the warehouse screen. The exact-once anchor tests protect the OBJECT_DEFINITION
    /// text replacement from silently drifting when 221/224/226/233 change.
    /// </summary>
    public sealed class ComponentTemNumberingContractTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        private static int Count(string text, string needle)
        {
            int n = 0, i = 0;
            while ((i = text.IndexOf(needle, i, StringComparison.Ordinal)) >= 0) { n++; i += needle.Length; }
            return n;
        }

        [Fact]
        public void PatchAnchorsOccurExactlyOnceInTheirSourceMigrations()
        {
            Assert.Equal(1, Count(Source("221_MES_ComponentAggregatedLotNo.sql"),
                "SELECT @TemNo = ISNULL(MAX(TemNo), 0) + 1 FROM MES.FVN_ComponentLot WHERE SiteCode = @SiteCode AND LotNo = @LotNo;"));
            Assert.Equal(1, Count(Source("224_MES_ComponentTemHandlingUnit.sql"),
                "IF @HuSite <> @Site OR @HuStatus <> 'SEALED'"));
            string m226 = Source("226_MES_ComponentLineageViewsAndTemSplitMerge.sql");
            Assert.Equal(1, Count(m226, "IF LEN(@Prefix)+10>120 THROW 61215"));
            Assert.Equal(1, Count(m226, "IF LEN(@Prefix)+10>120 THROW 61225"));
            Assert.Equal(1, Count(Source("233_MES_ComponentTemManualCombineAndSplit.sql"),
                "N'FVN_COMPONENT_TEMNO:' + @SiteCode + N'|' + @LotNo"));
        }

        [Fact]
        public void NextTemNoLooksAtReceivedTemsAndCartonQrsUnderTheSharedLot()
        {
            string m = Source("234_MES_ComponentTemNumberingAndTemStatus.sql");
            Assert.Contains("CREATE PROCEDURE MES.usp_FVN_ComponentLot_NextTemNo", m);
            Assert.Contains("FROM MES.FVN_ComponentLot WHERE LotNo = @LotNo", m);
            Assert.Contains("FROM MES.FVN_HandlingUnit h", m);
            Assert.Contains("N'FVN_ComponentLot:' + @SiteCode + N':' + @LotNo", m);
            Assert.Contains("EXEC MES.usp_FVN_ComponentLot_NextTemNo @SiteCode = @SiteCode, @LotNo = @LotNo, @TemNo = @TemNo OUTPUT;", m);
        }

        [Fact]
        public void SplitMergeAndReceiptAreGuardedAndNeverTouchStock()
        {
            string m = Source("234_MES_ComponentTemNumberingAndTemStatus.sql");
            Assert.Contains("61532", m);   // Split blocked by OPEN combine
            Assert.Contains("61533", m);   // Merge blocked by OPEN combine
            Assert.Contains("61534", m);   // Merge with different ProductionLotCode
            Assert.Contains("61535", m);   // SyncTem must not add quantity to a split/merge carton
            Assert.Contains("usp_FVN_ComponentLot_LockTemNo", m);
            Assert.DoesNotContain("INSERT MES.FVN_InventoryTransaction", m);
            Assert.DoesNotContain("UPDATE MES.FVN_InventoryBalance", m);
            Assert.DoesNotContain("CREATE OR ALTER", m);
            Assert.DoesNotContain("STRING_AGG", m);
        }

        [Fact]
        public void TemStatusViewExposesRemainingQuantityLineageAndCombineHold()
        {
            string m = Source("234_MES_ComponentTemNumberingAndTemStatus.sql");
            Assert.Contains("CREATE VIEW MES.vw_FVN_ComponentTemStatus", m);
            foreach (string col in new[] { "TemKind", "TemStateText", "SourceTemQr", "DerivedTemQr", "OpenCombineNo", "HeldByOpenCombineQty", "PartNotIssuedQty", "WipRemainingQty" })
                Assert.Contains(col, m);
            Assert.Contains("NULLIF(CHARINDEX(N'|', REVERSE(b.QrPayload)), 0) - 1", m);
        }

        [Fact]
        public void WarehouseScreenReadsTemsByCartonAndScanBlocksOpenCombineMembers()
        {
            string stock = Source("src-ComponentStockFilter.cs");
            Assert.Contains("MES.vw_FVN_ComponentTemStatus", stock);
            Assert.Contains("UNION ALL", stock);
            Assert.Contains("MES.vw_FVN_LocationArea", stock);
            Assert.DoesNotContain("SUM(CASE WHEN c.ReceivedQty > 0 THEN 1 ELSE 0 END) AS TemCount", stock);

            Assert.Contains("HeldByOpenCombineQty", stock);
            Assert.Contains("g.Status='OPEN'", Source("235_MES_ComponentCombineHoldGuard.sql"));

            string form = Source("FormXuatLinhKienSanXuat.source.cs");
            Assert.Contains("candidate.Table.Columns.Contains(\"PartFreeQty\")", form);
            Assert.Contains("Dec(candidate, \"PartFreeQty\") <= 0M", form);
            Assert.Contains("Txt(candidate, \"OpenCombineNo\")", form);
            Assert.Contains("Dec(candidate, \"HeldByOpenCombineQty\")", form);
        }
    }
}
