using System;
using System.IO;
using Xunit;

public class WarehouseRackAreaContractTests
{
    private static string Read(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));
    private static string Migration() => Read("249_MES_WarehouseRackAreaInheritance.sql");

    [Fact]
    public void Migration249_CascadesTheKhoAreaToItsSlotsAndKeepsTheStockGuard()
    {
        string sql = Migration();
        Assert.Contains("MigrationVersion = '248'", sql);
        Assert.Contains("VALUES ('249'", sql);
        int setAreaCode = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Warehouse_SetAreaCode", StringComparison.Ordinal);
        Assert.True(setAreaCode > 0);
        string proc = sql.Substring(setAreaCode);
        Assert.True(proc.IndexOf("UPDATE dbo.FVN_Warehouse SET AreaCode", StringComparison.Ordinal) < proc.IndexOf("EXEC MES.usp_FVN_Warehouse_SetArea ", StringComparison.Ordinal));
        Assert.Contains("EXEC MES.usp_FVN_Warehouse_EnsureA0Rack", proc);
        Assert.Contains("THROW 57937", proc);   // system A0 Kho keep their fixed area
        Assert.DoesNotContain("DELETE FROM dbo.FVN_InventoryAreaSlot", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Migration249_NewSlotInheritsAreaAndLocationWithoutOverwritingRows()
    {
        string sql = Migration();
        int trg = sql.IndexOf("CREATE TRIGGER dbo.TR_FVN_Slot_InheritWarehouseAreaLocation", StringComparison.Ordinal);
        Assert.True(trg > 0);
        string trigger = sql.Substring(trg, sql.IndexOf("/* ----", trg, StringComparison.Ordinal) - trg);
        Assert.Contains("AFTER INSERT", trigger);
        Assert.Contains("INSERT dbo.FVN_InventoryAreaSlot", trigger);
        Assert.Contains("INSERT dbo.FVN_SlotMesLocation", trigger);
        Assert.Equal(2, CountOf(trigger, "NOT EXISTS"));
        Assert.DoesNotContain("UPDATE", trigger);
        Assert.DoesNotContain("DELETE", trigger);
    }

    [Fact]
    public void Migration249_A0RackIsForRealKhoOnlyAndIdempotent()
    {
        string sql = Migration();
        int a = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_Warehouse_EnsureA0Rack", StringComparison.Ordinal);
        string proc = sql.Substring(a, sql.IndexOf("CREATE TRIGGER", a, StringComparison.Ordinal) - a);
        Assert.Contains("N'A0'", proc);
        Assert.Contains("NOT IN (N'KHO_AO_PART', N'KHO_AO_WIP', N'KHO_AO_NHAP_LOAT')", proc);
        Assert.Contains("NOT EXISTS (SELECT 1 FROM dbo.FVN_Rack", proc);
        Assert.Contains("NOT EXISTS (SELECT 1 FROM dbo.FVN_Slot", proc);
    }

    [Fact]
    public void Migration249_StatusViewIsPerRackAndNeverPerSlot()
    {
        string sql = Migration();
        int v = sql.IndexOf("ALTER VIEW MES.vw_FVN_WarehouseRackAreaStatus", StringComparison.Ordinal);
        string view = sql.Substring(v, sql.IndexOf("/* ----", v, StringComparison.Ordinal) - v);
        Assert.Contains("LEFT JOIN dbo.FVN_Rack AS r", view);
        Assert.Contains("COUNT(*) AS SlotCount", view);
        foreach (string status in new[] { "WAREHOUSE_NO_AREA", "NO_RACK", "SLOT_AREA_MISSING", "NO_IFS_MAP", "NO_WH_LOCATION", "LOCATION_NOT_SYNCED", "READY" })
            Assert.Contains("'" + status + "'", view);
        Assert.DoesNotContain("s.SlotId AS SlotId", view);
    }

    [Fact]
    public void Screen_WorksAtKhoAndRackLevelThroughTheKhoProcedures()
    {
        string repo = Read("WarehouseRackAreaRepository.source.cs");
        Assert.Contains("MES.vw_FVN_WarehouseRackAreaStatus", repo);
        Assert.Contains("MES.usp_FVN_Warehouse_SetAreaCode", repo);
        Assert.Contains("MES.usp_FVN_Warehouse_EnsureA0Rack", repo);
        Assert.Contains("MES.usp_FVN_Warehouse_SyncSlotLocations", repo);
        Assert.Contains("DemandActionAndScope(SlotMesLocationRepository.FunctionCode, \"EDIT\", \"SITE\", site, site)", repo);
        Assert.DoesNotContain("usp_FVN_SlotMesLocation_Assign", repo);

        string form = Read("FormWarehouseRackArea.source.cs");
        Assert.Contains("GroupIndex", form);
        Assert.Contains("AssignWarehouseArea", form);
        Assert.Contains("new FormSlotMesLocation(_site)", form);   // per-Slot screen stays reachable as detail
        Assert.Contains("FormWarehouseIfsMap", form);
        Assert.Contains("Summarize(ids, before, after, dlg.AreaCode)", form);   // the result of an assignment is always shown, never only a status line
        Assert.Contains("XtraMessageBox.Show(this, sb.ToString(), caption, MessageBoxButtons.OK, failures.Count == 0", form);
        Assert.DoesNotContain("\"SlotId\"", form);
    }

    private static int CountOf(string text, string value)
    {
        int count = 0, i = 0;
        while ((i = text.IndexOf(value, i, StringComparison.Ordinal)) >= 0) { count++; i += value.Length; }
        return count;
    }
}
