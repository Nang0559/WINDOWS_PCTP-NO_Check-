using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitAllowFgMigration313Tests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void MigrationAddsScopedModeWithoutEnablingIt()
    {
        string sql = Read("313_MES_HandlingUnitMultiLotAllowFg.sql");
        Assert.Contains("ReaderScope varchar(8)", sql, StringComparison.Ordinal);
        Assert.Contains("ReaderScope=''FG''", sql, StringComparison.Ordinal);
        Assert.Contains("@Mode NOT IN(''BLOCK'',''ALLOW_FG'',''ALLOW'')", sql, StringComparison.Ordinal);
        Assert.Contains("WHERE (@Mode=''ALLOW'' OR ReaderScope=''FG'')", sql, StringComparison.Ordinal);
        Assert.Contains("IF ISNULL((SELECT FlagValue", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 61325", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('313'", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.FVN_HandlingUnitFeatureFlag SET FlagValue='ALLOW_FG'", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void DatabaseGuardsRequireFgLotsForMultiLotHu()
    {
        string sql = Read("313_MES_HandlingUnitMultiLotAllowFg.sql");
        Assert.Contains("ISNULL(ml.LotType,'''')<>''FG''", sql, StringComparison.Ordinal);
        Assert.Contains("LotType=''FG''", sql, StringComparison.Ordinal);
        Assert.Contains("ALLOW_FG chỉ cho phép thêm LOT thành phẩm", sql, StringComparison.Ordinal);
        Assert.Contains("ALLOW_FG: chứng từ MERGE chỉ nhận LOT thành phẩm", sql, StringComparison.Ordinal);
        Assert.Contains("CK_FVN_HUFeatureFlag_Value", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void MigrationCapturesExactDefinitionsAndRollbackIsFailClosed()
    {
        string sql = Read("313_MES_HandlingUnitMultiLotAllowFg.sql");
        string rollback = Read("313_ROLLBACK.sql");
        Assert.Contains("OBJECT_DEFINITION(OBJECT_ID(v.ObjectName,v.ObjectType))", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_HandlingUnitMultiLotFgModeBackup", sql, StringComparison.Ordinal);
        Assert.Contains("IF ISNULL((SELECT FlagValue", rollback, StringComparison.Ordinal);
        Assert.Contains("GROUP BY HandlingUnitId HAVING COUNT(*)>1", rollback, StringComparison.Ordinal);
        Assert.Contains("DROP TABLE MES.FVN_HandlingUnitMultiLotFgModeBackup", rollback, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", rollback, StringComparison.OrdinalIgnoreCase);
    }
}
