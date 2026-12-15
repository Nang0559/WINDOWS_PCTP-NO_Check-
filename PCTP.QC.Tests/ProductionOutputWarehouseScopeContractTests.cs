using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class ProductionOutputWarehouseScopeContractTests
    {
        private static string Source(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void WorklistIsRestrictedToHandedOverPendingVouchersAtAnFgLocation()
        {
            string sql = Source("332_production_output_warehouse_scope.sql");
            Assert.Contains("MES.usp_FVN_ProductionOutput_WarehouseWorklist", sql);
            Assert.Contains("@LocationNo IS NULL OR sm.LocationNo=@LocationNo", sql);
            Assert.Contains("v.HandedOverAtUtc IS NOT NULL", sql);
            Assert.Contains("l.Qty>l.ReceivedQty", sql);
            Assert.Contains("a.AreaCode='FG'", sql);
            Assert.Contains("v.PackageStatus IN('READY_TO_PRINT','PRINTED')", sql);
        }

        [Fact]
        public void ServiceFiltersQueueAndCartonDetailsByWarehouseScope()
        {
            string service = Source("ProductionOutputReceivingService.source.cs");
            Assert.Contains("ResolveScopeValues(\"WAREHOUSE.RECEIPT\", \"WAREHOUSE\", _siteCode)", service);
            Assert.Contains("FilterRowsWarehouseScope(result)", service);
            Assert.Contains("session.HasDataScope(\"WAREHOUSE.RECEIPT\", \"WAREHOUSE\",", service);
            Assert.Contains("DemandActionAndScope(\"WAREHOUSE.RECEIPT\", \"VIEW\",", service);
            Assert.Contains("DemandRowsWarehouseScope(table, \"VIEW\")", service);
            Assert.Contains("GetLocationNo(targetSlotId)", service);
            Assert.Contains("DemandActionAndScope(\"WAREHOUSE.RECEIPT\", \"CONFIRM\",", service);
        }

        [Fact]
        public void ReceivingUiShowsScopedWorklistAndLoadsSelectedVoucher()
        {
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");
            Assert.Contains("_service.GetPendingVouchers()", form);
            Assert.Contains("SelectPendingVoucher()", form);
            Assert.Contains("Kho nhận", form);
            Assert.Contains("LoadPendingVouchers()", form);
        }

        [Fact]
        public void ExistingWarehouseProgressScreenProvidesTheRoutedFgReceivingFlow()
        {
            string form = Source("FormNhapKhoTienTrinh.source.cs");
            Assert.Contains("Nhận FG theo kho", form);
            Assert.Contains("FormProductionOutputWarehouseReceiving", form);
            Assert.Contains("BuildWarehouseScopedUi()", form);
            Assert.Contains("_warehouseScopedMode = !warehouseScope.Unrestricted || hasSpecificWarehousePolicy", form);
        }
    }
}
