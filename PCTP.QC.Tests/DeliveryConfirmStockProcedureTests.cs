using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryConfirmStockProcedureTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration119_posts_only_through_the_mes_adapter_and_slot_projection_procedure()
    {
        string sql = Read("119_MES_DeliveryConfirmStock.source.sql");
        Assert.Contains("EXEC dbo.usp_FVN_PCTP_PostStockMovement", sql);
        Assert.Contains("@MovementType='ISSUE'", sql);
        Assert.Contains("EXEC dbo.usp_FVN_Slot_SaveLots", sql);
        Assert.DoesNotContain("UPDATE dbo.FVN_STOCKTP", sql);
        Assert.DoesNotContain("UPDATE dbo.FVN_SlotLot", sql);
        Assert.DoesNotContain("SLCONLAI", sql.Substring(sql.IndexOf("ALTER PROCEDURE dbo.usp_FVN_Delivery_ConfirmStock", StringComparison.Ordinal)));
    }

    [Fact]
    public void Migration119_keys_everything_by_the_actual_factory_part_and_stops_on_plan_problems()
    {
        string sql = Read("119_MES_DeliveryConfirmStock.source.sql");
        Assert.Contains("INSERT #Plan EXEC dbo.usp_FVN_Delivery_ConfirmStockPlan", sql);
        Assert.Contains("PlanStatus NOT IN ('OK','FIFO_EXCEPTION')", sql);
        Assert.Contains("@AllowFifoException=0", sql);
        Assert.Contains("PartNo,MaterialLotId,CustomerCode", sql);
        Assert.Contains("s.MAHANG,s.MAHANG,s.CatalogNo", sql);   // MAHANG and CustomerPartNo keep the customer code
        Assert.DoesNotContain("MES.usp_FVN_DeliveryLot_Resolve", sql);
    }

    [Fact]
    public void Migration119_is_idempotent_and_archives_qr_before_removing_it()
    {
        string sql = Read("119_MES_DeliveryConfirmStock.source.sql");
        Assert.Contains("ALREADY_CONFIRMED", sql);
        Assert.Contains("sp_getapplock", sql);
        Assert.Contains("usp_FVN_DeliveryCommandQr_Claim", sql);
        int archive = sql.IndexOf("INSERT dbo.FVN_DeliveryQrArchive", StringComparison.Ordinal);
        int delete = sql.IndexOf("DELETE q FROM dbo.FVN_DocQrCode q", StringComparison.Ordinal);
        Assert.True(archive > 0 && delete > archive);
        Assert.Contains("FVN_DeliveryStockPosting", sql);
    }

    [Fact]
    public void Migration119_repairs_the_missing_tmpline_column_used_by_stage_order()
    {
        string sql = Read("119_MES_DeliveryConfirmStock.source.sql");
        Assert.Contains("ADD GIOGIAOFCC", sql);
        string stage = Read("114_MES_DeliveryOrderShortageAndMergeLot.source.sql");
        Assert.Contains("GIOGIAOFCC", stage);
    }

    [Fact]
    public void Migration119_closes_wait_to_deliver_with_history_and_blocks_double_issue_of_picked_lots()
    {
        string sql = Read("119_MES_DeliveryConfirmStock.source.sql");
        Assert.Contains("THROW 52217", sql);
        Assert.Contains("h.InventoryTransactionId IS NOT NULL OR h.NgayXuatKho IS NOT NULL", sql);
        Assert.Contains("UPDATE h SET TrangThai=N'DaGiao'", sql);
        Assert.Contains("EXPORT_CONFIRMED_HVN", sql);
        Assert.Contains("INSERT dbo.FVN_StockHistory", sql);
        Assert.True(sql.IndexOf("EXEC dbo.usp_FVN_Slot_SaveLots", StringComparison.Ordinal)
                    < sql.IndexOf("UPDATE h SET TrangThai=N'DaGiao'", StringComparison.Ordinal));
    }
}
