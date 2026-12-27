using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class LotLayoutPublishGuardMigrationTests
    {
        private static string Read(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Migration source fixture is missing: " + name);
            return File.ReadAllText(path);
        }

        private static string M168() { return Read("168_MES_LotLayoutPublishGuardAndLabelLot.sql"); }

        [Fact]
        public void Migration_168_requires_165_166_167_and_records_itself_last()
        {
            string sql = M168();
            Assert.Contains("MigrationVersion='165'", sql);
            Assert.Contains("MigrationVersion='166'", sql);
            Assert.Contains("MigrationVersion='167'", sql);
            Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
            int ledger = sql.IndexOf("INSERT MES.FVN_SchemaMigration", StringComparison.Ordinal);
            int post = sql.IndexOf("Post-check failed", StringComparison.Ordinal);
            Assert.True(post > 0 && ledger > post, "The ledger row must be written after the post-checks.");
            Assert.Equal(sql.LastIndexOf("INSERT MES.FVN_SchemaMigration", StringComparison.Ordinal), ledger);
        }

        [Fact]
        public void Publish_calls_the_allow_list_and_rejects_ungenerable_sources()
        {
            string sql = M168();
            Assert.Contains("EXEC MES.usp_FVN_LotNoLayout_AssertPublishable @LayoutId=@LayoutId;", sql);
            Assert.Contains("GEAR_CODE and LOT_PURPOSE_CODE are", sql);
            foreach (string rule in new[]
            {
                "('DATE','PRODUCTION_DATE',NULL,'YYYYMMDD',8,8)",
                "('ITEM','ITEM_ID5',NULL,'ZERO_PAD',5,30)",
                "('GEAR','SHIFT_CODE_CHAR',N'CHAR_INDEX=2',NULL,1,1)",
                "('PLANT','SITE_PLANT_CODE',NULL,NULL,2,2)"
            })
                Assert.Contains(rule, sql);
            Assert.DoesNotContain("('GEAR','GEAR_CODE'", sql);
            Assert.DoesNotContain("'LOT_PURPOSE_CODE',NULL", sql);
        }

        [Fact]
        public void Layout_table_gets_unique_published_index_and_generated_60_cap()
        {
            string sql = M168();
            Assert.Contains("UX_FVN_LotNoLayout_Published_Effective", sql);
            Assert.Contains("WHERE LayoutStatus='PUBLISHED'", sql);
            Assert.Contains("CK_FVN_LotNoLayout_GeneratedMax60", sql);
            Assert.Contains("MaxLotLength<=60", sql);
        }

        [Fact]
        public void Production_labels_use_stored_lot_and_policy_lot_type_not_hard_coded_FG()
        {
            string sql = M168();
            Assert.Contains("MES.FVN_ProductionLot pl JOIN MES.FVN_MaterialLot ml", sql);
            Assert.Contains("OutputLotType FROM MES.FVN_ProductionPartPolicy", sql);
            Assert.Contains("IF @StoredLotCount=0", sql);
            Assert.Contains("LOT_LABEL_STORED_168", sql);
        }
    }
}
