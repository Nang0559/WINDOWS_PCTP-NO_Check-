using PCTP.Shared.Models;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class WarehouseAreaCodesTests
{
    [Theory]
    [InlineData(" part ", "PART")]
    [InlineData("wip", "WIP")]
    [InlineData("Fg", "FG")]
    public void Normalize_TrimsAndUppercases(string input, string expected)
        => Assert.Equal(expected, WarehouseAreaCodes.Normalize(input));

    [Theory]
    [InlineData(null)]
    [InlineData("")]
    [InlineData("   ")]
    public void Normalize_EmptyReturnsNull(string input)
        => Assert.Null(WarehouseAreaCodes.Normalize(input));

    [Theory]
    [InlineData("PART", "Kho linh kiện")]
    [InlineData("WIP", "Kho sản xuất")]
    [InlineData("FG", "Kho thành phẩm")]
    public void DefaultName_MatchesAreaDefinition(string code, string expected)
        => Assert.Equal(expected, WarehouseAreaCodes.DefaultName(code));
}
