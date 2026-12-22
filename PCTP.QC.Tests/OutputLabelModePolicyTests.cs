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

    [Fact]
    public void Null_pallet_spec_is_carton_only_without_a_numeric_sentinel()
    {
        var r = OutputLabelModePolicy.Resolve("FULL", 50, null);
        Assert.Null(r.Error);
        Assert.Equal(OutputLabelModePolicy.Carton, r.Mode);
        Assert.True(r.PalletDisabledByMissingSpec);
        Assert.False(OutputLabelModePolicy.HasPalletSpec(null));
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
    public void Migration_393_and_form_keep_carton_only_pallet_quantity_null()
    {
        string root = System.AppContext.BaseDirectory;
        for (int i = 0; i < 8 && !System.IO.Directory.Exists(System.IO.Path.Combine(root, "SQL")); i++)
            root = System.IO.Path.GetFullPath(System.IO.Path.Combine(root, ".."));
        string migration = System.IO.File.ReadAllText(System.IO.Path.Combine(root,
            "SQL", "FVN_PCTP", "05_MES", "Migrations", "393_MES_ProductionOutputCartonOnlyWithoutPallet.sql"));
        Assert.Contains("SET QtyPerPallet=NULL WHERE LabelMode='CARTON'", migration);
        Assert.Contains("PackageMode='CARTON'", migration);
        Assert.Contains("DistributionLineId", migration);

        string form = System.IO.File.ReadAllText(System.IO.Path.Combine(root,
            "PCTP", "Modules", "MesPlanning", "UI", "FormProductionOutputDistribution.cs"));
        Assert.Contains("OutputLabelModePolicy.Resolve", form);
        Assert.Contains("int? QtyPerPallet", form);
        Assert.Contains("mode == \"CARTON\" ? DBNull.Value", form);
        Assert.DoesNotContain("destination.QtyPerCarton <= 0 || destination.QtyPerPallet <= 0", form);
    }
}
