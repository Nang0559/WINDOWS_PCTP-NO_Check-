using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract guards cho migration 125 (view ba tầng mã dùng cho màn Xem 3 mã / xuất Excel).</summary>
    public sealed class PartCodeThreeLayerContractTests
    {
        [Fact]
        public void View_joins_triple_with_item_id_map_and_is_read_only()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "125_MES_PartCodeThreeLayerView.sql");
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            string sql = File.ReadAllText(path);
            Assert.Contains("MigrationVersion = '122'", sql);
            Assert.Contains("MES.vw_FVN_PartCodeTriple", sql);
            Assert.Contains("MES.FVN_ProductionLotItemCodeMap", sql);
            Assert.Contains("MISSING_ITEM_ID", sql);
            Assert.Contains("VALUES ('125'", sql);
            Assert.DoesNotContain("INSERT MES.FVN_ProductionLotItemCodeMap", sql);
            Assert.DoesNotContain("UPDATE ", sql);
        }
    }
}
