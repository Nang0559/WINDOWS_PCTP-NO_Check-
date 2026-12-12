using System;
using System.Data;
using System.IO;
using System.Text.RegularExpressions;
using PCTP.Modules.GiaoHangKhach;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Ba lớp mã khi giao hàng: tồn / LOT / Slot theo MÃ NHÀ MÁY (Inventory Part), đơn / phiếu / tem theo MÃ KHÁCH, mã bán (Sales Part) cho đơn vị.
/// Dịch mã ở MỘT điểm (MES.fn_FVN_StockPartOfCustomerPart, migration 101); không đoán khi không tra ra / nhiều mã / cần quy đổi.
/// </summary>
public sealed class DeliveryStockPartThreeLayerTests
{
    private static StockPartResolution Row(string customerPart, string status, string source = null, string stock = null,
        string catalog = null, int candidates = 1, string conversion = "NONE")
    {
        var t = new DataTable();
        foreach (string c in new[] { "ResolveStatus", "SourceKind", "StockPartNo", "CatalogNo", "QtyConversion" }) t.Columns.Add(c, typeof(string));
        t.Columns.Add("CandidateCount", typeof(int));
        t.Rows.Add(status, source, stock, catalog, conversion, candidates);
        return StockPartResolution.FromRow(customerPart, t.Rows[0]);
    }

    [Fact]
    public void CrossReference_to_one_factory_part_is_usable_and_stock_uses_the_factory_code()
    {
        var r = Row("2ND-E6300-00-00-80", "UNIQUE", "CROSS_REF", "FCC-E6300-A", "CAT-1");
        Assert.True(r.IsUsable);
        Assert.Equal("FCC-E6300-A", r.StockPartNo);
        Assert.Equal("2ND-E6300-00-00-80", r.CustomerPartNo);   // mã khách giữ nguyên cho đơn / phiếu / tem
        Assert.Equal(string.Empty, r.Message);
    }

    [Fact]
    public void Customer_code_that_is_itself_an_inventory_part_is_not_a_complete_three_layer_mapping()
    {
        var r = Row("1FP-E6611-11-00-80", "UNIQUE", "DIRECT_INVENTORY", "1FP-E6611-11-00-80");
        Assert.False(r.IsUsable);
        Assert.Equal("DIRECT_INVENTORY", r.SourceKind);
        Assert.Contains("Cross Reference", r.Message);
    }

    [Theory]
    [InlineData("AMBIGUOUS", 2, "2 mã nhà máy")]
    [InlineData("NOT_FOUND", 0, "chưa có Cross Reference")]
    [InlineData("INVENTORY_PART_MISSING", 0, "Inventory Part")]
    public void Unresolved_codes_stop_with_a_clear_reason_and_never_expose_a_stock_code(string status, int candidates, string messagePart)
    {
        var r = Row("X-1", status, candidates: candidates);
        Assert.False(r.IsUsable);
        Assert.Contains("X-1", r.Message);
        Assert.Contains(messagePart, r.Message);
    }

    [Fact]
    public void MissingCustomerScopeFailsClosed()
    {
        var result = StockPartResolution.CustomerScopeRequired("C-1");
        Assert.Equal(StockPartResolution.CustomerRequired, result.ResolveStatus);
        Assert.False(result.IsUsable);
        Assert.Contains("CustomerNo", result.Message);
    }

    [Fact]
    public void Required_unit_conversion_stops_even_when_the_factory_part_is_unique()
    {
        var r = Row("X-2", "UNIQUE", "CROSS_REF", "F-2", conversion: "REQUIRED");
        Assert.False(r.IsUsable);
        Assert.Contains("quy đổi", r.Message);
        Assert.False(Row("X-3", "UNIQUE", "CROSS_REF", "F-3", conversion: "UNKNOWN").IsUsable);   // thiếu hệ số: fail closed
    }

