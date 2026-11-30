using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryOrderShortageAndMergeLotProcedureTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration114_exposes_site_scoped_order_and_shortage_read_models()
    {
        string sql = Read("114_MES_DeliveryOrderShortageAndMergeLot.source.sql");
        Assert.Contains("usp_FVN_Delivery_LoadOrderDocQr", sql);
        Assert.Contains("usp_FVN_Delivery_StageOrderDocQr", sql);
        Assert.Contains("FVN_IFSPHIEUGIAOHANG", sql);
        Assert.Contains("Chờ QR", sql);
        Assert.Contains("usp_FVN_Delivery_LoadShortage", sql);
        Assert.Contains("FVN_IFSPHIEUGIAOHANG_SP", sql);
        Assert.Contains("FVN_DeliveryTmpLine", sql);
        Assert.Contains("SiteCode=@site", sql);
        Assert.Contains("QrStream NOT IN ('MAIN','DB')", sql);
    }

    [Fact]
    public void Migration114_merges_claimed_qr_lots_back_to_the_exact_staging_line()
    {
        string sql = Read("114_MES_DeliveryOrderShortageAndMergeLot.source.sql");
        Assert.Contains("usp_FVN_Delivery_MergeLot", sql);
        Assert.Contains("usp_FVN_Delivery_TakeLotAndMerge", sql);
        Assert.Contains("BEGIN TRANSACTION;", sql);
        Assert.Contains("ROLLBACK TRANSACTION;", sql);
        Assert.Contains("STTBAN=@STT", sql);
        Assert.Contains("PartNoFcc=@partNo", sql);
        Assert.Contains("SUM(CONVERT(bigint,Qty))", sql);
        Assert.Contains("LOT=@mergedLot", sql);
        Assert.Contains("THROW 52177", sql);
        Assert.Contains("THROW 52178", sql);
        Assert.DoesNotContain("UPDATE dbo.FVN_STOCKTP", sql);
        Assert.DoesNotContain("FVN_SlotLot SET", sql);
        Assert.DoesNotContain("Usp_Qrcode_Update_Stock2405", sql);
    }

    [Fact]
    public void Migration114_is_additive_and_requires_migration112()
    {
        string sql = Read("114_MES_DeliveryOrderShortageAndMergeLot.source.sql");
        Assert.Contains("MigrationVersion='112'", sql);
        Assert.Contains("MigrationVersion='114'", sql);
        Assert.Contains("ALTER PROCEDURE dbo.usp_FVN_Delivery_MergeLot", sql);
        Assert.Contains("FVN_DeliveryTmpLine", sql);
    }
}
