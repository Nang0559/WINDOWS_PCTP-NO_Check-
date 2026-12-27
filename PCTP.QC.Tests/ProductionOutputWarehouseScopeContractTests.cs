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
            return File.ReadAllText(path).Replace("\r\n", "\n");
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
        public void ReceivingUiScansPalletOrCartonQrWithoutExtraQrOrQuantity()
        {
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");
            Assert.Contains("_service.GetHandlingUnitCartonsForReceiving(_handlingUnitQr.Text.Trim())", form);
            Assert.Contains("_service.ReceiveHandlingUnit(_handlingUnitQr.Text.Trim(), targetSlotId, Actor, _attemptKey)", form);
            Assert.Contains("_service.GetHandlingUnitReceivingSlots(_handlingUnitQr.Text.Trim())", form);
            Assert.Contains("_useA0.Checked = true", form);
            Assert.Contains("ReceiveHandlingUnit(string handlingUnitQr, int targetSlotId", Source("ProductionOutputReceivingService.source.cs"));
            Assert.Contains("Quét QR pallet hoặc QR thùng FVN v3", form);
            Assert.DoesNotContain("_cartonQr", form);
            Assert.DoesNotContain("_receiveQty", form);
        }

        [Fact]
        public void Migration393ResolvesDirectCartonQrAndKeepsReceiptLifecycle()
        {
            string migration = Source("393_MES_ProductionOutputCartonOnlyWithoutPallet.sql");
            Assert.Contains("h.QrPayload=@PalletQr", migration);
            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly", migration);
            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceiptComplete", Source("ProductionOutputReceivingService.source.cs"));
            Assert.Contains("MES.FVN_ProductionOutputCarton", migration);
            Assert.Contains("DistributionLineId=v.DistributionLineId", migration);
        }

        [Fact]
        public void PalletReceiptPostsEveryHuInsideOneUnitOfWorkAndUsesCanonicalReceiptLifecycle()
        {
            string service = Source("ProductionOutputReceivingService.source.cs");
            string sql = Source("333_production_output_pallet_atomic_receiving.sql");
            Assert.Contains("public DataTable ReceiveHandlingUnit(", service);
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
            Assert.Contains("COALESCE(rr.DestinationSlotId,tx.ToSlotId,v.DestinationSlotId)", repository);
            Assert.Contains("r.RackName IN (N'A0',N'RACK_AO')", repository);
            Assert.Contains("AS A0Qty", repository);
            Assert.Contains("AS SlotQty", repository);
            Assert.Contains("AS ReservedQty", repository);
            Assert.Contains("GROUP BY b.LocationNo,b.SlotId,b.PartNo", repository);
            Assert.Contains("l.SlotId=k.SlotId", repository);
            Assert.Contains("sb.SlotId=k.SlotId", repository);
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
        public void MesLedgerTracksPhysicalSlotAndPreservesLegacyUnallocatedBalances()
        {
            string sql = Source("334_MES_SlotLevelInventoryLedgerAndFgReceiving.sql");
            string repository = Source("MesStockBalanceRepository.source.cs");
            Assert.Contains("SlotId int NOT NULL", sql);
            Assert.Contains("EXEC sys.sp_executesql N'ALTER TABLE MES.FVN_InventoryBalance ADD CONSTRAINT PK_FVN_InventoryBalance_Slot", sql);
            Assert.Contains("EXEC sys.sp_executesql N'ALTER TABLE MES.FVN_InventoryBalance WITH CHECK ADD CONSTRAINT CK_FVN_InventoryBalance_SlotId", sql);
            Assert.Contains("EXEC(N'CREATE NONCLUSTERED INDEX IX_FVN_InventoryTransaction_SlotHistory", sql);
            Assert.Contains("SlotId=ISNULL(@FromSlotId,0)", sql);
            Assert.Contains("SlotId=ISNULL(@ToSlotId,0)", sql);
            Assert.Contains("CREATE VIEW MES.vw_FVN_InventorySlotBalance", sql);
            Assert.Contains("GROUP BY b.SiteCode,b.PartNo,ml.LotNo,b.MaterialLotId,b.LocationNo,b.StockState", sql);
            Assert.Contains("FromSlotId,ToSlotId", sql);
            Assert.Contains("b.SlotId=@SlotId", sql);
            Assert.Contains("b.SlotId=s.SlotId", sql);
            Assert.Contains("WHERE b.SlotId=0", sql);
            Assert.Contains("MES.usp_FVN_InventorySlot_AllocateUnassigned", sql);
            Assert.Contains("BEGIN TRY", sql);
            Assert.Contains("BEGIN CATCH", sql);
            Assert.DoesNotContain("\nGO\n", sql);
            Assert.DoesNotContain("Migration 334 đã được áp dụng; không chạy lại.", sql);
            Assert.Contains("IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='334')", sql);
            Assert.Contains("JOIN dbo.FVN_Slot destSlot", sql);
            Assert.Contains("ReferenceType=''SLOT_ALLOCATE''", sql);
            Assert.Contains("MES.usp_FVN_GenerateComponentDemand',N'P'", sql);
            Assert.Contains("MES.fn_FVN_ComponentDemandNet", sql);
            Assert.Contains("b.SlotId=@FromSlotId", sql);
            Assert.Contains("sm.SlotId=ib.SlotId", sql);
            Assert.Contains("b.SlotId=@WipSlotId", sql);
            Assert.Contains("ls.SlotId=b.SlotId", sql);
            Assert.Contains("PostingSlotId,PartNo,MaterialLotId,StockState", sql);
            Assert.Contains("AND b.SlotId = @slotId", repository);
            Assert.Contains("m.SlotId=b.SlotId", repository);
        }

        [Fact]
        public void PalletReceivingOffersOnlyActiveSlotsInTheHandedOverWarehouseAndPostsSlotProjection()
        {
            string sql = Source("334_MES_SlotLevelInventoryLedgerAndFgReceiving.sql");
            string service = Source("ProductionOutputReceivingService.source.cs");
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");
            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceivingSlots", sql);
            Assert.Contains("chosenWh.WarehouseId=assignedWh.WarehouseId", sql);
            Assert.Contains("r.RackName=N''A0'' AND s.SlotNumber=1", sql);
            Assert.Contains("DestinationSlotId,Qty,IdempotencyKey", sql);
            Assert.Contains("t.ToSlotId=@TargetSlotId", sql);
            Assert.Contains("MES.usp_FVN_CustomerOrderPart_MoveSlotProjection", service);
            Assert.Contains("usp_FVN_ComponentIssue_PostHandlingUnit_SingleLot", sql);
            Assert.Contains("IF @Taken<>@Qty", sql);
            Assert.Contains("Slot nguồn không đủ số lượng chiếu", sql);
            Assert.Contains("new SqlParameter(\"@TargetSlotId\"", service);
            Assert.Contains("_useA0.Checked = true", form);
            Assert.Contains("_rackSlot.Enabled = !_useA0.Checked", form);
        }

        [Fact]
        public void ExistingWarehouseProgressScreenProvidesTheRoutedFgReceivingFlow()
        {
            string form = Source("FormNhapKhoTienTrinh.source.cs");
            Assert.Contains("QUÉT QR PALLET / THÙNG – NHẬN FG", form);
            Assert.Contains("FormProductionOutputWarehouseReceiving", form);
            Assert.Contains("BuildWarehouseScopedUi()", form);
            Assert.Contains("All users use the same production handover and pallet/carton HU receiving flow.", form);
            Assert.DoesNotContain("Quét nhập (luồng cũ)", form);
            Assert.DoesNotContain("MoFormScanNhap", form);
        }
    }
}
