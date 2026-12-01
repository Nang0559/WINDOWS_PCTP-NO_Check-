using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Source-contract guards cho migration 122: Bravo B20Item.Code là mã KHÁCH, ItemId5 phải lấy bằng cách so cả ba mã
    /// (Inventory PartNo, CatalogNo, CustomerPartNo) và không bao giờ chọn theo thứ tự ưu tiên khi các mã cho ra Id Bravo khác nhau.
    /// </summary>
    public sealed class ItemIdBravoThreeCodeMatchContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_requires_121_and_registers_itself()
        {
            string sql = Read("122_MES_ItemIdBravoThreeCodeMatch.sql");
            Assert.Contains("MigrationVersion = '121'", sql);
            Assert.Contains("IFS.FVN_SalesPartCrossReference", sql);
            Assert.Contains("VALUES ('122'", sql);
        }

        [Fact]
        public void Import_compares_part_catalog_and_customer_part_against_bravo_code()
        {
            string sql = Read("122_MES_ItemIdBravoThreeCodeMatch.sql");
            Assert.Contains("b.CodeKey = UPPER(p.PartNo)", sql);
            Assert.Contains("b.CodeKey = UPPER(LTRIM(RTRIM(v.CatalogNo)))", sql);
            Assert.Contains("b.CodeKey = UPPER(LTRIM(RTRIM(t.CustomerPartNo)))", sql);
            Assert.Contains("+CUSTOMER_PART", sql);
            Assert.Contains("t.IsAvailable = 1 AND t.IsActive = 1", sql);
        }

        [Fact]
        public void Different_bravo_ids_are_never_resolved_by_priority()
        {
            string sql = Read("122_MES_ItemIdBravoThreeCodeMatch.sql");
            Assert.Contains("COUNT(DISTINCT BravoId) AS n", sql);
            Assert.Contains("WHEN a.n > 1 THEN 'MULTIPLE_BRAVO_IDS'", sql);
            Assert.Contains("CASE WHEN a.n = 1 THEN a.id END", sql);
            // The 121 priority fallback (priority 2 only when priority 1 is empty) must be gone.
            Assert.DoesNotContain("p1.n IS NULL AND p2.n = 1", sql);
        }

        [Fact]
        public void Existing_121_guards_and_dry_run_default_are_kept()
        {
            string sql = Read("122_MES_ItemIdBravoThreeCodeMatch.sql");
            Assert.Contains("@DryRun        bit = 1", sql);
            foreach (string reason in new[]
            {
                "NO_BRAVO_ITEM", "STOCK_LOT_MISMATCH", "DIFFERS_FROM_EXISTING_MAP", "DUPLICATE_ID_IN_BATCH",
                "ID_USED_BY_OTHER_PART", "ID_OVER_5_DIGITS", "UNCHANGED"
            })
                Assert.Contains(reason, sql);
            Assert.Contains("RIGHT('00000' + CONVERT(varchar(10), BravoId), 5)", sql);
            Assert.DoesNotContain("UPDATE MES.FVN_ProductionLotItemCodeMap", sql);
            Assert.DoesNotContain("DELETE MES.FVN_ProductionLotItemCodeMap", sql);
        }

        [Fact]
        public void Views_expose_customer_codes_without_changing_existing_status_columns()
        {
            string sql = Read("122_MES_ItemIdBravoThreeCodeMatch.sql");
            Assert.Contains("ALTER VIEW MES.vw_FVN_PartCodeTriple", sql);
            Assert.Contains("ALTER VIEW MES.vw_FVN_SalesPartCustomerCodes", sql);
            Assert.Contains("ALTER VIEW MES.vw_FVN_ProductionLotItemIdStatus", sql);
            Assert.Contains("cr.IsPresentInIfs = 1", sql);
            Assert.Contains("CustomerPartNos", sql);
            Assert.DoesNotContain("STRING_AGG", sql);
        }

        [Fact]
        public void Variant_screen_shows_customer_code_next_to_item_id_and_keeps_item_id_button()
        {
            string repo = Read("SalesPartInventoryVariantRepository.source.cs");
            string form = Read("FormSalesPartInventoryVariant.source.cs");
            Assert.Contains("MES.vw_FVN_SalesPartCustomerCodes", repo);
            Assert.Contains("cc.CustomerPairs", repo);
            Assert.Contains("CustomerPairs|Mã khách (CustomerNo: CustomerPartNo)", form);
            Assert.Contains("ItemId5|Item ID LOT (Bravo)", form);
            Assert.Contains("ItemIdStatus|Trạng thái Item ID", form);
            Assert.Contains("ITEM ID LOT…", form);
            Assert.Contains("Color.FromArgb(255, 222, 220)", form);
        }

        [Fact]
        public void Item_id_screen_lists_customer_codes_and_explains_conflicting_bravo_ids()
        {
            string repo = Read("ProductionLotItemIdRepository.source.cs");
            string form = Read("FormProductionLotItemId.source.cs");
            Assert.Contains("CustomerCount, CustomerPartNos", repo);
            Assert.Contains("CustomerPartNos|Mã khách (CustomerNo: CustomerPartNo)", form);
            Assert.Contains("Cell(row, \"Candidates\")", form);
        }

        [Fact]
        public void Migration_123_lets_the_part_equal_to_the_bravo_code_take_the_id_and_reports_variants()
        {
            string sql = Read("123_MES_ItemIdBravoExactPartWins.sql");
            Assert.Contains("MigrationVersion = '122'", sql);
            Assert.Contains("VALUES ('123'", sql);
            Assert.Contains("SET Reason = 'VARIANT_SHARES_BRAVO_ID'", sql);
            Assert.Contains("c.PartNo = k.PartNo AND c.BravoId = k.BravoId AND c.Priority = 1", sql);
            Assert.Contains("c2.BravoId = k.BravoId AND c2.Priority = 1 AND c2.PartNo <> k.PartNo", sql);
            // The variant rule must run before the generic duplicate guard, which stays for parts with no exact owner.
            Assert.True(sql.IndexOf("'VARIANT_SHARES_BRAVO_ID'", StringComparison.Ordinal) < sql.IndexOf("'DUPLICATE_ID_IN_BATCH'", StringComparison.Ordinal));
            // Padding to five digits and the dry-run default are unchanged.
            Assert.Contains("RIGHT('00000' + CONVERT(varchar(10), BravoId), 5)", sql);
            Assert.Contains("@DryRun        bit = 1", sql);
            Assert.DoesNotContain("UPDATE MES.FVN_ProductionLotItemCodeMap", sql);
            Assert.DoesNotContain("DROP CONSTRAINT", sql);
        }

        [Fact]
        public void Skipped_dialog_summarises_the_skip_reasons()
        {
            string form = Read("FormProductionLotItemId.source.cs");
            Assert.Contains("Theo lý do:", form);
            Assert.Contains("SortedDictionary<string, int>", form);
        }

        [Fact]
        public void Migration_124_compare_report_is_read_only_and_checks_all_three_codes_with_or()
        {
            string sql = Read("124_MES_ItemIdBravoCompareReport.sql");
            Assert.Contains("MigrationVersion = '123'", sql);
            Assert.Contains("VALUES ('124'", sql);
            Assert.Contains("b.CodeKey = UPPER(p.PartNo)", sql);
            Assert.Contains("b.CodeKey = UPPER(LTRIM(RTRIM(v.CatalogNo)))", sql);
            Assert.Contains("b.CodeKey = UPPER(LTRIM(RTRIM(t.CustomerPartNo)))", sql);
            Assert.Contains("AS ByPart", sql);
            Assert.Contains("AS ByCatalog", sql);
            Assert.Contains("AS ByCustomer", sql);
            Assert.Contains("'CONFLICT'", sql);
            Assert.DoesNotContain("INSERT MES.FVN_ProductionLotItemCodeMap", sql);
            Assert.DoesNotContain("UPDATE MES.", sql);
            Assert.DoesNotContain("DELETE MES.", sql);
        }

        [Fact]
        public void Item_id_screen_has_a_compare_button_wired_to_the_read_only_report()
        {
            string repo = Read("ProductionLotItemIdRepository.source.cs");
            string form = Read("FormProductionLotItemId.source.cs");
            Assert.Contains("MES.usp_FVN_ProductionLotItemId_BravoCompare", repo);
            Assert.Contains("CompareWithBravo(", repo);
            Assert.Contains("SO SÁNH 3 MÃ", form);
            Assert.Contains("ByCustomer|Bravo Id theo mã khách", form);
        }
    }
}
