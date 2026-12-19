using System;
using System.Collections.Generic;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>UNIFIED_LABEL_STANDARD.md §13 #1, #6, #19, #22: C# dựng QR v3 từ LabelId do allocator cấp.</summary>
public sealed class FvnLabelIssuerTests
{
    private sealed class FakeAllocator : ILabelIdAllocator
    {
        public readonly Dictionary<string, string> ByKey = new Dictionary<string, string>();
        public int Calls;
        public string Next = "3f2b8c1e-5a4d-4e7b-9c10-0a1b2c3d4e5f";
        public string Allocate(string site, string cat, string type, string key, string actor)
        {
            Calls++;
            string id;
            if (!ByKey.TryGetValue(key, out id)) ByKey[key] = id = Next;
            return id;
        }
    }

    private static FvnIssuedLabel Issue(FakeAllocator a, string key, params FvnLabelContent[] lines) =>
        FvnLabelIssuer.Issue(a, "HN", "FG", "CARTON", "ABC-001", lines, key, "tester");

    [Fact]
    public void Multi_lot_carton_qr_is_v3_and_decodes_per_lot()
    {
        var r = Issue(new FakeAllocator(), "k1", new FvnLabelContent("A", 60m, "PCS"), new FvnLabelContent("B", 40m, "PCS"));
        Assert.StartsWith("FVN|", r.QrText);
        Assert.True(FvnLabelCodec.TryDecode(r.QrText, out var s, out var err), err);
        Assert.Equal(2, s.Contents.Count);
        Assert.Equal("3f2b8c1e-5a4d-4e7b-9c10-0a1b2c3d4e5f", s.LabelId);
        Assert.True(r.PrintModel.MatchesQr(out err), err);
    }

    [Fact]
    public void Same_idempotency_key_returns_same_labelId_and_qr()
    {
        var a = new FakeAllocator();
        var r1 = Issue(a, "k1", new FvnLabelContent("A", 100m, "PCS"));
        a.Next = "00000000-0000-4000-8000-000000000002";
        var r2 = Issue(a, "k1", new FvnLabelContent("A", 100m, "PCS"));
        Assert.Equal(r1.QrText, r2.QrText);
    }

    [Fact]
    public void Duplicate_lot_lines_are_summed_into_one_line()
    {
        var r = Issue(new FakeAllocator(), "k2", new FvnLabelContent("A", 30m, "PCS"), new FvnLabelContent("A", 70m, "PCS"));
        Assert.Single(r.Snapshot.Contents);
        Assert.Equal(100m, r.Snapshot.Contents[0].Quantity);
    }

    [Fact]
    public void Same_lot_with_two_uoms_is_rejected_before_any_id_is_allocated()
    {
        var a = new FakeAllocator();
        Assert.Throws<ArgumentException>(() => Issue(a, "k3", new FvnLabelContent("A", 1m, "PCS"), new FvnLabelContent("A", 1m, "KG")));
        Assert.Equal(0, a.Calls);
    }

    [Fact]
    public void Invalid_data_does_not_burn_a_labelId()
    {
        var a = new FakeAllocator();
        Assert.Throws<ArgumentException>(() => Issue(a, "k4", new FvnLabelContent("A", 0m, "PCS")));
        Assert.Equal(0, a.Calls);
    }

    [Fact]
    public void Allocator_returning_bad_labelId_is_rejected()
    {
        var a = new FakeAllocator { Next = "3F2B8C1E-5A4D-4E7B-9C10-0A1B2C3D4E5F" }; // UUID in hoa: sai casing chuẩn
        Assert.Throws<InvalidOperationException>(() => Issue(a, "k5", new FvnLabelContent("A", 1m, "PCS")));
    }

    [Theory]
    [InlineData("FVN1|LOT|1")]
    [InlineData("FVNFG|abc")]
    [InlineData("FVN-HU:3f2b8c1e-5a4d-4e7b-9c10-0a1b2c3d4e5f")]
    public void Legacy_grammar_is_rejected_by_the_only_parser(string legacy)
    {
        Assert.False(FvnLabelCodec.TryDecode(legacy, out _, out _));
    }
}
