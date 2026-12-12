using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Migration 230: Control Tower linh kiện có dòng cho chặng 04–06 không gắn PO, không đổi proc Grid/Summary cũ.</summary>
    public sealed class ComponentFlowStageRowsContractTests
    {
        private static string Read(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing fixture: " + name);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_adds_a_read_only_stage_rows_proc_and_leaves_grid_and_summary_untouched()
        {
            string sql = Read("230_MES_ComponentFlowStageRows.sql");
            Assert.Contains("CREATE PROCEDURE MES.usp_FVN_ComponentFlow_StageRows", sql);
            Assert.DoesNotContain("ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Grid", sql);
            Assert.DoesNotContain("ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Summary", sql);
            Assert.DoesNotContain("INSERT MES.FVN_InventoryBalance", sql);   // read only
            Assert.Contains("N'REQUEST'", sql);
            Assert.Contains("N'ISSUE'", sql);
            Assert.Contains("N'STOCK'", sql);
            Assert.Contains("NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLot cl WHERE cl.MaterialLotId = s.MaterialLotId)", sql); // chỉ tồn không gắn PO
            Assert.Contains("MigrationVersion = '229'", sql);
            Assert.Contains("DROP PROCEDURE MES.usp_FVN_ComponentFlow_StageRows", Read("230_ROLLBACK.sql"));
        }

        [Fact]
        public void Migration_231_lists_every_stock_lot_for_card_06_and_keeps_po_counters_untouched()
        {
            string sql = Read("231_MES_ComponentFlowStockDetail.sql");
            Assert.Contains("DROP PROCEDURE MES.usp_FVN_ComponentFlow_StageRows", sql);
            Assert.Contains("CREATE PROCEDURE MES.usp_FVN_ComponentFlow_StageRows", sql);
            Assert.DoesNotContain("ALTER PROCEDURE MES.usp_FVN_ComponentFlow_Grid", sql);
            Assert.DoesNotContain("NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLot cl WHERE cl.MaterialLotId = s.MaterialLotId)", sql); // 230 chỉ liệt kê tồn không PO
            Assert.Contains("STOCK_PO", sql);
            Assert.Contains("MigrationVersion = '229'", sql);                                      // chạy được cả khi chưa chạy 230
            Assert.Contains("DROP PROCEDURE MES.usp_FVN_ComponentFlow_StageRows", Read("231_ROLLBACK.sql"));
        }

        [Fact]
        public void Tower_loads_stage_rows_without_breaking_po_rows_and_service_keeps_the_same_authorization()
        {
            string form = Read("FormMesComponentControlTower.source.cs");
            Assert.Contains("_service.GetStageRows(", form);
            Assert.Contains("stageError", form);
            Assert.Contains("StatusNotice(", form);                                 // lỗi tải chặng 04–06 không bị câu gợi ý ghi đè                                    // proc thiếu (chưa migrate) không làm mất dòng PO
            Assert.Contains("if (row[\"PurchaseOrderId\"] != DBNull.Value)", form); // dòng không gắn PO không làm UpdateCards văng lỗi
            string service = Read("ComponentFlowService.source.cs");
            int stage = service.IndexOf("public DataTable GetStageRows", StringComparison.Ordinal);
            Assert.True(stage > 0);
            string body = service.Substring(stage);
            Assert.Contains("AuthorizationGuard.Demand(Function, \"VIEW\")", body);
            Assert.Contains("AuthorizationGuard.DemandScope(Function, \"SITE\"", body);
        }
    }
}
