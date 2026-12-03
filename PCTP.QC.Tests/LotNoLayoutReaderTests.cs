using System;
using System.Collections.Generic;
using PCTP.Common;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class LotNoLayoutReaderTests
    {
        private static LotNoLayout V1()
        {
            return new LotNoLayout
            {
                LayoutId = 101,
                SiteCode = "SWARM",
                LotType = "WIP",
                VersionNo = 1,
                LayoutMode = "GENERATED",
                EffectiveFrom = new DateTime(1900, 1, 1),
                MaxLotLength = 60,
                Segments = new List<LotNoLayoutSegment>
                {
                    new LotNoLayoutSegment { SequenceNo=1, SegmentCode="DATE", Length=6, ValueSource="PRODUCTION_DATE", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=2, SegmentCode="ITEM", Length=5, ValueSource="ITEM_ID5", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=3, SegmentCode="SHIFT", Length=1, ValueSource="SHIFT_CODE_CHAR", SourceParameter="CHAR_INDEX=1", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=4, SegmentCode="GEAR", Length=1, ValueSource="SHIFT_CODE_CHAR", SourceParameter="CHAR_INDEX=2", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=5, SegmentCode="LINE", Length=3, ValueSource="PRODUCTION_LINE_CODE", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=6, SegmentCode="MACHINE", Length=4, ValueSource="MACHINE_CODE4", IsRequired=true }
                }
            };
        }

        [Fact]
        public void V1_reads_exactly_the_legacy_20_character_offsets()
        {
            var parts = LotNoLayoutReader.Read(V1(), "26080700748100851600");
            Assert.Equal("260807", parts.DateCode);
            Assert.Equal("00748", parts.ItemCode);
            Assert.Equal("1", parts.ShiftCode);
            Assert.Equal("0", parts.GearCode);
            Assert.Equal("085", parts.LineCode);
            Assert.Equal("1600", parts.MachineCode);
            Assert.Equal("0", LotCodeHelper.GetGearFromKey("26080700748100851600", V1()));
            Assert.Equal("2608070074810", LotCodeHelper.GetGenealogyKey("26080700748100851600", V1()));
        }

        [Fact]
        public void Moving_gear_changes_all_following_offsets_without_changing_reader_code()
        {
            var layout = V1();
            layout.LayoutId = 102;
            layout.Segments = new List<LotNoLayoutSegment>
            {
                new LotNoLayoutSegment { SequenceNo=1, SegmentCode="DATE", Length=6, ValueSource="PRODUCTION_DATE", IsRequired=true },
                new LotNoLayoutSegment { SequenceNo=2, SegmentCode="ITEM", Length=5, ValueSource="ITEM_ID5", IsRequired=true },
                new LotNoLayoutSegment { SequenceNo=3, SegmentCode="GEAR", Length=1, ValueSource="GEAR_CODE", IsRequired=true },
                new LotNoLayoutSegment { SequenceNo=4, SegmentCode="SHIFT", Length=1, ValueSource="SHIFT_CODE_CHAR", SourceParameter="CHAR_INDEX=1", IsRequired=true },
                new LotNoLayoutSegment { SequenceNo=5, SegmentCode="LINE", Length=3, ValueSource="PRODUCTION_LINE_CODE", IsRequired=true },
                new LotNoLayoutSegment { SequenceNo=6, SegmentCode="MACHINE", Length=4, ValueSource="MACHINE_CODE4", IsRequired=true }
            };

            var parts = LotNoLayoutReader.Read(layout, "26080700748010851600");
            Assert.Equal("0", parts.GearCode);
            Assert.Equal("1", parts.ShiftCode);
            Assert.Equal("085", parts.LineCode);
            Assert.Equal("1600", parts.MachineCode);
            Assert.True(LotCodeHelper.AreLotKeysEquivalent("26080700748100851600", V1(), "26080700748010851600", layout));
        }

        [Fact]
        public void Appended_plant_segment_and_label_suffix_are_parsed_by_layout_and_tail()
        {
            var layout = V1();
            layout.LayoutId = 103;
            layout.Segments.Add(new LotNoLayoutSegment
            {
                SequenceNo=7, SegmentCode="PLANT", Length=2, ValueSource="SITE_PLANT_CODE", IsRequired=true
            });

            string lotNo = "26080700748100851600VN";
            var parts = LotNoLayoutReader.Read(layout, lotNo);
            Assert.Equal("VN", parts.PlantCode);

            string parsedLot, counter, quantity;
            Assert.True(LotNoLayoutReader.TryStripLabelSuffix(lotNo + "00120024", layout,
                out parsedLot, out counter, out quantity));
            Assert.Equal(lotNo, parsedLot);
            Assert.Equal("0012", counter);
            Assert.Equal("0024", quantity);
        }

        [Fact]
        public void LotContext_distinguishes_full_V2_lot_from_label_suffix_by_layout()
        {
            var layout = V1();
            layout.LayoutId = 105;
            layout.Segments.Add(new LotNoLayoutSegment
            {
                SequenceNo=7, SegmentCode="PLANT", Length=2, ValueSource="SITE_PLANT_CODE", IsRequired=true
            });
            string fullV2Lot = "26080700748100851600VN";
            var context = LotContext.Create(5001, fullV2Lot, "0", layout);

            string normalized, counter, quantity;
            Assert.True(context.TryNormalizeScannedValue(fullV2Lot, out normalized, out counter, out quantity));
            Assert.Equal(fullV2Lot, normalized);
            Assert.Equal(string.Empty, counter);
            Assert.Equal(string.Empty, quantity);

            Assert.True(context.TryNormalizeScannedValue(fullV2Lot + "00120024",
                out normalized, out counter, out quantity));
            Assert.Equal(fullV2Lot, normalized);
            Assert.Equal("0012", counter);
            Assert.Equal("0024", quantity);
        }

        [Fact]
        public void Stock_tp_key_uses_the_supplied_layout_instead_of_truncating_to_20()
        {
            var layout = V1();
            layout.LayoutId = 106;
            layout.Segments.Add(new LotNoLayoutSegment
            {
                SequenceNo=7, SegmentCode="PLANT", Length=2, ValueSource="SITE_PLANT_CODE", IsRequired=true
            });
            const string v2Lot = "26080700748100851600VN";
            Assert.Equal(v2Lot, PCTP.Shared.Helpers.LotNoHelper.GetStockTpKey(v2Lot, layout));
            Assert.Equal(v2Lot, PCTP.Shared.Helpers.LotNoHelper.GetStockTpKey(v2Lot + "00120024", layout));
        }

        [Fact]
        public void Legacy_suffix_helper_strips_only_the_exact_V1_printed_label_width()
        {
            const string v1Lot = "26080700748100851600";
            const string v1Label = "2608070074810085160000120024";
            Assert.Equal(v1Lot, LotCodeHelper.StripCounterAndQty(v1Label));
            Assert.Equal(v1Lot, LotCodeHelper.StripCounterAndQty(v1Lot));
        }

        [Fact]
        public void Legacy_suffix_helper_never_truncates_a_longer_layout_lot_by_length_alone()
        {
            const string v2Lot = "26080700748100851600VN";
            Assert.Equal(v2Lot, LotCodeHelper.StripCounterAndQty(v2Lot));
            Assert.Equal(v2Lot + "00120024", LotCodeHelper.StripCounterAndQty(v2Lot + "00120024"));
        }

        [Fact]
        public void LotContext_rejects_label_suffix_when_candidate_does_not_match_material_lot()
        {
            var layout = V1();
            var context = LotContext.Create(5002, "26080700748100851600", "0", layout);

            string normalized, counter, quantity;
            Assert.False(context.TryNormalizeScannedValue("2608070074810085160000120025",
                out normalized, out counter, out quantity));
        }

        [Fact]
        public void External_supplier_lot_is_preserved_without_production_date_assumption()
        {
            var layout = new LotNoLayout
            {
                LayoutId = 104, SiteCode = "SWARM", LotType = "RAW", VersionNo = 1,
                LayoutMode = "EXTERNAL", EffectiveFrom = new DateTime(1900, 1, 1), MaxLotLength = 120,
                Segments = new List<LotNoLayoutSegment>
                {
                    new LotNoLayoutSegment { SequenceNo=1, SegmentCode="EXTERNAL", Length=0, ValueSource="ORIGINAL_LOT", IsRequired=true }
                }
            };

            var parts = LotNoLayoutReader.Read(layout, "SUPPLIER-LOT-20261203-A");
            Assert.Equal("SUPPLIER-LOT-20261203-A", parts.ExternalLotNo);
            Assert.Equal(string.Empty, parts.GearCode);
        }

        [Fact]
        public void Generated_layout_requires_date_first_and_exactly_one_gear()
        {
            var layout = V1();
            layout.Segments.RemoveAt(3);
            Assert.Throws<InvalidOperationException>(() => layout.Validate());
        }
    }
}