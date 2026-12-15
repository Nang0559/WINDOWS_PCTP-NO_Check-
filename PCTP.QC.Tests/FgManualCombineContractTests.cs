using System;
using System.IO;
using Xunit;

public sealed class FgManualCombineContractTests
{
    [Fact]
    public void Migration305_NeedsNoOrderSplitsRealCartonsAndOnlyWarnsOnFifo()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "305_MES_FgManualCombine.sql"));
        Assert.Contains("MES.usp_FVN_FgHU_SplitMulti", sql);
        Assert.Contains("VALUES(@SiteCode,@PartNo,NULL,NULL", sql);
        Assert.Contains("IssueWarning", sql);
        Assert.Contains("DeliverySessionLineId IS NOT NULL", sql);
    }
}
