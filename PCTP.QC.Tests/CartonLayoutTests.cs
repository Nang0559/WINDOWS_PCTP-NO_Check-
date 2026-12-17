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

        [Fact]
        public void Rejects_non_fifo_lot_reappearance_and_duplicate_source_qr()
        {
            Assert.Throws<InvalidOperationException>(() => CartonLayout.Build(new[]
            {
                P("a", "A", 10), P("b", "B", 10), P("a2", "A", 10)
            }, 50));
            Assert.Throws<InvalidOperationException>(() => CartonLayout.Build(new[]
            {
                P("a", "A", 10), P("a", "A", 10)
            }, 50));
        }

        [Fact]
        public void Every_layout_respects_pack_quantity_total_and_lot_order()
        {
            var random = new Random(1);
            for (int run = 0; run < 2000; run++)
            {
                int pack = random.Next(1, 60);
                var pieces = new List<CartonPiece>();
                for (int lot = 0; lot < random.Next(1, 5); lot++)
                    for (int c = 0; c < random.Next(1, 6); c++)
                        pieces.Add(P(lot + "-" + c, "L" + lot, random.Next(1, pack + 1)));

                var boxes = CartonLayout.Build(pieces, pack);
                var sums = boxes.Select(b => b.Sum(p => p.Take)).ToList();
                Assert.All(sums.Take(sums.Count - 1), s => Assert.Equal((decimal)pack, s));
                Assert.InRange(sums.Last(), 1, pack);
                Assert.All(pieces, p => Assert.Equal(p.Take, boxes.SelectMany(b => b).Where(x => x.Qr == p.Qr).Sum(x => x.Take)));
                var lots = boxes.SelectMany(b => b).Select(p => p.LotNo).ToList();
                Assert.Equal(lots.OrderBy(x => x), lots);
            }
        }
    }
}
