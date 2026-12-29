using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitMergeSourceLotGuardTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void MigrationIsSql2016CompatibleAndRequiresTheCurrentHuCutoverChain()
    {
        string sql = Read("315_MES_HandlingUnitMergeSourceLotGuard.sql");
        string executable = Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);
        Assert.DoesNotContain("CREATE OR ALTER", executable, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='314'", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='313'", sql, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitMergeSourceGuardBackup", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void AddLineAndDatabaseTriggersRejectDuplicateLotAndMultiLotSourceHu()
    {
        string sql = Read("315_MES_HandlingUnitMergeSourceLotGuard.sql");
        Assert.Contains("THROW 63157", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63158", sql, StringComparison.Ordinal);
        Assert.Contains("CREATE TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard", sql, StringComparison.Ordinal);
        Assert.Contains("CREATE TRIGGER MES.tr_FVN_HUOperation_MergePostGuard", sql, StringComparison.Ordinal);
        Assert.Contains("COUNT(DISTINCT l.HandlingUnitId)>1", sql, StringComparison.Ordinal);
        Assert.Contains("sys.sp_getapplock", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63168", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63169", sql, StringComparison.Ordinal);
        Assert.Contains("OperationType=''MERGE''", sql, StringComparison.Ordinal);
        Assert.Contains("LineRole=''SOURCE''", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void ManualMergeScreenValidatesOriginalSourceQuantityForRepeatedLotsBeforeAnySplit()
    {
        string form = Read("FormGhepLotThuCong.source.cs");
        Assert.Contains("CartonMergeRules.CheckSameLot", form, StringComparison.Ordinal);
        Assert.Contains("CellText(r, ColQty)", form, StringComparison.Ordinal);
        Assert.Contains("Cùng LOT chỉ được ghép các HU lẻ sau tách", form, StringComparison.Ordinal);
        int check = form.IndexOf("CartonMergeRules.CheckSameLot", StringComparison.Ordinal);
        int sourceQty = form.IndexOf("CellText(r, ColQty)", check, StringComparison.Ordinal);
        int split = form.IndexOf("HandlingUnitOperationService.DraftSplit(", sourceQty, StringComparison.Ordinal);
        int merge = form.IndexOf("HandlingUnitOperationService.DraftMerge(", split, StringComparison.Ordinal);
        Assert.True(check > 0 && sourceQty > check && split > sourceQty && merge > split);
    }

    [Fact]
    public void SharedMergeServiceChecksRepeatedLotsIndividuallyEvenInMultiLotOperations()
    {
        string service = Read("HandlingUnitOperationService.source.cs");
        Assert.Contains("ValidateSourceLotMergeRules(sources)", service, StringComparison.Ordinal);
        Assert.Contains("GroupBy(s => s.Lines[0].MaterialLotId).Where(g => g.Count() > 1)", service, StringComparison.Ordinal);
        Assert.Contains("CartonMergeRules.CheckSameLot", service, StringComparison.Ordinal);
        Assert.Contains("s.Lines.Count != 1", service, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration372AllowsRepeatedSameLotSourcesOnlyWhenEverySourceIsPartial()
    {
        string sql = Read("372_MES_HandlingUnitSameLotPartialMerge.sql");
        string rollback = Read("372_ROLLBACK.sql");
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("MigrationVersion='371'", sql, StringComparison.Ordinal);
        Assert.Contains("vFVN_PCTP_ItemCatalog", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_ComponentPackSpec", sql, StringComparison.Ordinal);
        Assert.Contains("l.Quantity>=p.PackQty", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63158", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63164", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63166", sql, StringComparison.Ordinal);
        // Câu cũ vẫn nằm trong @OldGuard (mốc để thay); chỉ kiểm phần guard mới.
        Assert.DoesNotContain("Mỗi LOT chỉ được có một thùng nguồn", sql.Substring(sql.IndexOf("@NewGuard", StringComparison.Ordinal)), StringComparison.Ordinal);
        Assert.Contains("HASHBYTES('SHA2_256'", rollback, StringComparison.Ordinal);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard", rollback, StringComparison.Ordinal);
    }

    [Fact]
    public void FinishedGoodsSplitAndMergeGridsUseTheCentralCaptionRegistry()
    {
        string localizer = Read("FvnGridLocalizer.source.cs");
        string merge = Read("FormGhepLotThuCong.source.cs");
        string split = Read("FormTachLotGiaoHang.source.cs");
        Assert.Contains("Attach(DataGridView grid)", localizer, StringComparison.Ordinal);
        Assert.Contains("Attach(ListView list)", localizer, StringComparison.Ordinal);
        Assert.Contains("FvnGridLocalizer.Attach(_grid)", merge, StringComparison.Ordinal);
        Assert.Contains("FvnGridLocalizer.Attach(_list)", split, StringComparison.Ordinal);
        Assert.Contains("{ \"OriginalQty\", \"SL tem gốc\" }", localizer, StringComparison.Ordinal);
    }

    [Fact]
    public void FinishedGoodsSplitAndMergeScreensExposeTheSharedHuLifecycleAndLineageHistory()
    {
        string service = Read("FgDeliveryHuMergeService.source.cs");
        string forms = Read("FormTachLotGiaoHang.source.cs");
        string merge = Read("FormGhepLotThuCong.source.cs");
        Assert.Contains("LoadLifecycle(string site)", service, StringComparison.Ordinal);
        Assert.Contains("HuLifecycleService.Load(site, PCTP.Shared.HuDomain.FinishedGood)", service, StringComparison.Ordinal);
        string lifecycle = Read("HuLifecycleService.source.cs");
        Assert.Contains("FVN_HandlingUnitLifecycleEvent", lifecycle, StringComparison.Ordinal);
        Assert.Contains("FVN_HandlingUnitOperationLine", lifecycle, StringComparison.Ordinal);
        Assert.Contains("public sealed class FormFgHuLifecycle", forms, StringComparison.Ordinal);
        string lifecycleForm = Read("FormHuLifecycle.source.cs");
        Assert.Contains("FilterEventsForSelectedHu", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("OpenSelectedPrintHistory", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("SỔ VÒNG ĐỜI HU", forms, StringComparison.Ordinal);
        Assert.Contains("SỔ VÒNG ĐỜI HU", merge, StringComparison.Ordinal);
    }

    [Fact]
    public void MultiLotHuSplitScreenUsesPerLotDraftAndPrintsBeforePosting()
    {
        string form = Read("FormTachLotGiaoHang.source.cs");
        Assert.Contains("SplitMultiLotThroughHuOperation", form, StringComparison.Ordinal);
        Assert.Contains("DraftSplitByLot", form, StringComparison.Ordinal);
        Assert.Contains("PrintPendingHuLabels", form, StringComparison.Ordinal);
        Assert.Contains("Post(draft.OperationId)", form, StringComparison.Ordinal);
    }

    [Fact]
    public void RollbackRestoresOnlyTheExactDefinitionInstalledByMigration315()
    {
        string sql = Read("315_ROLLBACK.sql");
        Assert.Contains("HASHBYTES('SHA2_256'", sql, StringComparison.Ordinal);
        Assert.Contains("AddLine đã được sửa sau migration 315", sql, StringComparison.Ordinal);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard", sql, StringComparison.Ordinal);
        Assert.Contains("DROP TRIGGER MES.tr_FVN_HUOperation_MergePostGuard", sql, StringComparison.Ordinal);
    }
}
