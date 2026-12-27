using System;
using System.Collections.Generic;
using PCTP.Common;
using PCTP.Shared.Helpers;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class LotContextTests
    {
        private const string V1Lot = "26080700748100851600";   // 20 ký tự: DATE ITEM SHIFT GEAR LINE MACHINE

        private static LotNoLayoutSegment Seg(int no, string code, int len, string source)
        {
            return new LotNoLayoutSegment { SequenceNo = no, SegmentCode = code, Length = len, ValueSource = source, IsRequired = true };
        }

        private static LotNoLayout Layout(long id, int version, DateTime from, params LotNoLayoutSegment[] segments)
        {
            return new LotNoLayout
            {
                LayoutId = id,
                SiteCode = "SWARM",
                LotType = "FG",
                VersionNo = version,
                LayoutMode = "GENERATED",
                EffectiveFrom = from,
                MaxLotLength = 60,
                Segments = new List<LotNoLayoutSegment>(segments)
            };
        }

        private static LotNoLayout V1()
        {
            return Layout(1, 1, new DateTime(1900, 1, 1),
                Seg(1, "DATE", 6, "PRODUCTION_DATE"), Seg(2, "ITEM", 5, "ITEM_ID5"),
                Seg(3, "SHIFT", 1, "SHIFT_CODE_CHAR"), Seg(4, "GEAR", 1, "SHIFT_CODE_CHAR"),
                Seg(5, "LINE", 3, "PRODUCTION_LINE_CODE"), Seg(6, "MACHINE", 4, "MACHINE_CODE4"));
        }

        /// <summary>V2 = V1 + PLANT(2) ở cuối → 22 ký tự.</summary>
        private static LotNoLayout V2Plant22()
        {
            return Layout(2, 2, new DateTime(2027, 1, 1),
                Seg(1, "DATE", 6, "PRODUCTION_DATE"), Seg(2, "ITEM", 5, "ITEM_ID5"),
                Seg(3, "SHIFT", 1, "SHIFT_CODE_CHAR"), Seg(4, "GEAR", 1, "SHIFT_CODE_CHAR"),
                Seg(5, "LINE", 3, "PRODUCTION_LINE_CODE"), Seg(6, "MACHINE", 4, "MACHINE_CODE4"),
                Seg(7, "PLANT", 2, "SITE_PLANT_CODE"));
        }

        /// <summary>V3 = Gear đứng ngay sau ITEM, thêm PLANT(2) và DEPT(6) → 28 ký tự trần.</summary>
        private static LotNoLayout V3GearMoved28()
        {
            return Layout(3, 3, new DateTime(2028, 1, 1),
                Seg(1, "DATE", 6, "PRODUCTION_DATE"), Seg(2, "ITEM", 5, "ITEM_ID5"),
                Seg(3, "GEAR", 1, "GEAR_CODE"), Seg(4, "SHIFT", 1, "SHIFT_CODE_CHAR"),
                Seg(5, "LINE", 3, "PRODUCTION_LINE_CODE"), Seg(6, "MACHINE", 4, "MACHINE_CODE4"),
                Seg(7, "PLANT", 2, "SITE_PLANT_CODE"), Seg(8, "DEPT", 6, "PRODUCTION_DEPARTMENT_CODE"));
        }

        private static LotContext Context(params LotNoLayout[] layouts)
        {
            return new LotContext("SWARM", "FG", new LotNoLayoutCatalog(layouts));
        }

        [Fact]
        public void V1_bare_lot_and_label_suffix_split_like_the_legacy_helper()
        {
            LotContext ctx = Context(V1());

            LotScanResolution bare = ctx.ResolveScan(V1Lot);
            Assert.True(bare.Success);
            Assert.Equal(LotScanKind.BareLot, bare.Kind);
            Assert.Equal(V1Lot, bare.LotNo);
            Assert.Equal("0", bare.GearCode);

            string label = V1Lot + "00030012";
            LotScanResolution tem = ctx.ResolveScan(label);
            Assert.True(tem.Success);
            Assert.Equal(LotScanKind.WithLabelSuffix, tem.Kind);
            Assert.Equal(V1Lot, tem.LotNo);
            Assert.Equal("0003", tem.Counter);
            Assert.Equal("0012", tem.Quantity);

            Assert.Equal(LotCodeHelper.StripCounterAndQty(label), ctx.ToLotKey(label));
            Assert.Equal(LotCodeHelper.StripCounterAndQty(V1Lot), ctx.ToLotKey(V1Lot));
        }

        [Fact]
        public void V2_22_character_lot_is_not_cut_to_14_characters()
        {
            string v2Lot = "27010500748100851600" + "AB"; // 22 ký tự
            Assert.Equal(22, v2Lot.Length);

            // The compatibility overload only strips the exact V1 20+8 shape; preserve an unlabelled V2 LOT.
            Assert.Equal(v2Lot, LotCodeHelper.StripCounterAndQty(v2Lot));

            LotContext ctx = Context(V1(), V2Plant22());
            Assert.Equal(v2Lot, ctx.ToLotKey(v2Lot));
            Assert.True(ctx.IsFullLot(v2Lot));
            Assert.Equal("AB", ctx.ResolveScan(v2Lot).Parts.PlantCode);

            string v2Label = v2Lot + "00070100";
            LotScanResolution tem = ctx.ResolveScan(v2Label);
            Assert.True(tem.Success);
            Assert.Equal(v2Lot, tem.LotNo);
            Assert.Equal("0007", tem.Counter);
            Assert.Equal("0100", tem.Quantity);
        }

        [Fact]
        public void Layout_in_effect_on_the_lot_date_breaks_ties_between_shapes()
        {
            // V3 trần dài 28 = V1 (20) + hậu tố tem (8): cùng độ dài, chỉ ngày trong DATE quyết định.
            LotContext ctx = Context(V1(), V3GearMoved28());

            string v1Label = "26080700748100851600" + "00010002";             // ngày 2026 → V1 + hậu tố
            LotScanResolution a = ctx.ResolveScan(v1Label);
            Assert.True(a.Success);
            Assert.Equal(1, a.Layout.LayoutId);
            Assert.Equal(LotScanKind.WithLabelSuffix, a.Kind);

            string v3Lot = "280215" + "00748" + "4" + "1" + "085" + "1600" + "XY" + "DEPT01"; // ngày 2028 → V3 trần
            Assert.Equal(28, v3Lot.Length);
            LotScanResolution b = ctx.ResolveScan(v3Lot);
            Assert.True(b.Success);
            Assert.Equal(3, b.Layout.LayoutId);
            Assert.Equal(LotScanKind.BareLot, b.Kind);
            Assert.Equal("4", b.GearCode);
        }

        [Fact]
        public void Ambiguous_shapes_without_a_usable_date_are_refused_instead_of_guessed()
        {
            LotContext ctx = Context(V1(), V3GearMoved28());
            string noDate = "XXXXXX" + "00748" + "4" + "1" + "085" + "1600" + "12" + "345678"; // 28 ký tự, 8 ký tự cuối là số, DATE không hợp lệ
            LotScanResolution r = ctx.ResolveScan(noDate);
            Assert.False(r.Success);
            Assert.True(r.Ambiguous);
        }

        [Fact]
        public void No_layout_in_effect_for_the_date_does_not_fall_back_to_the_latest_layout()
        {
            var catalog = new LotNoLayoutCatalog(new[] { V2Plant22() });
            Assert.Null(catalog.LayoutForDate(new DateTime(2026, 12, 31)));
            Assert.NotNull(catalog.LayoutForDate(new DateTime(2027, 1, 1)));
        }

        [Fact]
        public void Gear_is_read_from_the_layout_for_full_lots_and_short_keys()
        {
            LotContext v1 = Context(V1());
            Assert.Equal("0", v1.GearOfKey("2608070074810"));          // khóa 13 ký tự cũ
            Assert.Equal("0", v1.GearOfKey(V1Lot));
            Assert.Equal(LotCodeHelper.GetGearFromKey("2608070074810"), v1.GearOfKey("2608070074810"));
            Assert.Equal(LotCodeHelper.GetGearPart(V1Lot), v1.GearOfFullLot(V1Lot));

            LotContext moved = Context(V1(), V3GearMoved28());
            string v3Key = "280215" + "00748" + "4";                     // Gear ở vị trí 12 (index 11), không phải 13
            Assert.Equal("4", moved.GearOfKey(v3Key));
            Assert.Equal("", moved.GearOfKey("280215" + "0074"));        // chưa tới segment GEAR → rỗng, không đoán
        }

        [Fact]
        public void Unrecognized_string_never_uses_the_v1_gear_offset_when_the_layout_moved_gear()
        {
            LotContext moved = Context(V1(), V3GearMoved28());
            // 27 ký tự: không khớp layout nào, ngày thuộc layout V3 (Gear đã dời) → "" thay vì ký tự thứ 13 của V1.
            string odd = "280215" + "00748" + "4" + "1" + "085" + "1600" + "XY" + "DEPT0";
            Assert.Equal(27, odd.Length);
            Assert.Equal("", moved.GearOfFullLot(odd));
        }

        [Fact]
        public void Lot_key_is_built_from_named_segments()
        {
            LotContext v1 = Context(V1());
            Assert.Equal("2608070074810", v1.LotKeyOf(V1Lot + "00030012"));
            Assert.Equal(V1Lot.Substring(0, 13), v1.LotKeyOf(V1Lot));

            LotContext moved = Context(V1(), V3GearMoved28());
            string v3Lot = "280215" + "00748" + "4" + "1" + "085" + "1600" + "XY" + "DEPT01";
            Assert.Equal("280215" + "00748" + "1" + "4", moved.LotKeyOf(v3Lot)); // DATE+ITEM+SHIFT+GEAR theo tên segment
        }

        [Fact]
        public void V1Compat_context_matches_the_legacy_helper_exactly()
        {
            LotContext ctx = LotContext.V1Compat("SWARM", "FG");
            Assert.False(ctx.IsLayoutAware);
            string label = V1Lot + "00030012";
            Assert.Equal(LotCodeHelper.StripCounterAndQty(label), ctx.ToLotKey(label));
            Assert.Equal(LotCodeHelper.GetGearFromKey(V1Lot), ctx.GearOfKey(V1Lot));
            Assert.Equal(LotCodeHelper.GetGearPart(V1Lot), ctx.GearOfFullLot(V1Lot));
            Assert.Equal("2608070074810", ctx.LotKeyOf(label));
            Assert.Equal("26080700", ctx.LotKeyOf("26080700"));
            Assert.True(ctx.IsFullLot(V1Lot));
            Assert.False(ctx.IsFullLot("2608070074810"));
        }

        [Fact]
        public void Parser_and_ambient_bridge_use_published_dynamic_layout_without_fixed_offsets()
        {
            string v2Lot = "27010500748100851600AB";
            string printedToken = v2Lot + "00070100";
            var catalog = new LotNoLayoutCatalog(new[] { V1(), V2Plant22(), V3GearMoved28() });

            using (LotNoLayoutAmbient.Push(catalog))
            {
                var qr = QRCodeParser.ParseQRCode(
                    printedToken + ":22110-K2T-V000:05/01/2027:100");

                Assert.Equal(printedToken, qr.RawLotNoSL);
                Assert.Equal(v2Lot, qr.LotNo);
                Assert.Equal(v2Lot, qr.RawLotNo);
                Assert.Equal("2701050074810", LotNoLayoutAmbient.GetGenealogyKey(v2Lot));
                Assert.Equal("0", LotNoLayoutAmbient.GetGearCode(v2Lot));

                string v3Lot = "280215" + "00748" + "4" + "1" + "085" + "1600" + "XY" + "DEPT01";
                Assert.Equal("2802150074814", LotNoLayoutAmbient.GetGenealogyKey(v3Lot));
                Assert.Equal("4", LotNoLayoutAmbient.GetGearCode(v3Lot));
            }
        }

        [Fact]
        public void Date_code_uses_2000_plus_yy_so_lots_from_2030_are_not_read_as_1930()
        {
            DateTime d;
            Assert.True(LotNoLayoutCatalog.TryParseDateCode("301231", out d));
            Assert.Equal(new DateTime(2030, 12, 31), d);
            Assert.False(LotNoLayoutCatalog.TryParseDateCode("260230", out d));
            Assert.False(LotNoLayoutCatalog.TryParseDateCode("26AB07", out d));
        }

        [Fact]
        public void External_layouts_are_not_used_for_splitting_scans()
        {
            var external = new LotNoLayout
            {
                LayoutId = 9,
                SiteCode = "SWARM",
                LotType = "RAW",
                VersionNo = 1,
                LayoutMode = "EXTERNAL",
                EffectiveFrom = new DateTime(1900, 1, 1),
                MaxLotLength = 120,
                Segments = new List<LotNoLayoutSegment> { Seg(1, "EXTERNAL", 0, "ORIGINAL_LOT") }
            };
            Assert.Equal(0, new LotNoLayoutCatalog(new[] { external }).Count);
        }

        /// <summary>
        /// Round-trip in -> quét: token tem sản xuất = LOT + counter(4) + qty(4) phải được parser trả lại đúng
        /// LOT canonical / số lượng / mã hàng / ngày cho cả V1 (20), V2 (22, có PLANT) và V3 (28, Gear dời chỗ).
        /// </summary>
        [Fact]
        public void Printed_production_label_round_trips_through_parser_for_V1_V2_and_V3()
        {
            var catalog = new LotNoLayoutCatalog(new[] { V1(), V2Plant22(), V3GearMoved28() });
            string[] lots =
            {
                V1Lot,                                                                    // V1: 20
                "27010500748100851600AB",                                                 // V2: 22
                "280215" + "00748" + "4" + "1" + "085" + "1600" + "XY" + "DEPT01"          // V3: 28
            };
            string[] dates = { "07/08/2026", "05/01/2027", "15/02/2028" };

            using (LotNoLayoutAmbient.Push(catalog))
            {
                for (int i = 0; i < lots.Length; i++)
                {
                    int qty = 100 + (i * 50);
                    string printed = lots[i] + "0007" + qty.ToString("D4");
                    var parsed = QRCodeParser.ParseQRCode(printed + ":22110-K2T-V000:" + dates[i] + ":" + qty);

                    Assert.Equal(printed, parsed.RawLotNoSL);
                    Assert.Equal(lots[i], parsed.LotNo);
                    Assert.Equal(lots[i], parsed.RawLotNo);
                    Assert.Equal("22110-K2T-V000", parsed.ItemCode);
                    Assert.Equal(dates[i], parsed.NgaySX);
                    Assert.Equal(qty, parsed.Quantity);
                    Assert.Equal(8, printed.Length - parsed.LotNo.Length);
                }
            }
        }

        [Fact]
        public void Catalog_present_but_token_unresolvable_fails_closed_instead_of_cutting_to_20()
        {
            var catalog = new LotNoLayoutCatalog(new[] { V1(), V2Plant22() });
            using (LotNoLayoutAmbient.Push(catalog))
            {
                // 22 (V2 LOT) + 4 ký tự: không phải LOT trần cũng không phải LOT + counter(4) + qty(4).
                Assert.Throws<FormatException>(() =>
                    QRCodeParser.ParseQRCode("27010500748100851600AB0007:22110-K2T-V000:05/01/2027:1"));
            }
        }
    }
}
