using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Hợp đồng SQL 378 (writer v3 theo LabelId), 379 (xóa tem FVN2) và 380 (xóa kiến trúc cũ, fail-closed).</summary>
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
    public void Purge_380_is_fail_closed_by_default_and_backs_up_modules()
    {
        string s = Read("380_MES_FvnPurgeLegacyLabelArchitecture.sql"), e = Exe(s);
        Assert.Contains("IgnoreDependents bit NOT NULL CONSTRAINT DF_FVN_PurgeControl_Ign DEFAULT(0)", e, StringComparison.Ordinal);
        // 380 không còn dừng bằng 66790: object còn phụ thuộc được hoãn xóa.
        Assert.Contains("DECLARE @Deferred TABLE", e, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_Purge379Backup", e, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='379'", e, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", e, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("VALUES('380'", e, StringComparison.Ordinal);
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
    [InlineData("MES.usp_FVN_HandlingUnit_Phase1Activate")]
    [InlineData("MES.vw_FVN_HandlingUnitPhase1Readiness")]
    [InlineData("MES.usp_FVN_ComponentLot_LockTemNo")]
    [InlineData("MES.vw_FVN_ComponentTemStatus")]
    [InlineData("dbo.usp_FVN_Delivery_PreflightLegacyDependencies")]
    public void Purge_380_drops_old_architecture_objects(string name)
    {
        Assert.Contains("N'" + name + "'", Read("380_MES_FvnPurgeLegacyLabelArchitecture.sql"), StringComparison.Ordinal);
    }

    [Fact]
    public void Purge_380_preserves_the_canonical_fg_lot_register_view()
    {
        string s = Read("380_MES_FvnPurgeLegacyLabelArchitecture.sql");
        // Tên view chỉ được xuất hiện trong điều kiện tiên quyết OBJECT_ID, không được vào danh sách xóa.
        Assert.DoesNotContain("N'MES.vw_FVN_FgLotRegister'", s.Replace("OBJECT_ID(N'MES.vw_FVN_FgLotRegister'", "OBJECT_ID("), StringComparison.Ordinal);
        Assert.Contains("View LOT thành phẩm chuẩn", s, StringComparison.Ordinal);
        Assert.Contains("OBJECT_ID(N'MES.vw_FVN_FgLotRegister',N'V') IS NULL", s, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("MES.usp_FVN_Delivery_TakeLotAndMerge")]
    [InlineData("MES.usp_FVN_Delivery_MergeLot")]
    [InlineData("dbo.usp_FVN_Delivery_TakeLotAndMerge")]
    [InlineData("MES.usp_FVN_ProductionOutput_PackageBuild")]
    [InlineData("MES.usp_FVN_HandlingUnitOperation_Post")]
    [InlineData("MES.usp_FVN_Label_Allocate")]
    public void Purge_380_does_not_drop_delivery_flow_unified_operations_or_allocator(string name)
    {
        Assert.DoesNotContain("N'" + name + "'", Read("380_MES_FvnPurgeLegacyLabelArchitecture.sql"), StringComparison.Ordinal);
    }

    [Fact]
    public void Rollback_380_restores_modules_only_and_says_tables_are_not_restored()
    {
        string rb = Read("380_ROLLBACK.sql");
        Assert.Contains("BẢNG VÀ DỮ LIỆU ĐÃ XÓA KHÔNG KHÔI PHỤC", rb, StringComparison.Ordinal);
        Assert.Contains("ObjectKind<>N'table'", rb, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration379_removes_fvn2_labels_with_guarded_edits_and_backup()
    {
        string e = Exe(Read("379_MES_FvnRemoveProcessAndPalletLabelsFvn2.sql"));
        Assert.DoesNotContain("CREATE OR ALTER", e, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='378'", e, StringComparison.Ordinal);
        Assert.Contains("VALUES('379'", e, StringComparison.Ordinal);
        Assert.Contains("OBJECT_DEFINITION(OBJECT_ID(x.Module,N'P'))", e, StringComparison.Ordinal);
        Assert.Contains("'EDIT_START_NOT_FOUND'", e, StringComparison.Ordinal);      // mốc không khớp => gom vào result set, không ghi đè bản chữ
        Assert.Contains("'EDIT_START_MULTIPLE'", e, StringComparison.Ordinal);       // mốc mơ hồ
        Assert.Contains("'STILL_REFERENCES_DROPPED'", e, StringComparison.Ordinal);  // còn nhắc đối tượng FVN2 sau khi sửa
        Assert.Contains("'DEPENDENT_MODULE'", e, StringComparison.Ordinal);          // còn module khác phụ thuộc
        Assert.Contains("THROW 66819", e, StringComparison.Ordinal);                 // tất cả vấn đề => một THROW, chưa ghi gì
        Assert.Contains("MES.FVN_Purge379Backup", e, StringComparison.Ordinal);
        Assert.Contains("N'procedit'", e, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration379_rewrites_the_hu_label_print_qr_trigger_instead_of_reporting_it_as_a_blocker()
    {
        string raw = Read("379_MES_FvnRemoveProcessAndPalletLabelsFvn2.sql");
        string e = Exe(raw);
        // trigger 296 nhắc FVN_ComponentPallet: không được để nó là DEPENDENT_MODULE, và không được bị DROP rồi bỏ mất
        Assert.Contains("<>N'MES.tr_FVN_HULabelPrint_QrSnapshot'", e, StringComparison.Ordinal);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot;", e, StringComparison.Ordinal);
        Assert.Contains("CREATE TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot", e, StringComparison.Ordinal);
        Assert.Contains("N'trigedit'", e, StringComparison.Ordinal);
        int a = e.IndexOf("CREATE TRIGGER MES.tr_FVN_HULabelPrint_QrSnapshot", StringComparison.Ordinal);
        string body = e.Substring(a, e.IndexOf("EXEC sys.sp_executesql @trg;", a, StringComparison.Ordinal) - a);
        foreach (string gone in new[] { "FVN_ComponentPallet", "FVN_ProductionOrderLabel", "FVN_ComponentLotCombine", "FVN_FgLotCombine" })
            Assert.DoesNotContain(gone, body, StringComparison.Ordinal);
        Assert.Contains("''HU''", body, StringComparison.Ordinal);
        Assert.Contains("''FG_OUTPUT_PALLET''", body, StringComparison.Ordinal);
        Assert.Contains("THROW 59611", body, StringComparison.Ordinal);   // chủ thể in cũ không được tạo mới
        Assert.Contains("THROW 59610", body, StringComparison.Ordinal);
        Assert.Contains("THROW 59671", body, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("MES.usp_FVN_ProductionLabel_Prepare")]
    [InlineData("MES.usp_FVN_ProductionLabel_Print")]
    [InlineData("MES.usp_FVN_ProductionLabel_Apply")]
    [InlineData("MES.usp_FVN_ProductionLabel_Void")]
    [InlineData("MES.tr_FVN_ProductionOperationExecution_LabelGate")]
    [InlineData("MES.usp_FVN_ComponentPO_PalletBuild")]
    [InlineData("MES.usp_FVN_ComponentPO_PalletData")]
    [InlineData("MES.usp_FVN_ComponentPO_PalletLabelLog")]
    [InlineData("MES.usp_FVN_ComponentPallet_Lots")]
    [InlineData("MES.FVN_ProductionLabel")]
    [InlineData("MES.FVN_ProductionLabelEvent")]
    [InlineData("MES.FVN_ComponentPallet")]
    [InlineData("MES.FVN_ComponentPalletLabelHistory")]
    public void Migration379_drops_fvn2_process_label_and_component_pallet_objects(string name)
    {
        Assert.Contains("N'" + name + "'", Read("379_MES_FvnRemoveProcessAndPalletLabelsFvn2.sql"), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("MES.usp_FVN_ProductionWorkflow_Transition")]
    [InlineData("MES.usp_FVN_ComponentLabel_Reserve")]
    [InlineData("MES.usp_FVN_LabelPrint_Request")]
    public void Migration379_edits_dependents_but_never_drops_them(string name)
    {
        string s = Read("379_MES_FvnRemoveProcessAndPalletLabelsFvn2.sql");
        Assert.Contains("N'" + name + "'", s, StringComparison.Ordinal);
        Assert.DoesNotContain("DROP PROCEDURE " + name, s, StringComparison.Ordinal);
    }

    [Fact]
    public void Rollback_379_restores_edited_modules_and_says_tables_are_not_restored()
    {
        string rb = Read("379_ROLLBACK.sql");
        Assert.Contains("BẢNG VÀ DỮ LIỆU ĐÃ XÓA KHÔNG KHÔI PHỤC", rb, StringComparison.Ordinal);
        Assert.Contains("N'procedit'", rb, StringComparison.Ordinal);
        Assert.Contains("N'trigedit'", rb, StringComparison.Ordinal);
        Assert.Contains("THROW 66822", rb, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration380_defers_referenced_legacy_objects_instead_of_forcing_drop()
    {
        string s = Read("380_MES_FvnPurgeLegacyLabelArchitecture.sql");
        Assert.Contains("DECLARE @Deferred TABLE", s, StringComparison.Ordinal);
        Assert.Contains("INSERT @Deferred", s, StringComparison.Ordinal);
        Assert.Contains("DELETE d", s, StringComparison.Ordinal);
        Assert.Contains("ObjectsDeferred", s, StringComparison.Ordinal);
        Assert.Contains("PARSENAME(x.Name,1)", s, StringComparison.Ordinal);
        Assert.DoesNotContain("THROW 66790", s, StringComparison.Ordinal);
        Assert.Contains("Không dùng IgnoreDependents=1", s, StringComparison.Ordinal);
    }
}
