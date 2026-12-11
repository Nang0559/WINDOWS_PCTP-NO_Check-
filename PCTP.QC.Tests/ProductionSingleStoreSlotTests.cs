using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for migration 259 (not executed against SQL Server).</summary>
public sealed class ProductionSingleStoreSlotTests
{
    [Fact]
    public void Migration259_derives_input_slot_and_defaults_store_slot()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "259_MES_ProductionSingleStoreSlot.source.sql"));
        Assert.Contains("/*G259In*/", sql);
        Assert.Contains("/*G259Out*/", sql);
        Assert.Contains("IsVirtualA0=1", sql);
        Assert.Contains("ReceiptStatus='READY'", sql);
    }
}
