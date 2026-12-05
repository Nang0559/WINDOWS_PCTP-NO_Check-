using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class QrStationSessionFirstLoadContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Qr_station_ifs_load_skips_legacy_staging_procedure_when_session_coordinator_exists()
    {
        string loader = Read("PhieuLoadService.session-load.source.cs");
        int branch = loader.IndexOf("if (_sessionCoordinator != null)", loader.IndexOf("private OrderLoadResult LoadFromIfs", StringComparison.Ordinal), StringComparison.Ordinal);
        int legacy = loader.IndexOf("_workingState.SaveFromSource(context, donHangIFS", StringComparison.Ordinal);
        Assert.True(branch > 0 && legacy > branch, "Session-first branch must come before the legacy SaveFromSource call.");
        Assert.Contains("LegacyStagingSkipped = true", loader);
        Assert.Contains("result.LegacyStagingSkipped", loader);
    }

    [Fact]
    public void Qr_capable_machine_gets_execution_action_bar_and_opens_execution_form()
    {
        string presenter = Read("PhieuPresenter.session-view.source.cs");
        Assert.Contains("_c.IsMayBanQR && _c.ActiveDeliverySessionView != null", presenter);
        Assert.Contains("ActiveDeliveryExecutionSession = _c.ActiveDeliverySessionView", presenter);
    }
}
