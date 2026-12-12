using System;
using System.Collections.Generic;
using System.Data;

namespace PCTP.Modules.MesPlanning
{
    public enum ComponentFlowBadgeLevel { Normal, Warn, Alert }

    public sealed class ComponentFlowBadge
    {
        public int Count;
        public ComponentFlowBadgeLevel Level;
        public string Info = string.Empty;

        /// <summary>Cùng cách rút gọn với sơ đồ Kho thành phẩm: trên 99 hiện "99+".</summary>
        public string Text => Count > 99 ? "99+" : Count.ToString();
    }

    /// <summary>
    /// Dữ liệu nguồn để đếm. Bảng null = KHÔNG đọc được (thiếu quyền / lỗi): ô tương ứng không có số đếm,
    /// tuyệt đối không hiểu là 0 việc.
    /// </summary>
    public sealed class ComponentFlowBadgeSource
    {
        /// <summary>IComponentPurchaseOrderService.ListOrders: SiteCode, StatusCode.</summary>
        public DataTable Orders;
        /// <summary>MES.usp_FVN_ComponentFlow_Grid: ComponentLotId, IsPrinted, ReceivedQty, PoStatus.</summary>
        public DataTable Lots;
        /// <summary>MES.usp_FVN_ComponentRequest_List (phiếu đang mở): Status, NeededAtUtc.</summary>
        public DataTable Requests;
        /// <summary>IComponentStockService.Search: SiteCode, MaterialLotId, StockState, AvailableQty.</summary>
        public DataTable Stock;
    }

    /// <summary>Đếm số việc trên từng ô của sơ đồ Quản lý linh kiện. Hàm thuần, không phụ thuộc UI/DB.</summary>
    public static class ComponentFlowBadgeCounter
    {
        // Mã trạng thái PO, cùng giá trị với PCTP.Modules.KhoLinhKien.ComponentPoStatus.
        private const int Draft = 0, Validated = 10, Released = 20, PartiallyReceived = 30, Closed = 50;

        /// <param name="siteCode">Chỉ đếm PO của Site này; null = mọi Site trong phạm vi. Các bảng khác đã nạp sẵn theo Site.</param>
        public static IDictionary<string, ComponentFlowBadge> Count(ComponentFlowBadgeSource source, string siteCode, DateTime nowUtc)
        {
            var result = new Dictionary<string, ComponentFlowBadge>(StringComparer.Ordinal);
            if (source == null) return result;
            string scope = string.IsNullOrWhiteSpace(siteCode) ? "mọi Site được cấp" : "Site " + siteCode.Trim();
            if (source.Orders != null) CountOrders(result, source.Orders, siteCode, scope);
            if (source.Lots != null) CountLabels(result, source.Lots, scope);
            if (source.Requests != null) CountRequests(result, source.Requests, scope, nowUtc);
            if (source.Stock != null) CountStock(result, source.Stock, scope);
            return result;
        }

