using System;
using System.Collections.Generic;
using System.Data;
using System.IO;
using System.Linq;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>WP5: giao hàng thành phẩm qua chứng từ HU chung. Logic kế hoạch được chạy thật; SQL và nối dây kiểm theo chuỗi (chưa chạy trên SQL Server).</summary>
public sealed class FgDeliveryHuMergeContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    private static DataTable Picks()
    {
        var t = new DataTable();
        foreach (string c in new[] { "DeliverySessionLineId", "MH", "LG", "PartNo", "MaterialLotId", "LotNo", "Seq", "QrPayload", "Eff", "TakeQty", "Action", "ScannedQty", "PackQty" })
            t.Columns.Add(c, c is "MH" or "LG" or "PartNo" or "LotNo" or "QrPayload" or "Action" ? typeof(string) : typeof(object));
        return t;
    }

    private static void Add(DataTable t, long line, string chain, long lot, string lotNo, int seq, string qr, decimal eff, decimal take, string action,
        decimal scanned = 0m, object pack = null)
        => t.Rows.Add(line, "P1", chain, "P1", lot, lotNo, seq, qr, eff, take, action, scanned, pack ?? 100m);

    private static readonly KeyValuePair<string, string>[] Sel = { new("P1", "A-60,B-40") };

    [Fact]
    public void PlanWithWholeAndSplitCartonsIsRunnableWhenMultiLotIsAllowed()
    {
        DataTable t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 100m, 60m, "SPLIT", 0m, 100m);
        Add(t, 7, "A-60,B-40", 2, "B", 1, "FVN-HU:b", 40m, 40m, "WHOLE", 0m, 100m);
        FgDeliveryLinePlan plan = FgDeliveryHuPlanner.Build(t, Sel).Single();

        Assert.Equal(7, plan.LineId);
        Assert.Equal(2, plan.LotCount);
        Assert.Equal(100m, plan.TotalQty);
        Assert.Single(plan.Splits);
        Assert.Equal(40m, plan.Splits.Single().Rest);
        Assert.Null(FgDeliveryHuPlanner.Problem(plan, true));
        Assert.False(plan.ExceedsPackQty);
    }

    [Fact]
    public void SameLotPartialCartonsAreRunnableWithoutMultiLotMode()
    {
        DataTable t = Picks();
        Add(t, 9, "A-20,A-30", 1, "A", 1, "FVN-HU:a20", 20m, 20m, "WHOLE", 0m, 50m);
        Add(t, 9, "A-20,A-30", 1, "A", 2, "FVN-HU:a30", 30m, 30m, "WHOLE", 0m, 50m);
        var plan = FgDeliveryHuPlanner.Build(t, new[] { new KeyValuePair<string, string>("P1", "A-20,A-30") }).Single();
        Assert.Null(FgDeliveryHuPlanner.Problem(plan, false));
        Assert.Single(PCTP.Modules.MesPlanning.CartonLayout.Build(FgDeliveryHuPlanner.Pieces(plan), 50m));
    }

    [Fact]
    public void SameLotFullCartonCannotBeMergedWithAnotherCarton()
    {
        DataTable t = Picks();
        Add(t, 9, "A-50,A-20", 1, "A", 1, "FVN-HU:a50", 50m, 50m, "WHOLE", 0m, 50m);
        Add(t, 9, "A-50,A-20", 1, "A", 2, "FVN-HU:a20", 20m, 20m, "WHOLE", 0m, 50m);
        var plan = FgDeliveryHuPlanner.Build(t, new[] { new KeyValuePair<string, string>("P1", "A-50,A-20") }).Single();
        Assert.Contains("thùng lẻ", FgDeliveryHuPlanner.Problem(plan, false), StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void MergeAcrossLotsIsRefusedBeforeAnySplitWhileMultiLotModeIsBlocked()
    {
        DataTable t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 100m, 60m, "SPLIT");
        Add(t, 7, "A-60,B-40", 2, "B", 1, "FVN-HU:b", 40m, 40m, "WHOLE");
        string problem = FgDeliveryHuPlanner.Problem(FgDeliveryHuPlanner.Build(t, Sel).Single(), false);
        Assert.NotNull(problem);
        Assert.Contains("MULTILOT_HU_MODE", problem, StringComparison.Ordinal);
        Assert.Contains("Chưa tách / ghép gì", problem, StringComparison.Ordinal);
    }

    [Fact]
    public void ShortScannedAndSingleLotLinesAreRefused()
    {
        DataTable t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 60m, 60m, "WHOLE");
        Add(t, 7, "A-60,B-40", 2, "B", 1, string.Empty, 0m, 40m, "SHORT");
        Assert.Contains("thiếu 40", FgDeliveryHuPlanner.Problem(FgDeliveryHuPlanner.Build(t, Sel).Single(), true), StringComparison.Ordinal);

        t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 60m, 60m, "WHOLE", 20m);
        Add(t, 7, "A-60,B-40", 2, "B", 1, "FVN-HU:b", 40m, 40m, "WHOLE", 20m);
        Assert.Contains("đã quét", FgDeliveryHuPlanner.Problem(FgDeliveryHuPlanner.Build(t, Sel).Single(), true), StringComparison.Ordinal);

        t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 60m, 60m, "WHOLE");
        Assert.Contains("một LOT", FgDeliveryHuPlanner.Problem(FgDeliveryHuPlanner.Build(t, Sel).Single(), true), StringComparison.Ordinal);
    }

    [Fact]
    public void SplitMustTakeLessThanTheCartonAndWholeMustTakeAllOfIt()
    {
        DataTable t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 60m, 60m, "SPLIT");
        Add(t, 7, "A-60,B-40", 2, "B", 1, "FVN-HU:b", 40m, 40m, "WHOLE");
        Assert.NotNull(FgDeliveryHuPlanner.Problem(FgDeliveryHuPlanner.Build(t, Sel).Single(), true));

        t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 60m, 60m, "WHOLE");
        Add(t, 7, "A-60,B-40", 2, "B", 1, "FVN-HU:b", 40m, 30m, "WHOLE");
        Assert.NotNull(FgDeliveryHuPlanner.Problem(FgDeliveryHuPlanner.Build(t, Sel).Single(), true));
    }

    [Fact]
    public void OnlySelectedLinesAreInThePlanAndExceedingPackSizeIsFlagged()
    {
        DataTable t = Picks();
        Add(t, 7, "A-60,B-40", 1, "A", 1, "FVN-HU:a", 60m, 60m, "WHOLE", 0m, 80m);
        Add(t, 7, "A-60,B-40", 2, "B", 1, "FVN-HU:b", 40m, 40m, "WHOLE", 0m, 80m);
        t.Rows.Add(8L, "P1", "X-1,Y-1", "P1", 3L, "X", 1, "FVN-HU:x", 1m, 1m, "WHOLE", 0m, DBNull.Value);
        IList<FgDeliveryLinePlan> plans = FgDeliveryHuPlanner.Build(t, Sel);
        Assert.Single(plans);
        Assert.True(plans[0].ExceedsPackQty);
        Assert.Contains("Thùng 2: B 20", FgDeliveryHuPlanner.Describe(plans[0]), StringComparison.Ordinal);
    }

    [Fact]
    public void SqlAddsPicksLinkMultiLotScanAndTotalHuQuantityChecksWithAnchoredPatches()
    {
        string sql = Read("312_MES_FgDeliveryHuMergePlan.sql");
        Assert.Contains("usp_FVN_Delivery_FgCombinePicks", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_DeliveryLineHuMerge", sql, StringComparison.Ordinal);
        Assert.Contains("UX_FVN_DeliveryLineHuMerge_ActiveLine", sql, StringComparison.Ordinal);
        Assert.Contains("(SELECT COUNT(*) FROM MES.FVN_HandlingUnitContent n WHERE n.HandlingUnitId=h.HandlingUnitId)=1", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_Delivery_ScanMultiLotHandlingUnit", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_Delivery_FgCombinePicks", sql, StringComparison.Ordinal);
        Assert.Contains("ORDER BY l.LineId,MES.ufn_FVN_FgLotFifoKey(l.LotNo),l.LotNo,l.MaterialLotId", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 62515", sql, StringComparison.Ordinal);   // điểm neo ScanAndAllocate
        Assert.Contains("THROW 62518", sql, StringComparison.Ordinal);   // điểm neo trigger 60071 / 60072
        Assert.Contains("s.ScanQty<>(SELECT SUM(c2.PackedQty)", sql, StringComparison.Ordinal);
        Assert.Contains("@ScanQty<>@Total", sql, StringComparison.Ordinal);
        Assert.Contains("ReservedQty=ReservedQty+@Pick", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='311'", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("InventoryTransaction", sql, StringComparison.Ordinal);   // không ghi sổ tồn trong 312
        Assert.Contains("DROP PROCEDURE IF EXISTS MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit", Read("312_ROLLBACK.sql"), StringComparison.Ordinal);
    }

    [Fact]
    public void Migration366EnforcesSameLotPartialPackAndStrictManualFifo()
    {
        string sql = Read("366_MES_UnifiedCartonLifecycleRules.sql");
        string rollback = Read("366_ROLLBACK.sql");
        Assert.Contains("Cùng LOT chỉ được ghép các thùng lẻ", sql, StringComparison.Ordinal);
        Assert.Contains("IF @Warn IS NOT NULL SET @Problem", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='365'", sql, StringComparison.Ordinal);
        Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='366'", rollback, StringComparison.Ordinal);
    }

    [Fact]
    public void Migration367ComparesTakenQtyAndRollsBack()
    {
        string sql = Read("367_MES_ManualCombineSameLotAfterSplit.sql");
        string rollback = Read("367_ROLLBACK.sql");
        Assert.Contains("MigrationVersion='366'", sql, StringComparison.Ordinal);
        Assert.Contains("AND s.TakeQty>=@Pack) SET @Problem", sql, StringComparison.Ordinal);
        Assert.Contains("AND s.Eff>=@Pack) SET @Problem", rollback, StringComparison.Ordinal);
        Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='367'", rollback, StringComparison.Ordinal);
    }

    [Fact]
    public void PrintUsesHuOperationsOnlyWhenPhase1IsActiveAndNewFilesAddNoLegacyReferences()
    {
        string presenter = Read("PhieuPresenter.session-view.source.cs");
        int gate = presenter.IndexOf("HandlingUnitOperationService.IsPhase1Active()", StringComparison.Ordinal);
        int legacy = presenter.IndexOf("FgCartonService.RecordLotCombine(", StringComparison.Ordinal);
        Assert.True(gate > 0 && legacy > gate, "Cổng Phase 1 phải đứng trước đường chứng từ giữ chỗ cũ.");
        Assert.Contains("InGhepLotThroughHuOperations(session, selectedRows)", presenter, StringComparison.Ordinal);

        foreach (string file in new[] { "FgDeliveryHuMergeService.source.cs", "HuOperationPrintFlow.source.cs", "HuLabelData.source.cs" })
        {
            string text = Read(file);
            Assert.DoesNotContain("FgCartonService", text, StringComparison.Ordinal);
            Assert.DoesNotContain("FgManualCombineService", text, StringComparison.Ordinal);
            Assert.DoesNotContain("usp_FVN_FgCombine", text, StringComparison.Ordinal);
        }
        string service = Read("FgDeliveryHuMergeService.source.cs");
        Assert.Contains("DraftSplit(", service, StringComparison.Ordinal);
        Assert.Contains("DraftMerge(", service, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_Delivery_RecordHuMerge", service, StringComparison.Ordinal);
        Assert.Contains("HuOperationPrintFlow.PrintAndPost", service, StringComparison.Ordinal);
    }

    [Fact]
    public void ScopedAllowFg_IsRecognizedByCommonHuOperationService()
    {
        string service = Read("HandlingUnitOperationService.source.cs");
        Assert.Contains("ALLOW_FG", service, StringComparison.Ordinal);
        Assert.Contains("string.Equals(Text(t.Rows[0], \"FlagValue\"), \"ALLOW_FG\"", service, StringComparison.Ordinal);
    }

    [Fact]
    public void NativeHuDeliveryPair_RequiresPoPartAndExplicitQuantity_ThenDelegatesValidationToSql()
    {
        string service = Read("PhieuService.session-view.source.cs");
        Assert.Contains("isHandlingUnitQr", service, StringComparison.Ordinal);
        Assert.Contains("Pairing=PO_PART", service, StringComparison.Ordinal);
        Assert.Contains("quantity.HasValue", service, StringComparison.Ordinal);
        Assert.Contains("ResolvePartNo(session.SiteCode, fccPayload)", service, StringComparison.Ordinal);
        Assert.Contains("ResolveSingleLotNo(session.SiteCode, fccPayload)", service, StringComparison.Ordinal);
        Assert.Contains("Pairing=LOT", service, StringComparison.Ordinal);
        Assert.Contains("HU đang chứa nhiều LOT", service, StringComparison.Ordinal);
        Assert.Contains("ScanAndAllocate(session, lineId, fccPayload", service, StringComparison.Ordinal);
    }

    [Fact]
    public void MultiLotDeliveryFifoMigration_OrdersHuLotReservationsByCanonicalFgFifoKey()
    {
        string sql = Read("314_MES_DeliveryMultiLotFifoOrder.sql");
        string rollback = Read("314_ROLLBACK.sql");
        Assert.Contains("usp_FVN_Delivery_ScanMultiLotHandlingUnit", sql, StringComparison.Ordinal);
        Assert.Contains("ufn_FVN_FgLotFifoKey(ml.LotNo)", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 62524", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 62525", sql, StringComparison.Ordinal);
        Assert.Contains("ORDER BY MES.ufn_FVN_FgLotFifoKey(ml.LotNo),ml.LotNo,c.MaterialLotId", sql, StringComparison.Ordinal);
        Assert.Contains("FVN_DeliveryMultiLotFifoBackup", sql, StringComparison.Ordinal);
        Assert.Contains("OBJECT_DEFINITION", sql, StringComparison.Ordinal);
        Assert.Contains("AppliedDefinition", sql, StringComparison.Ordinal);
        Assert.Contains("@CurrentScan<>@AppliedScan", rollback, StringComparison.Ordinal);
        Assert.Contains("@CurrentPicks<>@AppliedPicks", rollback, StringComparison.Ordinal);
        Assert.Contains("FVN_DeliveryMultiLotFifoBackup", rollback, StringComparison.Ordinal);
        Assert.Contains("/* 314 */", rollback, StringComparison.Ordinal);
    }

    [Fact]
    public void MultiLotDeliveryScanKeepsTheConfiguredFifoGateAndRollbackRemovesOnlyItsOwnBlock()
    {
        string sql = Read("317_MES_DeliveryMultiLotFifoGate.sql");
        Assert.Contains("FVN_ItemFifoConfig", sql, StringComparison.Ordinal);
        Assert.Contains("EnforceFifo=1", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 61710", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 63206", sql, StringComparison.Ordinal);                 // điểm neo bắt buộc
        Assert.Contains("MigrationVersion='316'", sql, StringComparison.Ordinal);
        Assert.Contains("UPDATE MES.FVN_DeliveryScan SET ScanStatus=''ALLOCATED''", sql, StringComparison.Ordinal);
        Assert.Contains("REPLACE(@Def,@Anchor,@Gate+@Anchor)", sql, StringComparison.Ordinal);   // cổng đứng TRƯỚC điểm neo ALLOCATED
        Assert.DoesNotContain("InventoryTransaction", sql, StringComparison.Ordinal);
        string rollback = Read("317_ROLLBACK.sql");
        Assert.Contains("/* /317 */", rollback, StringComparison.Ordinal);
        Assert.Contains("THROW 63212", rollback, StringComparison.Ordinal);
    }

    [Fact]
    public void PatchedDefinitionsAreNotConvertedByBlindlyReplacingTheFirstCreateKeyword()
    {
        foreach (string file in new[] { "290_MES_FgCartonSplitAndLotCombine.sql", "312_MES_FgDeliveryHuMergePlan.sql", "312_ROLLBACK.sql" })
        {
            string sql = Read(file);
            Assert.DoesNotContain("CHARINDEX(N'CREATE',", sql, StringComparison.Ordinal);
            Assert.Contains("PATINDEX(N'%CREATE%PROC", sql.Replace("%%", "%"), StringComparison.Ordinal);
        }
    }
}
