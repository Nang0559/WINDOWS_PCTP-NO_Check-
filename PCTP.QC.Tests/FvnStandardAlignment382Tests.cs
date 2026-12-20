using System;
using System.IO;
using Xunit;

/// <summary>Hợp đồng dạng văn bản cho migration 382 và cổng HandlingUnitOperationService theo UNIFIED_LABEL_STANDARD (không thay cho test trên SQL Server).</summary>
public sealed class FvnStandardAlignment382Tests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void Migration_382_widens_qr_locks_plans_and_drops_the_multi_lot_mode()
    {
        string sql = Read("382_MES_FvnStandardAlignmentLotPlanAndMultiLot.sql");
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("ALTER COLUMN QrPayload nvarchar(850)", sql, StringComparison.Ordinal);
        Assert.Contains("@QrPayload nvarchar(850)", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("nvarchar(120)", sql.Substring(sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_LotPlan_CheckScan", StringComparison.Ordinal), 200), StringComparison.Ordinal);
        Assert.Contains("sp_getapplock", sql, StringComparison.Ordinal);
        Assert.Contains("p.PlanStatus IN('PLANNED','COMPLETE')", sql, StringComparison.Ordinal);
        Assert.Contains("CK_FVN_HUFeatureFlag_MultiLotAlways", sql, StringComparison.Ordinal);
        Assert.Contains("DROP PROCEDURE MES.usp_FVN_HandlingUnit_SetMultiLotMode", sql, StringComparison.Ordinal);
        Assert.Contains("vw_FVN_LotLabelLedger", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("MergedLotCode=@", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Gateway_issues_v3_labels_in_csharp_and_never_reads_legacy_prefix_state()
    {
        string cs = Read("HandlingUnitOperationService.source.cs");
        Assert.Contains("FvnLabelIssuer.Issue(", cs, StringComparison.Ordinal);
        Assert.Contains("SqlLabelIdAllocator", cs, StringComparison.Ordinal);
        Assert.Contains("AttachLotIdentity", cs, StringComparison.Ordinal);
        Assert.DoesNotContain("FVN_QrPrefix", cs, StringComparison.Ordinal);
        Assert.DoesNotContain("MULTILOT_HU_MODE", cs, StringComparison.Ordinal);
        Assert.DoesNotContain("Phase1", cs, StringComparison.Ordinal);
    }
}
