using System;
using System.Collections.Generic;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class OperationKeyRulesTests
{
    private static KeyValuePair<string, string> Op(string key, string status) => new(key, status);

    [Fact]
    public void Short_key_is_unchanged() =>
        Assert.Equal("LOTPLAN-7-MERGE-1", OperationKeyRules.Bound("LOTPLAN-7-MERGE-1", OperationKeyRules.MaxDraftBaseLength));

    [Theory]
    [InlineData(150)]
    [InlineData(170)]
    public void Long_keys_with_a_common_prefix_stay_distinct_and_keep_the_plan_prefix(int max)
    {
        string head = "LOTPLAN-7-SPLIT-" + new string('A', 300);
        string one = OperationKeyRules.Bound(head + "1", max), two = OperationKeyRules.Bound(head + "2", max);
        Assert.NotEqual(one, two);
        Assert.Equal(max, one.Length);
        Assert.StartsWith("LOTPLAN-7-SPLIT-", one, StringComparison.Ordinal);
        Assert.Equal(one, OperationKeyRules.Bound(head + "1", max));
    }

    [Fact]
    public void First_attempt_uses_the_base_key() =>
        Assert.Equal("K", OperationKeyRules.ForDraft("K", new List<KeyValuePair<string, string>>()));

    [Theory]
    [InlineData("DRAFT")]
    [InlineData("POSTED")]
    public void A_live_document_is_replayed(string status) =>
        Assert.Equal("K-R1", OperationKeyRules.ForDraft("K", new[] { Op("K", "CANCELLED"), Op("K-R1", status) }));

    [Fact]
    public void Cancelled_attempts_get_the_next_suffix() =>
        Assert.Equal("K-R2", OperationKeyRules.ForDraft("K", new[] { Op("K", "CANCELLED"), Op("K-R1", "CANCELLED") }));
}
