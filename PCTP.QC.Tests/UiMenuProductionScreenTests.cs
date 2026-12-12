using PCTP.Framework.UiLayout;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Màn hình sản xuất (migration 066) thuộc nhóm "Sản xuất", không nằm trong "Màn hình UI" chung.</summary>
    public sealed class UiMenuProductionScreenTests
    {
        [Theory]
        [InlineData("PRODUCTION_PLAN")]
        [InlineData("PRODUCTION_ORDER")]
        public void Production_screens_belong_to_the_production_group(string code)
        {
            Assert.True(UiMenuScreenKey.IsProductionScreen(code));
            Assert.Equal(UiMenuScreenKey.ProductionGroupCaption, UiMenuScreenKey.GroupCaptionFor(code));
            Assert.Equal("menuUiScreen_" + code, UiMenuScreenKey.For(code));   // ItemKey không đổi: profile đã lưu vẫn khớp
        }

        [Theory]
        [InlineData("COMPONENT_PO")]
        [InlineData("production_plan")]
        [InlineData("")]
        [InlineData(null)]
        public void Other_screens_stay_in_the_generic_group(string code)
        {
            Assert.False(UiMenuScreenKey.IsProductionScreen(code));
            Assert.Equal(UiMenuScreenKey.GroupCaption, UiMenuScreenKey.GroupCaptionFor(code));
            Assert.Equal(int.MaxValue, UiMenuScreenKey.ProductionOrder(code));
        }

        [Fact]
        public void Old_label_screen_is_retired_from_the_menu_but_plan_screen_is_not()
        {
            Assert.True(UiMenuScreenKey.IsRetired("PRODUCTION_ORDER"));
            Assert.False(UiMenuScreenKey.IsRetired("PRODUCTION_PLAN"));
        }

        [Fact]
        public void Plan_comes_before_order()
        {
            Assert.True(UiMenuScreenKey.ProductionOrder("PRODUCTION_PLAN") < UiMenuScreenKey.ProductionOrder("PRODUCTION_ORDER"));
        }
    }
}
