using System;
using PCTP.AI;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class AiToolCatalogTests
    {
        private static AiStatPlan Plan(string question)
        {
            string q = PctpAiGuides.Normalize(question);
            var kinds = PctpAiStatisticsParser.Detect(q);
            Assert.NotEmpty(kinds);
            return PctpAiToolCatalog.Plan(q, kinds);
        }

        [Theory]
        [InlineData("Biểu đồ tròn tỷ lệ lỗi theo nguyên nhân")]
        [InlineData("Biểu đồ đường xu hướng tồn kho")]
        [InlineData("Thống kê số lượng nhập kho theo tháng trong năm 2026")]
        [InlineData("Thống kê nhập kho tháng này")]
        [InlineData("Biểu đồ sản lượng, lỗi và tỷ lệ hoàn thành")]
        [InlineData("Biểu đồ sản lượng tháng 9 và tháng 10")]
        [InlineData("Biểu đồ sản lượng theo mã")]
        [InlineData("Thống kê tồn kho tháng trước")]
        public void Rejects_what_it_cannot_honor(string question) => Assert.NotNull(Plan(question).Rejection);

        [Theory]
        [InlineData("Biểu đồ sản lượng theo tháng trong năm 2026", "month", null)]
        [InlineData("Cho tôi xem biểu đồ đường sản lượng theo ngày tháng này", "day", "line")]
        [InlineData("Biểu đồ tròn tuổi tồn kho", null, "pie")]
        [InlineData("Biểu đồ kết hợp sản lượng quý 3", null, null)]
        [InlineData("Thống kê chất lượng QC 30 ngày qua", null, null)]
        [InlineData("Biểu đồ cột chồng giao dịch kho tuần này", null, "stacked")]
        [InlineData("Báo cáo kiểm kê năm nay", null, null)]
        [InlineData("Biểu đồ sản lượng theo tháng 10", null, null)]
        public void Accepts_supported_parameters(string question, string bucket, string chart)
        {
            var plan = Plan(question);
            Assert.Null(plan.Rejection);
            var request = Assert.Single(plan.Requests);
            Assert.Equal(bucket, request.Bucket);
            Assert.Equal(chart, request.Chart);
        }

        [Fact]
        public void Month_followed_by_year_keeps_the_year()
        {
            string question = "sản lượng tháng 10 năm 2025";
            var period = PctpAiStatisticsParser.Period(question, PctpAiGuides.Normalize(question), new DateTime(2026, 12, 16));
            Assert.Equal(new DateTime(2025, 10, 1), period.From);
        }

        [Fact]
        public void Unknown_tool_id_from_model_is_ignored() => Assert.Null(PctpAiToolCatalog.CommandFor("DROP"));

        [Fact]
        public void Every_sample_command_is_accepted()
        {
            foreach (AiStatKind kind in Enum.GetValues(typeof(AiStatKind)))
                Assert.Null(Plan(PctpAiToolCatalog.CommandFor(kind.ToString())).Rejection);
        }
    }
}

