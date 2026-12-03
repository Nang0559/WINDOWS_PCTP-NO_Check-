using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source-contract tests (no SQL Server): ConfirmStockMes wiring of usp_FVN_Delivery_ConfirmStock.</summary>
public sealed class DeliveryConfirmStockWiringContractTests
{
    private static string Repo() => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuKhoRepository.source.cs"));
    private static string Service() => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuKhoService.source.cs"));

    [Fact]
    public void Repository_calls_confirmstock_with_site_kind_customer_and_idempotent_business_key()
    {
        string s = Repo();
        Assert.Contains("ConfirmStockMes", s);
        Assert.Contains("dbo.usp_FVN_Delivery_ConfirmStock", s);
        foreach (string p in new[] { "@SiteCode", "@DeliveryKind", "@CustomerNo", "@BusinessKey", "@DeliveryReference", "@PerformedBy", "@QrStream", "@AllowFifoException" })
            Assert.Contains(p, s);
        Assert.Contains("FVN-DELIVERY-", s);
        Assert.Contains("ALREADY_CONFIRMED", s);
        Assert.Contains("catch (SqlException", s);
    }

    [Fact]
    public void Service_switches_engine_by_config_and_keeps_authorization()
    {
        string s = Service();
        Assert.Contains("PctpDeliveryConfirmEngine", s);
        Assert.Contains("_phieuRepo.ConfirmStockMes", s);
        Assert.Contains("SHIPPING.DISPATCH", s);
    }
}
