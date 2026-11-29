using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Hợp đồng nguồn của 2 màn hình kho thành phẩm: chỉ đọc, quyền riêng, đúng 6 chặng, không có đường ghi mới.</summary>
    public sealed class FgShippingFlowContractTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void ServiceIsReadOnlyAndUsesDedicatedViewPermission()
        {
            string svc = Source("FgFlowService.source.cs");
            Assert.Contains("\"SHIPPING.FG_TOWER\"", svc);
            Assert.Contains("DemandScope(Function, \"SITE\"", svc);
            Assert.Contains("MES.usp_FVN_FgFlow_Grid", svc);
            Assert.Contains("MES.usp_FVN_FgFlow_Summary", svc);
            foreach (string write in new[] { "INSERT ", "UPDATE ", "DELETE ", "ExecuteNonQuery" })
                Assert.DoesNotContain(write, svc);
        }

        [Fact]
        public void TowerHasSixStagesAndStageFilter()
        {
            string form = Source("FormMesFgControlTower.source.cs");
            foreach (string key in new[] { "\"ORDER\"", "\"FIFO\"", "\"QUEUE\"", "\"ISSUED\"", "\"RETURN\"", "\"STOCK\"" })
                Assert.Contains(key, form);
            Assert.Contains("ShowFooter = true", form);
            Assert.Contains("MỞ QUẢN LÝ LUỒNG KHO TP", form);
        }

        [Fact]
        public void ConsoleReusesExistingDeliveryOperationsWithoutOwnWritePath()
        {
            string form = Source("FormMesFgFlowConsole.source.cs");
            Assert.Contains("THÔNG TIN PHIẾU GIAO && THAO TÁC NHANH (ACTIVE CONTEXT)", form);
            Assert.Contains("XUẤT GIAO", form);
            Assert.Contains("IN TEM", form);
            Assert.Contains("LÀM MỚI", form);
            Assert.Contains("OpenGiaoHangHVN", form);
            Assert.Contains("SHIPPING.DISPATCH\", \"CONFIRM\"", form);
            Assert.DoesNotContain("SqlCommand", form);
        }

        [Fact]
        public void MapKeepsSixLaneTitles()
        {
            string map = Source("MesFgFlowMapControl.source.cs");
            foreach (string lane in new[] { "ĐƠN GIAO THEO NGÀY", "KIỂM TỒN & FIFO", "HÀNG CHỜ GIAO (PICK LOT / QR)", "XUẤT GIAO", "KẾT QUẢ GIAO",
                "TỒN THÀNH PHẨM & ĐÃ GIAO TRONG NGÀY" })
                Assert.Contains(lane, map);
        }

        [Fact]
        public void SqlIsReadOnlyAndEncodesConfirmedRules()
        {
            string sql = Source("088_FgFlow.source.sql");
            Assert.Contains("AreaCode = N'FG'", sql);
            Assert.Contains("EnforceFifo", sql);
            Assert.Contains("FVN_sys_WorkflowStatusLabels", sql);
            Assert.Contains("@DayStartHour", sql);
            Assert.Contains("FgSlotCount", sql);
            // Khóa phiếu = ngày giao + giờ giao + PO_NO + PO_ITEM, chỉ dựng bằng một hàm; 'đã xuất kho' = đã lưu phiếu.
            Assert.Contains("FVN_fn_DeliveryKey", sql);
            Assert.Contains("FVN_sys_WorkflowKeyDefinition", sql);
            Assert.Contains("N'ISSUED'", sql);
            Assert.Contains("N'PHIEU_GIAO'", sql);
            Assert.DoesNotContain("ADD DeliveryKey", sql); // hàng chờ giao không gắn đơn
            string svc2 = Source("FgFlowService.source.cs");
            Assert.Contains("yyyyMMdd", svc2); // DeliveryKey.Build phải khớp CONVERT(..., 112) của FVN_fn_DeliveryKey
            Assert.DoesNotContain("ISNULL(l.NHAMAY, N'') AS DocKey", sql);
            Assert.Contains("(N'HANG_CHO_GIAO',  2, N'Đang giao'", sql);
            Assert.DoesNotContain("UPDATE dbo.FVN_HangChoGiao", sql);
            Assert.DoesNotContain("DELETE ", sql);
            string perm = Source("087_FgTower.source.sql");
            Assert.Contains("SHIPPING.FG_TOWER", perm);
            Assert.Contains("p.ActionCode = 'VIEW'", perm);
        }
    }
}
