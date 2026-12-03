using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class DynamicProductionLotGeneratorMigrationTests
    {
        private static string ReadMigration()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "164_MES_DynamicProductionLotGeneratorAndWriters.sql");
            Assert.True(File.Exists(path), "Migration 164 source fixture is missing.");
            return File.ReadAllText(path);
        }

        [Fact]
        public void Generator_resolves_layout_by_site_type_and_production_date()
        {
            string sql = ReadMigration();
            Assert.Contains("MES.ufn_FVN_LotNoLayout_Resolve(@SiteCode,@LotType,@RequestDate)", sql);
            Assert.Contains("@LotNo nvarchar(120) OUTPUT", sql);
            Assert.Contains("@LotType varchar(12)='WIP'", sql);
            Assert.Contains("LotType must be RAW, WIP, FG or PACK", sql);
            Assert.Contains("@LayoutId bigint=NULL OUTPUT", sql);
            Assert.Contains("@GearCode nvarchar(20)=NULL OUTPUT", sql);
            Assert.Contains("MES.FVN_LotNoLayoutSegment", sql);
            Assert.Contains("ORDER BY SequenceNo", sql);
            Assert.Contains("SHIFT_CODE_CHAR", sql);
            Assert.Contains("CHAR_INDEX=", sql);
            Assert.Contains("SITE_PLANT_CODE", sql);
            Assert.Contains("LOT_PURPOSE_CODE", sql);
            Assert.Contains("ORIGINAL_LOT", sql);
        }

        [Fact]
        public void Production_writer_persists_layout_snapshot_and_uses_dynamic_lot()
        {
            string sql = ReadMigration();
            Assert.Contains("@Lot nvarchar(120)", sql);
            Assert.Contains("@LotType=@LotType", sql);
            Assert.Contains("@LayoutId=@LayoutId OUTPUT", sql);
            Assert.Contains("LotLayoutId,GearCode", sql);
            Assert.Contains("conflicting LotType or LayoutId", sql);
        }

        [Fact]
        public void Delivery_LOT_pairing_uses_candidate_stored_layout_segments_not_13_or_20_prefixes()
        {
            string sql = ReadMigration();
            Assert.Contains("MES.usp_FVN_Delivery_ScanAndAllocate", sql);
            Assert.Contains("MES.FVN_MaterialLot mlKey", sql);
            Assert.Contains("ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,@ParsedLotNo)", sql);
            Assert.Contains("ufn_FVN_LotNo_ReadSegments(mlKey.LotLayoutId,l.LotNo)", sql);
            Assert.Contains("SegmentCode IN(''DATE'',''ITEM'',''SHIFT'',''GEAR'')", sql);
        }

        [Fact]
        public void Carton_and_pallet_label_use_lot_plus_eight_digit_suffix_without_fixed_28_limit()
        {
            string sql = ReadMigration();
            Assert.Contains("ALTER COLUMN LabelNo varchar(128)", sql);
            Assert.Contains("@Lot nvarchar(120)", sql);
            Assert.Contains("@LabelNo varchar(128)", sql);
            Assert.Contains("counter(4)+quantity(4)", sql);
        }

        [Fact]
        public void Migration_requires_163_and_records_164()
        {
            string sql = ReadMigration();
            Assert.Contains("MigrationVersion='163'", sql);
            Assert.Contains("MigrationVersion='164'", sql);
        }
    }
}