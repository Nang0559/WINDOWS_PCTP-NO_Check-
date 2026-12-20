using System;
using System.IO;
using System.Text.RegularExpressions;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Hợp đồng SQL migration 377: tham số/biến QR của thủ tục đủ rộng cho QR FVN v3, không đổi logic, chạy lại được.</summary>
public sealed class FvnQrV3ProcedureParamWidthMigration377Tests
{
    private static string Sql() =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "377_MES_FvnQrV3ProcedureParamWidth.sql")).Replace("\r\n", "\n");

    private static string Executable(string sql) =>
        Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);

    [Fact]
    public void Replacement_width_equals_codec_max_everywhere()
    {
        string exe = Executable(Sql());
        foreach (Match m in Regex.Matches(exe, @"nvarchar\((\d+)\)'"))
            Assert.Equal(FvnLabelCodec.MaxQrLength, int.Parse(m.Groups[1].Value));
        Assert.Contains("nvarchar(850)'", exe, StringComparison.Ordinal);
        Assert.Equal(850, FvnLabelCodec.MaxQrLength);
    }

    [Fact]
    public void Is_sql2016_compatible_requires_375_registers_377_and_is_rerunnable()
    {
        string sql = Sql(), exe = Executable(sql);
        Assert.DoesNotContain("CREATE OR ALTER", exe, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("STRING_AGG", exe, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("STRING_SPLIT", exe, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='375'", sql, StringComparison.Ordinal);
        Assert.Contains("VALUES('377'", sql, StringComparison.Ordinal);
        Assert.Contains("IF @New=@Def RETURN;", sql, StringComparison.Ordinal); // thủ tục đã nới: không ALTER lại, không sao lưu lại
    }

    [Fact]
    public void Excludes_non_handling_unit_qr_params_and_checks_nothing_narrow_remains()
    {
        string sql = Sql();
        foreach (string name in new[] { "@QrStream", "@QrKey", "@CombineQrPayload" })
            Assert.Contains("N'" + name + "'", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 66377", sql, StringComparison.Ordinal);
        Assert.Contains("ROLLBACK TRANSACTION", sql, StringComparison.Ordinal); // DDL trong giao dịch: lỗi kiểm cuối hoàn tác tất cả
    }

    [Fact]
    public void Backs_up_definitions_and_never_touches_logic_only_declared_widths()
    {
        string sql = Sql();
        Assert.Contains("INSERT MES.FVN_QrProcWiden377Backup", sql, StringComparison.Ordinal);
        // Chỉ REPLACE khai báo "<tên> nvarchar(N)"; không có thao tác nào khác lên thân thủ tục ngoài CREATE->ALTER.
        string exe = Executable(sql);
        Assert.Equal(1, Regex.Matches(exe, @"SET @New=REPLACE\(").Count);
    }

    [Fact]
    public void Header_detection_tolerates_whitespace_variants_and_names_the_procedure_on_failure()
    {
        string sql = Sql();
        Assert.Contains("SUBSTRING(@U,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13))", sql, StringComparison.Ordinal); // CREATE<ws>PROC, ws = space/tab/xuống dòng
        Assert.DoesNotContain("CHARINDEX(N'CREATE PROCEDURE'", sql, StringComparison.Ordinal);                   // không dò chuỗi cố định
        Assert.Contains("ALTER", sql, StringComparison.Ordinal);
        Assert.Contains("Không nhận diện được CREATE/ALTER PROCEDURE của ',@Proc", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void Known_writers_and_readers_are_in_the_explicit_target_list()
    {
        string sql = Sql();
        foreach (string proc in new[] { "usp_FVN_HandlingUnit_Create", "usp_FVN_HandlingUnitOperation_CreateOutput", "usp_FVN_ComponentLot_SyncTemHandlingUnit",
                                         "usp_FVN_ComponentTem_Split", "usp_FVN_FgHU_SplitMulti", "usp_FVN_FgManualCombine",
                                         "usp_FVN_Delivery_ScanAndAllocate", "usp_FVN_Delivery_ScanMultiLotHandlingUnit", "usp_FVN_ComponentHU_LabelData" })
            Assert.Contains("[MES].[" + proc + "]", sql, StringComparison.Ordinal);
    }
}
