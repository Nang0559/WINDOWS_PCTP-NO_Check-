using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Màn Ghép LOT thủ công: báo điều kiện bật HU nhiều LOT ngay, phiếu kiểu cũ chỉ hiện khi còn phiếu.</summary>
public sealed class FgManualMergeScreenContractTests
{
    private static string Form => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FormGhepLotThuCong.merge.source.txt"));

    [Fact]
    public void Screen_no_longer_depends_on_a_multi_lot_flag()
    {
        string f = Form;
        Assert.DoesNotContain("IsMultiLotEnabled", f, StringComparison.Ordinal);
        Assert.DoesNotContain("MULTILOT_HU_MODE", f, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.DraftMerge(", f, StringComparison.Ordinal);
    }

    [Fact]
    public void Legacy_open_documents_button_is_removed_after_hu_lifecycle_cutover()
    {
        string form = Read("FormGhepLotThuCong.source.cs");
        Assert.DoesNotContain("_openButton", form, StringComparison.Ordinal);
        Assert.DoesNotContain("ShowOpenDocuments", form, StringComparison.Ordinal);
        Assert.DoesNotContain("FgManualCombineService.ListOpen", form, StringComparison.Ordinal);
        Assert.DoesNotContain("PHIẾU KIỂU CŨ CÒN MỞ", form, StringComparison.Ordinal);
        Assert.Contains("new FormFgHuLifecycle(Site)", form, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.DraftMerge(", form, StringComparison.Ordinal);
    }
}
