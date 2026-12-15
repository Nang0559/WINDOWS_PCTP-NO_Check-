using System;
using System.Collections.Generic;
using PCTP.Common;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>FIFO/gom tồn và Gear/Ca đọc theo layout, không theo offset V1 (thay LEFT(LOT,20|13), SUBSTRING(LOTKEY,12,1)).</summary>
    public sealed class LotFifoKeyTests
    {
        private const string V1Lot = "26080700748100851600";     // 20 ký tự: ca 1, gear 0
        private const string V2Lot = "2701050074811085160012";   // 22 ký tự: V1 + PLANT(2)

        private static LotNoLayoutSegment Seg(int no, string code, int len, string source)
        {
            return new LotNoLayoutSegment { SequenceNo = no, SegmentCode = code, Length = len, ValueSource = source, IsRequired = true };
        }

        private static LotNoLayout Layout(long id, int version, DateTime from, params LotNoLayoutSegment[] segs)
        {
            return new LotNoLayout
            {
                LayoutId = id, SiteCode = "SWARM", LotType = "FG", VersionNo = version, LayoutMode = "GENERATED",
                EffectiveFrom = from, MaxLotLength = 60, Segments = new List<LotNoLayoutSegment>(segs)
            };
        }

        private static LotContext Ctx()
        {
            var v1 = Layout(1, 1, new DateTime(1900, 1, 1),
                Seg(1, "DATE", 6, "PRODUCTION_DATE"), Seg(2, "ITEM", 5, "ITEM_ID5"),
                Seg(3, "SHIFT", 1, "SHIFT_CODE_CHAR"), Seg(4, "GEAR", 1, "SHIFT_CODE_CHAR"),
                Seg(5, "LINE", 3, "PRODUCTION_LINE_CODE"), Seg(6, "MACHINE", 4, "MACHINE_CODE4"));
            var v2 = Layout(2, 2, new DateTime(2027, 1, 1),
                Seg(1, "DATE", 6, "PRODUCTION_DATE"), Seg(2, "ITEM", 5, "ITEM_ID5"),
                Seg(3, "SHIFT", 1, "SHIFT_CODE_CHAR"), Seg(4, "GEAR", 1, "SHIFT_CODE_CHAR"),
                Seg(5, "LINE", 3, "PRODUCTION_LINE_CODE"), Seg(6, "MACHINE", 4, "MACHINE_CODE4"),
                Seg(7, "PLANT", 2, "SITE_PLANT_CODE"));
            return new LotContext("SWARM", "FG", new LotNoLayoutCatalog(new[] { v1, v2 }));
        }

        [Fact]
        public void V1_without_catalog_keeps_legacy_rule()
        {
            string key, date; int rank;
            Assert.True(LotContext.V1Compat().TryGetFifoKey(V1Lot + "00010100", out key, out date, out rank));
            Assert.Equal(V1Lot, key);
            Assert.Equal("260807", date);
            Assert.Equal(1, rank);

            Assert.True(LotContext.V1Compat().TryGetFifoKey(V1Lot.Substring(0, 13), out key, out date, out rank));
            Assert.Equal(V1Lot.Substring(0, 13), key);
            Assert.False(LotContext.V1Compat().TryGetFifoKey("2608070074", out key, out date, out rank));
        }

        [Fact]
        public void V2_lot_keeps_PLANT_in_stock_key()
        {
            string key, date; int rank;
            Assert.True(Ctx().TryGetFifoKey(V2Lot, out key, out date, out rank));
            Assert.Equal(V2Lot, key);
            Assert.Equal("270105", date);
        }

        [Fact]
        public void Printed_V2_label_reduces_to_full_lot_not_first_20()
        {
            string key, date; int rank;
            Assert.True(Ctx().TryGetFifoKey(V2Lot + "00010100", out key, out date, out rank));
            Assert.Equal(V2Lot, key);
        }

        [Fact]
        public void Unknown_shift_ranks_after_shifts_0_to_3()
        {
            string key, date; int rank;
            Assert.True(LotContext.V1Compat().TryGetFifoKey("26080700748" + "7" + "0" + "0851600", out key, out date, out rank));
            Assert.Equal(LotContext.FifoUnknownShiftRank, rank);
        }

        [Fact]
        public void Shift_is_read_from_layout_and_falls_back_to_V1_without_catalog()
        {
            int shift;
            Assert.True(Ctx().TryGetShift(V1Lot, out shift));
            Assert.Equal(1, shift);
            Assert.True(Ctx().TryGetShift(V2Lot, out shift));
            Assert.Equal(1, shift);
            Assert.True(LotContext.V1Compat().TryGetShift(V1Lot, out shift));
            Assert.Equal(1, shift);
            Assert.False(LotContext.V1Compat().TryGetShift("2608", out shift));
        }
    }
}
