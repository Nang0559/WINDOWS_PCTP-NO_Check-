using System;
using System.Data;
using System.IO;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class ProductionOutputRoutingAndPrintTests
    {
        private static string Source(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void SelectedCustomerNeverFallsBackToGeneralOrSiteDefaultRule()
        {
            string sql = Source("256_production_output_routing.sql");
            Assert.Contains("AND (r.CustomerNo=@CustomerNo OR (r.CustomerNo IS NULL AND @CustomerNo IS NULL))", sql);
            Assert.DoesNotContain("AND (r.CustomerNo IS NULL OR r.CustomerNo=@CustomerNo)", sql);
            Assert.Contains("LỖI CẤU HÌNH", Source("FormProductionOutputDistribution.source.cs"));
        }

        [Fact]
        public void Vn2wDefaultIsSeededFromItsOwnFinishedGoodsLocation()
        {
            string sql = Source("256_production_output_routing.sql");
            Assert.Contains("sm.SiteCode=N'VN2W' AND sm.LocationNo=N'40-FG-DOMESTIC'", sql);
            Assert.Contains("HAVING COUNT(*)=1", sql);
        }

        [Fact]
        public void SeveralSalesPartsRequireAnExplicitChoice()
        {
            string form = Source("FormProductionOutputDistribution.source.cs");
            Assert.Contains("if (_salesPart.Properties.Items.Count == 1) _salesPart.SelectedIndex = 0;", form);
            Assert.DoesNotContain("if (_salesPart.Properties.Items.Count > 0) _salesPart.SelectedIndex = 0;", form);
        }

        [Theory]
        [InlineData(950, 100, 1000, "9 thùng x 100 + 1 thùng x 50 (1 pallet)")]
        [InlineData(500, 100, 500, "5 thùng x 100 (1 pallet)")]
        [InlineData(500, 100, 250, "4 thùng x 100 + 2 thùng x 50 (2 pallet)")]
        [InlineData(30, 100, 500, "1 thùng x 30 (1 pallet)")]
        public void PackingDescriptionFollowsPalletThenCartonSplit(int qty, int perCarton, int perPallet, string expected)
        {
            Assert.Equal(expected, ProductionOutputPrintData.DescribePacking(qty, perCarton, perPallet));
        }

        [Fact]
        public void PrintDataHasOneVoucherPerPalletAndOneLabelPerCarton()
        {
            var rows = new DataTable();
            foreach (string c in new[] { "PalletId", "PalletNo", "CartonNo", "PartNo", "CustomerNo", "CustomerName",
                "InternalLotNo", "ProductionLotCode", "OrderNo", "PalletQrPayload", "CartonQrPayload" })
                rows.Columns.Add(c, typeof(string));
            rows.Columns.Add("PalletQty", typeof(decimal));
            rows.Columns.Add("CartonQty", typeof(decimal));
            rows.Rows.Add("1", "1", "1", "P1", "100001", "HVN", "LOT1", "PL1", "WO-1", "PQ1", "CQ1", 200m, 100m);
            rows.Rows.Add("1", "1", "2", "P1", "100001", "HVN", "LOT1", "PL1", "WO-1", "PQ1", "CQ2", 200m, 100m);
            rows.Rows.Add("2", "2", "1", "P1", DBNull.Value, DBNull.Value, "LOT1", DBNull.Value, DBNull.Value, "PQ2", "CQ3", 50m, 50m);

            DataTable vouchers = ProductionOutputPrintData.PreparePalletVouchers(rows);
            DataTable cartons = ProductionOutputPrintData.PrepareCartons(rows);

            Assert.Equal(2, vouchers.Rows.Count);
            Assert.Equal("100001 - HVN", vouchers.Rows[0]["CustomerText"]);
            Assert.Equal("PL1", vouchers.Rows[0]["LabelNo"]);
            Assert.Equal("PQ1", vouchers.Rows[0]["QrPayload"]);
            Assert.Contains("WO WO-1", Convert.ToString(vouchers.Rows[0]["ProductDescription"]));
            Assert.Equal("Kho chung", vouchers.Rows[1]["CustomerText"]);
            Assert.Equal("LOT1", vouchers.Rows[1]["LabelNo"]);
            Assert.Equal(3, cartons.Rows.Count);
            Assert.Equal("P1", cartons.Rows[2]["PartNo"]);
            Assert.Equal("CQ3", cartons.Rows[2]["QrPayload"]);
            Assert.Equal("WO-1", cartons.Rows[0]["OrderNo"]);
        }
    }
}
