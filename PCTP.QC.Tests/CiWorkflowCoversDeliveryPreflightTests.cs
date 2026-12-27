using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Legacy DB57 delivery acceptance is retired; keep the workflow's explicit deployment and retirement boundary aligned.</summary>
public sealed class CiWorkflowCoversDeliveryPreflightTests
{
    private static readonly string[] PreflightProcedures =
    {
        "Usp_Qrcode_Update_Stock_SP", "Usp_Qrcode_Update_Stock2405", "Usp_Qrcode_LOAD_PHIEU_DOCQR2405",
        "Usp_Qrcode_Take_Lot2405", "Usp_Qrcode_Take_LotYMVN2405", "sp_GetCurrentStockStatus"
    };

    private static string Read(string name)
    {
        var path = Path.Combine(AppContext.BaseDirectory, name);
        Assert.True(File.Exists(path), "Linked source fixture missing: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void SqlIntegrationProgram_ExplicitlyRetiresLegacyDeliveryAcceptance()
    {
        var program = Read("SqlIntegrationProgram.source.cs");
        Assert.Contains("legacy StockTP / Usp_Qrcode delivery acceptance is retired", program, StringComparison.Ordinal);
        Assert.DoesNotContain("VerifyDeliveryProcedureReadinessAsync", program, StringComparison.Ordinal);
    }

    [Fact]
    public void DeployStep_DeploysEveryPreflightProcedure()
    {
        var workflow = Read("pctp-qc-tests.workflow.yml");
        var deployStep = DeployLoop(workflow);
        foreach (var name in PreflightProcedures)
            Assert.True(deployStep.Contains(name + ".sql", StringComparison.Ordinal), "Disposable schema deployment omits " + name + ".sql.");
    }

    [Fact]
    public void ProceduresThatSelectDb57_AreDeployedFromUseFreeCopies()
    {
        // Scripts that begin with USE [B7R2_FCC] must never be deployed raw: they would leave PCTP_QC_CI.
        var workflow = Read("pctp-qc-tests.workflow.yml");
        foreach (var name in new[] { "Usp_Qrcode_Take_Lot2405", "Usp_Qrcode_Take_LotYMVN2405" })
        {
            var sql = Read(name + ".source.sql");
            if (sql.Contains("USE [B7R2_FCC]", StringComparison.OrdinalIgnoreCase))
            {
                Assert.DoesNotContain("SQL/" + name + ".sql", DeployLoop(workflow));
                Assert.Contains("RUNNER_TEMP/deploy/" + name + ".sql", DeployLoop(workflow));
            }
        }
    }

    private static string DeployLoop(string workflow)
    {
        var start = workflow.IndexOf("Deploy DB57-derived schema to disposable database", StringComparison.Ordinal);
        Assert.True(start >= 0, "Deploy step not found in workflow.");
        var end = workflow.IndexOf("      - name:", start + 1, StringComparison.Ordinal);
        if (end < 0) end = workflow.Length;
        return workflow.Substring(start, end - start);
    }
}

/// <summary>Source contract for the versioned YMVN LOT-merge procedure (B0-01 / WMS_YMVN_SQL_KEY_INVENTORY.md).</summary>
public sealed class YmvnTakeLotProcedureContractTests
{
    [Fact]
    public void TakeLotYmvn2405_DoesNotChangeSchemaAtRuntime()
    {
        var path = System.IO.Path.Combine(AppContext.BaseDirectory, "Usp_Qrcode_Take_LotYMVN2405.source.sql");
        Assert.True(System.IO.File.Exists(path), "Linked source fixture missing: " + path);
        var sql = System.IO.File.ReadAllText(path);
        Assert.DoesNotContain("ALTER TABLE", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("ALTER COLUMN", sql, StringComparison.OrdinalIgnoreCase);
    }
}
