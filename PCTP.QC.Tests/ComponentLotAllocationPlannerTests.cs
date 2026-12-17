using PCTP.Modules.MesPlanning;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Ghép LOT tự động cho linh kiện theo phiếu yêu cầu + migration 232.</summary>
    public sealed class ComponentLotAllocationPlannerTests
    {
        private static ComponentLotCarton Carton(string qr, long lotId, decimal qty, decimal lotAvailable, bool canSplit = true, bool fifo = true)
        {
            return new ComponentLotCarton
            {
                PartNo = "P1", QrPayload = qr, ContainerCode = qr, LotNo = "LOT" + lotId, MaterialLotId = lotId,
                PartRemainingQty = qty, LotAvailableQty = lotAvailable, CanSplit = canSplit, EnforceFifo = fifo
            };
        }

        private static ComponentLotDemand Demand(long line, decimal qty)
        {
            return new ComponentLotDemand { DemandLineId = line, PartNo = "P1", Outstanding = qty };
        }

        [Fact]
        public void Combines_lots_in_fifo_order_and_splits_only_the_last_carton()
        {
            var line = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 1000) },
                new[] { Carton("A1", 1, 600, 600), Carton("B1", 2, 500, 800), Carton("B2", 2, 300, 800) }).Single();

            Assert.Equal("LOT1-600,LOT2-400", line.LotChain);
            Assert.Equal(0M, line.Shortage);
            Assert.False(line.Picks[0].NeedsSplit);
            Assert.True(line.Picks[1].NeedsSplit);
            Assert.Equal(2, line.Picks.Count);
        }

        [Fact]
        public void Quantity_held_by_an_open_combine_tem_is_not_picked_and_fifo_does_not_skip_that_lot()
        {
            // LOT1 còn 500 tại PART nhưng 300 đang giữ cho tem ghép FVNG => thùng chỉ còn 200 lấy lẻ được.
            var held = Carton("A1", 1, 200, 500);
            held.LotHeldQty = 300M;
            var line = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 400) },
                new[] { held, Carton("B1", 2, 600, 600) }).Single();

            Assert.Equal(200M, line.Planned);                 // không lấy phần 300 đã giữ
            Assert.Equal("LOT1-200", line.LotChain);
            Assert.Contains("FVNG", line.Warning);            // CSDL vẫn thấy LOT1 còn tồn => FIFO không cho lấy LOT2
            Assert.Equal(200M, line.Shortage);
        }

        [Fact]
        public void Split_remainder_serves_the_next_line_of_the_same_part()
        {
            var plan = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 400), Demand(2, 100) },
                new[] { Carton("A1", 1, 500, 500) });

            Assert.Equal("LOT1-400", plan[0].LotChain);
            Assert.Equal("LOT1-100", plan[1].LotChain);
            Assert.Equal("A1", plan[1].Picks[0].QrPayload);
        }

        [Fact]
        public void Reports_shortage_when_stock_is_not_enough()
        {
            var line = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 900) }, new[] { Carton("A1", 1, 600, 600) }).Single();

            Assert.Equal(300M, line.Shortage);
            Assert.Contains("thiếu 300", line.Warning);
        }

        [Fact]
        public void Fifo_part_does_not_jump_over_lot_stock_that_has_no_carton()
        {
            var cartons = new[] { Carton("A1", 1, 600, 700), Carton("B1", 2, 500, 500) };
            var blocked = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 1000) }, cartons).Single();
            Assert.Equal("LOT1-600", blocked.LotChain);
            Assert.Contains("FIFO", blocked.Warning);

            // Ghép tự động LUÔN theo FIFO: mã chưa/không bật EnforceFifo cũng không được nhảy qua LOT cũ còn tồn.
            foreach (var c in cartons) c.EnforceFifo = false;
            var stillBlocked = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 1000) }, cartons).Single();
            Assert.Equal("LOT1-600", stillBlocked.LotChain);
            Assert.Contains("FIFO", stillBlocked.Warning);
        }

        [Fact]
        public void Fifo_is_enforced_when_issuing_only_for_parts_configured_with_enforce_fifo()
        {
            Assert.True(ComponentFifoPolicy.IsEnforced(false, null));                                  // CSDL cũ: SQL luôn chặn
            Assert.False(ComponentFifoPolicy.IsEnforced(true, new bool?[0]));                          // không có thùng ứng viên
            Assert.False(ComponentFifoPolicy.IsEnforced(true, new bool?[] { null, null }));            // chưa cấu hình => không buộc
            Assert.False(ComponentFifoPolicy.IsEnforced(true, new bool?[] { false }));                 // cấu hình tắt
            Assert.True(ComponentFifoPolicy.IsEnforced(true, new bool?[] { true, true }));             // cấu hình bật
        }

        [Fact]
        public void Migration_236_enforces_fifo_only_for_configured_parts_in_every_issue_path()
        {
            string sql = Read("236_MES_ComponentFifoOnlyConfigured.sql");
            Assert.Contains("AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@SiteCode AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)", sql);   // PostHandlingUnit
            Assert.Contains("AND EXISTS(SELECT 1 FROM dbo.FVN_ItemFifoConfig fc WHERE fc.SiteCode=@Site AND fc.PartNo=@PartNo AND fc.EnforceFifo=1)", sql);         // 196 PostCarton
            Assert.Contains("ISNULL(fc.EnforceFifo,0) AS EnforceFifo", sql);                       // chưa cấu hình = không buộc
            Assert.DoesNotContain("ISNULL(fc.EnforceFifo,1)", sql);
            Assert.DoesNotContain("INSERT MES.FVN_InventoryBalance", sql);
            Assert.Contains("MigrationVersion = '235'", sql);
            Assert.Contains("MigrationVersion = '236'", Read("236_ROLLBACK.sql"));
        }

        [Fact]
        public void Skips_queued_cartons_and_does_not_reuse_their_lot_quantity()
        {
            var line = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 500) },
                new[] { Carton("A1", 1, 600, 900), Carton("A2", 1, 300, 900), Carton("B1", 2, 500, 500) },
                new[] { "A1" }, new Dictionary<long, decimal> { { 1L, 600M } }).Single();

            Assert.Equal("LOT1-300,LOT2-200", line.LotChain);
        }

        [Fact]
        public void Carton_that_cannot_be_split_is_not_partially_consumed()
        {
            var line = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 100) },
                new[] { Carton("A1", 1, 250, 250, canSplit: false) }).Single();

            Assert.Empty(line.Picks);
            Assert.Equal(100M, line.Shortage);
            Assert.Contains("không thể tách an toàn", line.Warning);
        }

        [Fact]
        public void Unsplittable_carton_can_be_skipped_only_within_the_same_lot()
        {
            var sameLot = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 100) },
                new[] { Carton("A1", 1, 250, 350, canSplit: false), Carton("A2", 1, 100, 350) }).Single();
            Assert.Equal("A2", sameLot.Picks.Single().QrPayload);
            Assert.Equal(0M, sameLot.Shortage);

            var laterLot = ComponentLotAllocationPlanner.Plan(new[] { Demand(1, 200) },
                new[] { Carton("A1", 1, 250, 250, canSplit: false), Carton("B1", 2, 200, 200) }).Single();
            Assert.Equal(0M, laterLot.Planned);
            Assert.Equal(200M, laterLot.Shortage);
            Assert.Contains("FIFO", laterLot.Warning);
        }

        [Fact]
        public void Migration_232_relaxes_fifo_only_for_parts_configured_off_and_has_a_rollback()
        {
            string sql = Read("232_MES_ComponentLotCombineFifo.sql");
            Assert.Contains("LotAvailableQty", sql);
            Assert.Contains("ISNULL(fc.EnforceFifo,1) AS EnforceFifo", sql);   // chưa cấu hình = vẫn bắt buộc FIFO
            Assert.Contains("fc.EnforceFifo=0", sql);
            Assert.Contains("MigrationVersion = '226'", sql);
            Assert.DoesNotContain("INSERT MES.FVN_InventoryBalance", sql);
            Assert.Contains("MigrationVersion = '232'", Read("232_ROLLBACK.sql"));
        }

        private static string Read(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing fixture: " + name);
            return File.ReadAllText(path);
        }
    }
}
