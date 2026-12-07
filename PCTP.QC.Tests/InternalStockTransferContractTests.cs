using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class InternalStockTransferContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Transfer_DoesNotParkStockInASecondTable_AndIsBlockedUntilMesMoveExists()
    {
        var source = Read("InternalTransferRepository.source.cs");
        var start = source.IndexOf("public TransferResult ExecuteTransfer(", StringComparison.Ordinal);
        var end = source.IndexOf("public DataTable GetInternalStock(", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        var method = source.Substring(start, end - start);

        // Migration 017: internal on-hand is projected from the MES ledger, never kept in a second stock table.
        Assert.DoesNotContain("IncreaseDestinationStock", source, StringComparison.Ordinal);
        Assert.DoesNotContain("PCTP_Internal", source, StringComparison.Ordinal);
        Assert.DoesNotContain("FVN_InternalStock", source, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_InventoryBalance", source, StringComparison.Ordinal);

        // The old path (export out of MES, then add to a side table) is blocked before anything is written.
        var gate = method.IndexOf("RequireMesMoveImplementation();", StringComparison.Ordinal);
        var begin = method.IndexOf("uow.Begin()", StringComparison.Ordinal);
        Assert.True(gate >= 0 && gate < begin);
        Assert.Contains("uow.Rollback()", method, StringComparison.Ordinal);
        Assert.DoesNotContain("PhieuGiao", method, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Recall_ReadsMesBalance_UsesFvnLedgerTables_AndIsBlockedUntilMesMoveExists()
    {
        var source = Read("InternalTransferRecallRepository.source.cs");
        var start = source.IndexOf("public ReturnResult ExecuteReturn(", StringComparison.Ordinal);
        var end = source.IndexOf("private void RefreshSlotHeader(", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        var method = source.Substring(start, end - start);

        Assert.DoesNotContain("PCTP_Internal", source, StringComparison.Ordinal);
        Assert.DoesNotContain("FVN_InternalStock", source, StringComparison.Ordinal);
        Assert.Contains("dbo.FVN_InternalTransfer WITH (UPDLOCK, HOLDLOCK)", method, StringComparison.Ordinal);
        Assert.Contains("dbo.FVN_InternalReturn", method, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_InventoryBalance", source, StringComparison.Ordinal);

        var gate = method.IndexOf("RequireMesMoveImplementation();", StringComparison.Ordinal);
        var begin = method.IndexOf("uow.Begin()", StringComparison.Ordinal);
        Assert.True(gate >= 0 && gate < begin);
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
        Assert.Contains("AreaCode, SourceWarehouseId, DestWarehouseId", source, StringComparison.Ordinal);
        Assert.Contains("INSERT INTO dbo.FVN_InternalTransfer", source, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_MaterialLot m", source, StringComparison.Ordinal);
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
    public void Migration128_TargetsFvnInternalTables_AndKeepsInternalStockOnTheMesLedger()
    {
        var sql = Read("Migration128.source.sql");
        // Prerequisites are checked without THROW so that nothing runs when one is missing (SET NOEXEC ON).
        Assert.Contains("SET NOEXEC ON", sql, StringComparison.Ordinal);
        foreach (var table in new[] { "FVN_InternalLocation", "FVN_InternalTransfer", "FVN_InternalReturn" })
            Assert.Contains("dbo." + table, sql, StringComparison.Ordinal);
        foreach (var column in new[] { "AreaCode", "WarehouseId", "SourceWarehouseId", "DestWarehouseId", "TargetWarehouseId" })
            Assert.Contains("ADD " + column, sql, StringComparison.Ordinal);
        // The legacy PCTP_Internal* tables do not exist in FVN_PCTP; no second internal stock table may be created (migration 017).
        Assert.DoesNotContain("dbo.PCTP_Internal", sql.Replace("dbo.PCTP_Internal*", string.Empty), StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE TABLE dbo.FVN_InternalStock", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_InventoryBalance", sql, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_InternalLocation_EnsureForWarehouse", sql, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_InternalLocation_MapToWarehouse", sql, StringComparison.Ordinal);
        Assert.Contains("MES.vw_FVN_InternalLocationAssignment", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='127'", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('128'", sql, StringComparison.Ordinal);
        Assert.Contains("KHO_AO_NHAP_LOAT", sql, StringComparison.Ordinal);   // A0 is not an internal destination
    }

    [Fact]
    public void FgDashboard_EveryQueryIsScopedToTheSite_AndReconciliationToTheFgArea()
    {
        var source = Read("NhapKhoDashboardRepository.source.cs");
        Assert.Contains("WHERE s.SiteCode = @site", source, StringComparison.Ordinal);                       // STOCKTP side of the reconciliation
        Assert.Contains("sl.SiteCode = @site AND slw.AreaCode = @FgArea", source, StringComparison.Ordinal);  // slot side
        Assert.Contains("h.SiteCode = @site", source, StringComparison.Ordinal);                             // waiting-delivery side
        Assert.Contains("vw_FVN_FgLotRegister WHERE ISNULL(SLCONLAI,0) > 0 AND SiteCode = @site", source, StringComparison.Ordinal);
        Assert.Contains("sl.SiteCode = @site AND w.AreaCode = @FgArea", source, StringComparison.Ordinal);  // received-today count and grid
        Assert.DoesNotContain("JOIN dbo.FVN_Rack r ON r.RackId = s.RackId", source, StringComparison.Ordinal);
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
