using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract guards: Site / Production Line / Department / Shift / Machine / Part are chosen from the Site master data
/// through the shared lookups, never typed (same principle as migration 081). Guards the LOT code rule screen first.
/// </summary>
public sealed class MasterDataLookupContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + file);
        return File.ReadAllText(path);
    }

    private static readonly string[] MasterFields =
        { "_partNo", "_department", "_lineCode", "_shift", "_machine", "_registerPartNo", "_pvShift", "_pvMachine", "_pvPart" };

    [Fact]
    public void Master_data_directory_is_complete_and_parameterised_by_site()
    {
        string src = Read("FvnMasterDataDirectory.source.cs");
        Assert.Equal(src.Count(c => c == '{'), src.Count(c => c == '}'));   // a half-written file once reached the branch
        Assert.EndsWith("}", src.TrimEnd());
        Assert.Contains("private static DataTable Load(string sql, string tableName, string siteCode)", src);
        Assert.Contains("public static string NormalizeSite(string siteCode)", src);
        Assert.Contains("Parameters.Add(\"@SiteCode\"", src);
        foreach (string table in new[] { "dbo.FVN_ProductionLine", "dbo.FVN_ProductionDepartment", "MES.FVN_ProductionShift", "IFS.FVN_InventoryPart", "MES.vw_FVN_ProductionLotDepartmentScope" })
            Assert.Contains(table, src);
    }

    [Fact]
    public void Standard_lookups_exist_forbid_typing_and_are_compiled_into_the_app()
    {
        string master = Read("FvnMasterLookupEdit.source.cs");
        string part = Read("FvnPartLookupEdit.source.cs");
        foreach (string cls in new[] { "FvnProductionLineLookupEdit", "FvnDepartmentLookupEdit", "FvnShiftLookupEdit", "FvnMachineLookupEdit" })
            Assert.Matches(@"class " + cls + @"\s*:\s*FvnMasterLookupEdit", master);
        Assert.Matches(@"class FvnPartLookupEdit\s*:\s*GridLookUpEdit", part);
        Assert.Contains("TextEditStyles.DisableTextEditor", master);
        Assert.Contains("TextEditStyles.DisableTextEditor", part);
        Assert.DoesNotContain("TextEditStyles.Standard", master);
        Assert.DoesNotContain("TextEditStyles.Standard", part);

        string csproj = Read("PCTP.csproj.source.xml");
        foreach (string file in new[] { "FvnMasterDataDirectory", "FvnLookupModel", "FvnMasterLookupEdit", "FvnPartLookupEdit" })
            Assert.Contains("Shared\\MesControls\\" + file + ".cs", csproj);
    }

    [Fact]
    public void Lookup_keeps_unknown_codes_visible_but_flagged_so_the_form_can_refuse_them()
    {
        string model = Read("FvnLookupModel.source.cs");
        string master = Read("FvnMasterLookupEdit.source.cs");
        Assert.Contains("OrphanSuffix", model);
        Assert.Contains("public bool IsKnownCode", master);
        Assert.Contains("public bool IsKnownCode", Read("FvnPartLookupEdit.source.cs"));
        Assert.Contains("public string LineFilter", master);   // Department (and Machine) follow the chosen Line
    }

    [Fact]
    public void Lot_code_rule_screen_uses_the_lookups_for_every_master_code_and_never_reads_free_text()
    {
        string form = Read("FormLotCodeRuleAdmin.source.cs");
        foreach (string field in MasterFields)
        {
            Match declaration = Regex.Match(form, @"private readonly (\w+) " + field + @"\s*=");
            Assert.True(declaration.Success, field + " is not declared.");
            Assert.Matches(@"^Fvn(Part|Department|ProductionLine|Shift|Machine)LookupEdit$", declaration.Groups[1].Value);
            Assert.DoesNotMatch(@"\b" + field + @"\.Text\b", form);
        }

        Assert.Contains("FvnMasterDataDirectory.ProductionLines(_site)", form);
        Assert.Contains("FvnMasterDataDirectory.Departments(_site)", form);
        Assert.Contains("FvnMasterDataDirectory.Shifts(_site)", form);
        Assert.Contains("FvnMasterDataDirectory.Machines(_site)", form);
        Assert.Contains("FvnMasterDataDirectory.Parts(_site)", form);
        Assert.Contains("_department.LineFilter = _lineCode.Code", form);

        // The Site access check (GetScopeLookups demands VIEW) must run before the master data is read.
        int guard = form.IndexOf("_repository.GetScopeLookups(_site)", StringComparison.Ordinal);
        int master = form.IndexOf("FvnMasterDataDirectory.ProductionLines(_site)", StringComparison.Ordinal);
        Assert.True(guard > 0 && master > guard, "GetScopeLookups must run before the master data is read.");
    }

    [Fact]
    public void Saving_or_registering_is_refused_for_codes_outside_the_master_data()
    {
        string form = Read("FormLotCodeRuleAdmin.source.cs");
        int save = form.IndexOf("private void SaveDraft()", StringComparison.Ordinal);
        Assert.True(save > 0);
        int ensure = form.IndexOf("EnsureScopeKnown();", save, StringComparison.Ordinal);
        int call = form.IndexOf("_repository.SaveDraft(", save, StringComparison.Ordinal);
        Assert.True(ensure > 0 && call > ensure, "SaveDraft must call EnsureScopeKnown before the repository.");
        Assert.Contains("_registerPartNo.IsKnownCode", form);

        string repo = Read("LotCodeRuleRepository.source.cs");
        int register = repo.IndexOf("public DataTable RegisterExistingLot(", StringComparison.Ordinal);
        int assert = repo.IndexOf("AssertScope(site, null, null, null, shift, machine);", register, StringComparison.Ordinal);
        int proc = repo.IndexOf("MES.usp_FVN_LotCode_Register", register, StringComparison.Ordinal);
        Assert.True(register > 0 && assert > register && proc > assert, "RegisterExistingLot must assert the scope before registering.");
        Assert.Contains("MES.usp_FVN_LotCodeScope_Assert", repo);
    }

    [Fact]
    public void Migration_160_asserts_scope_against_master_data_and_guards_save_draft_without_touching_register()
    {
        string sql = Read("160_MES_LotCodeScopeFromMasterData.sql");
        Assert.Contains("MigrationVersion='159'", sql);
        Assert.Contains("VALUES('160'", sql);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);   // SQL Server 2012+ compatible
        Assert.DoesNotContain("ALTER PROCEDURE MES.usp_FVN_LotCode_Register", sql);

        foreach (string code in new[] { "55661", "55662", "55663", "55664", "55665", "55666" })
            Assert.Contains("THROW " + code, sql);
        foreach (string source in new[] { "dbo.FVN_ProductionLine", "dbo.FVN_ProductionDepartment", "MES.FVN_ProductionShift", "MES.FVN_ProductionLotMachineCodeMap", "IFS.FVN_InventoryPart" })
            Assert.Contains(source, sql);

        string saveDraft = Block(sql, "ALTER PROCEDURE MES.usp_FVN_LotCodeRule_SaveDraft", "\nGO");
        int assertCall = saveDraft.IndexOf("EXEC MES.usp_FVN_LotCodeScope_Assert", StringComparison.Ordinal);
        int beginTran = saveDraft.IndexOf("BEGIN TRAN;", StringComparison.Ordinal);
        Assert.True(assertCall > 0 && beginTran > assertCall, "The assertion must run before the transaction starts.");

        // Apart from the two added lines, SaveDraft must stay exactly the text of migration 159.
        string previous = Block(Read("159_MES_LotCodeRuleDepartmentScopeAndPermission.sql"),
            "ALTER PROCEDURE MES.usp_FVN_LotCodeRule_SaveDraft", "\nGO");
        Assert.Equal(Normalize(previous), Normalize(RemoveAddedLines(saveDraft)));
    }

    private static string Block(string sql, string start, string end)
    {
        int a = sql.IndexOf(start, StringComparison.Ordinal);
        Assert.True(a >= 0, "Missing: " + start);
        int b = sql.IndexOf(end, a, StringComparison.Ordinal);
        Assert.True(b > a, "Unterminated: " + start);
        return sql.Substring(a, b - a);
    }

    private static string RemoveAddedLines(string block)
    {
        return string.Join("\n", block.Replace("\r\n", "\n").Split('\n')
            .Where(l => !l.Contains("Migration 160:") && !l.Contains("usp_FVN_LotCodeScope_Assert")));
    }

    private static string Normalize(string text)
    {
        return text.Replace("\r\n", "\n").TrimEnd();
    }
}
