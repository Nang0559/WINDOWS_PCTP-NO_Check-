using System;
using System.Collections.Generic;
using System.Linq;
using PCTP.Modules.KhoLinhKien;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Một PO nhiều ngày đặt: file hay đánh lại LineNo từ 1 cho mỗi ngày; LineNo là khóa trong PO.</summary>
public sealed class ComponentPoLineNormalizerTests
{
    private static readonly DateTime D1 = new DateTime(2026, 12, 1);
    private static readonly DateTime D2 = new DateTime(2026, 12, 5);

    private static IList<KeyValuePair<int, DateTime>> L(params (int no, DateTime day)[] x) =>
        x.Select(i => new KeyValuePair<int, DateTime>(i.no, i.day)).ToList();

    [Fact]
    public void UniqueLineNosAreKept()
    {
        int[] r = ComponentPoLineNormalizer.Normalize(L((1, D1), (2, D2), (3, D2)), out bool renumbered);
        Assert.False(renumbered);
        Assert.Equal(new[] { 1, 2, 3 }, r);
    }

    [Fact]
    public void LineNoRestartingPerOrderDateIsRenumberedByDate()
    {
        // file: ngày 05/12 trước, rồi ngày 01/12; mỗi ngày đánh lại từ 1.
        int[] r = ComponentPoLineNormalizer.Normalize(L((1, D2), (2, D2), (1, D1), (2, D1)), out bool renumbered);
        Assert.True(renumbered);
        Assert.Equal(new[] { 3, 4, 1, 2 }, r);
        Assert.Equal(4, r.Distinct().Count());
    }

    [Fact]
    public void SameLineNoSameDayIsRejected()
    {
        var ex = Assert.Throws<ArgumentException>(() =>
            ComponentPoLineNormalizer.Normalize(L((1, D1), (1, D1)), out _));
        Assert.Contains("01/12/2026", ex.Message);
    }

    [Fact]
    public void TimeOfDayDoesNotSplitADay()
    {
        Assert.Throws<ArgumentException>(() =>
            ComponentPoLineNormalizer.Normalize(L((1, D1), (1, D1.AddHours(9))), out _));
    }
}
