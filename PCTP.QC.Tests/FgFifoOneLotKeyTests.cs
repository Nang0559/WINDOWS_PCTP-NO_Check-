using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for migration 242 (not executed against SQL Server).</summary>
public sealed class FgFifoOneLotKeyTests
{
    private static string Sql()
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "242_MES_FgFifoOneLotKey.source.sql")).Replace("\r\n", "\n");

    [Fact]
    public void Migration242_uses_the_take_lot_key_in_confirm_stock_session_scan_and_update_stock()
    {
        string sql = Sql();
        Assert.Contains("SUBSTRING(@Key,12,1)", sql);
        Assert.Contains("dbo.usp_FVN_Delivery_ConfirmStockPlan", sql);
        Assert.Contains("MES.usp_FVN_Delivery_ScanAndAllocate", sql);
        Assert.Contains("dbo.Usp_Qrcode_Update_Stock2405", sql);
        Assert.Contains("THROW 61733", sql);
        Assert.Contains("CHARINDEX(N'ufn_FVN_FgLotFifoKey',@Def)=0", sql);
    }
}
