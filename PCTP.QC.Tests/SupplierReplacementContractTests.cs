using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source/SQL contract coverage for NCC (supplier) make-up delivery allocation (migrations 228/229).</summary>
    public sealed class SupplierReplacementContractTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void AllocationLinksReceiptToDefectLineWithCapsAndImmutability()
        {
            string m228 = Source("228_MES_SupplierReplacementAllocation.sql");
            Assert.Contains("FVN_ComponentSupplierReplacementAllocation", m228);
            Assert.Contains("NgReturnLineId", m228);
            Assert.Contains("BatchReceiptId", m228);
            Assert.Contains("UQ_FVN_CompSupReplReceipt_Txn", m228);
            Assert.DoesNotContain("FVN_InventoryBalance (", m228);
            Assert.DoesNotContain("usp_FVN_PCTP_PostStockMovement", m228);
            Assert.Contains("PENDING_ALLOCATION", m228);
            Assert.Contains("PENDING_REPLACEMENT", m228);

            string m229 = Source("229_MES_SupplierReplacementGuardAndReaders.sql");
            Assert.Contains("61413", m229);
            Assert.Contains("61414", m229);
            Assert.Contains("61415", m229);
            Assert.Contains("61410", m229);
            Assert.Contains("mlo.SupplierCode <> b.SupplierCode", m229);
            Assert.Contains("d.SupplierCode = @Supplier", m229);
            Assert.Contains("MES.COMPONENT_SUPPLIER_REPLACEMENT", m229);
            Assert.DoesNotContain("CREATE OR ALTER", m229);
            Assert.DoesNotContain("STRING_AGG", m229);
        }

        [Fact]
        public void TimelineReadsSupplierReplacementInOneQueryPerGroupByMaterialLotBatch()
        {
            string repository = Source("ComponentLotLifecycleRepository.source.cs");
            Assert.Contains("COMPONENT_SUPPLIER_REPLACEMENT", repository);
            Assert.Contains("MES.FVN_ComponentSupplierReplacementAllocation", repository);
            Assert.Contains("a.VoidedAtUtc IS NULL", repository);
            Assert.Contains("l.MaterialLotId IN (", repository);
            Assert.Contains("r.MaterialLotId IN (", repository);
            Assert.Contains("\"ORIGINAL\"", repository);
            Assert.Contains("\"REPLACEMENT\"", repository);
            Assert.Contains("\"PENDING\"", repository);
            Assert.Contains("\"DUE\"", repository);
            Assert.Contains("_hasSupplierReplacement", repository);

            string builder = Source("LotTraceTimelineBuilder.source.cs");
            Assert.Contains("TraceTimelineNode.ForComponentSupplierReplacement", builder);

            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("EventType = \"COMPONENT_SUPPLIER_REPLACEMENT\"", node);
            Assert.Contains("PENDING_ALLOCATION", node);
        }

        [Fact]
        public void ServiceGuardsEveryWriteWithRbacAndNeverPostsStock()
        {
            string service = Source("ComponentSupplierReplacementService.source.cs");
            Assert.Contains("MES.COMPONENT_SUPPLIER_REPLACEMENT", service);
            Assert.Contains("DemandActionAndScope(Function, \"CREATE\"", service);
            Assert.Contains("DemandActionAndScope(Function, \"CONFIRM\"", service);
            Assert.Contains("DemandActionAndScope(Function, \"APPROVE\"", service);
            Assert.DoesNotContain("PostStockMovement", service);

            string form = Source("FormComponentSupplierReplacement.source.cs");
            Assert.Contains("AllocateFifo", form);
            Assert.Contains("VoidSelected", form);
            Assert.DoesNotContain("PostStockMovement", form);

            string console = Source("FormComponentNgReturnConsole.source.cs");
            Assert.Contains("FormComponentSupplierReplacement", console);
        }
    }
}
