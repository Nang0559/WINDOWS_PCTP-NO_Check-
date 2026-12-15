using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Màn Ghép LOT thủ công: báo điều kiện bật HU nhiều LOT ngay, phiếu kiểu cũ chỉ hiện khi còn phiếu.</summary>
public sealed class FgManualMergeScreenContractTests
{
    private static string Form => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FormGhepLotThuCong.merge.source.txt"));

    [Fact]
    public void Flag_is_checked_before_any_draft_and_the_commit_button_is_disabled_when_blocked()
    {
        string f = Form;
        int start = f.IndexOf("private void Commit()", StringComparison.Ordinal);
        int check = f.IndexOf("HandlingUnitOperationService.IsMultiLotEnabled()", start, StringComparison.Ordinal);
        int draft = f.IndexOf("HandlingUnitOperationService.DraftMerge(", StringComparison.Ordinal);
        Assert.True(start > 0 && check > start && draft > check, "Phải kiểm cờ MULTILOT_HU_MODE trước khi lập chứng từ.");
        Assert.Contains("_commitButton.Enabled = enabled;", f);
        Assert.Contains("MULTILOT_HU_MODE = BLOCK", f);
    }

    [Fact]
    public void A_pending_post_retry_does_not_depend_on_the_flag()
    {
        string f = Form;
        int start = f.IndexOf("private void Commit()", StringComparison.Ordinal);
        int pending = f.IndexOf("if (_pendingOperationId > 0)", start, StringComparison.Ordinal);
        int check = f.IndexOf("HandlingUnitOperationService.IsMultiLotEnabled()", start, StringComparison.Ordinal);
        Assert.True(pending > start && check > pending, "Ghi sổ tiếp chứng từ đã in xong không bị chặn bởi cờ.");
    }

    [Fact]
    public void Legacy_open_documents_button_is_hidden_until_there_are_documents()
    {
        string f = Form;
        Assert.Contains("_openButton.Visible = false;", f);
        Assert.Contains("_openButton.Visible = FgManualCombineService.ListOpen(Site).Rows.Count > 0;", f);
        Assert.Contains("Phiếu ghép kiểu cũ còn mở", f);
        Assert.Contains("LocalizeOpenGrid(grid);", f);
        Assert.DoesNotContain("PHIẾU ĐANG MỞ", f);
    }
}
