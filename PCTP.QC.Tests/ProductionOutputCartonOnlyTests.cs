using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ProductionOutputCartonOnlyTests
{
    [Theory]
    [InlineData(100, 25, "4 thùng x 25")]
    [InlineData(63, 25, "2 thùng x 25 + 1 thùng x 13")]
    [InlineData(10, 25, "1 thùng x 10")]
    public void CartonOnlySummaryDoesNotInventPallets(decimal quantity, int perCarton, string expected)
    {
        Assert.Equal(expected, ProductionOutputPrintData.DescribeCartons(quantity, perCarton));
    }
}
