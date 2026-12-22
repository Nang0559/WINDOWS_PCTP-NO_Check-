using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ManualDemandGuardMigrationContractTests
{
    private static string Read(string name)
    {
        string path = Path.Combine(AppContext.BaseDirectory, name);
        Assert.True(File.Exists(path), "Missing migration fixture: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void Migration402BlocksManualRequestAndReviewWrites()
    {
        string sql = Read("402_MES_ManualDemandRequestIssueGuards.sql");

        Assert.Contains("tr_FVN_ComponentRequest_BlockManualPlan", sql);
        Assert.Contains("tr_FVN_ComponentDemandReview_BlockManualPlan", sql);
        Assert.Contains("AFTER INSERT, UPDATE", sql);
        Assert.Contains("p.ProductPartSource=''MANUAL''", sql);
        Assert.Contains("MigrationVersion='337'", sql);
        Assert.Contains("MigrationVersion='401'", sql);
    }

    [Fact]
    public void Migration403RepairsOnlyProductPartSourceAndFailsClosedOnDrift()
    {
        string sql = Read("403_MES_RepairProductionPlanProductPartSourceDrift.sql");

        Assert.Contains("varchar(8) NOT NULL", sql);
        Assert.Contains("DEFAULT('IFS') WITH VALUES", sql);
        Assert.Contains("CK_FVN_ProductionPlanLine_ProductPartSource", sql);
        Assert.Contains("THROW 68304", sql);
        Assert.Contains("THROW 68305", sql);
        Assert.Contains("THROW 68306", sql);
        Assert.DoesNotContain("INSERT MES.FVN_SchemaMigration", sql);
    }

    [Fact]
    public void Migration404DetectsOldViolationsAndBlocksManualSourceTransition()
    {
        string sql = Read("404_MES_ManualPlanSourceTransitionGuard.sql");

        Assert.Contains("MigrationVersion='402'", sql);
        Assert.Contains("THROW 68404", sql);
        Assert.Contains("ON MES.FVN_ProductionPlanLine", sql);
        Assert.Contains("AFTER UPDATE", sql);
        Assert.Contains("UPDATE(ProductPartSource)", sql);
        Assert.Contains("tr_FVN_ProductionPlanLine_BlockManualWithCommonDemand", sql);
        Assert.Contains("MigrationVersion,MigrationName", sql);
        Assert.Contains("VALUES('404'", sql);
    }
}