        private static void CountOrders(IDictionary<string, ComponentFlowBadge> result, DataTable orders, string siteCode, string scope)
        {
            int open = 0, draft = 0, validated = 0, released = 0, partial = 0;
            foreach (DataRow row in orders.Rows)
            {
                if (!string.IsNullOrWhiteSpace(siteCode) &&
                    !string.Equals(Text(row, "SiteCode"), siteCode.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
                if (row.IsNull("StatusCode")) continue;
                int status = Convert.ToInt32(row["StatusCode"]);
                if (status < Closed) open++;
                if (status == Draft) draft++;
                else if (status == Validated) validated++;
                else if (status == Released) released++;
                else if (status == PartiallyReceived) partial++;
            }
            Add(result, "upload", open, ComponentFlowBadgeLevel.Normal, open + " PO chưa đóng / chưa hủy (" + scope + ")");
            Add(result, "validate", draft, ComponentFlowBadgeLevel.Normal, draft + " PO nháp chờ kiểm tra (" + scope + ")");
            Add(result, "release", validated, ComponentFlowBadgeLevel.Normal, validated + " PO đã kiểm tra chờ phát hành (" + scope + ")");
            Add(result, "receive", released + partial, partial > 0 ? ComponentFlowBadgeLevel.Warn : ComponentFlowBadgeLevel.Normal,
                (released + partial) + " PO chờ nhận hàng: " + released + " chưa nhận, " + partial + " đang nhận dở (" + scope + ")");
        }

        /// <summary>Cùng điều kiện với cảnh báo "Chờ in tem" của usp_FVN_ComponentFlow_Grid.</summary>
        private static void CountLabels(IDictionary<string, ComponentFlowBadge> result, DataTable lots, string scope)
        {
            var waiting = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow row in lots.Rows)
            {
                if (row.IsNull("ComponentLotId")) continue;
                string po = Text(row, "PoStatus");
                if (po != "RELEASED" && po != "PARTIALLY_RECEIVED") continue;
                if (!row.IsNull("IsPrinted") && Convert.ToBoolean(row["IsPrinted"])) continue;
                if (Number(row, "ReceivedQty") != 0m) continue;
                waiting.Add(Text(row, "SiteCode") + "|" + Text(row, "ComponentLotId"));
            }
            Add(result, "print", waiting.Count, ComponentFlowBadgeLevel.Normal, waiting.Count + " LOT chờ in tem (" + scope + ")");
        }

        private static void CountRequests(IDictionary<string, ComponentFlowBadge> result, DataTable requests, string scope, DateTime nowUtc)
        {
            int fresh = 0, partial = 0, freshLate = 0, partialLate = 0;
            foreach (DataRow row in requests.Rows)
            {
                string status = Text(row, "Status");
                bool late = requests.Columns.Contains("NeededAtUtc") && !row.IsNull("NeededAtUtc") &&
                            Convert.ToDateTime(row["NeededAtUtc"]) < nowUtc;
                if (status == "REQUESTED") { fresh++; if (late) freshLate++; }
                else if (status == "PARTIAL") { partial++; if (late) partialLate++; }
            }
            int open = fresh + partial, lateAll = freshLate + partialLate;
            Add(result, "request", open, lateAll > 0 ? ComponentFlowBadgeLevel.Alert : ComponentFlowBadgeLevel.Normal,
                open + " phiếu yêu cầu linh kiện đang mở, quá giờ cần: " + lateAll + " (" + scope + ")");
            Add(result, "issue", fresh, freshLate > 0 ? ComponentFlowBadgeLevel.Alert : ComponentFlowBadgeLevel.Normal,
                fresh + " phiếu chưa xuất lần nào, quá giờ cần: " + freshLate + " (" + scope + ")");
            Add(result, "wipmove", partial, partialLate > 0 ? ComponentFlowBadgeLevel.Alert
                    : partial > 0 ? ComponentFlowBadgeLevel.Warn : ComponentFlowBadgeLevel.Normal,
                partial + " phiếu xuất dở, còn phải chuyển WIP, quá giờ cần: " + partialLate + " (" + scope + ")");
        }

        private static void CountStock(IDictionary<string, ComponentFlowBadge> result, DataTable stock, string scope)
        {
            var lots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            decimal available = 0m;
            foreach (DataRow row in stock.Rows)
            {
                if (!string.Equals(Text(row, "StockState"), "AVAILABLE", StringComparison.OrdinalIgnoreCase)) continue;
                decimal qty = Number(row, "AvailableQty");
                if (qty <= 0m) continue;
                available += qty;
                lots.Add(Text(row, "SiteCode") + "|" + Text(row, "MaterialLotId"));
            }
            Add(result, "stock", lots.Count, ComponentFlowBadgeLevel.Normal,
                lots.Count + " LOT còn khả dụng trong kho PART, tổng " + available.ToString("#,##0.###") + " (" + scope + ")" +
                (stock.Rows.Count >= 5000 ? " - mới đếm trong 5000 dòng tồn đầu tiên" : string.Empty));
        }

        private static void Add(IDictionary<string, ComponentFlowBadge> result, string key, int count, ComponentFlowBadgeLevel level, string info)
        {
            result[key] = new ComponentFlowBadge { Count = count, Level = level, Info = info };
        }

        private static string Text(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private static decimal Number(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToDecimal(row[column]) : 0m;
        }
    }
}
