using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryCaptionContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void SessionViewKeepsOrderCaptionAndShowsSessionInTheFormTitle()
    {
        string loader = Read("PhieuLoadService.session-load.source.cs");
        Assert.DoesNotContain("\"MES Session | \"", loader, StringComparison.Ordinal);
        Assert.Contains("_sessionCoordinator.LoadReadModel(session)", loader, StringComparison.Ordinal);
        Assert.Contains("BuildOrderCaption(context", loader, StringComparison.Ordinal);

        string presenter = Read("PhieuPresenter.session-view.source.cs");
        Assert.Contains("_v.SetDeliverySessionInfo(DescribeSession(_c.ActiveDeliverySessionView))", presenter, StringComparison.Ordinal);
        Assert.Equal(2, CountOf(presenter, "_v.SetDeliverySessionInfo(null)"));

        string form = Read("HVN_PGH.upload.source.cs");
        Assert.Contains("public void SetDeliverySessionInfo(string info)", form, StringComparison.Ordinal);
        Assert.Contains("Text = string.IsNullOrWhiteSpace(info) ? title : title + \"  |  \" + info;", form, StringComparison.Ordinal);
    }

    private static int CountOf(string text, string needle)
    {
        int count = 0, at = 0;
        while ((at = text.IndexOf(needle, at, StringComparison.Ordinal)) >= 0) { count++; at += needle.Length; }
        return count;
    }
}
