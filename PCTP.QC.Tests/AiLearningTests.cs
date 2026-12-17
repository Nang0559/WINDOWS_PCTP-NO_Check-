using System;
using System.Collections.Generic;
using System.IO;
using PCTP.AI;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class AiLearningTests
    {
        private static PctpAiLearning Store() =>
            new PctpAiLearning(Path.Combine(Path.GetTempPath(), Guid.NewGuid().ToString("N")));

        [Fact]
        public void Learns_confirmed_question_and_can_forget()
        {
            var store = Store();
            Assert.True(store.Teach("tình hình làm hàng năm nay", "biểu đồ sản lượng theo tháng năm nay"));
            Assert.Equal("biểu đồ sản lượng theo tháng năm nay", store.Find("Tình hình làm hàng năm nay?"));
            Assert.True(store.Forget("tình hình làm hàng năm nay"));
            Assert.Null(store.Find("tình hình làm hàng năm nay"));
        }

        [Fact]
        public void Does_not_learn_a_target_that_cannot_run() =>
            Assert.False(Store().Teach("lỗi theo nguyên nhân", "biểu đồ tỷ lệ lỗi theo nguyên nhân"));

        private static List<AiMovement> History(decimal last)
        {
            var list = new List<AiMovement>();
            for (int i = 1; i <= 12; i++)
                list.Add(new AiMovement { Id = i, PartNo = "A", Type = "ISSUE", Quantity = 100, AtUtc = new DateTime(2026, 11, 1) });
            list.Add(new AiMovement { Id = 99, PartNo = "A", Type = "ISSUE", Quantity = last, AtUtc = new DateTime(2026, 12, 15) });
            return list;
        }

        [Fact]
        public void Flags_outlier_then_respects_user_confirmation()
        {
            var store = Store();
            var since = new DateTime(2026, 12, 9);
            var finding = Assert.Single(PctpAiAnomaly.Outliers("S", History(5000), since, store.AcceptedQuantities()));
            store.Dismiss(finding, "u", "đơn lớn");
            Assert.Contains(finding.Key, store.DismissedKeys());
            Assert.Empty(PctpAiAnomaly.Outliers("S", History(4000), since, store.AcceptedQuantities()));
            Assert.NotEmpty(PctpAiAnomaly.Outliers("S", History(9000), since, store.AcceptedQuantities()));
        }

        [Fact]
        public void Accepted_quantity_expires()
        {
            var store = Store();
            store.Dismiss(new AiFinding { Key = "K", BaselineKey = "B", Quantity = 5000 }, "u", "đơn lớn");
            Assert.Equal(5000m, store.AcceptedQuantities()["B"]);
            Assert.Empty(store.AcceptedQuantities(DateTime.Now.AddDays(PctpAiLearning.AcceptedDays + 1)));
        }

        [Fact]
        public void Flags_part_that_stopped_being_consumed()
        {
            var start = new DateTime(2026, 11, 1, 1, 0, 0, DateTimeKind.Utc);
            var list = new List<AiMovement>();
            for (int i = 0; i < 12; i++)
                list.Add(new AiMovement { Id = i, PartNo = "A", Type = "ISSUE/DELIVERY", Quantity = 1, AtUtc = start.AddDays(i) });

            Assert.Empty(PctpAiAnomaly.Stopped("S", list, start.AddDays(14)));
            Assert.Single(PctpAiAnomaly.Stopped("S", list, start.AddDays(21)));
            Assert.Empty(PctpAiAnomaly.Stopped("S", list, start.AddDays(60)));
        }

        [Fact]
        public void Normal_quantity_is_not_flagged() =>
            Assert.Empty(PctpAiAnomaly.Outliers("S", History(300), new DateTime(2026, 12, 9),
                new Dictionary<string, decimal>()));
    }
}