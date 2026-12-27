using System;
using System.IO;
using PCTP.Modules.BaoCao.Infrastructure.Repositories;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Regression coverage for consumed-NG and component carton lineage.</summary>
    public sealed class ComponentLotLineageTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Theory]
        [InlineData(1, 1, "EXACT")]
        [InlineData(1, 4, "EXACT")]
        [InlineData(3, 1, "EXACT")]
        [InlineData(2, 3, "TICKET_LEVEL_AMBIGUOUS")]
        [InlineData(4, 2, "TICKET_LEVEL_AMBIGUOUS")]
        [InlineData(0, 2, "UNLINKED")]
        [InlineData(2, 0, "UNLINKED")]
        public void ReplacementConfidenceNeverCreatesNxMEdges(int originalLots, int replacementLots, string expected)
        {
            Assert.Equal(expected, ComponentLotLineagePolicy.ReplacementConfidence(originalLots, replacementLots));
        }

        [Fact]
        public void ConsumedNgIsAttachedOnlyToTheExactAffectedProductionLot()
        {
            Assert.True(ComponentLotLineagePolicy.ShouldAttachConsumedNg(1001, 1001));
            Assert.False(ComponentLotLineagePolicy.ShouldAttachConsumedNg(1002, 1001));
            Assert.False(ComponentLotLineagePolicy.ShouldAttachConsumedNg(null, 1001));
            Assert.False(ComponentLotLineagePolicy.ShouldAttachConsumedNg(1001, 0));
        }

        [Fact]
        public void ConsumedNgIsReadByMaterialLotBatchAndCarriesProductionAndConsumeKeys()
        {
            string repository = Source("ComponentLotLifecycleRepository.source.cs");
            Assert.Contains("MES.FVN_ComponentNgReturnLine", repository);
            Assert.Contains("l.SourceType = 'CONSUMED_TRACED'", repository);
            Assert.Contains("l.MaterialLotId IN (", repository);
            Assert.Contains("l.ProductionLotId", repository);
            Assert.Contains("l.ConsumeEventId", repository);
            Assert.Contains("l.Quantity", repository);

            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("ComponentLotLineagePolicy.ShouldAttachConsumedNg", builder);
            Assert.Contains("TraceTimelineNode.ForComponentNgAfterConsume", builder);

            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("EventType = \"COMPONENT_NG_AFTER_CONSUME\"", node);
            Assert.Contains("ProductionLotId=", node);
            Assert.Contains("ConsumeEventId=", node);
            Assert.Contains("NG sau tiêu hao", node);
        }

        [Fact]
        public void ConsumedNgAndSplitMergeAreIncludedInBothTraceDirections()
        {
            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("BuildForDeliveryAsync", builder);
            Assert.Contains("BuildForLotAsync", builder);
            Assert.Contains("AddLotEvidenceAsync(result.Nodes", builder);
            Assert.Contains("COMPONENT_NG_AFTER_CONSUME", builder);
            Assert.Contains("COMPONENT_SPLIT", builder);
            Assert.Contains("COMPONENT_MERGE", builder);

            string lifecycle = Source("ComponentLotLifecycleRepository.source.cs");
            Assert.Contains("SPLIT_OUT", lifecycle);
            Assert.Contains("SPLIT_IN", lifecycle);
            Assert.Contains("MERGE_OUT", lifecycle);
            Assert.Contains("MERGE_IN", lifecycle);
        }

        [Fact]
        public void ReplacementReaderGroupsBothSidesByTicketAndPartBeforeTimelineRendering()
        {
            string repository = Source("ComponentLotReplacementRepository.source.cs");
            Assert.Contains("MES.vw_FVN_LotReplacementTicketLot", repository);
            Assert.Contains("WITH Tickets AS", repository);
            Assert.Contains("t.ReturnTicketId=v.ReturnTicketId AND t.PartNo=v.PartNo", repository);
            Assert.Contains("ComponentLotLineagePolicy.ReplacementConfidence", repository);
            Assert.Contains("GroupBy(x => x.SiteCode + \"|\" + x.ReturnTicketId + \"|\" + x.PartNo", repository);
            Assert.Contains("ReturnLineId", repository);
            Assert.Contains("LinkScope", repository);
            Assert.DoesNotContain("JOIN Originals", repository);
            Assert.DoesNotContain("JOIN Replacements", repository);

            string reconciliation = Source("ComponentLotReconciliationRepository.source.cs");
            Assert.Contains("ResolveMaterialLotIds", reconciliation);
            Assert.Contains("dbo.ufn_FVN_ResolveMaterialLotId", reconciliation);
            Assert.Contains("ct.MaterialLotId", reconciliation);
            Assert.Contains("a.MaterialLotId", reconciliation);
            Assert.Contains("AmbiguousReturnLines", reconciliation);
            Assert.Contains("LinkedByMaterialLotId", reconciliation);
            Assert.Contains("IS NULL AND", reconciliation);

            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("TICKET_LEVEL_AMBIGUOUS", node);
            Assert.Contains("tuyệt đối không tạo các cạnh chéo N×M", node);
        }

        [Fact]
        public void DeliveryProcedureUsesCanonicalMaterialLotResolverAndLedgerFifo()
        {
            string procedure = Source("Usp_Qrcode_Update_Stock2405.sql");
            Assert.Contains("dbo.ufn_FVN_ResolveMaterialLotId", procedure);
            Assert.Contains("MES.vw_FVN_InventoryLotBalance lotFifo", procedure);
            Assert.Contains("MES.ufn_FVN_FgLotFifoKey(s.LOT)", procedure);
            string oldPrefix = "LEFT(" +
                               "RTRIM(s.LOT), 13)";
            Assert.DoesNotContain(oldPrefix, procedure);
            Assert.DoesNotContain("SUBSTRING(s.LOT, 7, 1)", procedure);
        }

        [Fact]
        public void Migration225UnresolvedDeliveryHintUsesExactPartAndLotText()
        {
            string migration = Source("225_MES_ExceptionLotMaterialLotLinkAndTraceToDelivery.sql");
            Assert.Contains("x.PartNo = t.ToPartNo", migration);
            Assert.Contains("UPPER(LTRIM(RTRIM(x.LotNo))) = UPPER(LTRIM(RTRIM(t.ToLotNo)))", migration);
            string oldLotPrefix = "LEFT(" +
                                  "x.LotNo, 13)";
            string oldFinishedLotPrefix = "LEFT(" +
                                          "t.ToLotNo, 13)";
            Assert.DoesNotContain(oldLotPrefix, migration);
            Assert.DoesNotContain(oldFinishedLotPrefix, migration);
        }

        [Fact]
        public void Migration226GuardsPostQuantityPatchAndKeepsCanonicalStockUntouched()
        {
            string migration = Source("226_MES_ComponentLineageViewsAndTemSplitMerge.sql");
            Assert.Contains("@PackedQty=c.PackedQty", migration);
            Assert.Contains("@PackedQty=b.EffectivePackedQty", migration);
            Assert.Contains("vw_FVN_HandlingUnitWipBalance b", migration);
            Assert.Contains("THROW 61218", migration);
            Assert.Contains("THROW 61219", migration);
            Assert.Contains("OR CHARINDEX(N'vw_FVN_HandlingUnitWipBalance b'", migration);
            Assert.Contains("usp_FVN_ComponentHU_Split", migration);
            Assert.Contains("usp_FVN_ComponentHU_Merge", migration);
            Assert.Contains("SPLIT_OUT", migration);
            Assert.Contains("SPLIT_IN", migration);
            Assert.Contains("MERGE_OUT", migration);
            Assert.Contains("MERGE_IN", migration);
            Assert.DoesNotContain("UPDATE MES.FVN_InventoryBalance", migration);
            Assert.DoesNotContain("INSERT MES.FVN_InventoryTransaction", migration);
        }

        [Fact]
        public void IssueCandidateOrderUsesLotFifoBeforePartialCartonPriority()
        {
            string migration = Source("226_MES_ComponentLineageViewsAndTemSplitMerge.sql");
            Assert.Contains("lotFifo.FifoAtUtc,b.LotNo,b.MaterialLotId,PartialPriority", migration);
            Assert.DoesNotContain("firstReceipt.FirstReceiptAtUtc,PartialPriority", migration);

            string form = Source("FormXuatLinhKienSanXuat.source.cs");
            Assert.Contains("LOT nhập trước, tem lẻ trước trong cùng LOT", form);
            Assert.Contains("HandlingUnitOperationService.DraftSplit(", form); // tách đi qua chứng từ HU dùng chung
            Assert.DoesNotContain("ComponentPackSplit.Plan(", form);

            string packPlan = Source("ComponentPackSplit.source.cs");
            Assert.Contains("preview", packPlan, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("usp_FVN_ComponentHU_Split", packPlan);
        }

        [Fact]
        public void ReplacementDeliveryPersistsReturnLineOnlyWhenTicketPartIsUnique()
        {
            string migration = Source("227_MES_ReplacementDeliveryReturnLineLink.sql");
            Assert.Contains("PhieuTraHangCTId", migration);
            Assert.Contains("FK_FVN_HangChoGiao_ReturnLine", migration);
            Assert.Contains("COUNT_BIG(*)=1", migration);
            Assert.Contains("tm.ReturnLineId=ct.Id", migration);
            Assert.Contains("TICKET_LEVEL_AMBIGUOUS", migration);
            Assert.Contains("LinkScope", migration);

            string repository = Source("HangChoGiaoRepository.source.cs");
            Assert.Contains("COUNT_BIG(*)=1 THEN MIN(ct.Id)", repository);
            Assert.Contains("ct.PhieuTraHangId=@pkt AND ct.PartNo=@maHang", repository);
            Assert.Contains("PhieuTraHangCTId", repository);

            string model = Source("HangChoGiao.source.cs");
            Assert.Contains("public int? PhieuTraHangCTId", model);

            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("EXACT theo dòng trả", node);
            Assert.Contains("ReturnLineId=", node);

            string diagnostic = Source("227_ReplacementDeliveryReturnLineVerify.sql");
            Assert.Contains("LinkScope", diagnostic);
            Assert.Contains("PhieuTraHangCTId", diagnostic);
            Assert.Contains("ReturnLineCount", diagnostic);
        }

        [Fact]
        public void SplitMergeDiagnosticChecksPostProcedureAndIssueCandidateOrdering()
        {
            string diagnostic = Source("226_ComponentHandlingUnitSplitMergeVerify.sql");
            Assert.Contains("PostHandlingUnitEffectivePackedQty", diagnostic);
            Assert.Contains("IssueCandidateLotFifoBeforePartialPriority", diagnostic);
            Assert.Contains("SourceQty", diagnostic);
            Assert.Contains("TargetQty", diagnostic);
        }
    }
}
