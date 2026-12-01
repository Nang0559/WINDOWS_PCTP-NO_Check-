using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryPreflightAndConfirmStockPlanTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration118_preflight_lists_every_legacy_object_the_app_still_calls()
    {
        string sql = Read("118_MES_DeliveryPreflightAndConfirmStockPlan.source.sql");
        foreach (string name in new[]
        {
            "TMPPHIEUGIAOHANG", "DOCQRCODE", "B20ItemQuyCach", "Usp_Qrcode_LOAD_PHIEU_DOCQR2405",
            "Usp_Qrcode_Take_Lot2405", "Usp_Qrcode_Update_Stock2405", "Usp_Qrcode_gheplotYM1",
            "Usp_gheplotPrint", "ufn_QRcode_ADD_CMD_MANG", "vw_FVN_StockPartCoverage"
        })
            Assert.Contains(name, sql);
    }

    [Fact]
    public void Migration118_confirm_stock_plan_is_read_only_and_keyed_by_factory_part()
    {
        string sql = Read("118_MES_DeliveryPreflightAndConfirmStockPlan.source.sql");
        Assert.Contains("sl.SiteCode=@SiteCode AND sl.ItemCode=l.PartNo AND sl.LotNo=n.LotNo", sql);
        Assert.Contains("LOT_OTHER_PART", sql);
        Assert.Contains("NO_FACTORY_PART", sql);
        Assert.Contains("FIFO_EXCEPTION", sql);
        Assert.DoesNotContain("sl.ItemCode=l.MAHANG", sql);
        Assert.DoesNotContain("UPDATE dbo.FVN_SlotLot", sql);
        Assert.DoesNotContain("UPDATE dbo.FVN_STOCKTP", sql);
        Assert.DoesNotContain("usp_FVN_PCTP_PostStockMovement @", sql);
        Assert.DoesNotContain("EXEC dbo.usp_FVN_PCTP_PostStockMovement", sql);
    }
}
