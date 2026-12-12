using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 173 (IFS Production Line by Part), its wiring in IfsSyncService / FormIfsSync and the part-to-line gate of the
/// production plan upload. Text checks for SQL/UI (SQL and Oracle are not executed here) plus real tests of the pure check.
/// </summary>
public sealed class ProductionLinePartContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Stage_constraint_accepts_the_new_entity_and_keeps_every_existing_one()
    {
        string sql = Read("173_IfsProductionLinePart.source.sql");
        Match ck = Regex.Match(sql, @"CK_IFS_Stage_Entity CHECK\s*\((?<body>.*?)\);", RegexOptions.Singleline);
        Assert.True(ck.Success);
        foreach (string e in new[] { "PART_CATALOG", "INVENTORY_PART", "BOM_HEADER", "BOM_ALTERNATIVE", "BOM_COMPONENT", "WAREHOUSE",
                     "SUPPLIER", "PRODUCTION_LINE", "SITE", "WORK_CENTER", "INVENTORY_LOCATION", "CUSTOMER", "SALES_PART",
                     "SALES_PART_CROSS_REF", "PRODUCTION_LINE_PART" })
            Assert.Contains("'" + e + "'", ck.Groups["body"].Value);
    }

    [Fact]
    public void Migration_is_a_separate_mirror_that_never_deletes_and_leaves_the_shared_apply_alone()
    {
        string sql = Read("173_IfsProductionLinePart.source.sql");
        Assert.DoesNotContain("ALTER PROCEDURE IFS.usp_ApplySyncBatch", sql);
        Assert.Contains("PRIMARY KEY (SiteCode, ProductionLineCode, PartNo)", sql);
        Assert.Contains("sp_getapplock", sql);
        Assert.Contains("IsPresentInIfs = 0", sql);
        Assert.DoesNotContain("DELETE IFS.", sql);
        Assert.Contains("s.AlternativeNo AS ProductionLineCode", sql);
    }

    [Fact]
    public void Import_procedure_gate_fails_closed_for_a_line_without_part_list()
    {
        string sql = Read("173_IfsProductionLinePart.source.sql");
        Assert.Contains("THROW 59201", sql);
        Assert.Contains("THROW 59202", sql);
        // First check must be "line has ANY synchronized part", so an unsynchronized line is never treated as "allow all".
        Assert.True(sql.IndexOf("THROW 59201", StringComparison.Ordinal) < sql.IndexOf("THROW 59202", StringComparison.Ordinal));
        Assert.Contains("IFS.FVN_ProductionLinePart", sql);
        Assert.Contains("MES.usp_FVN_ProductionPlan_ImportRow", sql);
        Assert.Contains("MigrationVersion = '075'", sql);
    }

    [Fact]
    public void Sync_service_reads_the_view_stages_the_line_in_AlternativeNo_and_applies_with_its_own_procedure()
    {
        string cs = Read("IfsSyncService.source.cs");
        Assert.Contains("IFSAPP.PRODUCTION_LINE_PART ORDER BY", cs);
        Assert.Contains("IFS.usp_ApplyProductionLinePartBatch", cs);
        Assert.Contains("alternativeNo = ReadString(reader, \"PRODUCTION_LINE\")", cs);
        Assert.Contains("ProductionLinePartRows=@ProductionLinePartRows", cs);
    }

    [Fact]
    public void Sync_screen_has_one_checkbox_slot_per_entity()
    {
        string form = Read("FormIfsSync.source.cs");
        Match names = Regex.Match(form, @"string\[\]\s*entityNames\s*=\s*\{(?<list>[^}]*)\}");
        Match size = Regex.Match(form, @"_entityChecks\s*=\s*new CheckBox\[(?<n>\d+)\]");
        Assert.True(names.Success && size.Success);
        int count = Regex.Matches(names.Groups["list"].Value, "\"[A-Z_]+\"").Count;
        Assert.Equal(count, int.Parse(size.Groups["n"].Value));
        Assert.Contains("\"PRODUCTION_LINE_PART\"", names.Groups["list"].Value);
        // Substring matching made PRODUCTION_LINE look selected when only PRODUCTION_LINE_PART was.
        Assert.Contains("N',' + v.EntityName + N','", form);
    }

    [Fact]
    public void Plan_import_checks_parts_against_the_line_before_writing()
    {
        string service = Read("ProductionPlanService.source.cs");
        int check = service.IndexOf("CheckPartsForLine(first.SiteCode", StringComparison.Ordinal);
        int write = service.IndexOf("_repository.ImportRows(rows", StringComparison.Ordinal);
        Assert.True(check > 0 && write > check);
        Assert.Contains("MES.vw_FVN_ProductionLinePartEffective", Read("ProductionPlanRepository.source.cs"));
        Assert.Contains("CheckPartsForLine", Read("ProductionScreenActions.source.cs"));
        Assert.Contains("CheckPartsForLine", Read("FormUploadKeHoachSanXuat.source.cs"));
    }

    [Fact]
    public void Reader_does_not_require_a_line_column_and_numbers_rows_itself()
    {
        string reader = Read("ProductionPlanExcelReader.source.cs");
        Match m = Regex.Match(reader, @"string\[\]\s*required\s*=\s*\{(?<list>[^}]*)\}");
        Assert.True(m.Success);
        Assert.DoesNotContain("\"LineNo\"", m.Groups["list"].Value);
        Assert.DoesNotContain("\"PlanLineNo\"", m.Groups["list"].Value);
        Assert.Contains("\"PlanLineNo\"", reader);
        Assert.Contains("autoLineNo", reader);
        // Template tải về có cột PlanLineNo nhưng để trống: ô trống phải được đánh số tự động, không báo "không hợp lệ".
        Assert.Contains("string.IsNullOrEmpty(lineNoText)", reader);
        var cols = ProductionPlanTemplateDefinition.Create().Columns;
        Assert.Contains(cols, c => c.Name == "PlanLineNo");
        Assert.DoesNotContain(cols, c => c.Name == "LineNo");
    }

    [Fact]
    public void Plan_upload_has_a_single_menu_entry_on_the_layout_screen()
    {
        string menu = Read("Main_APP.Menu.source.cs");
        Assert.DoesNotContain("CreateMenuItem(\"menuUploadKeHoachSanXuat\"", menu);
        string flow = Read("ModuleFlowCatalog.source.cs");
        Assert.DoesNotContain("\"menuUploadKeHoachSanXuat\"", flow);
        Assert.Contains("\"menuUiScreen_PRODUCTION_PLAN\"", flow);
    }

    [Fact]
    public void Map_center_shows_a_card_for_the_line_part_stage_and_survives_a_missing_migration()
    {
        string form = Read("FormIfsMapCenter.source.cs");
        Assert.Contains("Code = \"PRODUCTION_LINE_PART\"", form);
        Assert.Contains("GetLinePartHub(_site)", form);
        Assert.Contains("linePartHubError", form);
        Assert.Contains("MES.vw_FVN_ProductionLinePartMapHub", Read("IfsMapCenterRepository.source.cs"));

        string sql = Read("174_IfsProductionLinePartMapHub.source.sql");
        foreach (string col in new[] { "SiteCode", "StageCode", "StageOrder", "TotalCount", "MappedCount", "PendingCount", "LastSyncUtc" })
            Assert.Contains(col, sql);
        Assert.Contains("N''PRODUCTION_LINE_PART''", sql);
        Assert.Contains("MigrationVersion = '173'", sql);
        Assert.DoesNotContain("DELETE ", sql);
    }

    [Fact]
    public void Migration_175_adds_a_mes_only_override_layer_and_never_writes_to_ifs()
    {
        string sql = Read("175_MesProductionLinePartOverride.source.sql");
        Assert.Contains("MigrationVersion = '174'", sql);
        Assert.Contains("PRIMARY KEY (SiteCode, ProductionLineCode, PartNo)", sql);
        Assert.Contains("OverrideAction IN ('ALLOW', 'BLOCK')", sql);
        Assert.Contains("MES.vw_FVN_ProductionLinePartEffective", sql);
        Assert.Contains("MES.FVN_ProductionLinePartOverrideAudit", sql);
        Assert.Contains("MES.PRODUCTION_LINE_PART", sql.Replace("'MES.PRODUCTION_LINE_PART'", "MES.PRODUCTION_LINE_PART"));
        // PC-TP only: no statement may modify the IFS mirror; the plan gate must read the effective view, not the mirror.
        Assert.DoesNotContain("INSERT IFS.", sql);
        Assert.DoesNotContain("UPDATE IFS.", sql);
        Assert.DoesNotContain("DELETE IFS.", sql);
        Assert.Contains("CHARINDEX(N'IFS.FVN_ProductionLinePart', @Live) > 0", sql);
    }

    [Fact]
    public void Line_part_screen_is_wired_and_writes_only_through_the_override_procedures()
    {
        string repo = Read("ProductionLinePartSetup.source.cs");
        Assert.Contains("MES.vw_FVN_ProductionLinePartEffective", repo);
        Assert.Contains("MES.usp_FVN_ProductionLinePartOverride_Set", repo);
        Assert.Contains("MES.usp_FVN_ProductionLinePartOverride_Remove", repo);
        Assert.DoesNotContain("INSERT IFS.", repo);
        Assert.DoesNotContain("UPDATE IFS.", repo);
        Assert.DoesNotContain("DELETE IFS.", repo);
        Assert.Contains("DemandActionAndScope(Function, \"CREATE\"", repo);
        Assert.Contains("FormProductionLinePart", Read("FormIfsMapCenter.source.cs"));
        Assert.Contains("ProductionLinePartService", Read("FormProductionLinePart.source.cs"));
    }

    [Fact]
    public void Check_accepts_parts_on_the_line_ignoring_case_and_padding()
    {
        var check = ProductionLinePartCheck.Evaluate(new[] { "100-E9G58-01", "100-E9G58-02 " }, new[] { " 100-e9g58-01", "100-E9G58-02" });
        Assert.True(check.IsOk);
        Assert.Empty(check.UnknownParts);
        Assert.Equal(string.Empty, check.Describe("VN2W", "CLUTCH_ASSY"));
    }

    [Fact]
    public void Check_lists_each_foreign_part_once_in_file_order()
    {
        var check = ProductionLinePartCheck.Evaluate(new[] { "A" }, new[] { "A", "X1", "x1", "B", "X1", "" });
        Assert.False(check.IsOk);
        Assert.True(check.LineHasPartList);
        Assert.Equal(new[] { "X1", "B" }, check.UnknownParts.ToArray());
        string text = check.Describe("VN2W", "CLUTCH_ASSY");
        Assert.Contains("X1, B", text);
        Assert.Contains("CLUTCH_ASSY", text);
    }

    [Fact]
    public void Check_fails_closed_when_the_line_has_no_synchronized_part_list()
    {
        var check = ProductionLinePartCheck.Evaluate(new string[0], new[] { "A" });
        Assert.False(check.IsOk);
        Assert.False(check.LineHasPartList);
        Assert.Contains("PRODUCTION_LINE_PART", check.Describe("VN2W", "L1"));
        Assert.False(ProductionLinePartCheck.Evaluate(null, null).IsOk);
    }

    [Fact]
    public void Describe_truncates_a_long_list()
    {
        var parts = Enumerable.Range(1, 30).Select(i => "P" + i).ToArray();
        var check = ProductionLinePartCheck.Evaluate(new[] { "OK" }, parts);
        string text = check.Describe("S", "L");
        Assert.Contains("30 mã hàng", text);
        Assert.Contains("P20", text);
        Assert.DoesNotContain("P21,", text);
        Assert.Contains("...", text);
    }
}
