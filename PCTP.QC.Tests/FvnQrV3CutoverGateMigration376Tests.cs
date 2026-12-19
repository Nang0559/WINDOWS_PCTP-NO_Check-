using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Hợp đồng SQL migration 376: cổng cutover QR v3 mặc định TẮT, không đổi dữ liệu, khớp đúng bytes mà FvnLabelCodec ghi.</summary>
public sealed class FvnQrV3CutoverGateMigration376Tests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    private static string Sql() => Read("376_MES_FvnQrV3CutoverGate.sql");

    private static string Executable(string sql) =>
        Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);

    private static string SampleQr(string labelId) =>
        FvnLabelCodec.Encode(new FvnLabelSnapshot
        {
            LabelId = labelId,
            LabelCategory = FvnLabelCodec.CategoryComponent,
            LabelType = FvnLabelCodec.TypeCarton,
            PartNo = "ABC-001",
            Site = "HN",
            Contents = new List<FvnLabelContent> { new FvnLabelContent("LOT-A", 60m, "PCS"), new FvnLabelContent("LOT-B", 40m, "PCS") }
        });

    private static string DecodedJson(string qr)
    {
        Assert.True(FvnLabelCodec.TryBase64UrlDecode(qr.Substring(FvnLabelCodec.Prefix.Length), out var bytes));
        return new UTF8Encoding(false).GetString(bytes);
    }

    [Fact]
    public void Sql_json_header_matches_what_the_codec_writes()
    {
        Match m = Regex.Match(Sql(), @"@Head varchar\(80\)='([^']+)';");
        Assert.True(m.Success);
        string head = m.Groups[1].Value;
        const string labelId = "3f2504e0-4f89-41d3-9a0c-0305e82c3301";
        string json = DecodedJson(SampleQr(labelId));
        Assert.StartsWith(head + labelId + "\"", json, StringComparison.Ordinal);
        Assert.Contains("\"contents\":[{", json, StringComparison.Ordinal);
        Assert.Equal(FvnLabelCodec.Version, 3);
    }

    [Fact]
    public void Qr_width_and_prefix_equal_codec_constants()
    {
        string sql = Sql();
        Assert.Contains("@Qr nvarchar(" + FvnLabelCodec.MaxQrLength + ")", sql, StringComparison.Ordinal);
        Assert.Contains("LEN(@Qr)>" + FvnLabelCodec.MaxQrLength, sql, StringComparison.Ordinal);
        Assert.Contains("N'" + FvnLabelCodec.Prefix + "'", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Enforcement_is_off_by_default_and_state_is_single_row()
    {
        string sql = Sql();
        Assert.Contains("EnforceV3Only bit NOT NULL CONSTRAINT DF_FVN_QrCutoverState_Enforce DEFAULT(0)", sql, StringComparison.Ordinal);
        Assert.Contains("CHECK(StateId=1)", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES(1,0,N'migration 376')", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration_is_sql2016_rtm_compatible_requires_375_and_registers_376()
    {
        string sql = Sql(), exe = Executable(sql);
        Assert.DoesNotContain("CREATE OR ALTER", exe, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("STRING_AGG", exe, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='375'", exe, StringComparison.Ordinal);
        Assert.Contains("VALUES('376'", exe, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration_does_not_touch_existing_hu_data_or_writers()
    {
        string exe = Executable(Sql());
        Assert.DoesNotMatch(new Regex(@"\b(UPDATE|DELETE)\s+MES\.FVN_HandlingUnit\b", RegexOptions.IgnoreCase), exe);
        Assert.DoesNotMatch(new Regex(@"INSERT\s+(INTO\s+)?MES\.FVN_HandlingUnit\b", RegexOptions.IgnoreCase), exe);
        Assert.DoesNotContain("OBJECT_DEFINITION", exe, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("ALTER PROCEDURE MES.usp_FVN_HandlingUnit_Create", exe, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Trigger_is_noop_unless_enforced_and_qr_changed_and_throws_66310()
    {
        string exe = Executable(Sql());
        Match t = Regex.Match(exe, @"ALTER TRIGGER MES\.tr_FVN_HandlingUnit_QrV3Only.*?\nGO", RegexOptions.Singleline);
        Assert.True(t.Success);
        string body = t.Value;
        Assert.Contains("IF NOT UPDATE(QrPayload) RETURN;", body, StringComparison.Ordinal);
        Assert.Contains("EnforceV3Only=1", body, StringComparison.Ordinal);
        Assert.Contains("i.LabelId IS NULL", body, StringComparison.Ordinal);
        Assert.Contains("ufn_FVN_QrV3Check(i.QrPayload,i.LabelId)=0", body, StringComparison.Ordinal);
        Assert.Contains("THROW 66310", body, StringComparison.Ordinal);
    }

    [Fact]
    public void Enable_is_refused_while_legacy_hu_or_unacknowledged_legacy_modules_remain()
    {
        string exe = Executable(Sql());
        Assert.Contains("THROW 66321", exe, StringComparison.Ordinal);
        Assert.Contains("THROW 66322", exe, StringComparison.Ordinal);
        Assert.Contains("@AcknowledgeLegacyModules bit=0", exe, StringComparison.Ordinal);
    }

    [Fact]
    public void Rollback_is_blocked_while_enforcement_is_on_and_removes_only_its_own_objects()
    {
        string rb = Read("376_ROLLBACK.sql");
        Assert.Contains("THROW 66332", rb, StringComparison.Ordinal);
        Assert.Contains("DROP TABLE MES.FVN_QrCutoverState", rb, StringComparison.Ordinal);
        Assert.DoesNotContain("FVN_HandlingUnit;", rb, StringComparison.Ordinal);
        Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='376'", rb, StringComparison.Ordinal);
    }
}
