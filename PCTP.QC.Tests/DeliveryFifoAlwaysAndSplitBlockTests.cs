using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for migration 239 (not executed against SQL Server).</summary>
public sealed class DeliveryFifoAlwaysAndSplitBlockTests
{
    private static string Read()
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "239_MES_DeliveryFifoAlwaysAndSplitBlock.source.sql"));

    [Fact]
    public void TakeLot_orders_tags_by_lot_date_shift_key_and_ignores_fifo_configuration()
    {
        string sql = Read();
        Assert.Contains("ORDER BY r.LotDate,r.ShiftRank,r.LotKey,ISNULL(r.STT,2147483647),r.QrRowId", sql);
        Assert.Contains("SUBSTRING(o.LotKey,12,1)", sql);
        Assert.DoesNotContain("subset-sum", sql.Substring(sql.IndexOf("ALTER PROCEDURE dbo.usp_FVN_Delivery_TakeLot", StringComparison.Ordinal),
            sql.IndexOf("ALTER PROCEDURE dbo.usp_FVN_Delivery_ConfirmStockPlan", StringComparison.Ordinal)
            - sql.IndexOf("ALTER PROCEDURE dbo.usp_FVN_Delivery_TakeLot", StringComparison.Ordinal)));
        Assert.DoesNotContain("#DP", sql);
    }

    [Fact]
    public void TakeLot_blocks_instead_of_skipping_an_older_tag_that_does_not_fit()
    {
        string sql = Read();
        Assert.Contains("THROW 61700", sql);
        Assert.Contains("Outcome='OVERSHOOT'", sql);
        Assert.Contains("TÁCH", sql);
    }

    [Fact]
    public void ConfirmStockPlan_checks_fifo_per_part_over_the_whole_delivery_at_lot_level()
    {
        string sql = Read();
        Assert.Contains("#LotStock", sql);
        Assert.Contains("o.StockQty>ISNULL(nd.NeedQty,0)", sql);
        Assert.Contains("'FIFO_EXCEPTION'", sql);
        Assert.DoesNotContain("MinChosen", sql);
    }
}
