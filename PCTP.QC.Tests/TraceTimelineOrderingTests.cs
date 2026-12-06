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
            Assert.Contains("TraceTimelineOrdering.ComponentSortTime(c.ConsumedAt, sortTime)", builder);
        }
    }
}
