using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract guards cho migration 096: mỗi Kho một vùng + một Location IFS, mọi chỗ nối tồn (balance có Location, không có Slot)
/// đi qua MES.vw_FVN_LocationArea (một dòng / Location) nên tồn không bị nhân theo số Slot.
/// </summary>
public sealed class OneAreaOneLocationPerWarehouseContractTests
{
    private static string Read(string relative) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, relative)).Replace("\r\n", "\n");
    private static string Migration() => Read("096_MES_OneAreaOneLocationPerWarehouse.sql");

    private static string Block(string sql, string header)
    {
        var start = sql.IndexOf(header, StringComparison.Ordinal);
        Assert.True(start >= 0, header);
        var rest = sql.Substring(start);
        var end = rest.IndexOf("\nGO", StringComparison.Ordinal);
        return end < 0 ? rest : rest.Substring(0, end);
    }

    [Fact]
    public void Migration_follows_086_registers_itself_and_does_not_drop_or_truncate()
    {
        var sql = Migration();
        Assert.Contains("MigrationVersion = '086'", sql);
        Assert.Contains("VALUES ('096'", sql);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DROP TABLE", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DROP PROCEDURE", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("TRUNCATE", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void A_location_belongs_to_one_kho_and_preflight_stops_before_changing_anything()
    {
        var sql = Migration();
        Assert.Contains("THROW 57894", sql);
        Assert.True(sql.IndexOf("THROW 57894", StringComparison.Ordinal) < sql.IndexOf("CREATE UNIQUE INDEX UX_FVN_Warehouse_IfsLocation", StringComparison.Ordinal));
        Assert.Contains("(SiteCode, IfsLocationNo)", sql);
        Assert.Contains("WHERE IsActive = 1 AND IfsLocationNo IS NOT NULL", sql);
        Assert.Contains("THROW 57892", Block(sql, "ALTER PROCEDURE MES.usp_FVN_Warehouse_SetLocation"));
    }

    [Fact]
    public void Resolver_returns_one_row_per_location()
    {
        var view = Block(Migration(), "ALTER VIEW MES.vw_FVN_LocationArea");
        Assert.Contains("GROUP BY sm.SiteCode, sm.LocationNo", view);
        Assert.Contains("COUNT(DISTINCT ar.AreaCode)", view);
        Assert.Contains("RepresentativeSlotId", view);
    }

    [Fact]
    public void One_area_per_kho_is_enforced_when_a_slot_is_assigned_or_created_and_an_area_with_stock_cannot_be_relabelled()
    {
        var sql = Migration();
        Assert.Contains("THROW 57897", Block(sql, "ALTER PROCEDURE MES.usp_FVN_SlotMesLocation_Assign"));
        var setArea = Block(sql, "ALTER PROCEDURE MES.usp_FVN_Warehouse_SetArea");
        Assert.Contains("THROW 57896", setArea);
        Assert.Contains("MES.FVN_InventoryBalance", setArea);
        Assert.Contains("FVN_InventoryAreaSlot", Block(sql, "ALTER TRIGGER dbo.TR_FVN_Slot_InheritWarehouseLocation"));
    }

    [Fact]
    public void Stock_consumers_no_longer_join_balance_to_the_slot_rows()
    {
        var sql = Migration();
        foreach (var header in new[]
        {
            "ALTER PROCEDURE MES.usp_FVN_GenerateComponentDemand\n",
            "ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Grid",
            "ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Summary",
        })
        {
            var block = Block(sql, header);
            Assert.Contains("MES.vw_FVN_LocationArea", block);
            Assert.DoesNotContain("JOIN dbo.FVN_SlotMesLocation", block);
            Assert.DoesNotContain("JOIN dbo.FVN_InventoryAreaSlot", block);
        }
        var v2 = Block(sql, "IF OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2'");
        Assert.Contains("LIKE N'%SourceAreaCode%'", v2);   // only the 034 definition is patched; the 038 wrapper stays
        Assert.Contains("MES.vw_FVN_LocationArea", v2);
        Assert.Contains("AND la.AreaCount=1 AND la.AreaCode='PART'", Block(sql, "ALTER PROCEDURE MES.usp_FVN_GenerateComponentDemand\n"));
    }

    [Fact]
    public void Component_flow_counts_wip_stock_posted_by_the_part_to_wip_move()
    {
        var grid = Block(Migration(), "ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Grid");
        Assert.Contains("la.AreaCode = 'WIP'", grid);
        Assert.Contains("b.StockState IN ('AVAILABLE', 'WIP')", grid);
    }

    [Fact]
    public void Slot_inventory_view_shows_each_stock_row_once_and_keeps_its_columns()
    {
        var view = Block(Migration(), "ALTER VIEW dbo.vFVN_PCTP_SlotInventory");
        Assert.Contains("ROW_NUMBER() OVER (PARTITION BY m.SiteCode, m.LocationNo", view);
        Assert.Contains("s.IsActive AS SlotIsActive", view);
        Assert.Contains("MIN(v.WarehouseName) AS LocationText", Block(Migration(), "ALTER PROCEDURE MES.usp_FVN_FgFlow_Grid"));
    }

    [Fact]
    public void Slot_save_compares_the_whole_location_and_locks_per_location()
    {
        var save = Block(Migration(), "ALTER PROCEDURE dbo.usp_FVN_Slot_SaveLots");
        Assert.Contains("@OtherSlots", save);
        Assert.Contains("sl.SlotId<>@SlotId", save);
        Assert.Contains("N':' + @LocationNo", save);
        Assert.Contains("THROW 51917", save);
    }

    [Fact]
    public void Lot_by_location_views_read_the_balance_once_per_row_and_split_part_wip_fg()
    {
        var sql = Migration();
        var loc = Block(sql, "ALTER VIEW MES.vw_FVN_LotLocationStock");
        Assert.Contains("FROM MES.FVN_InventoryBalance AS b", loc);
        Assert.Contains("LEFT JOIN MES.vw_FVN_LocationArea AS la", loc);
        Assert.DoesNotContain("FVN_SlotMesLocation", loc);
        var area = Block(sql, "ALTER VIEW MES.vw_FVN_LotAreaStock");
        Assert.Contains("PartOnHandQty", area);
        Assert.Contains("WipOnHandQty", area);
        Assert.Contains("FgOnHandQty", area);
        Assert.Contains("TotalOnHandQty", area);
    }

    [Fact]
    public void Component_lot_and_stock_screens_do_not_join_stock_to_every_slot()
    {
        foreach (var path in new[] { "PCTP/Modules/KhoLinhKien/ComponentStockFilter.cs", "PCTP/Modules/MesPlanning/ComponentDemandRepository.cs" })
        {
            var cs = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "src-" + Path.GetFileName(path))).Replace("\r\n", "\n");
            Assert.Contains("MES.vw_FVN_LocationArea", cs);
            Assert.DoesNotContain("JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode = s.SiteCode", cs);
        }
    }
}
