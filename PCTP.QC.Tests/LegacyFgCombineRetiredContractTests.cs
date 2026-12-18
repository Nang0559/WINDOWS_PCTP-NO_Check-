using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class LegacyFgCombineRetiredContractTests
{
    private static string Root()
    {
        DirectoryInfo dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null)
        {
            if (Directory.Exists(Path.Combine(dir.FullName, "PCTP", "Presentation")) && Directory.Exists(Path.Combine(dir.FullName, "SQL")))
                return dir.FullName;
            dir = dir.Parent;
        }
        throw new DirectoryNotFoundException("Không tìm thấy thư mục gốc repository từ " + AppContext.BaseDirectory);
    }

    private static string Read(params string[] parts) => File.ReadAllText(Path.Combine(Root(), Path.Combine(parts)));

    [Fact]
    public void Delivery_print_never_falls_back_to_the_reservation_document_path()
    {
        string s = Read("PCTP", "Presentation", "Presenters", "PhieuPresenter.cs");
        Assert.DoesNotContain("FgCartonService.RecordLotCombine", s, StringComparison.Ordinal);
        Assert.DoesNotContain("FgCartonService.CartonQrs", s, StringComparison.Ordinal);
        int gate = s.IndexOf("if (!PCTP.Modules.MesPlanning.HandlingUnitOperationService.IsPhase1Active())", StringComparison.Ordinal);
        int run = s.IndexOf("InGhepLotThroughHuOperations(session, selectedRows);", StringComparison.Ordinal);
        Assert.True(gate > 0 && run > gate, "Phải dừng khi chưa Phase 1 trước khi chạy đường HU chung.");
    }

    [Fact]
    public void Delivery_merge_uses_only_shared_operation_documents()
    {
        string s = Read("PCTP", "Modules", "GiaoHangKhach", "Services", "FgDeliveryHuMergeService.cs");
        Assert.Contains("DraftSplitByLot", s, StringComparison.Ordinal);
        Assert.Contains("DraftMerge", s, StringComparison.Ordinal);
        Assert.DoesNotContain("FgHU_SplitMulti", s, StringComparison.Ordinal);
        Assert.DoesNotContain("usp_FVN_FgLotCombine", s, StringComparison.Ordinal);
        Assert.DoesNotContain("usp_FVN_Delivery_RecordFgLotCombine", s, StringComparison.Ordinal);
    }

    [Fact]
    public void Legacy_transform_mode_is_locked_at_block_once_phase1_is_active()
    {
        string sql = Read("SQL", "FVN_PCTP", "05_MES", "Migrations", "368_MES_LegacyTransformModeLockedWhenPhase1Active.sql");
        Assert.Contains("LEGACY_HU_TRANSFORM_MODE", sql, StringComparison.Ordinal);
        Assert.Contains("PhaseStatus=''ACTIVE''", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 64802", sql, StringComparison.Ordinal);
    }
}
