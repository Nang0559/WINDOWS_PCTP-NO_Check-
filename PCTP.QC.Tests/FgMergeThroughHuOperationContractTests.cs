using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for WP4: finished-goods manual lot merge goes through the common HU MERGE operation (not compiled against the WinForms project).</summary>
public sealed class FgMergeThroughHuOperationContractTests
{
    private static string Form => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FormGhepLotThuCong.merge.source.txt"));

    [Fact]
    public void Merge_uses_the_common_operation_and_no_longer_commits_the_old_combine_document()
    {
        string f = Form;
        Assert.Contains("HandlingUnitOperationService.DraftMerge(", f);
        Assert.Contains("HandlingUnitOperationService.Post(", f);
        Assert.Contains("HandlingUnitOperationService.Cancel(", f);
        Assert.DoesNotContain("FgManualCombineService.Run(Site, Cartons(), Target(), true", f);
    }

    [Fact]
    public void SameLotMergeChecksOriginalSourceQuantityBeforeDraftingAnySplit()
    {
        string f = Form;
        int commit = f.IndexOf("private void Commit()", StringComparison.Ordinal);
        int rule = f.IndexOf("CartonMergeRules.CheckSameLot", commit, StringComparison.Ordinal);
        int sourceQty = f.IndexOf("CellText(r, ColQty)", rule, StringComparison.Ordinal);
        int split = f.IndexOf("HandlingUnitOperationService.DraftSplit(", sourceQty, StringComparison.Ordinal);
        int merge = f.IndexOf("HandlingUnitOperationService.DraftMerge(", split, StringComparison.Ordinal);
        Assert.True(commit > 0 && rule > commit && sourceQty > rule && split > sourceQty && merge > split);
        Assert.Contains("Cùng LOT chỉ được ghép các HU lẻ sau tách", f, StringComparison.Ordinal);
    }

    [Fact]
    public void Post_happens_only_after_the_new_label_is_confirmed_printed()
    {
        string f = Form;
        int print = f.IndexOf("printed = PrintMergeLabel(draft, labelData, template)", StringComparison.Ordinal);
        int post = f.IndexOf("HandlingUnitOperationService.Post(draft.OperationId)", StringComparison.Ordinal);
        Assert.True(print > 0 && post > print);
        Assert.Contains("CompleteLabelPrint(printId, \"PRINTED\"", f);
    }

    [Fact]
    public void The_pending_original_label_request_is_completed_not_duplicated()
    {
        string f = Form;
        int start = f.IndexOf("private void Commit()", StringComparison.Ordinal);
        int end = f.IndexOf("private static bool PrintMergeLabel(", StringComparison.Ordinal);
        Assert.True(start > 0 && end > start);
        // Commit mới không tự tạo yêu cầu in thứ hai: tem thùng ghép hoàn tất yêu cầu ORIGINAL do CreateOutput tạo sẵn.
        Assert.DoesNotContain("RequestLabelPrintForSubject(", f.Substring(start, end - start));
        Assert.Contains("output.PendingPrintId", f);
    }

    [Fact]
    public void A_failed_post_after_printing_is_retried_without_drafting_or_printing_again()
    {
        string f = Form;
        Assert.Contains("_pendingOperationId", f);
        Assert.Contains("if (_pendingOperationId > 0)", f);
    }
}
