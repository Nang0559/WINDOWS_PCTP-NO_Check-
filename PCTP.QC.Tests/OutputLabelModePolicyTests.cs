using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class OutputLabelModePolicyTests
{
    [Theory]
    [InlineData("FULL", 50, 500, "FULL")]
    [InlineData("SINGLE", 50, 500, "SINGLE")]
    [InlineData("CARTON", 50, 500, "CARTON")]
    [InlineData("", 50, 500, "FULL")]
    [InlineData(null, 50, 500, "FULL")]
    [InlineData("full", 50, 500, "FULL")]
    public void Co_quy_cach_palet_giu_kieu_nguoi_dung_chon(string requested, int perCarton, int perPallet, string expected)
    {
        var r = OutputLabelModePolicy.Resolve(requested, perCarton, perPallet);
        Assert.Null(r.Error);
        Assert.Equal(expected, r.Mode);
        Assert.False(r.PalletDisabledByMissingSpec);
    }

    [Theory]
    [InlineData("FULL", 0)]
    [InlineData("SINGLE", 0)]
    [InlineData("FULL", -1)]
    [InlineData("CARTON", 0)]
    public void Khong_co_quy_cach_palet_chi_sinh_tem_thung(string requested, int perPallet)
    {
        var r = OutputLabelModePolicy.Resolve(requested, 50, perPallet);
        Assert.Null(r.Error);
        Assert.Equal("CARTON", r.Mode);
        Assert.Equal(requested != "CARTON", r.PalletDisabledByMissingSpec);
    }

    [Theory]
    [InlineData(0, 500)]
    [InlineData(0, 0)]
    [InlineData(-5, 500)]
    public void Thieu_quy_cach_thung_van_bi_chan(int perCarton, int perPallet)
    {
        var r = OutputLabelModePolicy.Resolve("FULL", perCarton, perPallet);
        Assert.Equal(OutputLabelModePolicy.MissingCartonSpecMessage, r.Error);
        Assert.Equal(string.Empty, r.Mode);
    }

    [Fact]
    public void Kieu_in_la_bi_tu_choi()
    {
        var r = OutputLabelModePolicy.Resolve("PALLET", 50, 500);
        Assert.NotNull(r.Error);
    }

    [Fact]
    public void Migration_391_va_form_dung_cung_quy_tac()
    {
        string root = System.AppContext.BaseDirectory;
        for (int i = 0; i < 8 && !System.IO.Directory.Exists(System.IO.Path.Combine(root, "SQL")); i++)
            root = System.IO.Path.GetFullPath(System.IO.Path.Combine(root, ".."));
        string migration = System.IO.File.ReadAllText(System.IO.Path.Combine(root,
            "SQL", "FVN_PCTP", "05_MES", "Migrations", "391_MES_ProductionOutputOptionalPalletSpec.sql"));
        Assert.Contains("usp_FVN_ProductionOutputDistribution_Save", migration);
        Assert.Contains("usp_FVN_ProductionOutputDestinationRule_Save", migration);
        Assert.Contains("FVN_ProductionPackSpec", migration);

        string form = System.IO.File.ReadAllText(System.IO.Path.Combine(root,
            "PCTP", "Modules", "MesPlanning", "UI", "FormProductionOutputDistribution.cs"));
        Assert.Contains("OutputLabelModePolicy.Resolve", form);
        Assert.DoesNotContain("destination.QtyPerCarton <= 0 || destination.QtyPerPallet <= 0", form);
    }
}
