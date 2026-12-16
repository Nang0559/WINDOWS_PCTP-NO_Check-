using System.Collections.Generic;
using System.Text;

namespace PCTP.AI
{
    /// <summary>
    /// Build-time capability catalogue. Source presence is not proof of runtime enablement,
    /// authorization, configuration, or operational readiness.
    /// </summary>
    internal static class AiCapabilityRegistry
    {
        private sealed class Capability
        {
            public string Name;
            public string SourceArea;
            public string Description;
            public Capability(string name, string sourceArea, string description)
            {
                Name = name;
                SourceArea = sourceArea;
                Description = description;
            }
        }

        private static readonly IReadOnlyList<Capability> Items = new List<Capability>
        {
            new Capability("Nhập kho", "Modules/NhapKho", "Nhận thành phẩm, nhận linh kiện/component receiving, worklist và warehouse dashboard."),
            new Capability("Kho và vị trí", "Modules/KhoCore", "Warehouse, Rack, Slot, stock movement, stock history, kiểm kê và inspection."),
            new Capability("Kho linh kiện", "Modules/KhoLinhKien", "PO linh kiện, nhãn/QR, đóng gói, kiểm kê hàng về và cấu hình khu vực/rack."),
            new Capability("Kế hoạch và thực thi sản xuất", "Modules/MesPlanning", "Production plan, workflow, execution, component demand/issue, production trace và control tower."),
            new Capability("Cấu trúc sản phẩm và BOM", "Modules/MesBom", "Màn hình cấu trúc sản phẩm và quản lý Part/BOM nội bộ; trạng thái đồng bộ IFS cần kiểm tra riêng."),
            new Capability("Báo cáo và truy xuất", "Modules/BaoCao", "Tra cứu lịch sử kho, LOT, giao hàng, QC và timeline truy xuất."),
            new Capability("Giao hàng", "Modules/GiaoHangKhach", "Nguồn đơn hàng Bravo/IFS/table, FIFO, quét QR, LOT, đóng gói/handling unit và phiên giao hàng."),
            new Capability("Hàng lỗi/QC/rework", "Modules/XuLyHangLoi; Modules/KhoCore", "Xử lý bất thường, QC, trả hàng và rework."),
            new Capability("Workflow kho", "Workflow/FRM_WORKFLOW_*.cs", "Các workflow nhập kho, xuất kho, hàng lỗi và màn hình workflow chính.")
        };

        public static string BuildPromptSection()
        {
            var text = new StringBuilder();
            text.AppendLine("DANH MỤC NĂNG LỰC (CAPABILITY REGISTRY - SOURCE CATALOGUE):");
            text.AppendLine("Các mục dưới đây có dấu vết mã nguồn trong compile list của nhánh build; đây KHÔNG phải xác nhận chức năng đã bật hoặc sẵn sàng ở runtime.");
            foreach (Capability item in Items)
            {
                text.Append("- ").Append(item.Name).Append(" [source-present: ")
                    .Append(item.SourceArea).Append("] ").AppendLine(item.Description);
            }
            text.AppendLine("Runtime enabled: UNKNOWN nếu chưa có kiểm tra cấu hình/feature flag/menu và quyền tại phiên chạy.");
            text.AppendLine("Read-only business tools: NOT INTEGRATED. Transaction tools: DISABLED.");
            return text.ToString();
        }
    }
}
