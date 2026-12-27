using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FgMultiLotCartonLookupContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void LookupReturnsOneRowPerCartonWithLotCountAndChain()
    {
        string sql = Read("311_MES_FgMultiLotCartonLookupAndLabel.sql");
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_FgHU_Get", sql, StringComparison.Ordinal);
        Assert.Contains("COUNT(*) AS LotCount", sql, StringComparison.Ordinal);
        Assert.Contains("GROUP BY b.HandlingUnitId,b.QrPayload,b.ContainerCode,ch.LotChain", sql, StringComparison.Ordinal);
        // Thùng một LOT giữ nguyên giá trị cũ (không đổi hành vi hiện tại).
        Assert.Contains("CASE WHEN COUNT(*)=1 THEN MAX(b.InternalLotNo) ELSE ch.LotChain END", sql, StringComparison.Ordinal);
        Assert.Contains("MIN(b.IsFree) AS IsFree", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void LabelDataAggregatesPerCartonAndKeepsSingleLotFormat()
    {
        string sql = Read("311_MES_FgMultiLotCartonLookupAndLabel.sql");
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_FgHU_LabelData", sql, StringComparison.Ordinal);
        Assert.Contains("JOIN #B b ON b.QrPayload=t.Qr", sql, StringComparison.Ordinal);
        Assert.Contains("CASE WHEN b.LotCount>1 THEN b.LotChain ELSE b.InternalLotNo+RIGHT(N'0000'", sql, StringComparison.Ordinal);
        Assert.Contains("MES.ufn_FVN_FgLotFifoKey(ml.LotNo)", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 61100", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void MigrationDoesNotTouchViewsDataOrReaderRegistry()
    {
        string sql = Read("311_MES_FgMultiLotCartonLookupAndLabel.sql");
        Assert.DoesNotContain("ALTER VIEW", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("UPDATE MES.", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("INSERT MES.FVN_HandlingUnit", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE MES.", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void FormsRefuseToRemergeOrSplitAnAlreadyMultiLotCarton()
    {
        string merge = Read("FormGhepLotThuCong.source.cs");
        Assert.Contains("carton[\"LotCount\"]", merge, StringComparison.Ordinal);
        Assert.Contains("không ghép lại", merge, StringComparison.Ordinal);

        string split = Read("FormTachLotGiaoHang.source.cs");
        Assert.Contains("public bool MultiLot;", split, StringComparison.Ordinal);
        Assert.Contains("if (row.MultiLot)", split, StringComparison.Ordinal);
        Assert.Contains("SplitMultiLotThroughHuOperation", split, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.DraftSplitByLot", split, StringComparison.Ordinal);
    }
}
