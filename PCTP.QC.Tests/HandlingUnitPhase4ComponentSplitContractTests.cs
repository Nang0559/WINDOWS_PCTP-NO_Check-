using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitPhase4ComponentSplitContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void ServiceUsesOnlyTheSharedOperationApisInDraftPrintPostOrder()
    {
        string s = Read("HandlingUnitOperationService.source.cs");
        foreach (string proc in new[] { "usp_FVN_HandlingUnitOperation_Create", "usp_FVN_HandlingUnitOperation_AddLine",
            "usp_FVN_HandlingUnitOperation_CreateOutput", "usp_FVN_HandlingUnitOperation_Post", "usp_FVN_HandlingUnitOperation_Cancel",
            "usp_FVN_HandlingUnit_ResolveQr" })
            Assert.Contains(proc, s, StringComparison.Ordinal);
        Assert.DoesNotContain("usp_FVN_ComponentHU_Split", s, StringComparison.Ordinal);
        Assert.DoesNotContain("usp_FVN_ComponentHU_Merge", s, StringComparison.Ordinal);
        Assert.DoesNotContain("HandlingUnitSplitMerge", s, StringComparison.Ordinal);
        Assert.DoesNotContain("InventoryTransaction", s, StringComparison.Ordinal);
    }

    [Fact]
    public void SourceMustBeInStockAndOutputsAlwaysGetNewQr()
    {
        string s = Read("HandlingUnitOperationService.source.cs");
        Assert.Contains("\"IN_STOCK\"", s, StringComparison.Ordinal);
        Assert.Contains("parts.Sum() != src.Quantity", s, StringComparison.Ordinal);
        Assert.Contains("DraftMerge", s, StringComparison.Ordinal);
        Assert.Contains("cùng LOT", s, StringComparison.Ordinal);                       // Phase 1: one LOT per HU
        Assert.Contains("TryCancel(draft.OperationId", s, StringComparison.Ordinal);    // a failed draft never lingers silently
    }

    [Fact]
    public void SplitScreenPostsOnlyAfterTheNewLabelsArePrintedAndCancelsOtherwise()
    {
        string f = Read("FormTachTemLinhKien.phase4.source.cs");
        int draft = f.IndexOf("HandlingUnitOperationService.DraftSplit", StringComparison.Ordinal);
        int print = f.IndexOf("PrintPendingCartons", StringComparison.Ordinal);
        int cancel = f.IndexOf("HandlingUnitOperationService.Cancel", StringComparison.Ordinal);
        int post = f.IndexOf("HandlingUnitOperationService.Post", StringComparison.Ordinal);
        Assert.True(draft > 0 && draft < print && print < cancel && cancel < post,
            "Order must be draft -> print -> (cancel when not printed) -> post.");
        Assert.DoesNotContain("SplitHandlingUnitMulti", f, StringComparison.Ordinal);   // legacy 233 path is no longer used here
    }

    [Fact]
    public void IssueScreenSplitAndMergeGoThroughSharedOperationsAndPostOnlyAfterPrinting()
    {
        string issue = Read("FormXuatLinhKienSanXuat.phase4.source.cs");
        Assert.Contains("HandlingUnitOperationService.DraftSplit", issue, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.DraftMerge", issue, StringComparison.Ordinal);
        Assert.DoesNotContain("_service.SplitHandlingUnit(", issue, StringComparison.Ordinal);
        Assert.DoesNotContain("_service.MergeHandlingUnits(", issue, StringComparison.Ordinal);
        string printer = Read("ComponentTemLabelPrinter.phase4.source.cs");
        int print = printer.IndexOf("PrintPendingCartons(owner, labels", StringComparison.Ordinal);
        int cancel = printer.IndexOf("HandlingUnitOperationService.Cancel", StringComparison.Ordinal);
        int post = printer.IndexOf("HandlingUnitOperationService.Post", StringComparison.Ordinal);
        Assert.True(print > 0 && print < cancel && cancel < post);
    }
}
