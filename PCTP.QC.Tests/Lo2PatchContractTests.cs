using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Contract theo mã nguồn cho patch Lô 2; không thay cho kiểm thử trên SQL Server.</summary>
public sealed class Lo2PatchContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void MultiLotSplitExpectsOneOutputPerPart()
    {
        string form = Read("FormTachLotGiaoHang.source.txt");
        Assert.Contains("draft.Outputs.Count != parts.Count", form, StringComparison.Ordinal);
        Assert.DoesNotContain("draft.Outputs.Count != 2", form, StringComparison.Ordinal);
    }

    [Fact]
    public void TopUpRejectsMultiLotSourcesAndLineageShowsPostedOnly()
    {
        Assert.Contains("main.IsMultiLot || donor.IsMultiLot", Read("HandlingUnitOperationService.source.cs"), StringComparison.Ordinal);
        Assert.Contains("op.OperationStatus='POSTED'", Read("HuLifecycleService.source.cs"), StringComparison.Ordinal);
    }

    [Fact]
    public void Migration412GuardsPostAndDraftOutputsWithoutTouchingStatus()
    {
        string sql = Read("412B_MES_HandlingUnitSplitMergeGuards.sql");
        foreach (string code in new[] { "68431", "68432", "68433", "68434", "68435", "68436" })
            Assert.Contains("THROW " + code, sql, StringComparison.Ordinal);
        Assert.DoesNotContain("SET HandlingUnitStatus", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
    }
}
