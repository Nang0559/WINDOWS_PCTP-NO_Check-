using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionViewWiringContractTests
{
    [Fact]
    public void Presenter_maps_session_read_model_and_sets_grid_read_only()
    {
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuPresenter.session-view.source.cs"));
        Assert.Contains("SessionViewGridMapper.Map(data)", source);
        Assert.Contains("SetDeliverySessionViewReadOnly(true)", source);
        Assert.Contains("SetupDeliverySessionViewButtons()", source);
        Assert.Contains("if (!sessionView)", source);
    }

    [Fact]
    public void Legacy_grid_checks_guard_missing_LOT_and_STATUS_columns()
    {
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuService.session-view.source.cs"));
        Assert.Contains("!donHang.Columns.Contains(\"LOT\")", source);
        Assert.Contains("!donHang.Columns.Contains(\"STATUS\")", source);
        Assert.Contains("!donHang.Columns.Contains(\"LOT\")) return false", source);
    }
}
