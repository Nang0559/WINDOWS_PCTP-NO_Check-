using PCTP.Shared.Common;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class FifoPolicyRulesTests
    {
        [Theory]
        [InlineData(null, "L1", "P1", 1)]
        [InlineData("PART", null, "P1", 2)]
        [InlineData(null, null, "P1", 3)]
        [InlineData(null, "L1", null, 4)]
        [InlineData("PART", null, null, 5)]
        [InlineData(null, null, null, 6)]
        public void Level_matches_the_sql_priority(string area, string location, string part, int expected)
        {
            Assert.Equal(expected, FifoPolicyRules.Level(area, location, part));
        }

        [Fact]
        public void Only_more_specific_overlapping_rules_with_the_opposite_value_override()
        {
            var site = new FifoRule { Enforce = true };
            var partOff = new FifoRule { PartNo = "P1", Enforce = false };
            var wipArea = new FifoRule { AreaCode = "WIP", Enforce = true };
            var partLocationInPart = new FifoRule { PartNo = "P1", LocationNo = "L1", LocationAreaCode = "PART", Enforce = true };
            var all = new[] { site, partOff, wipArea, partLocationInPart };

            Assert.Equal(1, FifoPolicyRules.OverrideCount(site, all));
            Assert.Equal(1, FifoPolicyRules.OverrideCount(partOff, all));
            Assert.Equal(1, FifoPolicyRules.OverrideCount(wipArea, all));   // quy tắc Mã hàng cụ thể hơn Area
            Assert.Equal(0, FifoPolicyRules.OverrideCount(partLocationInPart, all));
        }

        [Fact]
        public void Rules_outside_part_area_are_reported_as_not_checked_anywhere()
        {
            Assert.StartsWith("CHƯA", FifoPolicyRules.AppliesTo(new FifoRule { AreaCode = "WIP" }));
            Assert.Equal("Xuất linh kiện (PART)", FifoPolicyRules.AppliesTo(new FifoRule()));
        }
    }
}
