using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryMesQrCutoverSourceContractTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Scanner_mirrors_MAIN_QR_to_FVN_and_keeps_legacy_grid_row_transactional()
    {
        string source = Read("DocQRRepository.source.cs");
        Assert.Contains("dbo.usp_FVN_DocQrCode_Insert", source);
        Assert.Contains("dbo.usp_FVN_DocQrCode_UpdatePair", source);
        Assert.Contains("GetCanonicalQrStream(docQrTable) == \"MAIN\"", source);
        Assert.Contains("tx.Commit()", source);
        Assert.Contains("GetCanonicalQrStream(docQrTable)", source);
        Assert.Contains("QValidated(docQrTable)", source);
        Assert.Contains("table.Any(ch => !(char.IsLetterOrDigit(ch) || ch == '_'))", source);
    }

    [Fact]
    public void QR_completion_stages_same_STT_then_claims_and_merges_canonical_LOT()
    {
        string service = Read("PhieuService.giaodb.source.cs");
        string presenter = Read("PhieuPresenter.giaodb.source.cs");
        Assert.Contains("StageMesDeliveryRows(ifs", service);
        Assert.Contains("dbo.usp_FVN_Delivery_TakeLotAndMerge", service);
        Assert.Contains("HasMesDeliveryReady", service);
        Assert.Contains("TakeMesDeliveryLots(t, isSp, \"MAIN\")", presenter);
        Assert.Contains("ConfirmMesDeliveryStock(_c.Cfg.CustomerNo", presenter);
    }
}
