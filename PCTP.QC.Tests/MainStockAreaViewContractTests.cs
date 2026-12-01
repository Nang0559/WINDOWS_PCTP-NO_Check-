using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Bản đồ kho: A0 hiển thị riêng theo khu vực, số liệu dashboard theo khu vực đang chọn, bố cục không dùng toạ độ cố định.</summary>
public sealed class MainStockAreaViewContractTests
{
    private static string Read(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Dashboard_rack_and_a0_totals_follow_the_selected_area_and_a0_name_of_that_area()
    {
        var repo = Read("NhapKhoDashboardRepository.source.cs");
        Assert.Contains("public int GetTongTonRackThat(string areaCode)", repo);
        Assert.Contains("public int GetTongTonKhoTam(string areaCode)", repo);
        Assert.Contains("BulkImportConfig.WarehouseNameForArea(area)", repo);
        Assert.Contains("w.AreaCode = @Area", repo);
        Assert.DoesNotContain("AreaCode IS NULL", repo);

        var ui = Read("MainStockSV.Dashboard.source.cs");
        Assert.Contains("GetTongTonRackThat(area)", ui);
        Assert.Contains("GetTongTonKhoTam(area)", ui);
        // STOCKTP / reconciliation are finished-goods figures: shown for FG only
        Assert.Contains("_chipStockTp.Visible = isFg", ui);
        Assert.Contains("_chipLech.Visible = isFg", ui);
    }

    [Fact]
    public void Canvas_puts_a0_first_as_a_card_and_reports_a_missing_a0_instead_of_hiding_it()
    {
        var cs = Read("MainStockSV.Canvas.source.cs");
        Assert.Contains("OrderBy(r => IsBulkRack(r) ? 0 : 1)", cs);
        Assert.Contains("IsBulk = IsBulkRack(rackInfo)", cs);
        Assert.Contains("_a0MissingMessage", cs);
        Assert.Contains("A0 · kho ảo, không cần Slot vật lý", cs);
        // a Rack header must never be scrolled out of view when the content fits the panel
        Assert.Contains("AutoScrollPosition = new Point(0, 0)", cs);
        // no area permission is an explicit message, not a blank screen
        Assert.Contains("chưa được cấp quyền khu vực (AREA)", cs);
    }

    [Fact]
    public void Area_selector_is_docked_next_to_the_toolbar_buttons_not_placed_by_pixel_coordinates()
    {
        var cs = Read("MainStockSV.Search.source.cs");
        Assert.Contains("Dock = DockStyle.Left", cs);
        Assert.Contains("panelTop.Controls.SetChildIndex(host, 0)", cs);
        Assert.DoesNotContain("Location = new System.Drawing.Point(590, 9)", cs);
        Assert.DoesNotContain("Location = new System.Drawing.Point(532, 17)", cs);
    }

    [Fact]
    public void Canvas_is_docked_last_so_the_toolbar_never_covers_the_legend_and_rack_headers()
    {
        var ui = Read("MainStockSV.Dashboard.source.cs");
        Assert.Contains("private void ArrangeDockOrder()", ui);
        // Fill (canvas) at index 0 = processed last; edges above it
        Assert.Contains("Controls.SetChildIndex(pnlMain, 0);", ui);
        Assert.DoesNotContain("panelTop.BringToFront();", ui);
        // KPI chips are sized to their text (long A0 warehouse names are not cut)
        Assert.Contains("FitChip(_lblDashTongA0);", ui);
    }
}
