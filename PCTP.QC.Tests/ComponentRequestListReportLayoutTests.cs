using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentRequestListReportLayoutTests
{
    private static string Section()
    {
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "ComponentSlipReports.source.cs"));
        int start = source.IndexOf("class ComponentRequestDailyListReport", StringComparison.Ordinal);
        int end = source.IndexOf("class ComponentIssueSlipHeader", StringComparison.Ordinal);
        Assert.True(start > 0 && end > start);
        return source.Substring(start, end - start);
    }

    [Fact]
    public void FirstLinePageIsNotPrecededByATitleOnlyPage()
    {
        string report = Section();
        // Nhóm chuyền ngắt trang BeforeBand => không được có ReportHeaderBand, nếu không trang 1 chỉ còn tiêu đề.
        Assert.Contains("PageBreak = PageBreak.BeforeBand", report, StringComparison.Ordinal);
        Assert.DoesNotContain("new ReportHeaderBand", report, StringComparison.Ordinal);
        Assert.Contains("DANH SÁCH PHIẾU YÊU CẦU LINH KIỆN", report, StringComparison.Ordinal);
    }
}
