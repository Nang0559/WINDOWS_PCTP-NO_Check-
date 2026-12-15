using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Migration 178 (Bravo B20Gear / B20Shift -> dbo.FVN_Gear / MES.FVN_ProductionShift) and its screen. Text checks only:
/// SQL Server and Bravo are not executed here.
/// </summary>
public sealed class GearShiftBravoContractTests
{
    private static string Read(string file) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Shift_sync_reuses_the_existing_shift_table_and_never_overwrites_maintained_times()
    {
        string sql = Read("178_MesGearShiftFromBravo.source.sql");
        Assert.Contains(".dbo.B20Shift", sql);
        Assert.Contains("INSERT MES.FVN_ProductionShift", sql);
        Assert.DoesNotContain("CREATE TABLE MES.FVN_ProductionShift", sql);
        Assert.DoesNotContain("DELETE MES.FVN_ProductionShift", sql);

        // The Bravo update touches name / active only.
        Match upd = Regex.Match(sql, @"/\* Only name / active flag.*?\*/\s*UPDATE t SET (?<set>[^\r\n]+)", RegexOptions.Singleline);
        Assert.True(upd.Success);
        Assert.DoesNotContain("StartTime", upd.Groups["set"].Value);
        Assert.DoesNotContain("EndTime", upd.Groups["set"].Value);
    }

    [Fact]
    public void Shift_times_are_optional_but_stay_consistent()
    {
        string sql = Read("178_MesGearShiftFromBravo.source.sql");
        Assert.Contains("ALTER COLUMN StartTime time(0) NULL", sql);
        Assert.Contains("ALTER COLUMN EndTime time(0) NULL", sql);
        Assert.Contains("(StartTime IS NULL AND EndTime IS NULL)", sql);
        Assert.Contains("StartTime IS NOT NULL AND EndTime IS NOT NULL AND StartTime <> EndTime", sql);
    }

    [Fact]
    public void Plan_import_procedure_still_requires_an_active_shift_of_the_site()
    {
        string s033 = Read("033_MesShiftPlanning.source.sql");
        Assert.Contains("ShiftCode is not configured for this Site.", s033);
        Assert.Contains("MES.FVN_ProductionShift WHERE SiteCode=@SiteCode AND ShiftCode=@ShiftCode AND IsActive=1", s033);
    }

    [Fact]
    public void Both_imports_default_to_dry_run_and_skip_bravo_group_rows()
    {
        string sql = Read("178_MesGearShiftFromBravo.source.sql");
        Assert.Equal(2, Regex.Matches(sql, @"@DryRun\s+bit = 1").Count);
        Assert.Contains(".dbo.B20Gear", sql);
        Assert.Equal(2, Regex.Matches(sql, @"ISNULL\(IsGroup, 0\) = 0").Count);
        Assert.Contains("GEAR_CODE_NOT_INT", sql);
        Assert.Contains("SHIFT_CODE_INVALID", sql);
    }

    [Fact]
    public void Permissions_are_seeded_for_both_functions_and_site_scope_only_for_shift()
    {
        string sql = Read("178_MesGearShiftFromBravo.source.sql");
        Assert.Contains("MES.PRODUCTION_SHIFT_SETUP", sql);
        Assert.Contains("MES.GEAR_SETUP", sql);
        Assert.Contains("INSERT SEC.RoleDataScope(RoleId, FunctionCode, ScopeType, ScopeValue, SiteCode, IsAllowed)" , sql);
        Assert.DoesNotContain("'MES.GEAR_SETUP', s.ScopeType", sql);
    }

    [Fact]
    public void Service_checks_permission_before_calling_the_repository()
    {
        string cs = Read("ShiftGearSetup.source.cs");
        Assert.Contains("DemandActionAndScope(ShiftFunction, \"CREATE\", \"SITE\"", cs);
        Assert.Contains("Demand(GearFunction, \"CREATE\")", cs);
        Assert.Contains("MES.usp_FVN_ProductionShift_ImportBravo", cs);
        Assert.Contains("MES.usp_FVN_Gear_ImportBravo", cs);
    }

    [Fact]
    public void Screen_runs_a_dry_run_before_writing()
    {
        string ui = Read("FormShiftGearSetup.source.cs");
        Assert.Contains("ImportShiftsFromBravo(_site, true)", ui);
        Assert.Contains("ImportShiftsFromBravo(_site, false)", ui);
        Assert.Contains("ImportGearsFromBravo(true)", ui);
        Assert.Contains("ImportGearsFromBravo(false)", ui);
        Assert.True(ui.IndexOf("ImportShiftsFromBravo(_site, true)", StringComparison.Ordinal)
                  < ui.IndexOf("ImportShiftsFromBravo(_site, false)", StringComparison.Ordinal));
    }
}
