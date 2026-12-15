using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Migration 323: phiên rà soát nhu cầu không đưa linh kiện NO_TRACK vào phiếu gửi kho.</summary>
public sealed class NoTrackReviewExclusionMigration323Tests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    private const string File323 = "323_MES_ComponentDemandReviewExcludeNoTrack.sql";

    [Fact]
    public void OpenAppliesPolicyAndExcludesNoTrackFromSnapshotAndResult()
    {
        string sql = Read(File323);
        int open = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Open", StringComparison.Ordinal);
        int submit = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Submit", StringComparison.Ordinal);
        Assert.True(open > 0 && submit > open);
        string o = sql.Substring(open, submit - open);
        Assert.Contains("usp_FVN_ComponentDemand_ApplyNoTrackPolicy", o, StringComparison.Ordinal);
        Assert.Contains("@Apply=1", o, StringComparison.Ordinal);
        Assert.Contains("INSERT @NtApplied EXEC", o, StringComparison.Ordinal);                 // không để result set thừa lên client
        Assert.True(Count(o, "PolicyState='BLOCKS_REQUEST'") >= 4);                              // snapshot mới, dòng cũ, kiểm tra rỗng, kết quả
        Assert.Contains("ActionCode", o, StringComparison.Ordinal);
        Assert.Contains("'ADJUST_QTY'", o, StringComparison.Ordinal);                            // ActionCode hợp lệ theo CK của 187
    }

    [Fact]
    public void SubmitSkipsNoTrackAndOnlyMarksSubmittedLines()
    {
        string sql = Read(File323);
        string s = sql.Substring(sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Submit", StringComparison.Ordinal));
        Assert.Contains("PolicyState='BLOCKS_REQUEST'", s, StringComparison.Ordinal);
        Assert.Contains("rl.ComponentDemandLineId IN(SELECT ComponentDemandLineId FROM @Approved)", s, StringComparison.Ordinal);
        Assert.Contains("THROW 58743,N'", s, StringComparison.Ordinal);                          // N'' để không mất dấu tiếng Việt
    }

    [Fact]
    public void TriggerRuleIsUntouchedAndRollbackRestoresOriginals()
    {
        string sql = Read(File323);
        Assert.DoesNotContain("tr_FVN_ComponentRequestLine_BlockNoTrack", sql.Substring(sql.IndexOf("GO", StringComparison.Ordinal)), StringComparison.Ordinal);
        string rb = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "323_ROLLBACK.sql"));
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Open", rb, StringComparison.Ordinal);
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_ComponentDemandReview_Submit", rb, StringComparison.Ordinal);
        Assert.DoesNotContain("vw_FVN_ComponentDemandLineTrackingPolicy", rb, StringComparison.Ordinal);
    }

    private static int Count(string s, string needle)
    {
        int n = 0, i = 0;
        while ((i = s.IndexOf(needle, i, StringComparison.Ordinal)) >= 0) { n++; i += needle.Length; }
        return n;
    }
}
