using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract guards for migration 098 and the IFS-first part check in DocQRRepository.KiemTraTemMa.</summary>
    public sealed class DeliveryPartIfsCompareContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_ChecksMembershipAndNeverTakesTopOne()
        {
            string sql = Read("098_DeliveryPartIfsCompare.source.sql");
            Assert.Contains("'NOT_FOUND'", sql);
            Assert.Contains("'MATCH'", sql);
            Assert.Contains("'MISMATCH'", sql);
            Assert.DoesNotContain("TOP 1", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
            Assert.Contains("x.IsPresentInIfs = 1", sql);
            Assert.Contains("sp.IsPresentInIfs = 1", sql);
            Assert.Contains("x.SiteCode = @SiteCode AND x.CustomerNo = @CustomerNo", sql);
        }

        [Fact]
        public void Migration_IsReadOnly_AndRequires097()
        {
            string sql = Read("098_DeliveryPartIfsCompare.source.sql");
            Assert.Contains("MigrationVersion = '097'", sql);
            Assert.DoesNotContain("UPDATE ", sql);
            Assert.DoesNotContain("DELETE ", sql);
            Assert.DoesNotContain("tbl_QR_ComparePart SET", sql);
        }

        [Fact]
        public void KiemTraTemMa_UsesIFSOnlyAndFailsClosed()
        {
            string src = Read("DocQRRepository.source.cs");
            Assert.Contains("MES.fn_FVN_DeliveryPartCheck", src);
            Assert.Contains("return string.Equals(ifsStatus, \"MATCH\", StringComparison.OrdinalIgnoreCase)", src);
            Assert.Contains("return \"ERROR\";", src);
            Assert.DoesNotContain("FROM tbl_QR_ComparePart", src);
            Assert.DoesNotContain("UseIfsPartCompare", src);
        }

        [Fact]
        public void Migration104_RetiresComparePartAndKeepsIFSInventoryPartFallbackExplicit()
        {
            string sql = Read("104_MES_DeliveryPartIfsOnlyAndRetireComparePart.source.sql");
            Assert.Contains("MigrationVersion = '103'", sql);
            Assert.Contains("MES.fn_FVN_DeliveryPartCheck", sql);
            Assert.Contains("FVN_Archive_QR_ComparePart", sql);
            Assert.Contains("'MATCH_CONVERSION'", Read("103_DeliveryPartCheckConversionGuard.source.sql"));
            Assert.Contains("IFS.FVN_InventoryPart", sql);
        }
        [Fact]
        public void FccScan_ValidatesCustomerOrderMappingAndStockLotTogether()
        {
            string validation = Read("PhieuValidationRepository.source.cs");
            Assert.Contains("MES.fn_FVN_DeliveryPartCheck(@site, @customer, o.MAHANG, @factory)", validation);
            Assert.Contains("CheckStatus = 'MATCH'", validation);

            string scan = Read("DocQRScanEngine.source.cs");
            Assert.Contains("_repo.CheckFactoryPartLot", scan);
            Assert.Contains("PART của LOT", scan);

            string qrRepo = Read("DocQRRepository.source.cs");
            Assert.Contains("MES.vw_FVN_FgLotRegister", qrRepo);
            Assert.Contains("CheckFactoryPartLot", qrRepo);
        }

        [Fact]
        public void FccScanUsesCustomerPartMappingAndChecksFactoryLot()
        {
            string validation = Read("PhieuValidationRepository.source.cs");
            Assert.Contains("MES.fn_FVN_DeliveryPartCheck(@site, @customer, o.MAHANG, @factory)", validation);
            Assert.Contains("CheckStatus = 'MATCH'", validation);

            string scan = Read("DocQRScanEngine.source.cs");
            Assert.Contains("_repo.CheckFactoryPartLot", scan);

            string qrRepository = Read("DocQRRepository.source.cs");
            Assert.Contains("MES.vw_FVN_FgLotRegister", qrRepository);
            Assert.Contains("CheckFactoryPartLot", qrRepository);

            string fifo = Read("PhieuRepository.source.cs");
            Assert.Contains("q.FactoryPartNo", fifo);
            Assert.Contains("fifoEnforcedParts.Contains((r[\"FactoryPartNo\"]?.ToString()", fifo);
            Assert.DoesNotContain("cfg.PartNo = tmp.MAHANG", fifo);
        }

        [Fact]
        public void MesVariantMappingHasSiteScopedUiAndAuditedSave()
        {
            string repository = Read("SalesPartInventoryVariantRepository.source.cs");
            Assert.Contains("MES.usp_FVN_SalesPartInventoryVariant_Save", repository);
            Assert.Contains("DemandActionAndScope", repository);
            Assert.Contains("GetVariants", repository);

            string form = Read("FormSalesPartInventoryVariant.source.cs");
            Assert.Contains("AuthorizationGuard.Demand", form);
            Assert.Contains("SaveVariant", form);
            Assert.Contains("MappingSource", form);

            string menu = Read("Main_APP.Menu.source.cs");
            Assert.Contains("OpenSalesPartInventoryVariant", menu);
            Assert.Contains("FormSalesPartInventoryVariant", menu);
        }

        [Fact]
        public void Migration105_ResolvesSavedKeysAndClearsStaleAmbiguousFactoryPart()
        {
            string sql = Read("105_MES_DeliveryPartKeysOnSave.source.sql");
            Assert.Contains("AFTER INSERT, UPDATE", sql);
            Assert.Contains("MES.usp_FVN_DeliveryPartKey_Resolve", sql);
            Assert.Contains("CatalogNo = @CatalogNo", sql);
            Assert.Contains("PartNo = @PartNo", sql);
            Assert.Contains("IF @PartCount <> 1 SET @PartNo = NULL", sql);
            Assert.Contains("MigrationVersion = '104'", sql);
        }

    }
}
