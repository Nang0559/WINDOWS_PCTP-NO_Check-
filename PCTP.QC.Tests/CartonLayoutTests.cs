using System;
using System.Collections.Generic;
using System.Linq;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class CartonLayoutTests
    {
        private static CartonPiece P(string qr, string lot, decimal take, decimal onHand = 0) =>
            new CartonPiece { Qr = qr, LotNo = lot, Take = take, OnHand = onHand == 0 ? take : onHand };

        [Fact]
        public void Order_230_pack_50_gives_five_boxes_with_one_split()
        {
            var boxes = CartonLayout.Build(new[]
            {
                P("a1", "A", 50), P("a2", "A", 50), P("a3", "A", 20),
                P("b3", "B", 30), P("b1", "B", 50), P("b2", "B", 30, 50)
            }, 50);
            Assert.Equal("Thùng 1: A 50\nThùng 2: A 50\nThùng 3: A 20 + B 30\nThùng 4: B 50\nThùng 5: B 30",
                CartonLayout.Describe(boxes));

            var splits = new List<string>();
            var result = CartonLayout.Execute(boxes,
                (qr, parts) => { splits.Add(qr + ":" + string.Join("/", parts)); return parts.Select((x, i) => qr + "-" + i).ToList(); },
                (sources, box, content) => "merged" + box);
            Assert.Equal(new[] { "b2:30/20" }, splits);
            Assert.Equal(new[] { "a1", "a2", "merged3", "b1", "b2-0" }, result);
        }

        [Fact]
        public void Same_lot_can_be_combined_only_from_partial_cartons()
        {
            var valid = CartonLayout.Build(new[] { P("a20", "A", 20), P("a30", "A", 30) }, 50);
            Assert.Single(valid);
            Assert.Equal(50m, valid[0].Sum(x => x.Take));

            var fullAndPartial = CartonLayout.Build(new[] { P("a50", "A", 50), P("a20", "A", 20) }, 50);
            Assert.Equal(2, fullAndPartial.Count); // giữ thùng nguyên và thùng lẻ riêng, không ghép cùng LOT
        }

        private static PCTP.Modules.GiaoHangKhach.Services.FgDeliveryLinePlan Plan(params (string qr, string lot, long id, decimal take, decimal eff)[] picks)
        {
            var plan = new PCTP.Modules.GiaoHangKhach.Services.FgDeliveryLinePlan { Mh = "M", PartNo = "P", PackQty = 50m };
            foreach (var x in picks)
                plan.Picks.Add(new PCTP.Modules.GiaoHangKhach.Services.FgDeliveryPick
                { Qr = x.qr, LotNo = x.lot, LotId = x.id, Take = x.take, Eff = x.eff, Action = x.take == x.eff ? "WHOLE" : "SPLIT" });
            return plan;
        }

        [Fact]
        public void Planner_accepts_order_230_and_two_full_cartons_of_same_lot()
        {
            Assert.Null(PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Problem(Plan(
                ("a1", "A", 1, 50, 50), ("a2", "A", 1, 50, 50), ("a3", "A", 1, 20, 20),
                ("b3", "B", 2, 30, 30), ("b1", "B", 2, 50, 50), ("b2", "B", 2, 30, 50)), true));
            Assert.Null(PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Problem(Plan(("a1", "A", 1, 50, 50), ("a2", "A", 1, 50, 50)), true));
        }

        [Fact]
        public void Same_lot_never_opens_a_full_carton_to_top_up_a_partial_one()
        {
            // A30 (lẻ) + lấy 20 từ thùng nguyên A50: bị từ chối ở Build và ở planner.
            var ex = Assert.Throws<InvalidOperationException>(() => CartonLayout.Build(new[] { P("a30", "A", 30), P("a50", "A", 20, 50) }, 50));
            Assert.Contains("thùng lẻ", ex.Message);
            Assert.NotNull(PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Problem(Plan(("a30", "A", 1, 30, 30), ("a50", "A", 1, 20, 50)), true));
        }

        [Fact]
        public void Different_lot_may_take_part_of_a_full_carton_and_two_partials_of_same_lot_merge()
        {
            var cross = CartonLayout.Build(new[] { P("a20", "A", 20), P("b50", "B", 30, 50) }, 50);
            Assert.Single(cross);
            Assert.Equal(50m, cross[0].Sum(x => x.Take));
            var same = CartonLayout.Build(new[] { P("a20", "A", 20), P("a30", "A", 30) }, 50);
            Assert.Single(same);
            Assert.Null(PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Problem(Plan(("a20", "A", 1, 20, 20), ("b50", "B", 2, 30, 50)), true));
        }

        [Fact]
        public void Shared_merge_rules_cover_same_lot_and_total()
        {
            Assert.Null(CartonMergeRules.CheckSameLot("A", 50m, new[] { 20m, 30m }));
            Assert.NotNull(CartonMergeRules.CheckSameLot("A", 50m, new[] { 20m, 50m }));
            Assert.NotNull(CartonMergeRules.CheckSameLot("A", null, new[] { 20m, 30m }));
            Assert.Null(CartonMergeRules.CheckTotal(50m, new Dictionary<long, decimal> { { 1, 20m }, { 2, 30m } }));
            Assert.NotNull(CartonMergeRules.CheckTotal(50m, new Dictionary<long, decimal> { { 1, 20m }, { 2, 31m } }));
            Assert.NotNull(CartonMergeRules.CheckTotal(0m, new Dictionary<long, decimal> { { 1, 20m } }));
        }

        [Fact]
        public void Same_qr_can_supply_multiple_lots_and_split_preserves_each_lot()
        {
            var pieces = new[]
            {
                new CartonPiece { Qr = "hu-multi", LotId = 101, LotNo = "A", Take = 30, OnHand = 30 },
                new CartonPiece { Qr = "hu-multi", LotId = 202, LotNo = "B", Take = 30, OnHand = 30 }
            };
            var boxes = CartonLayout.Build(pieces, 50);
            Assert.Equal(2, boxes.Count);

            IList<IDictionary<long, decimal>> captured = null;
            var output = CartonLayout.ExecuteByLot(boxes,
                (qr, parts) => { captured = parts; return parts.Select((p, i) => qr + "-new-" + i).ToList(); },
                (qrs, box, content) => "merged-" + box);
            Assert.Equal(new[] { "hu-multi-new-0", "hu-multi-new-1" }, output);
            Assert.Equal(2, captured.Count);
            Assert.Equal(30m, captured[0][101]);
            Assert.Equal(20m, captured[0][202]);
            Assert.Equal(10m, captured[1][202]);
        }

        [Fact]
        public void Rejects_non_fifo_lot_reappearance_and_duplicate_source_qr()
        {
            Assert.Throws<InvalidOperationException>(() => CartonLayout.Build(new[]
            {
                P("a", "A", 10), P("b", "B", 10), P("a2", "A", 10)
            }, 50));
            Assert.Throws<InvalidOperationException>(() => CartonLayout.Build(new[]
            {
                new CartonPiece { Qr = "a", LotId = 1, LotNo = "A", Take = 10, OnHand = 20 },
                new CartonPiece { Qr = "a", LotId = 1, LotNo = "A", Take = 10, OnHand = 20 }
            }, 50));
        }

        [Fact]
        public void Every_layout_respects_pack_quantity_total_and_lot_order()
        {
            var random = new Random(1);
            int accepted = 0, rejected = 0;
            for (int run = 0; run < 2000; run++)
            {
                int pack = random.Next(1, 60);
                var pieces = new List<CartonPiece>();
                for (int lot = 0; lot < random.Next(1, 5); lot++)
                    for (int c = 0; c < random.Next(1, 6); c++)
                        pieces.Add(P(lot + "-" + c, "L" + lot, random.Next(1, pack + 1)));

                List<List<CartonPiece>> boxes;
                try { boxes = CartonLayout.Build(pieces, pack); }
                catch (InvalidOperationException ex) when (ex.Message.StartsWith("Cùng LOT chỉ được ghép các thùng lẻ", StringComparison.Ordinal))
                { rejected++; continue; }   // luật mới: không mở thùng nguyên cùng LOT để bù thùng lẻ
                accepted++;
                var sums = boxes.Select(b => b.Sum(p => p.Take)).ToList();
                Assert.All(sums.Take(sums.Count - 1), s => Assert.Equal((decimal)pack, s));
                Assert.InRange(sums.Last(), 1, pack);
                Assert.All(pieces, p => Assert.Equal(p.Take, boxes.SelectMany(b => b).Where(x => x.Qr == p.Qr).Sum(x => x.Take)));
                var lots = boxes.SelectMany(b => b).Select(p => p.LotNo).ToList();
                Assert.Equal(lots.OrderBy(x => x), lots);
            }
            Assert.InRange(accepted, 100, 2000);
            Assert.InRange(rejected, 1, 2000);
        }
    }
}
