using System;
using System.IO;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.XuLyHangLoi.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Điều kiện hoàn tất phiếu NG linh kiện, badge node NG trên sơ đồ Điều hành, và guard nguồn cho migration 193 / form.</summary>
public sealed class ComponentNgFlowTests
{
    private static string Source(string name)
    {
        string path = Path.Combine(AppContext.BaseDirectory, name);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    private static ComponentReplacementInfo Info(int lines = 1, int pending = 0, string request = null, string status = null)
    {
        return new ComponentReplacementInfo { NgReturnId = 1, NgReturnNo = "NG20261205-00001", LineCount = lines, PendingLineCount = pending, RequestNo = request, RequestStatus = status };
    }

    // ---------------------------------------------------------------- ComponentNgCompletionPolicy
    [Fact]
    public void CannotCompleteWithoutNgReturnRecord()
    {
        Assert.NotNull(ComponentNgCompletionPolicy.CheckCanComplete(null, false));
    }

    [Fact]
    public void CannotCompleteWhenMigration193IsMissing()
    {
        Assert.Contains("migration 193", ComponentNgCompletionPolicy.CheckCanComplete(Info(lines: -1, pending: -1), false));
    }

    [Fact]
    public void CannotCompleteWithoutAnyNgLine()
    {
        Assert.NotNull(ComponentNgCompletionPolicy.CheckCanComplete(Info(lines: 0), false));
    }

    [Fact]
    public void CannotCompleteWhileLinesAreStillInQuarantine()
    {
        string why = ComponentNgCompletionPolicy.CheckCanComplete(Info(lines: 2, pending: 1), false);
        Assert.NotNull(why);
        Assert.Contains("1 dòng", why);
    }

    [Theory]
    [InlineData("REQUESTED")]
    [InlineData("PARTIAL")]
    public void CannotCompleteWhileReplacementIsNotFullyIssued(string status)
    {
        Assert.NotNull(ComponentNgCompletionPolicy.CheckCanComplete(Info(request: "RQ1", status: status), false));
        Assert.NotNull(ComponentNgCompletionPolicy.CheckCanComplete(Info(request: "RQ1", status: status), true));
    }

    [Fact]
    public void CanCompleteReturnOrScrapOnlyTicketWithoutReplacement()
    {
        Assert.Null(ComponentNgCompletionPolicy.CheckCanComplete(Info(), false));
    }

    [Fact]
    public void CanCompleteWhenReplacementIssued()
    {
        Assert.Null(ComponentNgCompletionPolicy.CheckCanComplete(Info(request: "RQ1", status: "ISSUED"), true));
    }

    [Fact]
    public void ChiGiaoBuNeedsAnActiveReplacement()
    {
        Assert.NotNull(ComponentNgCompletionPolicy.CheckCanComplete(Info(), true));
        Assert.NotNull(ComponentNgCompletionPolicy.CheckCanComplete(Info(request: "RQ1", status: "CANCELLED"), true));
    }

    [Fact]
    public void CancelledReplacementDoesNotBlockATicketThatNeedsNone()
    {
        Assert.Null(ComponentNgCompletionPolicy.CheckCanComplete(Info(request: "RQ1", status: "CANCELLED"), false));
    }

    // ---------------------------------------------------------------- ComponentNgFlowBadge
    [Fact]
    public void BadgeIsEmptyWhenThereAreNoOpenTickets()
    {
        var b = ComponentNgFlowBadge.Evaluate(null);
        Assert.Equal(ComponentNgBadgeLevel.None, b.Level);
        Assert.Equal(string.Empty, b.Text);
    }

    [Fact]
    public void BadgeIsAlertWithPendingQuarantineLines()
    {
        var b = ComponentNgFlowBadge.Evaluate(new[]
        {
            new ComponentNgTicketState { LineCount = 3, PendingLineCount = 2 },
            new ComponentNgTicketState { LineCount = 1, PendingLineCount = 1, ReplacementStatus = "REQUESTED" }
        });
        Assert.Equal(ComponentNgBadgeLevel.Alert, b.Level);
        Assert.Equal("3", b.Text);
    }

    [Fact]
    public void BadgeIsWarnWhenOnlyWaitingForWarehouseOrEmptyTicket()
    {
        var waiting = ComponentNgFlowBadge.Evaluate(new[] { new ComponentNgTicketState { LineCount = 1, ReplacementStatus = "PARTIAL" } });
        Assert.Equal(ComponentNgBadgeLevel.Warn, waiting.Level);
        var empty = ComponentNgFlowBadge.Evaluate(new[] { new ComponentNgTicketState { LineCount = 0 } });
        Assert.Equal(ComponentNgBadgeLevel.Warn, empty.Level);
    }

    [Fact]
    public void BadgeIsInfoForOpenTicketsWithNothingPending()
    {
        var b = ComponentNgFlowBadge.Evaluate(new[] { new ComponentNgTicketState { LineCount = 1, ReplacementStatus = "ISSUED" } });
        Assert.Equal(ComponentNgBadgeLevel.Info, b.Level);
        Assert.Equal("1", b.Text);
    }

    [Fact]
    public void BadgeTextIsCappedAtNinePlus()
    {
        var b = ComponentNgFlowBadge.Evaluate(new[] { new ComponentNgTicketState { LineCount = 12, PendingLineCount = 12 } });
        Assert.Equal("9+", b.Text);
    }

    // ---------------------------------------------------------------- source guards
    [Fact]
    public void FlowMapNodeKeyDoesNotCollideWithTheNgQuantityPill()
    {
        string map = Source("MesProductionFlowMapControl.source.cs");
        Assert.Contains("AddNode(\"ngreturn\"", map);
        Assert.DoesNotContain("AddNode(\"ng\"", map);
        string form = Source("FormDieuHanhSanXuat.source.cs");
        Assert.Contains("case \"ngreturn\":", form);
        Assert.DoesNotContain("SetNode(\"ng\"", form);
    }

    [Fact]
    public void ControlTowerFormWiresNodeAlertsAndNgContext()
    {
        string form = Source("FormDieuHanhSanXuat.source.cs");
        Assert.Contains("SetNodeAlert(\"ngreturn\"", form);
        Assert.Contains("_flowMap.SetNodeAlert(key,", form);
        Assert.Contains("ComponentNgFlowBadge.Evaluate(", form);
        Assert.Contains("new FormComponentNgReturnConsole(site, planLineId, null, orderCtx, lotCtx)", form);
        Assert.Contains("TryAutoCloseReplacements();", form);
        // ApplyOrderState không được tự gọi RefreshNgBadge (tránh vòng lặp): chỉ RefreshNgBadge gọi ApplyOrderState.
        int apply = form.IndexOf("private void ApplyOrderState()", StringComparison.Ordinal);
        int stepper = form.IndexOf("private void UpdateStepper(", StringComparison.Ordinal);
        Assert.True(apply > 0 && stepper > apply);
        Assert.DoesNotContain("RefreshNgBadge();", form.Substring(apply, stepper - apply));
    }

    [Fact]
    public void ConsoleListsOpenTicketsOfTheOrderAndOpensWithContext()
    {
        string console = Source("FormComponentNgReturnConsole.source.cs");
        Assert.Contains("_service.ListByContext(", console);
        Assert.Contains("_service.Open(site,ticket,_planLineId,_orderId,_lotId,_reason.Text)", console);
    }

    [Fact]
    public void QtChungServiceChecksMesBeforeCompletingComponentNgTickets()
    {
        string svc = Source("QTChungService.source.cs");
        Assert.Contains("ComponentNgCompletionPolicy.CheckCanComplete(ngInfo, phieu.HuongXuLy == HuongXuLyBatThuong.ChiGiaoBu)", svc);
        Assert.Contains("ComponentNgCompletionPolicy.CheckCanComplete(info, true)", svc);
    }

    [Fact]
    public void Migration193AddsContextListAndAutoClose()
    {
        string sql = Source("193_migration.source.sql");
        Assert.Contains("ADD ProductionOrderId bigint NULL", sql);
        Assert.Contains("usp_FVN_ComponentNgReturn_ListByContext", sql);
        Assert.Contains("usp_FVN_ComponentReplacement_AutoCloseDepleted", sql);
        Assert.Contains("wb.WipRemainingQty > 0", sql);
        Assert.Contains("MigrationVersion = '192'", sql);
        Assert.DoesNotContain("SlotLot", TestSourceText.SqlCode(sql));
        Assert.DoesNotContain("STOCKTP", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
    }
}
