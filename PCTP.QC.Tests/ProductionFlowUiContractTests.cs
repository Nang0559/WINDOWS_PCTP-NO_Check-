using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class ProductionFlowUiContractTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing UI source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void ControlTowerUsesSharedFlowAndHoldControlsAndLayout()
        {
            string form = Source("FormMesProductionControlTower.source.cs");
            Assert.Contains("FvnFlowStepperControl", form);
            Assert.Contains("FvnHoldListControl", form);
            // Bố cục hiện tại dùng TableLayoutPanel (đã thay LayoutControl ở commit "Rebuild production Control Tower layout").
            Assert.Contains("TableLayoutPanel", form);
            Assert.DoesNotContain("LayoutControl ", form);
            Assert.Contains("FvnFlowStageCardsControl", form);
            Assert.Contains("CHỌN DÒNG FIRM", form);
            Assert.Contains("PreloadContext", form);
            Assert.Contains("OpenSelectedTimeline", form);
            Assert.DoesNotContain("MemoEdit", form);
            Assert.DoesNotContain("SplitterPosition = 840", form);
            Assert.Contains("_refreshTimer.Interval = 5000", form);
        }

        [Fact]
        public void ControlTowerPollsEvery5SecondsInBackgroundAndUpdatesInPlace()
        {
            string form = Source("FormMesProductionControlTower.source.cs");
            Assert.Contains("_refreshTimer.Interval = 5000", form);
            // poll chạy ngầm: chỉ lần tải chủ động (force) mới khoá bộ lọc / đổi dòng trạng thái
            Assert.Contains("if (force)", form);
            // không chặn poll theo thao tác người dùng, không hook thông điệp toàn ứng dụng
            Assert.DoesNotContain("AddMessageFilter", form);
            // dữ liệu không đổi thì không bind lại; đổi thì cập nhật từng ô tại chỗ, không thay DataSource
            Assert.Contains("KnownSignature", form);
            Assert.Contains("MergeFlowRows(", form);
            Assert.Contains("BeginDataUpdate()", form);
            Assert.Contains("_suspendFocusEvents", form);
            // BOM làm mới ngầm, bỏ qua nếu nội dung không đổi
            Assert.Contains("LoadBomForFocusedRow(true, true)", form);
            Assert.Contains("_bomSignature", form);
            Assert.DoesNotContain("_bomLoadedLineId = 0; // dữ liệu mới", form);
        }

        [Fact]
        public void ControlTowerCanReclassifyAlreadyGeneratedDemandOnlyAfterPreviewAndConfirm()
        {
            string form = Source("FormMesProductionControlTower.source.cs");
            Assert.Contains("CẬP NHẬT PHÂN LOẠI", form);
            int preview = form.IndexOf("_requests.ReclassifyDemand(site, lineId, false)", StringComparison.Ordinal);
            int confirm = form.IndexOf("MessageBoxButtons.YesNo", preview, StringComparison.Ordinal);
            int apply = form.IndexOf("_requests.ReclassifyDemand(site, lineId, true)", StringComparison.Ordinal);
            Assert.True(preview >= 0 && confirm > preview && apply > confirm, "preview -> confirm -> apply order");
        }

        [Fact]
        public void ControlTowerSendsComponentRequestOnlyThroughDemandReview()
        {
            string form = Source("FormMesProductionControlTower.source.cs");
            Assert.DoesNotContain("_requests.Create(", form);
            Assert.Contains("_requests.OpenReview(", form);
            Assert.Contains("FormComponentDemandReviewDialog", form);
            Assert.Contains("DemandStatus", form);
        }

        [Fact]
        public void WorkflowNavigationUsesTypedTaskCodeNotVietnameseText()
        {
            string form = Source("FormMesProductionControlTower.source.cs");
            Assert.Contains("switch (task)", form);
            Assert.Contains("ProductionFlowTaskCode.IssueComponents", form);
            Assert.DoesNotContain("task == \"Cấp linh kiện\"", form);
            Assert.DoesNotContain("task == \"Kiểm tra kế hoạch\"", form);
        }

        [Fact]
        public void SharedFlowControlsAreReadOnlyPresentationComponents()
        {
            string stepper = Source("FvnFlowStepperControl.source.cs");
            string holds = Source("FvnHoldListControl.source.cs");
            Assert.Contains("FvnFlowStepState.Blocked", stepper);
            Assert.Contains("FvnFlowStepState.Hold", stepper);
            Assert.Contains("OptionsBehavior.Editable = false", holds);
            Assert.DoesNotContain("SqlConnection", stepper);
            Assert.DoesNotContain("SqlConnection", holds);
        }
    }
}