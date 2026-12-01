using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryCanonicalQrScannerBridgeMigrationTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration116_upgrades_take_lot_to_customer_part_association_and_exposes_qr_bridge()
    {
        string sql = Read("116_MES_CanonicalDeliveryQrScannerBridge.source.sql");
        Assert.Contains("AND MAHANGHVN=@ma", sql);
        Assert.Contains("usp_FVN_DocQrCodeDb_Insert", sql);
        Assert.Contains("usp_FVN_DocQrCode_UpdatePair", sql);
        Assert.Contains("usp_FVN_DocQrCode_DeletePending", sql);
        Assert.Contains("usp_FVN_DocQrCode_UpdateHvnQty", sql);
        Assert.Contains("MigrationVersion='116'", sql);
    }

    [Fact]
    public void Migration114_nested_dynamic_sql_throw_messages_are_escaped()
    {
        string sql = Read("114_MES_DeliveryOrderShortageAndMergeLot.source.sql");
        Assert.Contains("THROW 52183,N''Không có dòng đơn giao", sql);
        Assert.Contains("THROW 52184,N''Số lượng IFS", sql);
        Assert.Contains("THROW 52198,N''IFS snapshot", sql);
        Assert.Contains("THROW 52185,N''Phiên giao hàng cũ", sql);
        Assert.Contains("THROW 52186,N''Không có dòng có CustomerPartNo", sql);
    }
}
