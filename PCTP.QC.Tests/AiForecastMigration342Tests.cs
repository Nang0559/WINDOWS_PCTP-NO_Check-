using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class AiForecastMigration342Tests
    {
        private static string Migration()
        {
            string path = Path.Combine(AppContext.BaseDirectory,
                "342_MES_AiStockoutCensoringAndBomShortageRisk.sql");
            Assert.True(File.Exists(path), "Migration 342 must be copied to the test output directory.");
            return File.ReadAllText(path);
        }

        [Fact]
        public void Forecast_uses_issue_ledger_and_excludes_reversals()
        {
            string sql = Migration();
            Assert.Contains("t.MovementType='ISSUE'", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("t.ReversalOfTransactionId IS NULL", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("x.ReversalOfTransactionId=t.InventoryTransactionId", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("MovementType='MOVE'", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Stockout_days_are_censored_not_recorded_as_zero_consumption()
        {
            string sql = Migration();
            Assert.Contains("IsCensored", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("THEN NULL ELSE d.RawQty END", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("CurrentPartAvailable", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("vw_FVN_LocationArea", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Firm_plan_bom_demand_is_separate_from_historical_consumption()
        {
            string sql = Migration();
            Assert.Contains("vw_FVN_AiPlannedMaterialDemand7d", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("vw_FVN_AiShortageRisk7d", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("HistoricalConsumptionBaseline7d", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("PlannedBomDemand7d", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("p.PlannedBomDemand7d", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("HistoricalConsumptionBaseline7d", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Forecast_requires_a_minimum_number_of_uncensored_days()
        {
            string sql = Migration();
            Assert.Contains("w.N7>=4", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("w.N28>=14", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("w.NDow4>=2", sql, StringComparison.OrdinalIgnoreCase);
        }
    }
}