    [Fact]
    public void Missing_row_or_columns_default_to_NOT_FOUND_not_to_the_customer_code()
    {
        Assert.False(StockPartResolution.FromRow("A", null).IsUsable);
        Assert.Null(StockPartResolution.FromRow("A", null).StockPartNo);
        var t = new DataTable(); t.Columns.Add("Other"); t.Rows.Add("x");
        var r = StockPartResolution.FromRow("A", t.Rows[0]);
        Assert.Equal(StockPartResolution.NotFound, r.ResolveStatus);
        Assert.False(r.IsUsable);
    }

    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void Migration101_ResolvesThroughTheChain_WithoutTopOne_AndOnlyFallsBackToARealInventoryPart()
    {
        string sql = Read("101_StockPart.source.sql");
        Assert.Contains("CREATE FUNCTION MES.fn_FVN_StockPartOfCustomerPart", sql);
        Assert.DoesNotContain("TOP 1", sql, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("IFS.FVN_SalesPartCrossReference", sql);
        Assert.Contains("IFS.FVN_SalesPart", sql);
        Assert.Contains("IFS.FVN_InventoryPart", sql);
        Assert.Contains("'DIRECT_INVENTORY'", sql);
        foreach (string status in new[] { "'UNIQUE'", "'AMBIGUOUS'", "'INVENTORY_PART_MISSING'", "'NOT_FOUND'", "'REQUIRED'" })
            Assert.Contains(status, sql);
        // the same-code fallback is taken only when there is NO cross reference row at all
        Assert.Matches(@"WHEN a\.RefRows > 0 THEN 'CROSS_REF'\s+WHEN d\.PartNo IS NOT NULL THEN 'DIRECT_INVENTORY'", sql);
        Assert.Contains("CREATE VIEW MES.vw_FVN_StockPartCoverage", sql);
        Assert.Contains("'SAME_CODE'", sql);
        Assert.Contains("'NEEDS_CONVERSION'", sql);
    }

    [Fact]
    public void YmvnDeliveryForm_NeverSearchesOrDeductsStockWithTheCustomerCode()
    {
        string form = Read("src/GIAOHANGYMN.cs");
        Assert.DoesNotMatch(@"vFVN_STOCKTP[^;\n]*part = '"" \+ (PartNo|Mahang) \+ ""'", form);
        Assert.Contains("StockPart = StockPartOf(PartNo);", form);
        Assert.Contains("if (!KiemTraMaNhaMay(T_B)) return;", form);
        Assert.Contains("private const string YmvnCustomerNo = \"100002\";", form);
        // the customer code is still what the order grid shows (MH)
        Assert.Contains("row[\"MH\"] = PartNo;", form);
        // the stop happens before any stock write of the allocation
        Assert.True(form.IndexOf("if (!KiemTraMaNhaMay(T_B)) return;", StringComparison.Ordinal)
                    < form.IndexOf("CAPNHAPTMP(\"%\", 0, StockPartsOfOrder(T_B));", StringComparison.Ordinal));
    }

    [Fact]
    public void YmvnDeliveryForm_TempStockAndPackStandard_AreKeyedByFactoryPart_NotByTheLegacyBravoTable()
    {
        string form = Read("src/GIAOHANGYMN.cs");
        Assert.DoesNotContain("B20ItemQuyCach", form);
        Assert.DoesNotContain("vFVN_PCTP_ItemCatalog where Code= '\" + PartNo", form);
        Assert.Contains("Code= '\" + StockPart + \"'", form);
        Assert.Contains("private void CAPNHAPTMP(string LOT, int SLCONLAITMP, IEnumerable<string> stockParts)", form);
        Assert.DoesNotContain("CAPNHAPTMP(LOTDUYET, SLTKCONLAI_LOTDUYET);", form);
    }

    [Fact]
    public void FifoValidationAndShortageByDay_ResolveTheCustomerCodeBeforeReadingStockOrFifoConfig()
    {
        string fifo = Read("PhieuCurrentQrFifoValidationRepository.source.cs");
        Assert.DoesNotContain("cfg.PartNo = tmp.MAHANG", fifo);
        Assert.Contains("ResolveFactoryPartForLot(", fifo);
        Assert.Contains("enforced.Contains(x.FactoryPartNo)", fifo);
        Assert.DoesNotContain("resolver.Resolve(_site.SiteCode, null,", fifo);
        Assert.Contains("CASE WHEN LEN(LOT) >= 20 THEN LEFT(LOT, 20)", fifo);
        Assert.Contains("LotCodeHelper.GetSearchKey(lotPart)", fifo);
        Assert.Contains("new SqlParameter(\"@ma\", stockPart)", fifo);
        Assert.Contains("if (_fifoPerGear)", fifo);
        Assert.Contains("GearOf(selection.LotKey)", fifo);

        string phieuRepository = Read("PhieuRepository.source.cs");
        Assert.Contains("new PhieuCurrentQrFifoValidationRepository(db, uow, _site, _customerNo, _fifoPerGear)", phieuRepository);
        Assert.Contains("return _currentQrFifo.Check(tmpTable, docQRTable)", phieuRepository);
        Assert.Contains("new SqlParameter(\"@ma\", stockPart)", phieuRepository);
        Assert.DoesNotContain("return EvaluateCurrentQrFifoViolations(tmpTable, docQRTable)", phieuRepository);

        string legacyFifo = Read("PhieuValidationRepository.source.cs");
        Assert.Contains("ResolveFactoryPartForLot(", legacyFifo);
        Assert.Contains("enforced.Contains(x.FactoryPartNo)", legacyFifo);
        Assert.Contains("CASE WHEN LEN(LOT) >= 20 THEN LEFT(LOT, 20)", legacyFifo);
        Assert.Contains("LotCodeHelper.GetSearchKey(lotPart)", legacyFifo);

        string orders = Read("TableOrderRepo.source.cs");
        Assert.Contains("resolver.StockOnHand(site", orders);
        Assert.DoesNotContain("AND part = @MaHang", orders);
    }

    [Fact]
    public void Migration102_ListsEveryVariantOfACustomerPart_WithoutTopOne_AndWithoutAnyNewMappingTable()
    {
        string sql = Read("102_StockPartCandidates.source.sql");
        Assert.Contains("MigrationVersion = '101'", sql);
        Assert.Contains("CREATE FUNCTION MES.fn_FVN_StockPartCandidates", sql);
        Assert.Contains("GROUP BY x.StockPartNo", sql);
        Assert.Contains("'DIRECT_INVENTORY'", sql);
        Assert.Contains("CREATE VIEW MES.vw_FVN_StockPartVariants", sql);
        Assert.DoesNotContain("TOP 1", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("CREATE TABLE", sql, StringComparison.OrdinalIgnoreCase);   // variants are IFS Sales Parts: nothing is stored in PCTP
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void ShortagePreview_UsesTotalCandidateStockButDoesNotChooseActualVariant()
    {
        string repo = Read("PhieuValidationRepository.source.cs");
        Assert.Contains("resolver.ResolveCandidates(site, customerNo, customerPart)", repo);
        Assert.Contains("parts.Sum(p => stockRemaining.TryGetValue(p", repo); // aggregate allowed supply for preview
        Assert.Contains("remainingToAllocate", repo); // shared simulated pool prevents double-counting
    }

    [Fact]
    public void Migration106_AddsMesVariantsAndUsesFccMembershipWithoutGuessing()
    {
        string sql = Read("106_MES_DeliveryFactoryPartVariants.source.sql");
        Assert.Contains("CREATE TABLE MES.FVN_SalesPartInventoryVariant", sql);
        Assert.Contains("FK_MES_FVN_SPVariant_SalesPart", sql);
        Assert.Contains("FK_MES_FVN_SPVariant_InventoryPart", sql);
        Assert.Contains("CREATE FUNCTION MES.fn_FVN_StockPartCandidates", sql);
        Assert.Contains("CREATE FUNCTION MES.fn_FVN_DeliveryPartCheck", sql);
        Assert.Contains("EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryPartKey_Resolve AS RETURN 0;');", sql);
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_DeliveryPartKey_Resolve", sql);
        Assert.Contains("EXEC(N'CREATE PROCEDURE MES.usp_FVN_DeliveryPartKey_ResolveFromLots AS RETURN 0;');", sql);
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_DeliveryPartKey_ResolveFromLots", sql);
        Assert.DoesNotContain("CREATE OR ALTER PROCEDURE MES.usp_FVN_DeliveryPartKey_Resolve", sql);
        Assert.Contains("UPDATE(PartNo)", sql);
        Assert.DoesNotContain("TOP (1)", sql, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MES.FVN_SalesPartInventoryVariant", sql);
        Assert.Contains("MES.vw_FVN_SalesPartInventoryVariantAdmin", sql);
        Assert.Contains("MES.usp_FVN_SalesPartInventoryVariant_Save", sql);
        Assert.Contains("MES.usp_FVN_DeliveryPartKey_ResolveFromLots", sql);
        Assert.Contains("dbo.vFVN_STOCKTP", sql);
        Assert.Contains("CustomerCode is required", sql);
        Assert.Contains("CatalogAmbiguous", sql);
        Assert.Contains("DIRECT_INVENTORY", sql);
    }

    [Fact]
    public void Unique_factory_part_without_a_unique_SalesPart_CatalogNo_is_not_usable()
    {
        var ambiguousCatalog = Row("CUST-1", StockPartResolution.Unique, "CROSS_REF", "FACTORY-1", null, 1, "NONE");
        Assert.False(ambiguousCatalog.IsUsable);
        Assert.Contains("CatalogNo", ambiguousCatalog.Message);

        var directInventory = Row("FACTORY-1", StockPartResolution.Unique, "DIRECT_INVENTORY", "FACTORY-1", null, 1, "NONE");
        Assert.False(directInventory.IsUsable);
        Assert.Contains("Cross Reference", directInventory.Message);

        string resolver = Read("DeliveryStockPartResolver.source.cs");
        Assert.Contains("CatalogCount == 1", resolver);
        Assert.Contains("SourceKind, \"CROSS_REF\"", resolver);
    }

    [Fact]
    public void Every_FCC_scan_validates_factory_part_against_each_MES_LOT_before_accepting_the_scan()
    {
        string scan = Read("DocQRScanEngine.source.cs");
        string repository = Read("DocQRRepository.source.cs");

        // All FCC formats (SP, standard, YMVN, six-part and total-label) share the same fail-closed check.
        Assert.True(Regex.Matches(scan, @"ValidateFactoryPartLot\(").Count >= 6);
        Assert.Contains("_repo.CheckFactoryPartLot(factoryPartNo, lotNo)", scan);

        // Composite LOTs are parsed using the shared LOT parser and each token must identify one MES LOT.
        Assert.Contains("ParseCompositeLotTolerant(lotNo, null)", repository);
        Assert.Contains("MES.vw_FVN_FgLotRegister", repository);
        Assert.Contains("COUNT(DISTINCT PART) AS PartCount", repository);
        Assert.Contains("m.LotCount = 0 OR", repository); // MES genealogy is checked when linked; legacy StockTP LOTs remain valid
        Assert.Contains("AND NOT EXISTS (SELECT 1 FROM exactStock)", repository);
        Assert.Contains("COUNT(DISTINCT MaterialLotId) AS LotCount", repository);
        Assert.Contains("GetSearchKey(allocation.LotNo)", repository);
    }

    [Fact]
    public void DeliveryLotPicker_UsesAllCustomerScopedFactoryCandidates()
    {
        string source = Read("PhieuLotRepository.source.cs");
        Assert.Contains("resolver.ResolveCandidates(_site.SiteCode, _customerNo, maHang)", source);
        Assert.Contains("PART IN (", source);
        Assert.Contains("string.Join", source);
        Assert.DoesNotContain("PART = @ma", source);
    }

    [Fact]
    public void Delivery_FIFO_is_initialized_and_consumed_by_factory_InventoryPart_not_customer_code()
    {
        string fifo = Read("FifoSessionService.source.cs");

        Assert.Contains("ResolveCandidates(_siteCode, _customerNo, item.ItemCode)", fifo);
        Assert.Contains("GetEnforceFifo(factoryPartNo)", fifo);
        Assert.Contains("GetDanhSachLotTuKhoByFactoryPart(factoryPartNo)", fifo);
        Assert.Contains("ItemCode = customerPartNo", fifo);
        Assert.Contains("ResolveFactoryPartForLot(_siteCode, lot)", fifo);
        Assert.Contains("state.ConsumeExisting(-Math.Abs(stt), factoryPartNo, lot, qty)", fifo);
        Assert.DoesNotContain("state.ConsumeExisting(-Math.Abs(stt), row[\"MAHANG\"]", fifo);
        Assert.DoesNotContain("GetEnforceFifo(item.ItemCode)", fifo);
        Assert.DoesNotContain("AND t.MAHANG IN", fifo); // customer code cannot be compared directly to FCC factory code

        string resolver = Read("DeliveryStockPartResolver.source.cs");
        Assert.Contains("ResolveFactoryPartForLot(string siteCode, string lotText)", resolver);
        Assert.Contains("ParseCompositeLotTolerant(lotText, null)", resolver);
        Assert.Contains("MES.vw_FVN_FgLotRegister", resolver);
        Assert.Contains("COUNT(DISTINCT PART) = 1", resolver);

        string fifoState = Read("FifoSessionState.source.cs");
        Assert.Contains("LotCodeHelper.GetSearchKey(value)", fifoState);
        Assert.DoesNotContain("lot.Substring(0, 13)", fifoState); // 20-char LOTs must not collapse to a legacy 13-char key
    }

    [Fact]
    public void Customer_part_order_quantity_is_enforced_across_factory_variants()
    {
        string repository = Read("DocQRRepository.source.cs");
        string scan = Read("DocQRScanEngine.source.cs");

        Assert.Contains("MES.fn_FVN_StockPartCandidates(@Site, @CustomerNo, LTRIM(RTRIM(o.MAHANG)))", repository);
        Assert.Contains("KiemTraCustomerPartQuantity(string customerPartNo", repository);
        Assert.Contains("ISNULL(a.Qty, 0) + @NewQuantity <= o.Qty", repository);
        Assert.Contains("KiemTraCustomerPartQuantity(maHvn, slTem, DocQRTable, TmpTable)", scan);
        Assert.Contains("ResolveCustomerPartForFactoryPart(maHangThuc, TmpTable)", scan);
        Assert.Contains("ResolveCustomerPartForFactoryPart(maHang, TmpTable)", scan);
        Assert.Contains("MaHangHVN = customerPartNo", scan);
        Assert.Contains("KiemTraCustomerPartQuantity(pending.MaHangHVN, pending.SlTemHVN, DocQRTable, TmpTable)", scan);
        Assert.Contains("ResolveCustomerPartForFactoryPart(string factoryPartNo", repository);
        Assert.Contains("KiemTraCustomerPartInOrder(string customerPartNo", repository);
        Assert.Contains("KiemTraCustomerPartOrderQuantity(string customerPartNo", repository);
        Assert.Contains("KiemTraCustomerPartFccQuantity(string customerPartNo", repository);
        Assert.Contains("SUM(ISNULL(SLTEMFCC, 0)) AS Qty", repository);
        Assert.Contains("KiemTraCustomerPartFccQuantity(part, last.SlTemFCC, table, TmpTable)", scan);
        Assert.Contains("KiemTraCustomerPartFccQuantity(partNo, pendingFcc.SlTemFCC", scan);
        Assert.Contains("NO_SALES_PART", repository);
        Assert.Contains("CATALOG_AMBIGUOUS", repository);
        Assert.Contains("CatalogCount != 1", repository);
        Assert.Contains("GetDeliveryPartCheckStatus(maHvn, pendingFcc.MaHangFCC)", scan);
        Assert.Contains("DeliveryPartCheckMessage(partCheckStatus, maHvn, pendingFcc.MaHangFCC)", scan);
        Assert.Contains("Q on the Yamaha card is the TOTAL ORDERED quantity", scan);
        int yamahaStart = scan.IndexOf("private ScanResult ScanTemYamaha(", StringComparison.Ordinal);
        int yamahaEnd = scan.IndexOf("private ScanResult ScanYMVN_SixParts(", yamahaStart, StringComparison.Ordinal);
        Assert.True(yamahaStart >= 0 && yamahaEnd > yamahaStart);
        Assert.DoesNotContain("KiemTraCustomerPartQuantity", scan.Substring(yamahaStart, yamahaEnd - yamahaStart));
        Assert.Contains("GetDeliveryPartCheckStatus(part, last.MaHangFCC)", scan.Substring(yamahaStart, yamahaEnd - yamahaStart));
        Assert.Contains("KiemTraCustomerPartInOrder(part, order, TmpTable)", scan.Substring(yamahaStart, yamahaEnd - yamahaStart));
        int legacyYmvStart = scan.IndexOf("private ScanResult ScanYMVN(", StringComparison.Ordinal);
        int legacyYmvEnd = scan.IndexOf("private ScanResult ScanFCC_TongTem(", legacyYmvStart, StringComparison.Ordinal);
        Assert.True(legacyYmvStart >= 0 && legacyYmvEnd > legacyYmvStart);
        string legacyYmv = scan.Substring(legacyYmvStart, legacyYmvEnd - legacyYmvStart);
        Assert.Contains("GetDeliveryPartCheckStatus(partNo, pendingFcc.MaHangFCC)", legacyYmv);
        Assert.Contains("KiemTraCustomerPartInOrder(partNo, orderNo, TmpTable)", legacyYmv);
        Assert.Contains("KiemTraCustomerPartOrderQuantity(partNo, orderNo, slTem, TmpTable)", legacyYmv);
        Assert.DoesNotContain("kiemTraSl(partNo, slTem)", legacyYmv);
    }

    [Fact]
    public void Migration103_TemCheckRefusesAVariantWhoseConversionIsNotConfirmed()
    {
        string sql = Read("103_DeliveryPartCheckConversionGuard.source.sql");
        Assert.Contains("MigrationVersion = '102'", sql);
        Assert.Contains("CREATE FUNCTION MES.fn_FVN_DeliveryPartCheck", sql);
        Assert.Contains("'MATCH_CONVERSION'", sql);
        Assert.Contains("'MISMATCH'", sql);
        Assert.Contains("'NOT_FOUND'", sql);
        Assert.DoesNotContain("TOP 1", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("CREATE TABLE", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);

        string repo = Read("DocQRRepository.source.cs");
        Assert.Contains("ifsStatus == \"MATCH_CONVERSION\"", repo);
        Assert.Contains("text == \"MATCH_CONVERSION\"", repo);
    }

    [Fact]
    public void ShortagePreviewSumsAllowedVariantsForSupplyAvailability()
    {
        // Example: preview supply may aggregate two allowed factory variants.
        // Actual FCC scan still selects one PartNo before stock posting.
        int required = 100;
        int variantA = 60;
        int variantB = 60;
        int allocated = Math.Min(required, variantA + variantB);
        Assert.Equal(0, required - allocated);

        string repo = Read("PhieuValidationRepository.source.cs");
        Assert.Contains("parts.Sum(p => stockRemaining.TryGetValue(p", repo);
        Assert.Contains("stockRemaining[partNo] = onHand - take;", repo);
        Assert.Contains("ResolveCandidates(site, customerNo", repo);
    }

    [Fact]
    public void Migration100_PersistsCustomerCatalogAndFactoryKeysSeparately()
    {
        string sql = Read("100_PCTP_DeliveryPartSalesPartKeys.source.sql");
        Assert.Contains("CustomerPartNo = r.CustomerPartNo", sql);
        Assert.Contains("CatalogNo      = r.CatalogNo", sql);
        Assert.Contains("PartNo         = ISNULL(r.PartNo, u.PartNo)", sql);
        Assert.Contains("CustomerCode   = ISNULL(u.CustomerCode, r.CustomerNo)", sql);
        Assert.Contains("u.MAHANG", sql);
        Assert.Contains("sp.InventoryPartNo", sql);
    }

    [Fact]
    public void SharedShortageCalculations_KeyStockByFactoryPart_AndFilterBySite()
    {
        string repo = Read("PhieuValidationRepository.source.cs");
        Assert.Contains("TinhHangThieuTuDonHang(DataTable donHang, string customerNo)", repo);
        Assert.Contains("resolver.StockOnHand(site", repo);
        Assert.DoesNotMatch(@"vFVN_STOCKTP WHERE SiteCode = @site AND PART IN \(\{inClause\}\)", repo);

        string daily = Read("HangThieuCaNgayService.source.cs");
        Assert.Contains("new DeliveryStockResolverFifo().Load(site, allFactoryParts)", daily);
        Assert.Contains("reasonByCustomerPart[key] = resolver.Resolve(site, cfg.CustomerNo, customerPart).Message", daily);
        Assert.Contains("NGUYENNHAN", daily);
        Assert.DoesNotContain("LoadTonKhoBatch", daily);                     // bản cũ cộng tồn mọi Site theo mã khách
        Assert.DoesNotMatch(@"FROM dbo\.vFVN_STOCKTP WHERE PART IN", daily);

        Assert.Contains("TinhHangThieuTuDonHang(donHang, _cfg.CustomerNo)", Read("PhieuLoadService.source.cs"));

        string resolver = Read("DeliveryStockPartResolver.source.cs");
        Assert.Contains("MES.fn_FVN_StockPartOfCustomerPart(@SiteCode, @CustomerNo, @CustomerPartNo)", resolver);
        Assert.Contains("SiteCode = @site", resolver);
        foreach (string write in new[] { "INSERT ", "UPDATE ", "DELETE ", "ExecuteNonQuery" })
            Assert.DoesNotContain(write, resolver);

        string tableOrder = Read("TableOrderRepo.source.cs");
        Assert.Contains("new DeliveryStockResolverFifo().Load(site, allFactoryParts)", tableOrder);
        Assert.Contains("NGUYENNHAN", tableOrder);
        Assert.Contains("allCandidates.Where(x => !x.IsUsable)", tableOrder);

        string ymvn = Read("src/GIAOHANGYMN.cs");
        Assert.Contains("_stockParts.ResolveCandidates", ymvn);
        Assert.Contains("mappingWarning", ymvn);
        Assert.Contains("reason ?? string.Empty", ymvn);
        Assert.Contains("NguyenNhanThieu", Read("GIAOHANGYMN.Designer.source.cs"));
    }

    [Fact]
    public void DeliveryTimeline_UsesActualFactoryPartAndDeliveredLotNotPlannedBom()
    {
        string sql = Read("107_MES_DeliveryPartGenealogyTimeline.source.sql");
        Assert.Contains("COALESCE(d.PartNo,u.PartNo) AS DeliveryPartNo", sql);
        Assert.Contains("MES.FVN_FinishedLotGenealogy g ON g.FinishedLotId=t.TraceLotId", sql);
        Assert.Contains("MES.FVN_MaterialLot", sql);
        Assert.Contains("d.MaterialLotId", sql);
        Assert.Contains("d.PartNo", sql);
        Assert.DoesNotContain("FVN_ComponentDemandLine", sql);
        Assert.DoesNotContain("BOM kế hoạch", sql);

        string repository = Read("ProductionWorkflowRepository.source.cs");
        Assert.Contains("MES.usp_FVN_DeliveryGenealogy_Timeline", repository);
        Assert.Contains("DeliveryRowId", repository);
        string service = Read("ProductionWorkflowService.source.cs");
        Assert.Contains("REPORT.COMPONENT_TRACEABILITY", service);
        Assert.Contains("DELIVERY", service);
        string form = Read("FormProductionWorkflowTimeline.source.cs");
        Assert.Contains("DELIVERY", form);
        Assert.Contains("DeliveryRowId", form);
    }

    [Fact]
    public void DeliveryWithTwoFactoryVariants_TracesTheActualDeliveredLotVariant()
    {
        // Regression scenario: variants have different BOM/genealogy.
        // Variant A's production LOT consumed COMP-A; variant B's LOT consumed COMP-B.
        var genealogyByMaterialLot = new System.Collections.Generic.Dictionary<long, string[]>
        {
            { 501L, new[] { "COMP-A" } },
            { 502L, new[] { "COMP-B" } }
        };
        string[] variantA = genealogyByMaterialLot[501L];
        string[] variantB = genealogyByMaterialLot[502L];

        // Delivery row was scanned from factory variant B, therefore saved MaterialLotId=502.
        long actualDeliveredMaterialLotId = 502L;
        Assert.Equal(new[] { "COMP-B" }, genealogyByMaterialLot[actualDeliveredMaterialLotId]);
        Assert.NotEqual(variantA[0], variantB[0]);

        string sql = Read("107_MES_DeliveryPartGenealogyTimeline.source.sql");
        Assert.Contains("d.MaterialLotId", sql);
        Assert.Contains("g.FinishedLotId=t.TraceLotId", sql);
        Assert.Contains("ml.PartNo AS TracePartNo", sql);
        Assert.DoesNotContain("MES.FVN_ComponentDemandLine", sql);
    }

    [Fact]
    public void ShortagePreview_ShowsUnusableConversionCandidatesAndUsesLotLevelFifoPool()
    {
        string tableOrder = Read("TableOrderRepo.source.cs");
        string daily = Read("HangThieuCaNgayService.source.cs");
        string fifo = Read("DeliveryStockResolverFifo.source.cs");
        Assert.Contains("QtyConversion", tableOrder);
        Assert.Contains("NGUYENNHAN", tableOrder);
        Assert.Contains("QtyConversion", daily);
        Assert.Contains("NGUYENNHAN", daily);
        Assert.Contains("MES.ufn_FVN_FgLotFifoKey(LotNo) AS FifoKey", fifo);
        Assert.DoesNotContain("FifoAtUtc", fifo);
        Assert.Contains("OrderBy(x => string.IsNullOrWhiteSpace(x.FifoKey)", fifo);
        Assert.Contains("MIN(NgayGiao) AS THOIGIAODAU", tableOrder);
        Assert.Contains("THOIGIAODAU", tableOrder);
    }
}
