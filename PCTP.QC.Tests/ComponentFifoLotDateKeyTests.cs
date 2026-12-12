using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for migration 241 (not executed against SQL Server).</summary>
public sealed class ComponentFifoLotDateKeyTests
{
    private static string Sql()
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "241_MES_ComponentFifoLotDateKey.source.sql")).Replace("\r\n", "\n");

    [Fact]
    public void Migration241_orders_components_by_lot_date_like_finished_goods()
    {
        string sql = Sql();
        Assert.Contains("TRY_CONVERT(date,LEFT(@LotNo,6),12)", sql);
        Assert.DoesNotContain("SUBSTRING(", sql);   // component LOT has no shift character
        Assert.Contains("MES.usp_FVN_ComponentHU_ListIssueCandidates", sql);
        Assert.Contains("MES.usp_FVN_ComponentIssue_PostHandlingUnit", sql);
        Assert.Contains("MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit", sql);
        Assert.Contains("MES.usp_FVN_WhVoucher_PostCarton", sql);
    }

    [Fact]
    public void Migration241_patches_exactly_once_and_does_not_change_whether_fifo_is_enforced()
    {
        string sql = Sql();
        Assert.Contains("THROW 61723", sql);
        Assert.Contains("CHARINDEX(N'ufn_FVN_ComponentLotFifoDate',@Def)=0", sql);
        Assert.DoesNotContain("FVN_ItemFifoConfig", sql);
        Assert.DoesNotContain("FVN_FifoPolicy", sql);
    }
}
