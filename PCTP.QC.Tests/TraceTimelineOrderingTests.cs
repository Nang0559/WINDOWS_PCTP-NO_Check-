using System;
using System.IO;
using PCTP.Modules.BaoCao.UI;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Guard cho thứ tự thời gian linh kiện / sản xuất và số lượng phân bổ LOT lặp trong timeline truy vết.</summary>
    public sealed class TraceTimelineOrderingTests
    {
        private static readonly DateTime ProductionDay = new DateTime(2026, 11, 20);

        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void ComponentConsumedEarlierDaySortsAtItsRealTime()
        {
            DateTime consumed = new DateTime(2026, 11, 18, 14, 30, 0);
            Assert.Equal(consumed, TraceTimelineOrdering.ComponentSortTime(consumed, ProductionDay));
        }

        [Fact]
        public void ComponentConsumedOnProductionDayIsPinnedToProductionMomentSoItPrecedesProduction()
        {
            DateTime consumed = new DateTime(2026, 11, 20, 8, 15, 0);
            Assert.Equal(ProductionDay, TraceTimelineOrdering.ComponentSortTime(consumed, ProductionDay));
        }

        [Fact]
        public void ComponentWithoutConsumptionTimeFallsBackToProductionMoment()
        {
            Assert.Equal(ProductionDay, TraceTimelineOrdering.ComponentSortTime(null, ProductionDay));
        }

        [Fact]
        public void ComponentOfLotWithoutProductionUsesItsOwnConsumptionTimeNotMinValue()
        {
            DateTime consumed = new DateTime(2026, 11, 20, 8, 15, 0);
            Assert.Equal(consumed, TraceTimelineOrdering.ComponentSortTime(consumed, DateTime.MinValue));
        }

        [Fact]
        public void ComponentConsumedAfterProductionDayKeepsRealTimeSoDataAnomalyStaysVisible()
        {
            DateTime consumed = new DateTime(2026, 11, 22, 9, 0, 0);
            Assert.Equal(consumed, TraceTimelineOrdering.ComponentSortTime(consumed, ProductionDay));
        }

        [Fact]
        public void SumPositiveAddsEveryRepeatOfTheSameLot()
        {
            Assert.Equal(8m, TraceTimelineOrdering.SumPositive(new decimal?[] { 5m, null, 3m, 0m }));
        }

        [Fact]
        public void SumPositiveReturnsNullWhenNoQuantity()
        {
            Assert.Null(TraceTimelineOrdering.SumPositive(new decimal?[] { null, 0m }));
            Assert.Null(TraceTimelineOrdering.SumPositive(null));
        }

        [Fact]
        public void ComponentNodeSortsBeforeProductionNodeAtTheSameMoment()
        {
            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("SortOrder = 4,", node);          // linh kiện
            Assert.Contains("SortOrder = 5", node);           // sản xuất
        }

        [Fact]
        public void DeliveryBuilderUsesEachAllocationRowInsteadOfFirstMatchByLotNo()
        {
            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.DoesNotContain("parts.First(", builder);
            Assert.Contains("ForDeliveryLot(row, lot.Allocation, lot.Index, lot.Total)", builder);
            Assert.Contains("TraceTimelineOrdering.ComponentSortTime(c.ConsumedAt, prodTime)", builder);
        }
        // ---------------------------------------------------------------- vòng đời LOT linh kiện

        [Theory]
        [InlineData("RECEIPT", "COMPONENT_PO_RECEIPT", "", TraceTimelineOrdering.MoveReceipt)]
        [InlineData("ADJUST_IN", "", "", TraceTimelineOrdering.MoveReceipt)]
        [InlineData("MOVE", "WH_VOUCHER_ISSUE", "AVAILABLE", TraceTimelineOrdering.MoveIssueToProduction)]
        [InlineData("MOVE", "COMPONENT_TO_WIP", "AVAILABLE", TraceTimelineOrdering.MoveIssueToProduction)]
        [InlineData("move", "wh_voucher_issue", null, TraceTimelineOrdering.MoveIssueToProduction)]
        [InlineData("MOVE", "WH_VOUCHER_RETURN", "WIP", TraceTimelineOrdering.MoveReturn)]
        [InlineData("RETURN", "", "", TraceTimelineOrdering.MoveReturn)]
        [InlineData("PROD_RECEIPT", "", "", TraceTimelineOrdering.MoveProduced)]
        [InlineData("ISSUE", "PRODUCTION_CONSUME", "AVAILABLE", TraceTimelineOrdering.MoveWarehouseIssue)]
        [InlineData("SCRAP", "", "", TraceTimelineOrdering.MoveScrap)]
        [InlineData("ADJUST_OUT", "", "", TraceTimelineOrdering.MoveAdjustOut)]
        public void ClassifyComponentMovementMapsWarehouseTransactions(string movement, string reference, string fromState, string expected)
        {
            Assert.Equal(expected, TraceTimelineOrdering.ClassifyComponentMovement(movement, reference, fromState));
        }

        [Fact]
        public void ConsumptionFromWipIsSkippedBecauseTheBomNodeAlreadyShowsIt()
        {
            Assert.Equal(TraceTimelineOrdering.MoveSkip, TraceTimelineOrdering.ClassifyComponentMovement("ISSUE", "PRODUCTION_CONSUME", "WIP"));
        }

        [Fact]
        public void PlainWarehouseMovesAreSkipped()
        {
            Assert.Equal(TraceTimelineOrdering.MoveSkip, TraceTimelineOrdering.ClassifyComponentMovement("MOVE", "STOCKTAKE", "AVAILABLE"));
            Assert.Equal(TraceTimelineOrdering.MoveSkip, TraceTimelineOrdering.ClassifyComponentMovement("MOVE", "", ""));
            Assert.Equal(TraceTimelineOrdering.MoveSkip, TraceTimelineOrdering.ClassifyComponentMovement(null, null, null));
        }

        [Fact]
        public void ReceiptSortsBeforeIssueBeforeBomConsumptionBeforeProduction()
        {
            int receipt = TraceTimelineOrdering.ComponentEventSortOrder(TraceTimelineOrdering.MoveReceipt);
            int issue = TraceTimelineOrdering.ComponentEventSortOrder(TraceTimelineOrdering.MoveIssueToProduction);
            Assert.True(receipt < issue);
            Assert.True(issue < 4);   // node tiêu hao BOM (SortOrder = 4)
            Assert.True(4 < 5);       // node Sản xuất (SortOrder = 5)
        }

        [Fact]
        public void RemainingQtyIsProducedMinusDeliveredAndNullWhenProducedUnknown()
        {
            Assert.Equal(40m, TraceTimelineOrdering.RemainingQty(100m, 60m));
            Assert.Equal(100m, TraceTimelineOrdering.RemainingQty(100m, null));
            Assert.Null(TraceTimelineOrdering.RemainingQty(null, 60m));
        }

        [Fact]
        public void RemainingQtyStaysNegativeSoOverDeliveryIsVisible()
        {
            Assert.Equal(-10m, TraceTimelineOrdering.RemainingQty(50m, 60m));
        }

        [Fact]
        public void LifecycleIsReadOncePerBomTreeNotPerLot()
        {
            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("_lifecycleQuery.GetAsync(t.SiteCode, rows.Select(x => x.ComponentLotId).Distinct().ToList(), ct)", builder);
            Assert.Contains("emitted.Add(lot.ComponentLotId)", builder);
        }

        [Fact]
        public void BuilderWarnsWhenBomTreeIsTruncatedAndProductionSourcesDisagree()
        {
            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("TraceTimelineNode.BomTruncated(", builder);
            Assert.Contains("TraceTimelineNode.ProductionMismatch(", builder);
            Assert.Contains("TraceTimelineNode.ForFinishedGoodsReceipt(", builder);
            Assert.Contains("TraceTimelineNode.LotBalance(", builder);

            string repo = Source("ComponentBomTraceRepository.source.cs");
            Assert.Contains("DetectTruncation(result, site);", repo);
            Assert.Contains("public bool BomTruncated;", repo);
        }

        [Fact]
        public void LifecycleQueryUsesPhysicalFvnTablesAndIncludesWarehouseVoucherMoves()
        {
            string repo = Source("ComponentLotLifecycleRepository.source.cs");
            Assert.Contains("MES.FVN_InventoryTransaction", repo);
            Assert.Contains("MES.FVN_MaterialReceiptLine", repo);
            Assert.Contains("MES.FVN_MaterialReceipt", repo);
            Assert.Contains("MES.FVN_WhComponentVoucherPosting", repo);
            Assert.Contains("'WH_VOUCHER_ISSUE'", repo);
            Assert.Contains("'COMPONENT_TO_WIP'", repo);
            Assert.Contains("'PROD_RECEIPT'", repo);
            // đừng quay lại tên bảng không tiền tố (chỉ còn là synonym tương thích)
            Assert.DoesNotContain("MES.InventoryTransaction", repo);
            Assert.DoesNotContain("MES.MaterialReceipt", repo);
        }

        [Fact]
        public void BomNodesAreCollapsibleUnderAGroupHeaderAndControlTogglesIt()
        {
            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("IsGroupHeader = true", node);
            Assert.Contains("Collapsible = true", node);

            string control = Source("TraceTimelineControl.source.cs");
            Assert.Contains("ToggleGroup(", control);
            Assert.Contains("_collapsed.Add(n.GroupLot)", control);
        }

        [Fact]
        public void CustomerFilterNoLongerDropsEveryCustomerExceptHondaAndYamaha()
        {
            string repo = Source("DeliveryTraceRepository.source.cs");
            Assert.Contains("@CustomerNhaMay", repo);
            Assert.DoesNotContain("where.Add(\"1 = 0\");", repo);
        }

        [Fact]
        public void ReconciledQtyAddsCustomerReturnsAndSubtractsScrap()
        {
            
            Assert.Equal(55m, TraceTimelineOrdering.ReconciledQty(100m, 60m, 20m, 5m));
            Assert.Null(TraceTimelineOrdering.ReconciledQty(null, 60m, 20m, 5m));
        }

        [Fact]
        public void BalanceIsReadInBatchesAndReconciledAgainstReturnTickets()
        {
            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("await AddLotBalancesAsync(nodes, balanceInputs, partNo, ct);", builder);
            Assert.DoesNotContain("AddLotBalanceAsync(", builder);
            Assert.Contains("_reconciliationQuery.GetAsync(", builder);

            string repo = Source("ComponentLotReconciliationRepository.source.cs");
            Assert.Contains("dbo.FVN_PhieuTraHangCT", repo);
            Assert.Contains("dbo.FVN_PhieuXuLyBatThuongAffectedLot", repo);
            Assert.Contains("h.Nguon = 2", repo);
            Assert.Contains("<> 900", repo);
        }

        [Fact]
        public void StockHistoryFiltersLotsInChunksInsteadOfReadingWholeTable()
        {
            string repo = Source("StockHistoryRepository.source.cs");
            Assert.Contains("LotKeyChunk", repo);
            Assert.DoesNotContain("lotKeys.Count <= 50", repo);
        }
    }
}
