using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Migration 235: tem ghép FVNG OPEN giữ thùng ở tầng SQL (mọi đường xuất), và kế hoạch FIFO trừ phần đang giữ.</summary>
    public sealed class ComponentCombineHoldGuardContractTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Trigger_guards_every_issue_path_and_only_the_named_combine_is_released()
        {
            string sql = Source("235_MES_ComponentCombineHoldGuard.sql");
            Assert.Contains("CREATE TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold", sql);
            Assert.Contains("ON MES.FVN_HandlingUnitMaterialEvent", sql);
            Assert.Contains("'ISSUE_TO_WIP', 'DIRECT_ISSUE'", sql);               // quét lẻ + xuất trực tiếp (196)
            Assert.Contains("SESSION_CONTEXT(N'FVN_COMBINE_QR')", sql);
            Assert.Contains("g.QrPayload <> @CombineQr", sql);                      // chỉ nhả phần giữ của đúng tem ghép được nêu
            Assert.Contains("THROW 61644", sql);
            Assert.DoesNotContain("ALTER PROCEDURE MES.usp_FVN_ComponentIssue_PostHandlingUnit", sql);   // không vá lại proc xuất
            Assert.DoesNotContain("INSERT MES.FVN_InventoryBalance", sql);
            Assert.Contains("DROP TRIGGER MES.tr_FVN_HandlingUnitMaterialEvent_CombineHold", Source("235_ROLLBACK.sql"));
        }

        [Fact]
        public void Candidates_expose_the_held_quantity_and_the_app_uses_the_same_context_key()
        {
            string sql = Source("235_MES_ComponentCombineHoldGuard.sql");
            foreach (string column in new[] { "HeldByOpenCombineQty", "PartFreeQty", "OpenCombineNo", "LotHeldQty" })
                Assert.Contains(column, sql);
            Assert.Contains("AND ISNULL(hold.HeldQty,0)=0 THEN 1 ELSE 0 END AS CanSplit", sql);   // thùng đang giữ không được tách

            string repo = Source("src-ComponentDemandRepository.cs");
            Assert.Contains("sys.sp_set_session_context @key=N'FVN_COMBINE_QR'", repo);
            Assert.Contains("SetCombineContext(cn,null)", repo);                                  // trả context khi xong (kết nối pool)

            string form = Source("FormXuatLinhKienSanXuat.source.cs");
            Assert.Contains("_service.PostIssueHandlingUnit(site, issueNo, line, qrPayload, from, toSlot, qty, user, key, combineQr", form);
            Assert.Contains("PartFreeQty", form);                                                  // kế hoạch FIFO trừ phần đang giữ
        }
    }
}
