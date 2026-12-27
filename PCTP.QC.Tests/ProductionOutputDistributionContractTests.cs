using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class ProductionOutputDistributionContractTests
    {
        private static string Source(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void SqlStoresEachFinalOperationSplitAndCalculatesWipRemainderServerSide()
        {
            string sql = Source("250_production_output_distribution.sql");
            Assert.Contains("MES.FVN_ProductionOutputDistribution", sql);
            Assert.Contains("MES.FVN_ProductionOutputDistributionLine", sql);
            Assert.Contains("SET @WipRemainder=@GoodQty-@AllocatedQty", sql);
            Assert.Contains("IF @AllocatedQty>@GoodQty", sql);
            Assert.Contains("Qty <> ROUND(Qty,0)", sql);
            Assert.Contains("@GoodQty <> ROUND(@GoodQty,0)", sql);
            Assert.Contains("UQ_FVN_OutputDistribution_Execution UNIQUE (OperationExecutionId)", sql);
            Assert.Contains("UQ_FVN_OutputDistribution_Idempotency UNIQUE (IdempotencyKey)", sql);
            Assert.Contains("ISNULL(ISJSON(@LinesJson),0) <> 1", sql);
        }

        [Fact]
        public void CustomerAndDestinationResolutionFailClosed()
        {
            string sql = Source("250_production_output_distribution.sql");
            Assert.Contains("IFS.FVN_SalesPartCrossReference", sql);
            Assert.Contains("s.InventoryPartNo=@Part", sql);
            Assert.Contains("MES.usp_FVN_ProductionOutputDestinationRule_Save", sql);
            Assert.Contains("RuleCount<>1", sql);
            Assert.Contains("overlapping active destination rule already exists", sql);
            Assert.Contains("DestinationRuleId bigint '$.destinationRuleId'", sql);
            Assert.Contains("r.RuleId=i.DestinationRuleId", sql);
            Assert.Contains("destinationRuleId", Source("FormProductionOutputDistribution.source.cs"));
            Assert.Contains("THROW 58267", sql);
            Assert.Contains("THROW 58268", sql);
            Assert.Contains("a.AreaCode='FG'", sql);
        }

        [Fact]
        public void AllocatedButUnreceivedOutputIsHeldBackFromWipConsumption()
        {
            string sql = Source("250_production_output_distribution.sql");
            Assert.Contains("G250OutputHold", sql);
            Assert.Contains("SUM(dl.Qty-dl.ReceivedQty)", sql);
            Assert.Contains("d.Status=''RECORDED''", sql);
            Assert.Contains("SourceSlotId=@FromSlotId", sql);
        }

        [Fact]
        public void FinalOperationOpensDistributionDialogAndKeepsUnallocatedGoodQtyInWip()
        {
            string form = Source("FormProductionOutputDistribution.source.cs");
            string execution = Source("FormDieuHanhSanXuat.source.cs");
            Assert.Contains("Kho chung / không gắn khách hàng", form);
            Assert.Contains("GetOutputCustomerCandidates", form);
            Assert.Contains("GetOutputDestinationCandidates", form);
            Assert.Contains("ĐỂ TOÀN BỘ Ở WIP / ĐÓNG", form);
            Assert.Contains("Tự giữ WIP", form);
            Assert.Contains("new FormProductionOutputDistribution", execution);
            Assert.Contains("Convert.ToBoolean(selectedStep[\"IsFinishedProduct\"])", execution);
            Assert.Contains("THỬ LẠI / TẠO THÙNG / IN TEM", form);
            Assert.Contains("_handoverButton.Text = handedOver ?", form);
            Assert.Contains("ApplyDistributionState", execution);
            Assert.Contains("GoToFinalOutputStep", execution);
            Assert.Contains("GetContext(_operationExecutionId)", form);
            Assert.Contains("LoadExistingDistribution();", form);
            Assert.Contains("LoadExistingDistribution", form);
            Assert.Contains("THỬ LẠI / IN LẠI PHIẾU", form);
        }

        [Fact]
        public void PackageBuildCreatesOnePalletVoucherPerDistributionLineAndUsesCanonicalCartonHu()
        {
            string sql = Source("251_production_output_packages.sql");
            Assert.Contains("MES.FVN_ProductionOutputPalletVoucher", sql);
            Assert.Contains("UQ_FVN_OutputPalletVoucher_Line UNIQUE(DistributionLineId)", sql);
            Assert.Contains("MES.FVN_ProductionOutputPallet", sql);
            Assert.Contains("MES.FVN_ProductionOutputCarton", sql);
            Assert.Contains("MES.usp_FVN_HandlingUnit_Create", sql);
            Assert.Contains("MES.usp_FVN_HandlingUnit_AddLot", sql);
            Assert.Contains("MES.usp_FVN_HandlingUnit_Seal", sql);
            Assert.Contains("FVN-PALLET:", sql);
            Assert.Contains("OUTPKG-LINE-", Source("FormProductionOutputDistribution.source.cs"));
            Assert.Contains("IF @ExistingKey<>@IdempotencyKey", sql);
            Assert.Contains("Rollback/251_ROLLBACK.sql", Source("251_production_output_packages.sql"));
            Assert.Contains("IssueCartonLabels", Source("FormProductionOutputDistribution.source.cs"));
            Assert.Contains("FvnLabelCatalog.CartonCode", Source("FormProductionOutputDistribution.source.cs"));
            Assert.DoesNotContain("InventoryBalance", sql);
            Assert.DoesNotContain("InventoryTransaction", sql);
        }

        [Fact]
        public void PartialWarehouseReceiptUsesKhoCoreAndCompletesMoveInTheSameUnitOfWork()
        {
            string sql = Source("252_production_output_receiving.sql");
            string service = Source("ProductionOutputReceivingService.source.cs");
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");
            string balanceContract = Source("IStockBalanceRepository.source.cs");
            string balanceRepository = Source("MesStockBalanceRepository.source.cs");

            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceiptClaim", sql);
            Assert.Contains("MES.usp_FVN_ProductionOutput_ReceiptComplete", sql);
            Assert.Contains("IF @@TRANCOUNT=0 THROW 58417", sql);
            Assert.Contains("IF @@TRANCOUNT=0 THROW 58418", sql);
            Assert.Contains("ReceivedQty<=PlannedQty", sql);
            Assert.Contains("UX_FVN_OutputReceipt_InventoryTxn", sql);
            Assert.Contains("IStockBalanceRepository", service);
            Assert.Contains("_balance.Post(new StockLedgerEntry", service);
            Assert.Contains("MovementType = \"MOVE\"", service);
            Assert.Contains("FromStockState = \"WIP\"", service);
            Assert.Contains("ToStockState = \"AVAILABLE\"", service);
            Assert.Contains("_wipBalance.GetWipAvailableQuantity(lot, sourceSlotId)", service);
            Assert.Contains("GetWipAvailableQuantity(StockLotKey lot, int slotId)", balanceContract);
            Assert.Contains("b.StockState='WIP'", balanceRepository);
            Assert.DoesNotContain("QrData =", service);
            Assert.Contains("CartonRemainingQty", sql);
            Assert.Contains("LineRemainingQty", sql);
            Assert.Contains("IdempotencyKey đã được dùng cho một QR hoặc số lượng khác", sql);
            Assert.Contains("_uow.Begin()", service);
            Assert.Contains("_uow.Commit()", service);
            Assert.Contains("_uow.Rollback()", service);
            Assert.Contains("InventoryTransactionId", service);
            Assert.Contains("FROM MES.FVN_InventoryTransaction t", sql);
            Assert.Contains("NHẬN KHO THEO QR", Source("FormMesFgControlTower.source.cs"));
            Assert.Contains("AlreadyPosted", service);
            Assert.DoesNotContain("StockMovementService", service);
            Assert.DoesNotContain("_slots.AddLot", service);
            Assert.DoesNotContain("FVN_SlotLot", service);
            Assert.DoesNotContain("INSERT MES.FVN_InventoryBalance", service);
            Assert.DoesNotContain("UPDATE MES.FVN_InventoryBalance", service);
            Assert.DoesNotContain("INSERT MES.FVN_InventoryTransaction", service);
        }

        [Fact]
        public void IFSOutboxIsTransactionalAndRequiresExternalAcknowledgement()
        {
            string sql = Source("253_production_output_ifs_outbox.sql");
            string rollback = Source("253_production_output_ifs_outbox.rollback.sql");
            Assert.Contains("TR_FVN_ProductionOutputReceipt_IfsOutbox", sql);
            Assert.Contains("MES.usp_FVN_ProductionOutput_IfsOutboxClaim", sql);
            Assert.Contains("MES.usp_FVN_ProductionOutput_IfsOutboxAcknowledge", sql);
            Assert.Contains("MES.usp_FVN_ProductionOutput_IfsOutboxFail", sql);
            Assert.Contains("ExternalTransactionId", sql);
            Assert.Contains("UQ_FVN_OutputIfsOutbox_EventKey", sql);
            Assert.Contains("THROW 58510", sql);
            Assert.Contains("THROW 58551", rollback);
            Assert.DoesNotContain("UPDATE IFS.", sql);
            Assert.DoesNotContain("INSERT IFS.", sql);
        }

        [Fact]
        public void PartialReceiptRollbackRefusesToErasePostedInventoryFacts()
        {
            string rollback = Source("252_production_output_receiving.rollback.sql");
            Assert.Contains("THROW 58451", rollback);
            Assert.Contains("FVN_ProductionOutputReceipt", rollback);
            Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='252'", rollback);
        }

        [Fact]
        public void PackageRollbackRefusesToOrphanGeneratedPalletAndCartonQr()
        {
            string rollback = Source("251_production_output_packages.rollback.sql");
            Assert.Contains("FVN_ProductionOutputCarton", rollback);
            Assert.Contains("FVN_ProductionOutputPallet", rollback);
            Assert.Contains("THROW 58351", rollback);
            Assert.Contains("THROW 58352", rollback);
        }

        [Fact]
        public void RollbackRestoresTheOriginalWipConsumptionGuard()
        {
            string rollback = Source("250_production_output_distribution.rollback.sql");
            Assert.Contains("G250OutputHold", rollback);
            Assert.Contains("DROP PROCEDURE MES.usp_FVN_ProductionOutputDistribution_Save", rollback);
            Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='250'", rollback);
        }
    }
}
