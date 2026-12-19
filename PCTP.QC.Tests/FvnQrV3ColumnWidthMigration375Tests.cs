using System;
using System.IO;
using System.Text.RegularExpressions;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Hợp đồng SQL migration 375: cột lưu QR đủ chứa QR FVN v3 (FvnLabelCodec.MaxQrLength) mà không phá dữ liệu/writer hiện có.</summary>
public sealed class FvnQrV3ColumnWidthMigration375Tests
{
    private static string Sql() =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "375_MES_FvnQrV3ColumnWidth.sql")).Replace("\r\n", "\n");

    private static string Executable(string sql) =>
        Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);

    [Fact]
    public void Width_equals_codec_max_and_fits_unique_index_key_limit()
    {
        Match m = Regex.Match(Sql(), @"@QrWidth int=(\d+);");
        Assert.True(m.Success);
        int width = int.Parse(m.Groups[1].Value);
        Assert.Equal(FvnLabelCodec.MaxQrLength, width);
        Assert.True(width * 2 <= 1700, "UQ_FVN_HandlingUnit_Qr là khóa nonclustered: tối đa 1700 byte.");
    }

    [Fact]
    public void Migration_is_sql2016_rtm_compatible_requires_374_and_registers_375()
    {
        string sql = Sql();
        string exe = Executable(sql);
        Assert.DoesNotContain("CREATE OR ALTER", exe, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("STRING_AGG", exe, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='374'", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('375'", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Core_columns_are_targeted_and_widening_keeps_collation_and_nullability()
    {
        string sql = Sql();
        Assert.Contains("(N'MES.FVN_HandlingUnit',N'QrPayload',1)", sql, StringComparison.Ordinal);
        Assert.Contains("(N'MES.FVN_HandlingUnitLabelPrint',N'QrPayloadSnapshot',1)", sql, StringComparison.Ordinal);
        Assert.Contains("COLLATE '+@Coll", sql, StringComparison.Ordinal);
        Assert.Contains("@IsNull=1 THEN N' NULL;' ELSE N' NOT NULL;'", sql, StringComparison.Ordinal);
        Assert.Contains("@MaxLen>=@QrWidth*2 CONTINUE", sql, StringComparison.Ordinal); // chạy lại không đổi gì
    }

    [Fact]
    public void Print_hash_is_rebuilt_without_the_1000_byte_truncation()
    {
        string sql = Sql();
        string exe = Executable(sql);
        Assert.Contains("DROP INDEX IX_FVN_HULabelPrint_Qr_Time", sql, StringComparison.Ordinal);
        Assert.Contains("DROP COLUMN QrPayloadHash", sql, StringComparison.Ordinal);
        Assert.Contains("CONVERT(varbinary(1700),QrPayloadSnapshot)", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("varbinary(1000)", exe, StringComparison.Ordinal);
        Assert.Contains("THROW 66203", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Guards_fail_loudly_and_migration_does_not_break_existing_writers()
    {
        string sql = Sql();
        string exe = Executable(sql);
        Assert.Contains("THROW 66206", sql, StringComparison.Ordinal); // computed column phụ thuộc
        Assert.Contains("THROW 66207", sql, StringComparison.Ordinal); // khóa index vượt giới hạn
        // Không chặn writer cũ trước cutover và không sửa dữ liệu QR.
        Assert.DoesNotContain("CHECK(", exe, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotMatch(new Regex(@"\bUPDATE\b[^;]*\bQr", RegexOptions.IgnoreCase), exe);
        Assert.DoesNotContain("FVN-HU:", exe, StringComparison.Ordinal);
    }
}
