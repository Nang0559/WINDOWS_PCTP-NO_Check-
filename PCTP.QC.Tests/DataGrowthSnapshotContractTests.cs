using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source contract for migration 281 (not executed against SQL Server).</summary>
public sealed class DataGrowthSnapshotContractTests
{
    private static string Sql => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "281_MES_DataGrowthSnapshot.sql"));

    [Fact]
    public void Capture_reads_only_catalog_statistics_and_never_removes_data()
    {
        string capture = Sql.Substring(Sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_DataGrowth_Capture", StringComparison.Ordinal),
            Sql.IndexOf("IF OBJECT_ID(N'MES.vw_FVN_DataGrowthTrend'", StringComparison.Ordinal)
            - Sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_DataGrowth_Capture", StringComparison.Ordinal));
        Assert.Contains("sys.dm_db_partition_stats", capture);
        Assert.DoesNotContain("DELETE ", capture);
        Assert.DoesNotContain("TRUNCATE", capture);
        Assert.DoesNotContain("DROP ", capture);
    }

    [Fact]
    public void Projection_needs_a_seven_day_span_and_is_labelled_linear()
    {
        Assert.Contains(">=7", Sql);
        Assert.Contains("LinearProjectionReservedMBIn20Years", Sql);
    }
}
