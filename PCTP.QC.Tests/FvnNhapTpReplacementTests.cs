using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FvnNhapTpReplacementTests
{
    [Fact]
    public void Migration111_exposes_legacy_view_name_from_fvn_mes_worklist_only()
    {
        string path = Path.Combine(AppContext.BaseDirectory, "111_MES_RetireBravoNhapTPView.source.sql");
        string sql = File.ReadAllText(path);
        Assert.Contains("CREATE VIEW dbo.vNhapTP", sql);
        Assert.Contains("FROM dbo.vFVN_NhapTP", sql);
        Assert.Contains("MigrationVersion='094'", sql);
        Assert.Contains("MigrationVersion='110'", sql);
        Assert.DoesNotContain("B30AccDoc", TestSourceText.SqlCode(sql));
        Assert.DoesNotContain("vB20Item", TestSourceText.SqlCode(sql));
        string executable = System.Text.RegularExpressions.Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty,
            System.Text.RegularExpressions.RegexOptions.Singleline);
        Assert.DoesNotContain("Stocktp", executable, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("B7R2_FCC", sql);
    }
}
