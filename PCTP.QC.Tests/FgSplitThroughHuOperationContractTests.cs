using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for WP3: finished-goods carton split goes through the common HU operation (not compiled against the WinForms project).</summary>
public sealed class FgSplitThroughHuOperationContractTests
{
    private static string Form => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FormTachLotGiaoHang.source.txt"));

    [Fact]
    public void Carton_split_uses_draft_print_post_and_never_the_old_split_procedure()
    {
        string f = Form;
        Assert.DoesNotContain("FgCartonService.SplitCarton(", f);
        Assert.Contains("HandlingUnitOperationService.DraftSplit(", f);
        Assert.Contains("HandlingUnitOperationService.Post(", f);
        Assert.Contains("HandlingUnitOperationService.Cancel(", f);
    }

    [Fact]
    public void Post_happens_only_after_the_new_labels_are_confirmed_printed()
    {
        string f = Form;
        int print = f.IndexOf("PrintPendingHuLabels(site, draft, template)", StringComparison.Ordinal);
        int post = f.IndexOf("HandlingUnitOperationService.Post(draft.OperationId)", StringComparison.Ordinal);
        Assert.True(print > 0 && post > print);
        Assert.Contains("CompleteHuPrints(printIds, \"PRINTED\"", f);
    }

    [Fact]
    public void A_failed_post_is_retried_without_printing_or_drafting_again()
    {
        string f = Form;
        Assert.Contains("PendingOperationId", f);
        Assert.Contains("if (row.PendingOperationId > 0)", f);
    }

    [Fact]
    public void A_split_that_was_just_posted_is_not_reprinted()
    {
        Assert.Contains("splitNow += row.SplitQrs.Count;", Form);
    }

    [Fact]
    public void MultiLotHuPartialDelivery_CreatesOneDeliveryHuPerLotAndOptionalRemainderHu()
    {
        string f = Form;
        Assert.Contains("SplitMultiLotThroughHuOperation", f);
        Assert.Contains("HandlingUnitOperationService.LoadLotContents", f);
        Assert.Contains("HandlingUnitOperationService.DraftSplitByLot", f);
        Assert.Contains("parts.Add(new Dictionary<long, decimal> { { lotId, take } });", f);
        Assert.Contains("parts.Add(remainder);", f);
        Assert.Contains("HandlingUnitOperationService.MaxSplitParts", f);
        Assert.Contains("row.PendingOperationId = draft.OperationId", f);
        Assert.Contains("HandlingUnitOperationService.Post(draft.OperationId)", f);
        Assert.DoesNotContain("chỉ in lại tem (IN LẠI TEM), chưa tách được", f);
    }
}
