using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Linh kiện dùng chung đường tách/ghép HU với thành phẩm: HU nhiều LOT tách theo từng dòng LOT (DraftSplitByLot),
/// màn hình ghép LOT thủ công FVNG đã gỡ, tem in theo HU (không theo dòng LOT).
/// </summary>
public sealed class ComponentUnifiedSplitMergeContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void ComponentSplitScreenSplitsMultiLotHuPerLotAndNoLongerRejectsIt()
    {
        string f = Read("FormTachTemLinhKien.phase4.source.cs");
        Assert.Contains("DraftSplitByLot", f, StringComparison.Ordinal);
        Assert.Contains("LoadLotContents", f, StringComparison.Ordinal);
        Assert.DoesNotContain("IsComponentMultiLotEnabled", f, StringComparison.Ordinal);
        Assert.DoesNotContain("Thùng chứa nhiều mã / LOT, không tách được", f, StringComparison.Ordinal);
        // Thùng một LOT vẫn đi DraftSplit; thứ tự draft -> in -> hủy nếu chưa in -> ghi sổ không đổi.
        Assert.Contains("HandlingUnitOperationService.DraftSplit(", f, StringComparison.Ordinal);
        int print = f.IndexOf("PrintPendingCartons", StringComparison.Ordinal);
        int cancel = f.IndexOf("HandlingUnitOperationService.Cancel", StringComparison.Ordinal);
        int post = f.IndexOf("HandlingUnitOperationService.Post", StringComparison.Ordinal);
        Assert.True(print > 0 && print < cancel && cancel < post);
    }

    [Fact]
    public void MultiLotSplitNeedsBothPartsAndKeepsEveryLotQuantity()
    {
        string f = Read("FormTachTemLinhKien.phase4.source.cs");
        Assert.Contains("Cả hai phần đều phải có số lượng", f, StringComparison.Ordinal);
        Assert.Contains("packed - q", f, StringComparison.Ordinal);                 // phần 2 = phần còn lại của TỪNG LOT
        Assert.Contains("Thùng nhiều LOT chưa chia theo LOT", f, StringComparison.Ordinal);
    }

    [Fact]
    public void ManualFvngCombineScreenIsRetiredFromComponentScreens()
    {
        string issue = Read("FormXuatLinhKienSanXuat.phase4.source.cs");
        Assert.DoesNotContain("FormGhepLotLinhKienThuCong", issue, StringComparison.Ordinal);
        Assert.DoesNotContain("OpenManualCombine", issue, StringComparison.Ordinal);
        Assert.DoesNotContain("CreateLotCombine(", issue, StringComparison.Ordinal);
    }

    [Fact]
    public void LabelPrinterPrintsOneLabelPerHuEvenWhenTheHuHasSeveralLotRows()
    {
        string p = Read("ComponentTemLabelPrinter.phase4.source.cs");
        Assert.Contains("CollapseToOneRowPerHu", p, StringComparison.Ordinal);
        Assert.Contains("PartNotIssuedQty", p, StringComparison.Ordinal);
        Assert.Contains("CollapseToOneRowPerHu(service.GetHandlingUnitLabels", p, StringComparison.Ordinal);
        string f = Read("FormTachTemLinhKien.phase4.source.cs");
        Assert.Contains("CollapseToOneRowPerHu", f, StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentPurchaseOrderTabUsesUnifiedHuLifecycleOperations()
    {
        string f = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("SỔ HU ĐANG HIỆU LỰC CỦA PO", f, StringComparison.Ordinal);
        Assert.Contains("GHÉP CÁC HU ĐÃ CHỌN", f, StringComparison.Ordinal);
        Assert.Contains("OpenHuLifecycle()", f, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.DraftMerge(", f, StringComparison.Ordinal);
        Assert.DoesNotContain("IsComponentMultiLotEnabled", f, StringComparison.Ordinal);
        Assert.Contains("ComponentTemLabelPrinter.PrintAndPostDraft(", f, StringComparison.Ordinal);
        Assert.DoesNotContain("FormGhepHaiLotHu", f, StringComparison.Ordinal);
        Assert.DoesNotContain("DraftMergeTopUp(", f, StringComparison.Ordinal);
        Assert.DoesNotContain("GHÉP THÙNG VỚI LOT KHÁC (FIFO)", f, StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentHuLifecycleGridsUseVietnameseCaptionsAndSearchPrompt()
    {
        string form = Read("FormComponentHuLifecycle.source.cs");
        string localizer = Read("FvnGridLocalizer.source.cs");
        Assert.Contains("FindNullPrompt = \"Nhập nội dung cần tìm...\"", form, StringComparison.Ordinal);
        Assert.Contains("FvnGridLocalizer.Attach(new GridView(_huGrid))", form, StringComparison.Ordinal);
        Assert.Contains("FvnGridLocalizer.Attach(new GridView(_eventGrid))", form, StringComparison.Ordinal);
        Assert.DoesNotContain("SetCaptions(", form, StringComparison.Ordinal);
        Assert.Contains("{ \"SupplierOriginalQr\", \"QR gốc nhà cung cấp\" }", localizer, StringComparison.Ordinal);
        Assert.Contains("{ \"LifecycleState\", \"Vòng đời\" }", localizer, StringComparison.Ordinal);
        Assert.Contains("{ \"QuantityBefore\", \"SL trước thao tác\" }", localizer, StringComparison.Ordinal);
        Assert.Equal(1, System.Text.RegularExpressions.Regex.Matches(localizer, "\\{\\s*\\\"CreatedAtUtc\\\"\\s*,").Count);
    }

    [Fact]
    public void ComponentMergeBlocksFullCartonsWhenTheyShareTheSameLot()
    {
        string form = Read("FormComponentPurchaseOrderDetail.source.cs");
        string service = Read("HandlingUnitOperationService.source.cs");
        string rules = Read("CartonMergeRules.source.cs");
        Assert.Contains("ValidateComponentMergeSelection(_site,qrs)", form, StringComparison.Ordinal);
        Assert.Matches(@"CartonMergeRules\.CheckSameLot\(\s*ResolveLotNo\(lotId\),\s*ResolvePackQty\(lotId\),\s*group\.Select\(s => s\.Quantity\)\)", service);
        Assert.Contains("sources.Select(s => s.Quantity)", service, StringComparison.Ordinal);
        Assert.Contains("!IsPartial(q, pack.Value)", rules, StringComparison.Ordinal);
    }
}
