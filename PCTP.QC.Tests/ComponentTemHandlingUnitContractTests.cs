using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Migration 224: mỗi tem nhận hàng thành một thùng SEALED có QR = QR in trên tem; mọi cổng quét dùng một quy tắc chung.</summary>
    public sealed class ComponentTemHandlingUnitContractTests
    {
        private static string Read(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing fixture: " + name);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Backfill_skips_lots_that_already_have_issue_lines_and_form_scans_off_the_ui_thread()
        {
            string backfill = Read("ComponentTemHandlingUnitBackfill.sql");
            Assert.Contains("FVN_ComponentIssueLine", backfill);   // PART->WIP does not lower on-hand, so on-hand alone is not proof the LOT is intact
            string form = Read("FormXuatLinhKienSanXuat.source.cs");
            Assert.Contains("await Task.Run(() => _service.GetHandlingUnitForIssue", form);
            Assert.Contains("_scanBacklog", form);                 // scanner bursts are processed one by one, never in parallel
            Assert.Contains("chưa có thùng", form);                // legacy tem (received before 224) gets an actionable message
        }

        [Fact]
        public void Migration_creates_a_sealed_carton_per_tem_with_the_tem_qr_and_hooks_the_receipt_proc()
        {
            string sql = Read("224_MES_ComponentTemHandlingUnit.sql");
            Assert.Contains("usp_FVN_ComponentLot_SyncTemHandlingUnit", sql);
            Assert.Contains("'SEALED'", sql);
            Assert.Contains("QrPayload = @Qr", sql);                       // carton found/created by the tem QR itself
            Assert.Contains("PackedQty = PackedQty + @Quantity", sql);     // partial receipts accumulate
            Assert.Contains("ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_Post", sql);
            int hook = sql.IndexOf("EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit @ComponentLotId=@ComponentLotId", StringComparison.Ordinal);
            int commit = sql.IndexOf("COMMIT TRANSACTION;\n  SELECT @ReceiptId", StringComparison.Ordinal);
            if (commit < 0) commit = sql.IndexOf("COMMIT TRANSACTION;\r\n  SELECT @ReceiptId", StringComparison.Ordinal);
            Assert.True(hook > 0 && commit > hook, "The carton sync must run inside the receipt transaction, before COMMIT.");
        }

        [Fact]
        public void Rollback_restores_receipt_proc_without_the_carton_sync()
        {
            string rb = Read("224_ROLLBACK.sql");
            Assert.Contains("ALTER PROCEDURE MES.usp_FVN_ComponentReceipt_Post", rb);
            Assert.DoesNotContain("EXEC MES.usp_FVN_ComponentLot_SyncTemHandlingUnit", rb);
            Assert.Contains("DROP PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit", rb);
        }

        [Theory]
        [InlineData("FormXuatLinhKienSanXuat.source.cs")]
        [InlineData("ComponentDemandService.source.cs")]
        [InlineData("ProductionExecutionService.source.cs")]
        [InlineData("ComponentDemandIssueInputProvider.source.cs")]
        public void Scan_guards_use_the_shared_carton_qr_rule_not_a_hard_coded_fvn_hu_prefix(string file)
        {
            string cs = Read(file);
            Assert.Contains("WarehouseVoucherRules.IsHandlingUnitQr", cs);
            Assert.DoesNotContain("StartsWith(\"FVN-HU:\"", cs);
        }
    }
}
