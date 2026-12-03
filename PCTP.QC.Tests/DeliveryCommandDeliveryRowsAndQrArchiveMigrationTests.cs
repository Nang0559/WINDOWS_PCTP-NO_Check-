using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryCommandDeliveryRowsAndQrArchiveMigrationTests
{
    private static string Read()
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "115_MES_DeliveryCommandDeliveryRowsAndQrArchive.source.sql"));

    [Fact]
    public void Migration115_preserves_many_delivery_rows_for_one_command()
    {
        string sql = Read();
        Assert.Contains("FVN_DeliveryCommandDeliveryRow", sql);
        Assert.Contains("SiteCode,LedgerId,DeliveryRowId", sql);
        Assert.Contains("FK_FVN_DeliveryCommandDeliveryRow_Ledger", sql);
        Assert.Contains("FK_FVN_DeliveryCommandDeliveryRow_Delivery", sql);
        Assert.Contains("MigrationVersion='114'", sql);
    }

    [Fact]
    public void Migration115_archives_qr_content_before_active_scan_rows_are_removed()
    {
        string sql = Read();
        Assert.Contains("FVN_DeliveryQrArchive", sql);
        Assert.Contains("QrStream", sql);
        Assert.Contains("QrRowId", sql);
        Assert.Contains("LOTFCC", sql);
        Assert.Contains("PartNoFcc", sql);
        Assert.Contains("DeliveryRowId", sql);
        Assert.Contains("UQ_FVN_DeliveryQrArchive_Qr", sql);
    }
}
