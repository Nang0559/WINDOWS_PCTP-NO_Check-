using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Guard: migration 216 - tieu hao linh kiem tra trang thai lenh / PartNo / tran BOM, lenh chi COMPLETED khi moi LOT xong, nhap TP khong vuot san luong.</summary>
    public sealed class ProductionConsumptionAndFgGuardsContractTests
    {
        private static string Migration()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "216_migration.source.sql");
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        private static string Rollback()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "216_rollback.source.sql");
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void ConsumeGuardsOrderStatusPartAndBomCap()
        {
            string sql = Migration();
            Assert.Contains("THROW 61300", sql);
            Assert.Contains("NOT IN(~RELEASED~,~RUNNING~)", sql);
            Assert.Contains("THROW 61301", sql);
            Assert.Contains("@G216LotPart<>@ComponentPart", sql);
            Assert.Contains("THROW 61302", sql);
            Assert.Contains("@G216Required*(1+@G216TolPct/100.0)", sql);
            Assert.Contains("e.EventType=~CONSUME~", sql);
        }

        [Fact]
        public void PatchesViaObjectDefinitionAndRefusesWhenAnchorMissing()
        {
            string sql = Migration();
            Assert.Contains("OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_Consume'))", sql);
            Assert.Contains("OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOperation_Complete'))", sql);
            Assert.Contains("THROW 61310", sql);
            Assert.Contains("THROW 61311", sql);
            Assert.Contains("NOT LIKE N'%G216TolPct%'", sql);       // re-runnable
            Assert.Contains("NOT LIKE N'%G216AllLotsDone%'", sql);  // re-runnable
        }

        [Fact]
        public void OrderCompletesOnlyWhenEveryFinishedLotReachedFinalOperation()
        {
            string sql = Migration();
            Assert.Contains("pl2.IsFinishedProduct=1", sql);
            Assert.Contains("s2.IsFinalOutput=1", sql);
            Assert.Contains("THEN ~COMPLETED~ ELSE o.Status END", sql);
            Assert.Contains("SUM(ISNULL(pl3.FinalGoodQty,0))", sql);
        }

        [Fact]
        public void FgReceiptTriggerRejectsOverProducedQuantity()
        {
            string sql = Migration();
            Assert.Contains("CREATE TRIGGER MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced", sql);
            Assert.Contains("MovementType = 'PROD_RECEIPT' AND ReferenceType = 'NHAP_TP'", sql);
            Assert.Contains("r.ReceivedQty > ISNULL(pl.FinalGoodQty, pl.GoodQty)", sql);
            Assert.Contains("THROW 61303", sql);
        }

        [Fact]
        public void RollbackRemovesTriggerAndRegistryRow()
        {
            string sql = Rollback();
            Assert.Contains("DROP TRIGGER MES.tr_FVN_InventoryTransaction_FgReceiptNotOverProduced", sql);
            Assert.Contains("DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion='216'", sql);
        }
    }
}
