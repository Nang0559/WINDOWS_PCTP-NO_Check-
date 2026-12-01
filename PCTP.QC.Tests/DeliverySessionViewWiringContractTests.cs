using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliverySessionViewWiringContractTests
{
    [Fact]
    public void Presenter_maps_session_read_model_and_sets_grid_read_only()
    {
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuPresenter.session-view.source.cs"));
        Assert.Contains("SessionViewGridMapper.Map(data)", source);
        Assert.Contains("SetDeliverySessionViewReadOnly(true)", source);
        Assert.Contains("SetupDeliverySessionViewButtons()", source);
        Assert.Contains("if (!sessionView)", source);
    }

    [Fact]
    public void Profile_hardening_uses_active_inner_join_and_denies_audit_alter()
    {
        string sql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "144_MES_DeliveryProfileActiveViewAndAuditPermission.sql"));
        Assert.Contains("INNER JOIN MES.FVN_DeliveryCustomerProfile", sql);
        Assert.Contains("WHERE p.IsActive=1", sql);
        Assert.Contains("DENY ALTER ON OBJECT::MES.FVN_DeliveryCustomerProfileAudit TO public", sql);
        string profileSql = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "142_MES_TypedDeliveryCustomerProfile.sql"));
        Assert.Contains("PRIMARY KEY(SiteCode,CustomerNo,DeliveryMode,OrderSource)", profileSql);
        Assert.Contains("@OrderSource varchar(20)", profileSql);
        Assert.Contains("MES.vFVN_DeliveryCustomerProfile_Active", profileSql);
    }

    [Fact]
    public void Legacy_grid_checks_guard_missing_LOT_and_STATUS_columns()
    {
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "PhieuService.session-view.source.cs"));
        Assert.Contains("!donHang.Columns.Contains(\"LOT\")", source);
        Assert.Contains("!donHang.Columns.Contains(\"STATUS\")", source);
        Assert.Contains("!donHang.Columns.Contains(\"LOT\")) return false", source);
    }
}
