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
