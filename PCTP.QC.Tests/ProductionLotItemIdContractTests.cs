using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Source-contract guards cho migration 121 và hai màn hình Map IFS: ItemId5 của LOT 20 ký tự (YYMMDD + ItemId5 + Shift2 + Line3 + Machine4)
    /// lấy từ Bravo B20Item.Id, không đoán, không ghi đè map đã có.
    /// </summary>
    public sealed class ProductionLotItemIdContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_requires_106_and_120_and_registers_itself()
        {
            string sql = Read("121_MES_ProductionLotItemIdFromBravo.sql");
            Assert.Contains("MigrationVersion = '106'", sql);
            Assert.Contains("MigrationVersion = '120'", sql);
            Assert.Contains("VALUES ('121'", sql);
        }

        [Fact]
        public void Status_view_uses_the_same_part_set_as_the_variant_screen_and_checks_the_ItemId5_inside_STOCKTP_LOT()
        {
            string sql = Read("121_MES_ProductionLotItemIdFromBravo.sql");
            Assert.Contains("FROM MES.vw_FVN_SalesPartInventoryVariantAdmin AS v", sql);
            Assert.Contains("WHERE v.IsAvailable = 1 AND v.IsActive = 1", sql);
            Assert.Contains("SUBSTRING(s.LOT, 7, 5)", sql);
            Assert.Contains("MISSING_ITEM_ID", sql);
            Assert.Contains("MISMATCH_STOCK_LOT", sql);
            Assert.Contains("CAST(N'PRODUCTION_LOT_ITEM_ID' AS nvarchar(30)) AS StageCode", sql);
            Assert.Contains("CAST(11 AS int) AS StageOrder", sql);
        }

        [Fact]
        public void Import_reads_B20Item_of_the_same_instance_dry_run_by_default_and_never_guesses_or_overwrites()
        {
            string sql = Read("121_MES_ProductionLotItemIdFromBravo.sql");
            Assert.Contains("QUOTENAME(@BravoDatabase) + N'.dbo.B20Item", sql);
            Assert.Contains("@DryRun        bit = 1", sql);
            Assert.Contains("b.CodeKey = UPPER(p.PartNo)", sql);
            Assert.Contains("RIGHT('00000' + CONVERT(varchar(10), BravoId), 5)", sql);
            foreach (string reason in new[]
            {
                "NO_BRAVO_ITEM", "MULTIPLE_BRAVO_IDS", "ID_OVER_5_DIGITS", "STOCK_LOT_MISMATCH",
                "DIFFERS_FROM_EXISTING_MAP", "DUPLICATE_ID_IN_BATCH", "ID_USED_BY_OTHER_PART"
            })
                Assert.Contains(reason, sql);
            // existing mapping is never updated by the import: only INSERT into the map
            Assert.DoesNotContain("UPDATE MES.FVN_ProductionLotItemCodeMap", sql);
            Assert.DoesNotContain("DELETE MES.FVN_ProductionLotItemCodeMap", sql);
        }

        [Fact]
        public void MapCenter_has_stage_11_and_survives_a_missing_migration_121()
        {
            string form = Read("FormIfsMapCenter.source.cs");
            Assert.Contains("Code = \"PRODUCTION_LOT_ITEM_ID\"", form);
            Assert.Contains("new ProductionLotItemIdRepository().GetHub(_site)", form);
            Assert.Contains("lotItemIdHubError", form);
            Assert.Contains("new FormProductionLotItemId(site)", form);
            Assert.Contains("new FormSalesPartInventoryVariant(site)", form);
        }

        [Fact]
        public void Variant_screen_shows_ItemId5_and_opens_the_Item_ID_screen_for_the_selected_part()
        {
            string repo = Read("SalesPartInventoryVariantRepository.source.cs");
            Assert.Contains("LEFT JOIN MES.FVN_ProductionLotItemCodeMap AS m", repo);
            Assert.Contains("m.LegacyItemId5 AS ItemId5", repo);
            string form = Read("FormSalesPartInventoryVariant.source.cs");
            Assert.Contains("ItemIdStatus|Trạng thái Item ID", form);
            Assert.Contains("new FormProductionLotItemId(_site, part.Length == 0 ? null : part)", form);
        }

        [Fact]
        public void Item_id_repository_writes_only_through_procedures_with_the_EDIT_grant()
        {
            string repo = Read("ProductionLotItemIdRepository.source.cs");
            Assert.Contains("MES.usp_FVN_ProductionLotItemCodeMap_Save", repo);
            Assert.Contains("MES.usp_FVN_ProductionLotItemId_ImportBravo", repo);
            Assert.Contains("DemandActionAndScope(", repo);
            Assert.Contains("ConfigurationManager.AppSettings[\"BravoDatabase\"]", repo);
            Assert.DoesNotContain("INSERT ", repo);
            Assert.DoesNotContain("UPDATE MES.", repo);
        }

        [Fact]
        public void Item_id_form_asks_for_confirmation_before_writing_and_shows_the_skipped_parts()
        {
            string form = Read("FormProductionLotItemId.source.cs");
            Assert.Contains("ImportBravo(_site, true)", form);
            Assert.Contains("MessageBoxButtons.YesNo", form);
            Assert.Contains("ImportBravo(_site, false)", form);
            Assert.Contains("SkippedText(", form);
        }
    }
}
