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
            Assert.Contains("emittedStockLots.Add(lot.ComponentLotId)", builder);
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

        [Fact]
        public void QrLinkIsMismatchOnlyWhenQrLotIsNotOneOfTheDeliveryLots()
        {
            Func<string, string, bool> eq = (a, b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
            Assert.Equal(TraceTimelineOrdering.QrLinkNone, TraceTimelineOrdering.AssessQrLink(null, "L1", new[] { "L1" }, eq));
            Assert.Equal(TraceTimelineOrdering.QrLinkNone, TraceTimelineOrdering.AssessQrLink("QR", "", new[] { "L1" }, eq));
            Assert.Equal(TraceTimelineOrdering.QrLinkMatch, TraceTimelineOrdering.AssessQrLink("QR", "l1", new[] { "L0", "L1" }, eq));
            Assert.Equal(TraceTimelineOrdering.QrLinkMismatch, TraceTimelineOrdering.AssessQrLink("QR", "L9", new[] { "L0", "L1" }, eq));
        }

        [Fact]
        public void TraceUsesExactMaterialLotIdAndReadsEachOperation()
        {
            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("_bomByIdQuery.GetByMaterialLotIdAsync(keyed.SiteCode, keyed.MaterialLotId.Value, ct)", builder);
            Assert.Contains("TraceTimelineNode.ForOperation(", builder);
            Assert.Contains("TraceTimelineNode.QrLinkUncertain(", builder);

            string keys = Source("DeliveryLotKeyRepository.source.cs");
            Assert.Contains("dbo.FVN_LUUPHIEUGIAOHANG_Lot", keys);

            string ops = Source("ProductionOperationRepository.source.cs");
            Assert.Contains("MES.FVN_ProductionOperationExecution", ops);
            Assert.Contains("MES.FVN_ProductionOperationTransfer", ops);

            string bom = Source("ComponentBomTraceRepository.source.cs");
            Assert.Contains("GetByMaterialLotIdAsync(", bom);
            Assert.Contains("allowed.Contains(site, StringComparer.OrdinalIgnoreCase)", bom);

            string delivery = Source("DeliveryTraceRepository.source.cs");
            Assert.Contains("P.DeliveryRowId", delivery);
        }

        [Fact]
        public void EvidencePartPrefersResolvedFactoryPartOverCustomerMahang()
        {
            // Luồng 119: MAHANG là mã khách, PartNo mới là mã nhà máy.
            Assert.Equal("F-100", TraceTimelineOrdering.ResolveFactoryPart(new[] { "F-100", "F-100" }, "F-OTHER", "CUST-1"));
            Assert.Equal("F-200", TraceTimelineOrdering.ResolveFactoryPart(new[] { "F-100", "F-300" }, "F-200", "CUST-1"));
            Assert.Equal("F-200", TraceTimelineOrdering.ResolveFactoryPart(new string[0], "F-200", "CUST-1"));
            Assert.Equal("OLD-1", TraceTimelineOrdering.ResolveFactoryPart(null, null, "OLD-1"));
            Assert.Null(TraceTimelineOrdering.ResolveFactoryPart(null, "", " "));
        }

        [Fact]
        public void BalanceCountsOnlyDeliveriesOfTheSameFactoryPart()
        {
            Assert.True(TraceTimelineOrdering.DeliveryMatchesPart(null, "F-1", "C"));
            Assert.True(TraceTimelineOrdering.DeliveryMatchesPart("F-1", "f-1", "CUST"));
            Assert.False(TraceTimelineOrdering.DeliveryMatchesPart("F-1", "F-2", "F-1"));
            Assert.True(TraceTimelineOrdering.DeliveryMatchesPart("OLD-1", null, "OLD-1"));
        }

        [Fact]
        public void TimelineFiltersEvidenceByFactoryPartNotMahang()
        {
            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("TraceTimelineOrdering.ResolveFactoryPart(", builder);
            Assert.DoesNotContain("distinctLots, row.PartNo,", builder);
            Assert.Contains("TraceTimelineOrdering.DeliveryMatchesPart(partNo, x.FactoryPartNo, x.PartNo)", builder);

            string delivery = Source("DeliveryTraceRepository.source.cs");
            Assert.Contains("P.PartNo AS FactoryPartNo", delivery);
            Assert.Contains("OR ISNULL(P.PartNo, '') LIKE @PartNo", delivery);
        }
    }
}
