using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for migration 282 (not executed against SQL Server).</summary>
public sealed class SyncStageRetentionContractTests
{
    private static string Sql => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "282_IFS_SyncStageRetention.sql"));

    private static string PurgeProcedure
    {
        get
        {
            int a = Sql.IndexOf("ALTER PROCEDURE IFS.usp_FVN_SyncStage_Purge", StringComparison.Ordinal);
            return Sql.Substring(a, Sql.IndexOf("IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration", a, StringComparison.Ordinal) - a);
        }
    }

    [Fact]
    public void Policy_is_created_disabled_and_purge_defaults_to_dry_run()
    {
        Assert.Contains("DEFAULT(0)", Sql);
        Assert.Contains("@DryRun bit=1", PurgeProcedure);
        Assert.Contains("IF @DryRun=0 AND (@Enabled=0 OR @ApprovedBy IS NULL)", PurgeProcedure);
        Assert.Contains("THROW 62967", PurgeProcedure);
    }

    [Fact]
    public void Only_applied_batches_without_errors_outside_the_newest_per_entity_are_eligible()
    {
        string p = PurgeProcedure;
        Assert.Contains("b.Status='APPLIED'", p);
        Assert.Contains("PARTITION BY p.EntityName", p);
        Assert.Contains("r.rn>@Keep", p);
        Assert.Contains("NOT EXISTS(SELECT 1 FROM IFS.FVN_SyncError", p);
    }

    [Fact]
    public void Purge_deletes_only_stage_rows_in_bounded_chunks_and_never_during_a_sync()
    {
        string p = PurgeProcedure;
        Assert.Contains("DELETE TOP (@Step) s", p);
        Assert.Contains("FROM IFS.FVN_SyncStageRow s", p);
        Assert.DoesNotContain("DELETE FROM IFS.FVN_SyncBatch", p);
        Assert.DoesNotContain("DELETE FROM IFS.FVN_SyncError", p);
        Assert.DoesNotContain("TRUNCATE", p);
        Assert.Contains("Status IN('RUNNING','STAGED')", p);
    }
}
