using System;
using System.IO;
using System.Text.RegularExpressions;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>UNIFIED_LABEL_STANDARD.md §3: LabelId toàn cục, bất biến, không tái sử dụng, cấp có idempotency (hợp đồng SQL migration 374).</summary>
public sealed class FvnLabelIdentityMigration374Tests
{
    private static string Sql() =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "374_MES_FvnLabelIdentityAllocator.sql")).Replace("\r\n", "\n");

    [Fact]
    public void Migration_is_sql2016_rtm_compatible_and_requires_373()
    {
        string sql = Sql();
        string executable = Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);
        Assert.DoesNotContain("CREATE OR ALTER", executable, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("STRING_AGG", executable, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='373'", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('374'", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Ledger_is_unique_by_label_and_key_and_blocks_update_delete()
    {
        string sql = Sql();
        Assert.Contains("CONSTRAINT UQ_FVN_LabelIdentity_LabelId UNIQUE(LabelId)", sql, StringComparison.Ordinal);
        Assert.Contains("CONSTRAINT UQ_FVN_LabelIdentity_Key UNIQUE(IdempotencyKey)", sql, StringComparison.Ordinal);
        Assert.Contains("AFTER UPDATE, DELETE", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 66110", sql, StringComparison.Ordinal);
        Assert.Contains("Latin1_General_100_BIN2", sql, StringComparison.Ordinal); // phân biệt hoa/thường
    }

    [Fact]
    public void Sql_check_pattern_accepts_exactly_what_the_codec_accepts_for_uuid()
    {
        Match m = Regex.Match(Sql(), @"LabelId LIKE '([^']+)'");
        Assert.True(m.Success);
        var re = new Regex("^" + m.Groups[1].Value + "$", RegexOptions.CultureInvariant);

        for (int i = 0; i < 50; i++)
        {
            string id = Guid.NewGuid().ToString("D");               // chữ thường
            Assert.True(re.IsMatch(id), id);
            Assert.True(FvnLabelCodec.IsValidLabelId(id), id);      // cùng quyết định với codec
            Assert.False(re.IsMatch(id.ToUpperInvariant()));        // SQL từ chối chữ hoa, codec cũng từ chối
            Assert.False(FvnLabelCodec.IsValidLabelId(id.ToUpperInvariant()));
        }
    }

    [Fact]
    public void Allocator_is_idempotent_and_rejects_key_reuse_for_a_different_label()
    {
        string sql = Sql();
        Assert.Contains("CREATE PROCEDURE MES.usp_FVN_Label_Allocate", sql.Replace("EXEC(N'CREATE PROCEDURE", "CREATE PROCEDURE"), StringComparison.Ordinal);
        Assert.Contains("sys.sp_getapplock", sql, StringComparison.Ordinal);
        Assert.Contains("LOWER(CONVERT(varchar(36),NEWID()))", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 66115", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void AssignLabelId_is_once_only_site_checked_and_never_touches_qr()
    {
        string sql = Sql();
        Assert.Contains("THROW 66119", sql, StringComparison.Ordinal);  // khác Site
        Assert.Contains("THROW 66120", sql, StringComparison.Ordinal);  // HU đã có LabelId khác
        Assert.Contains("UX_FVN_HandlingUnit_LabelId", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("SET QrPayload", sql, StringComparison.Ordinal);
    }
}
