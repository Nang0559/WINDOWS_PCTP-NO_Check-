using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class ManualBomSqlContractTests
    {
        private static string Migration => File.ReadAllText(Path.Combine(
            AppContext.BaseDirectory, "336_MES_ManualPartAndBom.sql"));
        private static string PlanningMigration => File.ReadAllText(Path.Combine(
            AppContext.BaseDirectory, "337A_MES_ManualProductionPlanningDemand.sql"));

        [Fact]
        public void ManualPartAndBomArePctpOwnedAndDoNotReferenceIfsTables()
        {
            string sql = Migration;
            Assert.Contains("MES.FVN_ManualPart", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("MES.FVN_ManualBomRevision", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("MES.FVN_ManualBomComponent", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("REFERENCES IFS.", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("INSERT IFS.", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("UPDATE IFS.", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("DELETE IFS.", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void BomAuthoringRequiresDraftAndApprovalChecksEffectiveDateOverlap()
        {
            string sql = Migration;
            Assert.Contains("BomStatus<>''DRAFT''", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("BomStatus=''APPROVED''", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("59633", sql);
            Assert.Contains("SupplyMode=''MAKE''", sql);
            Assert.Contains("59636", sql);
            Assert.Contains("EffectiveFrom", sql);
            Assert.Contains("EffectiveTo", sql);
        }

        [Fact]
        public void ExplosionPreviewExpandsMakeAndRejectsCyclesAndDepthOverflow()
        {
            string sql = Migration;
            Assert.Contains("MES.usp_FVN_ManualBom_ExplodePreview", sql);
            Assert.Contains("SupplyMode=''MAKE''", sql);
            Assert.Contains("59644", sql);
            Assert.Contains("59646", sql);
            Assert.Contains("59647", sql);
            Assert.Contains("AlternateNo=@AlternateNo", sql);
            Assert.Contains("n.NodeNo=@NodeNo", sql);
            Assert.Contains("PathText", sql);
        }

        [Fact]
        public void MigrationIsGuardedByDatabaseAndPreviousLedgerVersion()
        {
            string sql = Migration;
            Assert.Contains("DB_NAME()<>N'FVN_PCTP'", sql);
            Assert.Contains("MigrationVersion='335A'", sql);
            Assert.Contains("MigrationVersion='336'", sql);
        }
        [Fact]
        public void ExistingPlanImportDefaultsToIfsUnlessManualIsExplicit()
        {
            var row = new PCTP.Modules.MesPlanning.ProductionPlanImportRow();
            Assert.Equal("IFS", row.ProductPartSource);
        }

        [Fact]
        public void ManualPlanSourceUsesSeparateDemandLedgerAndKeepsLegacyIfsFlow()
        {
            string sql = PlanningMigration;
            Assert.Contains("ProductPartSource", sql);
            Assert.Contains("ProductPartSource=''MANUAL''", sql);
            Assert.Contains("MES.FVN_ManualComponentDemandHeader", sql);
            Assert.Contains("MES.FVN_ManualComponentDemandLine", sql);
            Assert.Contains("usp_FVN_GenerateManualComponentDemand", sql);
            Assert.Contains("usp_FVN_GenerateComponentDemandV2", sql);
            Assert.Contains("Status=''OPEN''", sql);
            Assert.Contains("59711", sql);
            Assert.Contains("59712", sql);
            Assert.Contains("59713", sql);
            Assert.Contains("59730", sql);
            Assert.Contains("59731", sql);
            Assert.Contains("59735", sql);
            Assert.Contains("tr_FVN_ProductionPlanLine_PartSourceGuard", sql);
            Assert.Contains("FK_MES_PlanLine_Part", sql);
            Assert.Contains("FOREIGN KEY(ManualComponentDemandId,SiteCode)", sql);
            Assert.Contains("INSERT INTO @ManualBomValidation", sql);
            Assert.Contains("usp_FVN_ProductionOrder_CreateFromPlan", sql);
            Assert.Contains("tr_FVN_ProductionOrder_BlockManualPart", sql);
            Assert.Contains("59722", sql);
            Assert.Contains("VIRTUAL", sql);
            Assert.Contains("TrackingMode=''VIRTUAL''", sql);
            Assert.Contains("WHERE BomLevel=@Level AND TrackingMode=''VIRTUAL''", sql);
            Assert.Contains("MES.FVN_ManualComponentDemandExpansion", sql);
            Assert.Contains("TrackingMode<>''VIRTUAL''", sql);
            Assert.Contains("VIRTUAL_EXPLODED", sql);
            Assert.Contains("MAKE_TRACKED", sql);
            Assert.Contains("ProductPartSource", sql);
            Assert.DoesNotContain("INSERT IFS.", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("UPDATE IFS.", sql, StringComparison.OrdinalIgnoreCase);
        }
    }
}
