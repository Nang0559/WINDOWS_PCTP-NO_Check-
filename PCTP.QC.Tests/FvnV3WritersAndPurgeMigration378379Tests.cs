using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Hợp đồng SQL 378 (writer v3 theo LabelId) và 379 (xóa kiến trúc cũ, fail-closed).</summary>
public sealed class FvnV3WritersAndPurgeMigration378379Tests
{
    private static string Read(string n) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, n)).Replace("\r\n", "\n");
    private static string Exe(string s) => Regex.Replace(s, @"/\*.*?\*/|--[^\n]*", string.Empty, RegexOptions.Singleline);

    private static string Proc(string sql, string name)
    {
        Match m = Regex.Match(Exe(sql), @"ALTER PROCEDURE " + Regex.Escape(name) + @".*?\nGO", RegexOptions.Singleline);
        Assert.True(m.Success, name);
        return m.Value;
    }

    [Theory]
    [InlineData("MES.usp_FVN_HandlingUnit_Create")]
    [InlineData("MES.usp_FVN_HandlingUnitOperation_CreateOutput")]
    public void Writers_require_label_id_and_issued_v3_qr_and_never_build_qr(string name)
    {
        string p = Proc(Read("378_MES_FvnV3HandlingUnitWriters.sql"), name);
        Assert.Contains("@LabelId varchar(36)", p, StringComparison.Ordinal);
        Assert.Contains("@QrPayload nvarchar(850) OUTPUT", p, StringComparison.Ordinal);
        Assert.Contains("MES.ufn_FVN_QrV3Check(", p, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_LabelIdentity", p, StringComparison.Ordinal);
        Assert.Contains("LabelId,HandlingUnitType", p.Replace("QrPayload,LabelId,HandlingUnitType", "LabelId,HandlingUnitType"), StringComparison.Ordinal);
        foreach (string legacy in new[] { "FVN-HU:", "FVN1|", "NEWID()+", "Tem_NextTemNo", "BuildTemQr", "AllocateQr", "MergedLot" })
            Assert.DoesNotContain(legacy, p, StringComparison.Ordinal);
    }

    [Fact]
    public void CreateOutput_keeps_the_lot_and_production_lot_guards_of_migration_300()
    {
        string p = Proc(Read("378_MES_FvnV3HandlingUnitWriters.sql"), "MES.usp_FVN_HandlingUnitOperation_CreateOutput");
        foreach (string code in new[] { "THROW 60031", "THROW 60032", "THROW 60033", "THROW 60034", "ProductionLotCode", "usp_FVN_HandlingUnit_LabelPrintRequest", "'CREATED'" })
            Assert.Contains(code, p, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration_378_requires_374_376_377_backs_up_and_registers()
    {
        string e = Exe(Read("378_MES_FvnV3HandlingUnitWriters.sql"));
        Assert.Contains("IN('374','376','377')", e, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_Writer378Backup", e, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", e, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("VALUES('378'", e, StringComparison.Ordinal);
        Assert.Contains("THROW 66424", Read("378_ROLLBACK.sql"), StringComparison.Ordinal);
    }

    [Fact]
    public void Purge_379_is_fail_closed_by_default_and_backs_up_modules()
    {
        string s = Read("379_MES_FvnPurgeLegacyLabelArchitecture.sql"), e = Exe(s);
        Assert.Contains("IgnoreDependents bit NOT NULL CONSTRAINT DF_FVN_PurgeControl_Ign DEFAULT(0)", e, StringComparison.Ordinal);
        Assert.Contains("THROW 66790", e, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_Purge379Backup", e, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='378'", e, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", e, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("VALUES('379'", e, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("MES.usp_FVN_Tem_NextTemNo")]
    [InlineData("MES.usp_FVN_HandlingUnit_AllocateQr")]
    [InlineData("MES.ufn_FVN_BuildTemQr")]
    [InlineData("dbo.ufn_FVN_QrKind")]
    [InlineData("dbo.FVN_QrPrefix")]
    [InlineData("MES.FVN_MergedLot")]
    [InlineData("MES.usp_FVN_ComponentHU_Split")]
    [InlineData("MES.usp_FVN_ComponentHU_Merge")]
    [InlineData("MES.usp_FVN_FgHU_SplitMulti")]
    [InlineData("MES.usp_FVN_FgManualCombine")]
    [InlineData("MES.FVN_FgLotCombine")]
    [InlineData("MES.FVN_ComponentLotCombine")]
    public void Purge_379_drops_old_architecture_objects(string name)
    {
        Assert.Contains("N'" + name + "'", Read("379_MES_FvnPurgeLegacyLabelArchitecture.sql"), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("MES.usp_FVN_Delivery_TakeLotAndMerge")]
    [InlineData("MES.usp_FVN_Delivery_MergeLot")]
    [InlineData("dbo.usp_FVN_Delivery_TakeLotAndMerge")]
    [InlineData("MES.usp_FVN_ProductionOutput_PackageBuild")]
    [InlineData("MES.usp_FVN_HandlingUnitOperation_Post")]
    [InlineData("MES.usp_FVN_Label_Allocate")]
    public void Purge_379_does_not_drop_delivery_flow_unified_operations_or_allocator(string name)
    {
        Assert.DoesNotContain("N'" + name + "'", Read("379_MES_FvnPurgeLegacyLabelArchitecture.sql"), StringComparison.Ordinal);
    }

    [Fact]
    public void Rollback_379_restores_modules_only_and_says_tables_are_not_restored()
    {
        string rb = Read("379_ROLLBACK.sql");
        Assert.Contains("BẢNG VÀ DỮ LIỆU ĐÃ XÓA KHÔNG KHÔI PHỤC", rb, StringComparison.Ordinal);
        Assert.Contains("ObjectKind<>N'table'", rb, StringComparison.Ordinal);
    }
}
