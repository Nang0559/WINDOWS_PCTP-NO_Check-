using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Guard: migration 194 phan loai MAKE/BUY theo IFS Accounting Group, khong de rong nhu BomTypeConfig cua 190.</summary>
    public sealed class ComponentAccountingGroupClassificationContractTests
    {
        private static string Migration()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "194_migration.source.sql");
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void SeedsTheSevenIfsAccountingGroupsWithWipAsMake()
        {
            string sql = Migration();
            Assert.Contains("MES.FVN_ProductionAccountingGroupConfig", sql);
            Assert.Contains("(N''WIP'', ''MAKE'', ''WIP''", sql);
            foreach (string g in new[] { "FG", "RM", "PPL", "PPI", "PS", "CS" })
                Assert.Contains("(N''" + g + "'',", sql);
        }

        [Fact]
        public void GeneratorMarksAccountingGroupMakeAsMakeTrackedAndKeepsLegacyPrecedence()
        {
            string sql = Migration();
            Assert.Contains("WHEN OutputLotType IS NOT NULL OR AccGroupMake = 1", sql);
            Assert.Contains("ISNULL(MAX(n.OutputLotType), ISNULL(MAX(n.AccGroupArea), ~WIP~))", sql);
            Assert.Contains("MES.fn_FVN_ProductionPartTrackingMode", sql); // VIRTUAL / NO_TRACK still win
            Assert.Contains("NOT LIKE N'%MakeBomCount%'", sql);       // refuses to overwrite a non-190 body
        }
    }
}
