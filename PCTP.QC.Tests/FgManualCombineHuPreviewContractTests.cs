using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class FgManualCombineHuPreviewContractTests
    {
        private static string Read(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Manual_merge_preview_uses_the_shared_hu_operation_engine()
        {
            string adapter = Read("FgManualCombineService.source.cs");
            string form = Read("FormGhepLotThuCong.source.cs");
            string engine = Read("HandlingUnitOperationService.source.cs");

            Assert.Contains("HandlingUnitOperationService.PreviewMerge(site, cartons, targetQty)", adapter);
            Assert.Contains("AuthorizationGuard.DemandActionAndScope(\"HU.FG.MERGE\", \"CREATE\", \"SITE\"", form);
            Assert.Contains("AuthorizationGuard.DemandActionAndScope(\"HU.FG\", \"PRINT\", \"SITE\"", form);
            Assert.Contains("ValidateSourceLotMergeRules(selectedSources)", engine);
            Assert.Contains("CartonMergeRules.CheckTotal(pack, perLot)", engine);
            Assert.DoesNotContain("CombinePlanAvailable = false", form);
        }

        [Fact]
        public void Same_lot_manual_merge_checks_original_source_carton_quantity_before_split()
        {
            string form = Read("FormGhepLotThuCong.source.cs");
            string engine = Read("HandlingUnitOperationService.source.cs");

            Assert.Contains("CartonMergeRules.CheckSameLot", form);
            Assert.Contains("CellText(r, ColQty)", form);
            Assert.Contains("ValidateSourceLotMergeRules(sources)", engine);
            Assert.Contains("CartonMergeRules.CheckSameLot(", engine);
            Assert.Contains("selectedSources = allocations.Where(x => x.Item2 > 0m)", engine);
        }

        [Fact]
        public void Manual_merge_commit_ignores_zero_take_rows_without_mutating_those_cartons()
        {
            string form = Read("FormGhepLotThuCong.source.cs");

            Assert.Contains("take > 0M", form);
            Assert.Contains("Chỉ các dòng có TakeQty > 0 mới thuộc chứng từ ghép", form);
        }
    }
}
