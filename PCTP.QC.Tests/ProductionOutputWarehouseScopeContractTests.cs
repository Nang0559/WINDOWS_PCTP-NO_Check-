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
            Assert.Contains("DemandRowsWarehouseScope(cartons, \"VIEW\")", service);
            Assert.Contains("DemandRowsWarehouseScope(cartons, \"CONFIRM\")", service);
            Assert.Contains("DemandActionAndScope(\"WAREHOUSE.RECEIPT\", \"CONFIRM\",", service);
        }

        [Fact]
        public void ReceivingUiScansOnlyOnePalletAndDoesNotRequireIndividualHuQrOrQuantity()
        {
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");
            Assert.Contains("_service.GetPalletCartonsForReceiving(_palletQr.Text.Trim())", form);
            Assert.Contains("_service.ReceivePallet(_palletQr.Text.Trim(), Actor, _attemptKey)", form);
            Assert.Contains("QUÉT 1 TEM PALLET", form);
            Assert.Contains("NHẬN TOÀN BỘ PALLET VÀ CÁC HU", form);
            Assert.DoesNotContain("_cartonQr", form);
            Assert.DoesNotContain("_receiveQty", form);
        }

        [Fact]
        public void PalletReceiptPostsEveryHuInsideOneUnitOfWorkAndUsesCanonicalReceiptLifecycle()
        {
            string service = Source("ProductionOutputReceivingService.source.cs");
            string sql = Source("333_production_output_pallet_atomic_receiving.sql");
            Assert.Contains("public DataTable ReceivePallet(", service);
            Assert.Contains("MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt", service);
            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceiptClaim", service);
            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceiptComplete", service);
            Assert.Contains("_uow.Begin();", service);
            Assert.Contains("_uow.Commit();", service);
            Assert.Contains("_uow.Rollback();", service);
            Assert.Contains("p.QrPayload=@PalletQr", sql);
            Assert.Contains("h.QrPayload AS CartonQrPayload", sql);
            Assert.Contains("c.PlannedQty-c.ReceivedQty", sql);
            Assert.Contains("MigrationVersion='333'", sql);
            Assert.DoesNotContain("public DataTable Receive(", service);
            Assert.DoesNotContain("public DataTable ResolveScan(", service);
            Assert.DoesNotContain("public DataTable GetCartons(", service);
            string huLifecycle = Source("300_hu_lifecycle_receipt_trigger.sql");
            Assert.Contains("MES.tr_FVN_ProductionOutputReceipt_HULifecycle", huLifecycle);
            Assert.Contains("RECEIVED_INTO_STOCK", huLifecycle);
            Assert.Contains("@Hu,''IN_STOCK'',''RECEIVED_INTO_STOCK''", huLifecycle);
        }

        [Fact]
        public void TodayReceivedDashboardIsScopedByLocationAndUsesTheSameAuthorizedRowsForCount()
        {
            string repository = Source("NhapKhoDashboardRepository.source.cs");
            string form = Source("FormNhapKhoTienTrinh.source.cs");
            Assert.Contains("GetGridDaNhapHomNayTheoPhamViKho", repository);
            Assert.Contains("sm.LocationNo AS LocationNo", repository);
            Assert.Contains("BuildWarehouseLocationFilter(scope, \"sm.LocationNo\", parameters)", repository);
            Assert.Contains("FilterRowsByWarehouseScope(rows, session)", repository);
            Assert.Contains("session.HasDataScope(\"WAREHOUSE.RECEIPT\", \"WAREHOUSE\",", repository);
            Assert.Contains("DemDaNhapHomNayTheoPhamViKho()\n            => GetGridDaNhapHomNayTheoPhamViKho().Rows.Count", repository);
            Assert.Contains("GetGridDaNhapHomNayTheoPhamViKho()", form);
            Assert.Contains("DemDaNhapHomNayTheoPhamViKho()", form);
            Assert.Contains("MES.FVN_ProductionOutputReceipt", repository);
            Assert.Contains("tx.ReferenceType='PROD_OUT_RECEIPT'", repository);
            Assert.Contains("tx.ToLocationNo=sm.LocationNo", repository);
        }

        [Fact]
        public void ReconciliationIsCalculatedPerLocationAndSeparatesA0FromPhysicalSlots()
        {
            string repository = Source("NhapKhoDashboardRepository.source.cs");
            string form = Source("FormNhapKhoTienTrinh.source.cs");
            Assert.Contains("MES.FVN_InventoryBalance", repository);
            Assert.Contains("dbo.FVN_SlotMesLocation", repository);
            Assert.Contains("sm.LocationNo", repository);
            Assert.Contains("r.RackName IN (N'A0',N'RACK_AO')", repository);
            Assert.Contains("AS A0Qty", repository);
            Assert.Contains("AS SlotQty", repository);
            Assert.Contains("AS ReservedQty", repository);
            Assert.Contains("GROUP BY b.LocationNo,b.PartNo", repository);
            Assert.Contains("BuildWarehouseLocationFilter(scope, \"k.LocationNo\", parameters)", repository);
            Assert.Contains("GetGridLechDoiChieuTheoPhamViKho()", form);
            Assert.Contains("SetScopedColumn(\"SL_A0\", \"SL A0\"", form);
            Assert.Contains("SetScopedColumn(\"SL_SLOT\", \"SL Slot\"", form);
        }

        [Fact]
        public void ScopedDashboardUsesLocationScopedCountsAndNeverFallsBackToSiteWideGrids()
        {
            string form = Source("FormNhapKhoTienTrinh.source.cs");
            Assert.Contains("LoadWarehouseScopedStep()", form);
            Assert.Contains("GetGridDaNhapHomNayTheoPhamViKho()", form);
            Assert.Contains("GetGridLechDoiChieuTheoPhamViKho()", form);
            Assert.Contains("GetPendingVouchers().Rows.Count", form);
            Assert.Contains("RefreshBadges();\n            SetActiveStep(1);", form);
        }

        [Fact]
        public void PalletReceivingDefaultsToEachWarehouseA0AndAllowsOnlyItsActiveRackSlots()
        {
            string sql = Source("334_warehouse_specific_a0_and_pallet_slot_receiving.sql");
            string service = Source("ProductionOutputReceivingService.source.cs");
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");

            Assert.Contains("WHERE IsActive=1 AND AreaCode='FG' AND Name<>N'KHO_AO_NHAP_LOAT'", sql);
            Assert.Contains("RackName=N'RACK_A0'", sql);
            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceivingSlots", sql);
            Assert.Contains("targetWh.WarehouseId=sourceRack.WarehouseId", sql);
            Assert.Contains("targetMap.LocationNo=sourceMap.LocationNo", sql);
            Assert.Contains("@TargetSlotId int = NULL", sql);
            Assert.Contains("DestinationSlotId,ReceiptStatus,CreatedBy", sql);
            Assert.Contains("COALESCE(@ReceiptTargetSlotId,v.DestinationSlotId)", sql);

            Assert.Contains("GetPalletReceivingSlots", service);
            Assert.Contains("@TargetSlotId", service);
            Assert.Contains("ReceivePallet(string palletQr, int targetSlotId", service);
            Assert.Contains("_useA0.Checked = true", form);
            Assert.Contains("if (_useA0.Checked)", form);
            Assert.Contains("ReceivePallet(_palletQr.Text.Trim(), targetSlotId, Actor, _attemptKey)", form);
            Assert.Contains("_rackSlot.Enabled = !_useA0.Checked", form);
        }

        [Fact]
        public void ExistingWarehouseProgressScreenProvidesTheRoutedFgReceivingFlow()
        {
            string form = Source("FormNhapKhoTienTrinh.source.cs");
            Assert.Contains("QUÉT TEM PALLET – NHẬN FG", form);
            Assert.Contains("FormProductionOutputWarehouseReceiving", form);
            Assert.Contains("BuildWarehouseScopedUi()", form);
            Assert.Contains("All users use the same production handover and Pallet/HU receiving flow.", form);
            Assert.DoesNotContain("Quét nhập (luồng cũ)", form);
            Assert.DoesNotContain("MoFormScanNhap", form);
        }
    }
}
