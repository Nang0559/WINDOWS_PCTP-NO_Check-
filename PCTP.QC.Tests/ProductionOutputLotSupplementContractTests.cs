using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Contracts for the FG receiving screen (2 tabs, auto receive, auto close) and the LOT supplement flow (A -> B,
    /// migration 335A): same LotNo, Pallet numbering continues per LOT + customer + receiving Location.
    /// </summary>
    public sealed class ProductionOutputLotSupplementContractTests
    {
        private static string Source(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void ReceivingScreenHasPendingAndHuTabsAndHighlightsTheMatchedVoucher()
        {
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");
            Assert.Contains("1. Lệnh chờ nhập", form);
            Assert.Contains("2. Tem HU theo QR", form);
            Assert.Contains("_service.GetPendingVouchers()", form);
            Assert.Contains("SelectPendingVoucher(voucherNo)", form);
            Assert.Contains("e.Appearance.BackColor = Color.Orange", form);
            Assert.Contains("KHÔNG có trong danh sách lệnh chờ nhập", form);
        }

        [Fact]
        public void MatchedPalletIsReceivedAutomaticallyAndTheOrderClosesWhenFullyReceived()
        {
            string form = Source("FormProductionOutputWarehouseReceiving.source.cs");
            Assert.Contains("if (_autoReceive.Checked && _canConfirm) ConfirmHandlingUnitReceipt();", form);
            Assert.Contains("if (_busy) return;", form);
            Assert.Contains("RefreshPending();", form);
            Assert.Contains("ĐÃ ĐÓNG LỆNH", form);
            // Receipt still goes through the single-transaction pallet service with an idempotency key.
            Assert.Contains("_service.ReceiveHandlingUnit(_handlingUnitQr.Text.Trim(), targetSlotId, Actor, _attemptKey)", form);
        }

        [Fact]
        public void SupplementKeepsTheOriginalExecutionAndLotAndContinuesPalletNumbering()
        {
            string sql = Source("335A_MES_ProductionOutputLotSupplementAndContinuedNumbering.sql");
            Assert.Contains("MES.FVN_ProductionOutputSupplement", sql);
            Assert.Contains("MES.usp_FVN_ProductionOutputSupplement_Record", sql);
            Assert.Contains("UQ_FVN_OutputDistribution_Anchor", sql);
            Assert.Contains("CK_FVN_OutputDistribution_Anchor", sql);
            Assert.DoesNotContain("UQ_FVN_OperationExecution_LotStep", TestSourceText.SqlCode(sql).Replace("UQ_FVN_OperationExecution_LotStep stays in force", string.Empty));
            Assert.Contains("@MaterialLotId=l.MaterialLotId", sql);
            Assert.Contains("SET @PalletNo=@PalletOffset+@PalletIdx;", sql);
            Assert.Contains("ISNULL(v2.CustomerNo,N'')=ISNULL(@CustomerNo,N'')", sql);
            Assert.Contains("sm2.LocationNo=@LocationNo", sql);
            Assert.Contains("sp_getapplock", sql);
            Assert.Contains("v.RunNo AS [Lần]", sql);
            Assert.Contains("MigrationVersion='335A'", sql);
        }

        [Fact]
        public void SupplementUiUsesTheNewRecordAndPrintsThroughTheExistingLabelFlow()
        {
            string ui = Source("FormProductionOutputSupplement.source.cs");
            string repo = Source("ProductionOutputRepository.source.cs");
            string dist = Source("FormProductionOutputDistribution.source.cs");
            Assert.Contains("ProductionOutputRepository.RecordSupplement(", ui);
            Assert.Contains("BuildAndPrintSupplementPackages()", ui);
            Assert.Contains("MES.usp_FVN_ProductionOutputSupplement_Record", repo);
            Assert.Contains("MarkSupplementPrinted", dist);
            Assert.Contains("TĂNG LOT (GHI BỔ SUNG)", dist);
        }
    }
}
