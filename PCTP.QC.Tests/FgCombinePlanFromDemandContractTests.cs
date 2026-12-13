using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FgCombinePlanFromDemandContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void CombinePlanIsBuiltFromDemandAndFifoStockNotOnlyFromScans()
    {
        string sql = Read("304_MES_FgCombinePlanFromDemand.sql");
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_FgCombine_Targets", sql, StringComparison.Ordinal);
        Assert.Contains("l.RequiredQty-ISNULL(al.Qty,0)", sql, StringComparison.Ordinal);
        Assert.Contains("MES.vw_FVN_FgCartonBalance", sql, StringComparison.Ordinal);
        Assert.Contains("b.IsFree=1", sql, StringComparison.Ordinal);
        Assert.Contains("MES.ufn_FVN_FgLotFifoKey(ml.LotNo)", sql, StringComparison.Ordinal);
        Assert.Contains("ORDER BY DueAt,LineId", sql, StringComparison.Ordinal);       // chia tồn theo thứ tự dòng, không cấp trùng thùng
        Assert.Contains("N'(THIẾU TỒN)'", sql, StringComparison.Ordinal);
        Assert.Contains("FROM MES.FVN_FgLotCombine g", sql, StringComparison.Ordinal);  // dòng đã ghi nhận vẫn hiện trước khi quét
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("Usp_Qrcode_gheplot", sql, StringComparison.OrdinalIgnoreCase);
    }
}
