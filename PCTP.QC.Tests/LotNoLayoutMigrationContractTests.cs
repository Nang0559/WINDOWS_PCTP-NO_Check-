using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class LotNoLayoutMigrationContractTests
    {
        [Fact]
        public void Migration_163_seeds_v1_for_all_lot_types_and_persists_layout_identity()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "163_MES_DynamicLotNoLayoutFoundation.sql");
            Assert.True(File.Exists(path), "Migration 163 source fixture is missing.");
            string sql = File.ReadAllText(path);

            Assert.Contains("MigrationVersion='162'", sql);
            Assert.Contains("MES.FVN_LotNoLayout", sql);
            Assert.Contains("MES.FVN_LotNoLayoutSegment", sql);
            Assert.Contains("MES.FVN_LotNoLayoutAudit", sql);
            Assert.Contains("MES.FVN_SitePlantCode", sql);
            foreach (string lotType in new[] { "RAW", "WIP", "FG", "PACK" })
                Assert.Contains("'" + lotType + "'", sql);
            Assert.Contains("CHAR_INDEX=2", sql);
            Assert.Contains("ALTER TABLE MES.FVN_MaterialLot ADD LotLayoutId", sql);
            Assert.Contains("ALTER TABLE MES.FVN_MaterialLot ADD GearCode", sql);
            Assert.Contains("ALTER TABLE MES.FVN_ProductionLot ADD LotLayoutId", sql);
            Assert.Contains("ALTER TABLE MES.FVN_ProductionLot ADD GearCode", sql);
            Assert.Contains("MES.ufn_FVN_LotNoLayout_Resolve", sql);
            Assert.Contains("MES.ufn_FVN_LotNo_ReadSegments", sql);
            Assert.Contains("MES.ufn_FVN_LotNo_Read", sql);
            Assert.Contains("MES.tr_FVN_MaterialLot_AssignLotNoLayout", sql);
            Assert.Contains("MES.tr_FVN_ProductionLot_CopyLotNoLayout", sql);
            Assert.Contains("CHAR_INDEX=1", sql);
            Assert.DoesNotContain("CREATE FUNCTION MES.fn_FVN_LotNo", sql);
            Assert.Contains("LayoutMode='EXTERNAL'", sql);
            Assert.Contains("DB57", sql);
        }

        [Fact]
        public void Legacy_business_lot_code_rules_are_not_reused_as_internal_lot_layouts()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "163_MES_DynamicLotNoLayoutFoundation.sql");
            string sql = File.ReadAllText(path);
            Assert.Contains("FVN_LotCodeRule / FVN_LotCodeRegistration", sql);
            Assert.Contains("INTERNAL MaterialLot.LotNo", sql);
        }
    }
}