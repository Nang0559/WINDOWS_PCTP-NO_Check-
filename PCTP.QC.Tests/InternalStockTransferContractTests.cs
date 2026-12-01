using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class InternalStockTransferContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Transfer_UsesOneTransactionToReduceSlotAndStockAndIncreaseInternalBalance()
    {
        var source = Read("InternalTransferRepository.source.cs");
        var start = source.IndexOf("public TransferResult ExecuteTransfer(", StringComparison.Ordinal);
        var end = source.IndexOf("public DataTable GetInternalStock(", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        var method = source.Substring(start, end - start);

        var begin = method.IndexOf("uow.Begin()", StringComparison.Ordinal);
        var export = method.IndexOf("movement.Export(", StringComparison.Ordinal);
        var internalIncrease = method.IndexOf("IncreaseDestinationStock(", StringComparison.Ordinal);
        var history = method.IndexOf("history.SaveHistory(", StringComparison.Ordinal);
        var commit = method.IndexOf("uow.Commit()", StringComparison.Ordinal);
        Assert.True(begin >= 0 && begin < export && export < internalIncrease && internalIncrease < history && history < commit);
        Assert.Contains("ReferenceType = \"INTERNAL_TRANSFER\"", method, StringComparison.Ordinal);
        Assert.Contains("uow.Rollback()", method, StringComparison.Ordinal);
        Assert.DoesNotContain("PhieuGiao", method, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Recall_ConsumesInternalBalanceAndReceivesIntoSlotAndStockInSameTransaction()
    {
        var source = Read("InternalTransferRecallRepository.source.cs");
        var start = source.IndexOf("public ReturnResult ExecuteReturn(", StringComparison.Ordinal);
        var end = source.IndexOf("private void RefreshSlotHeader(", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        var method = source.Substring(start, end - start);

        var begin = method.IndexOf("uow.Begin()", StringComparison.Ordinal);
        var lockTransfer = method.IndexOf("PCTP_InternalTransfer WITH (UPDLOCK, HOLDLOCK)", StringComparison.Ordinal);
        var consumeInternal = method.IndexOf("UPDATE PCTP_InternalStock", StringComparison.Ordinal);
        var receive = method.IndexOf("movement.Receive(", StringComparison.Ordinal);
        var history = method.IndexOf("history.SaveHistory(", StringComparison.Ordinal);
        var commit = method.IndexOf("uow.Commit()", StringComparison.Ordinal);
        Assert.True(begin >= 0 && begin < lockTransfer && lockTransfer < consumeInternal &&
                    consumeInternal < receive && receive < history && history < commit);
        Assert.Contains("ReferenceType = \"INTERNAL_RETURN\"", method, StringComparison.Ordinal);
        Assert.Contains("quantity > transferred - returned", method, StringComparison.Ordinal);
        Assert.Contains("slotService.LockSlotForUpdate(targetSlotId)", method, StringComparison.Ordinal);
        Assert.Contains("uow.Rollback()", method, StringComparison.Ordinal);
    }

    [Fact]
    public void NewForms_UseDevExpressControlsAndDoNotIntroduceWinFormsDataGridView()
    {
        var transfer = Read("FormChuyenHangNoiBo.source.cs");
        var recall = Read("FormThuHoiHangNoiBo.source.cs");
        foreach (var form in new[] { transfer, recall })
        {
            Assert.Contains("XtraForm", form, StringComparison.Ordinal);
            Assert.Contains("GridControl", form, StringComparison.Ordinal);
            Assert.Contains("GridView", form, StringComparison.Ordinal);
            Assert.Contains("SimpleButton", form, StringComparison.Ordinal);
            Assert.DoesNotContain("DataGridView", form, StringComparison.Ordinal);
        }
        Assert.Contains("LookUpEdit", recall, StringComparison.Ordinal);
        Assert.Contains("SpinEdit", recall, StringComparison.Ordinal);
    }

    [Fact]
    public void Shell_ExposesTransferAndRecallUnderDedicatedMenuGroup()
    {
        var menu = Read("Main_APP.Menu.internal-transfer.source.cs");
        Assert.Contains("Text = \"Điều chuyển nội bộ\"", menu, StringComparison.Ordinal);
        Assert.Contains("menuChuyenHangNoiBo", menu, StringComparison.Ordinal);
        Assert.Contains("menuThuHoiHangNoiBo", menu, StringComparison.Ordinal);
        Assert.Contains("OpenThuHoiHangNoiBo", menu, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration_CreatesRecallLedgerWithUniqueRequestAndOriginalTransferReference()
    {
        var sql = Read("PCTP_InternalTransfer.source.sql");
        Assert.Contains("CREATE TABLE dbo.PCTP_InternalReturn", sql, StringComparison.Ordinal);
        Assert.Contains("RequestKey uniqueidentifier NOT NULL", sql, StringComparison.Ordinal);
        Assert.Contains("UX_PCTP_InternalReturn_RequestKey", sql, StringComparison.Ordinal);
        Assert.Contains("FK_PCTP_InternalReturn_Transfer", sql, StringComparison.Ordinal);
        Assert.Contains("TargetSlotId int NOT NULL", sql, StringComparison.Ordinal);
        Assert.Contains("Quantity int NOT NULL", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Transfer_UsesStandardWarehouseInsideOneSiteAndArea_NotFreeText()
    {
        var source = Read("InternalTransferRepository.source.cs");
        var start = source.IndexOf("public TransferResult ExecuteTransfer(", StringComparison.Ordinal);
        var end = source.IndexOf("public DataTable GetInternalStock(", start, StringComparison.Ordinal);
        var method = source.Substring(start, end - start);

        Assert.Contains("int destinationWarehouseId", method, StringComparison.Ordinal);
        Assert.DoesNotContain("destinationName", method, StringComparison.Ordinal);
        Assert.Contains("RequireAssignedArea(src", method, StringComparison.Ordinal);
        Assert.Contains("RequireAssignedArea(dest", method, StringComparison.Ordinal);
        Assert.Contains("Không chuyển nội bộ giữa hai khu vực", method, StringComparison.Ordinal);
        Assert.Contains("BulkImportConfig.IsBulkWarehouse(dest.WarehouseName)", method, StringComparison.Ordinal);
        Assert.Contains("IfsWarehouseCode", method, StringComparison.Ordinal);
        // Quyền WAREHOUSE + AREA của CẢ nguồn lẫn đích được kiểm trước khi ghi bất cứ gì (trước movement.Export).
        var scopeSrc = method.IndexOf("DemandScope(src)", StringComparison.Ordinal);
        var scopeDest = method.IndexOf("DemandScope(dest)", StringComparison.Ordinal);
        var ensure = method.IndexOf("EnsureDestinationLocation(", StringComparison.Ordinal);
        var export = method.IndexOf("movement.Export(", StringComparison.Ordinal);
        Assert.True(scopeSrc > 0 && scopeSrc < scopeDest && scopeDest < ensure && ensure < export);

        Assert.Contains("\"AREA\", wh.AreaCode", source, StringComparison.Ordinal);
        Assert.Contains("SiteCode, AreaCode, SourceWarehouseId, DestWarehouseId", source, StringComparison.Ordinal);
        Assert.Contains("l.SiteCode = @site", source, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_InternalLocation_EnsureForWarehouse", source, StringComparison.Ordinal);
        // Không còn tự tạo vị trí nội bộ từ chuỗi tự do.
        Assert.DoesNotContain("INSERT INTO PCTP_InternalLocation", source, StringComparison.Ordinal);
    }

    [Fact]
    public void Recall_StaysInTransferSiteAndAreaAndBlocksUnassignedData()
    {
        var source = Read("InternalTransferRecallRepository.source.cs");
        Assert.Contains("t.SiteCode = @site AND t.AreaCode IS NOT NULL AND t.DestWarehouseId IS NOT NULL", source, StringComparison.Ordinal);
        Assert.Contains("w.AreaCode = @AreaCode", source, StringComparison.Ordinal);
        Assert.Contains("RequireAssignedArea(target", source, StringComparison.Ordinal);
        Assert.Contains("Chỉ thu hồi về cùng khu vực", source, StringComparison.Ordinal);
        Assert.Contains("TargetWarehouseId", source, StringComparison.Ordinal);
    }

    [Fact]
    public void Forms_PickDestinationFromStandardWarehouses()
    {
        var transfer = Read("FormChuyenHangNoiBo.source.cs");
        Assert.DoesNotContain("_txtDestination", transfer, StringComparison.Ordinal);
        Assert.Contains("_lookDestination", transfer, StringComparison.Ordinal);
        Assert.Contains("GetTransferDestinations(", transfer, StringComparison.Ordinal);
        var recall = Read("FormThuHoiHangNoiBo.source.cs");
        Assert.Contains("GetReturnSlots(itemCode, Convert.ToString(row[\"AreaCode\"]))", recall, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration128_AddsSiteAreaWarehouseToInternalLedgers()
    {
        var sql = Read("Migration128.source.sql");
        foreach (var table in new[] { "PCTP_InternalLocation", "PCTP_InternalTransfer", "PCTP_InternalStock", "PCTP_InternalReturn" })
            Assert.Contains("dbo." + table + "',N'SiteCode'", sql.Replace(" ", string.Empty), StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_InternalLocation_EnsureForWarehouse", sql, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_InternalLocation_MapToWarehouse", sql, StringComparison.Ordinal);
        Assert.Contains("MES.vw_FVN_InternalLocationAssignment", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='127'", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('128'", sql, StringComparison.Ordinal);
        Assert.Contains("KHO_AO_NHAP_LOAT", sql, StringComparison.Ordinal);   // A0 không phải Kho đích
    }

    [Fact]
    public void FgDashboard_FiltersBySiteAndStandardArea_WithoutNullAreaFallback()
    {
        var source = Read("NhapKhoDashboardRepository.source.cs");
        foreach (var method in new[] { "public int GetTongTonRackThat()", "public int GetTongTonKhoTam()" })
        {
            var start = source.IndexOf(method, StringComparison.Ordinal);
            Assert.True(start >= 0);
            var next = source.IndexOf("public ", start + method.Length, StringComparison.Ordinal);
            var body = next < 0 ? source.Substring(start) : source.Substring(start, next - start);
            Assert.Contains("s.SiteCode = @site", body, StringComparison.Ordinal);
            Assert.Contains("w.AreaCode = @FgArea", body, StringComparison.Ordinal);
            Assert.DoesNotContain("AreaCode IS NULL", body, StringComparison.Ordinal);
        }
    }
}
