using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Guard cho hiển thị BTP ảo (VIRTUAL) ở Truy xuất linh kiện và Rà soát nhu cầu, và cho cú pháp chuỗi của migration 187/190/191.</summary>
    public sealed class ComponentVirtualParentContractTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void BomTraceCarriesVirtualParentOnConsumedRowsAndGapRowsAndToleratesPre190Schema()
        {
            string repo = Source("ComponentBomTraceRepository.source.cs");
            Assert.Contains("public string VirtualParentPartNo", repo);
            Assert.Contains("public string VirtualOperationNo", repo);
            // columns are probed, not assumed: the query must still run before migration 190
            Assert.Contains("COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'VirtualParentPartNo')", repo);
            Assert.Contains("VirtualColumns(\"pm\")", repo);
            Assert.Contains("VirtualColumns(\"m\")", repo);
            Assert.Contains("VirtualParentPartNo = Str(r, \"VirtualParentPartNo\")", repo);
            Assert.Contains("m.ProductionOrderMaterialId;", repo);
        }

        [Fact]
        public void TimelineNodesDistinguishTheSamePartUnderDifferentVirtualParents()
        {
            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("public static string VirtualSuffix(", node);
            Assert.Contains("VirtualSuffix(c.VirtualParentPartNo, c.VirtualOperationNo)", node);
            Assert.Contains("VirtualSuffix(gap.VirtualParentPartNo, gap.VirtualOperationNo)", node);
            Assert.Contains("[BTP ảo \" + gap.VirtualParentPartNo.Trim()", node);
        }

        [Fact]
        public void DemandReviewDialogShowsVirtualParentColumnAndWorksWithoutIt()
        {
            string dialog = Source("FormComponentDemandReviewDialog.source.cs");
            Assert.Contains("SetColumn(\"VirtualParentPartNos\"", dialog);
            Assert.Contains("_view.Columns[\"VirtualParentPartNos\"] == null", dialog);
            Assert.Contains("virtualColumn != null && descriptionColumn != null", dialog);
        }

        [Theory]
        [InlineData("187_migration.source.sql")]
        [InlineData("190_migration.source.sql")]
        [InlineData("191_migration.source.sql")]
        [InlineData("194_migration.source.sql")]
        [InlineData("195_migration.source.sql")]
        public void MigrationSqlStringLiteralsAndCommentsAreBalanced(string fixture)
        {
            // A stray apostrophe inside an EXEC(N'...') body (e.g. "controller's" in a comment) ends the literal and the whole batch fails to parse.
            string t = Source(fixture);
            bool inString = false, inBlock = false;
            for (int i = 0; i < t.Length; i++)
            {
                char c = t[i];
                if (inBlock) { if (c == '*' && i + 1 < t.Length && t[i + 1] == '/') { inBlock = false; i++; } }
                else if (inString)
                {
                    if (c == '\'') { if (i + 1 < t.Length && t[i + 1] == '\'') i++; else inString = false; }
                }
                else if (c == '/' && i + 1 < t.Length && t[i + 1] == '*') { inBlock = true; i++; }
                else if (c == '-' && i + 1 < t.Length && t[i + 1] == '-') { while (i < t.Length && t[i] != '\n') i++; }
                else if (c == '\'') inString = true;
            }
            Assert.False(inString, fixture + ": unterminated string literal");
            Assert.False(inBlock, fixture + ": unterminated block comment");
        }
    }
}
