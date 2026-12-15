using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Màn hình kiểm kê: nút phải có tooltip, được nhóm theo thứ tự quy trình và bật/tắt theo trạng thái đợt.</summary>
public sealed class StocktakeButtonGuidanceContractTests
{
    private static string Form()
    {
        string path = Path.Combine(AppContext.BaseDirectory, "FormMesStocktake.source.cs");
        Assert.True(File.Exists(path), "Stocktake source contract file missing: " + path);
        return File.ReadAllText(path).Replace("\r\n", "\n");
    }

    private static List<string> ActionCaptions(string form)
    {
        // AddAction(group, "Caption", "Tooltip", Handler[, width]);  tooltip bắt buộc, không được rỗng.
        var matches = Regex.Matches(form, "AddAction\\(\\w+, \"((?:[^\"\\\\]|\\\\.)+)\", \"((?:[^\"\\\\]|\\\\.){10,})\", \\w+");
        return matches.Cast<Match>().Select(m => m.Groups[1].Value).ToList();
    }

    [Fact]
    public void EveryActionButtonHasATooltip()
    {
        string form = Form();
        int declared = Regex.Matches(form, "\\n\\s+AddAction\\(\\w+, ").Count;
        Assert.True(declared >= 18, "Expected the stocktake action buttons to be declared.");
        Assert.Equal(declared, ActionCaptions(form).Count);
    }

    [Fact]
    public void ButtonsAreGroupedInWorkflowOrder()
    {
        string form = Form();
        int[] positions =
        {
            form.IndexOf("① CHUẨN BỊ", StringComparison.Ordinal),
            form.IndexOf("② ĐẾM", StringComparison.Ordinal),
            form.IndexOf("③ NỘP → ④ DUYỆT", StringComparison.Ordinal),
            form.IndexOf("⑤ KẾT THÚC", StringComparison.Ordinal)
        };
        Assert.All(positions, p => Assert.True(p >= 0));
        Assert.Equal(positions.OrderBy(p => p).ToArray(), positions);
    }

    [Fact]
    public void ButtonStateRulesFollowStoredProcedureStatuses()
    {
        string form = Form();
        Assert.Contains("private void UpdateActionStates()", form);
        Assert.Contains("SetAction(\"Ghi số đếm\", counting && lineSelected", form);
        Assert.Contains("SetAction(\"Nộp kiểm kê\", counting", form);
        Assert.Contains("SetAction(\"Duyệt & ghi sổ\", submitted", form);
        Assert.Contains("SetAction(\"Từ chối\", submitted", form);
        Assert.Contains("SetAction(\"Mở lại\", rejected", form);
        Assert.Contains("SetAction(\"Đồng bộ lại tồn\", counting", form);
        Assert.Contains("_headerView.FocusedRowChanged += (s, e) => { LoadLines(); UpdateActionStates(); };", form);
    }

    [Fact]
    public void EveryStateRuleTargetsARealButtonAndKeepsCaptionsUsedByNavigation()
    {
        string form = Form();
        var captions = ActionCaptions(form);
        foreach (Match m in Regex.Matches(form, "SetAction\\(\"((?:[^\"\\\\]|\\\\.)+)\""))
            Assert.Contains(m.Groups[1].Value, captions);
        // FocusAction() tìm nút theo caption: đổi caption sẽ làm hỏng điều hướng từ luồng kiểm kê.
        foreach (string caption in new[] { "Đóng kho (khoá GD)", "Nộp kiểm kê", "Duyệt & ghi sổ", "Mở kho", "Lịch sử" })
            Assert.Contains(caption, captions);
    }
}
