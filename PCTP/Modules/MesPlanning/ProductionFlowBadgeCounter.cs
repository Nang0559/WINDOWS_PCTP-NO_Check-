using System;
using System.Collections.Generic;
using System.Data;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Đếm số việc trên từng ô của sơ đồ Điều hành sản xuất từ chính bảng dòng chảy đã nạp
    /// (MES.usp_FVN_ProductionFlow_Dashboard). Hàm thuần, không phụ thuộc UI/DB.
    /// Chỉ đếm đúng tập dòng mà danh sách lệnh đang hiển thị: kế hoạch FIRM và không phải phòng ban liên quan (chỉ xem).
    /// Dùng chung kiểu <see cref="ComponentFlowBadge"/> (số đếm + mức cảnh báo + diễn giải) với sơ đồ linh kiện.
    /// </summary>
    public static class ProductionFlowBadgeCounter
    {
        private sealed class Tally
        {
            public int Count, Late;
            public void Add(bool late) { Count++; if (late) Late++; }
        }

        /// <param name="today">Ngày hiện tại; dòng có ProductionDate trước ngày này là quá ngày sản xuất.</param>
        public static IDictionary<string, ComponentFlowBadge> Count(DataTable dashboard, DateTime today)
        {
            var result = new Dictionary<string, ComponentFlowBadge>(StringComparer.Ordinal);
            // null = chưa đọc được dữ liệu: không có số đếm, không hiểu là 0 việc.
            if (dashboard == null || !dashboard.Columns.Contains("PlanStatus")) return result;

            Tally select = new Tally(), create = new Tally(), release = new Tally(), lot = new Tally(), start = new Tally(),
                consume = new Tally(), output = new Tally(), resume = new Tally(), complete = new Tally(), close = new Tally();
            int waitingComponents = 0, pausedOperations = 0;

            foreach (DataRow row in dashboard.Rows)
            {
                if (Text(row, "PlanStatus") != "FIRM") continue;
                if (Text(row, "IsRelatedDepartment") == bool.TrueString) continue;

                bool late = row.Table.Columns.Contains("ProductionDate") && !row.IsNull("ProductionDate") &&
                            Convert.ToDateTime(row["ProductionDate"]).Date < today.Date;
                if (Text(row, "ProductionOrderId").Length == 0)
                {
                    select.Add(late);
                    // Cùng điều kiện với công việc "Tạo lệnh sản xuất": linh kiện đã cấp đủ (chặng ORDER).
                    if (Text(row, "FlowStage") == "ORDER") create.Add(late);
                    else if (Text(row, "FlowStage") == "COMPONENTS") waitingComponents++;
                    continue;
                }

                string status = Text(row, "OrderStatus");
                bool active = status == "RELEASED" || status == "RUNNING" || status == "PAUSED";
                bool hasLot = Number(row, "ProductionLotCount") > 0;
                if (status == "CREATED") release.Add(late);
                if (status == "RELEASED") start.Add(late);
                if (active && !hasLot) lot.Add(late);
                if (active && hasLot) consume.Add(late);
                if (status == "RUNNING")
                {
                    output.Add(late);
                    long operations = Number(row, "OperationCount");
                    if (operations > 0 && Number(row, "CompletedOperationCount") >= operations) complete.Add(late);
                }
                if (status == "PAUSED") resume.Add(late);
                if (active && Number(row, "PausedOperationCount") > 0) pausedOperations++;
                if (status == "COMPLETED") close.Add(false);
            }

            Add(result, "select", select, select.Count + " dòng kế hoạch FIRM chưa có lệnh");
            Add(result, "create", create, create.Count + " dòng đã đủ linh kiện, chờ tạo lệnh; " + waitingComponents + " dòng còn chờ linh kiện");
            Add(result, "release", release, release.Count + " lệnh chờ RELEASE");
            Add(result, "lot", lot, lot.Count + " lệnh đã phát hành chưa có LOT sản xuất");
            Add(result, "start", start, start.Count + " lệnh đã phát hành chờ START");
            Add(result, "consume", consume, consume.Count + " lệnh đang hoạt động đã có LOT (ghi tiêu hao được)");
            Add(result, "output", output, output.Count + " lệnh đang sản xuất, chờ ghi nhận sản lượng");
            Add(result, "resume", resume, resume.Count + " lệnh đang tạm dừng; " + pausedOperations + " lệnh có công đoạn tạm dừng");
            Add(result, "complete", complete, complete.Count + " lệnh đã xong mọi công đoạn, chờ COMPLETE");
            Add(result, "close", close, close.Count + " lệnh hoàn thành chờ CLOSE");
            if (resume.Count > 0 && resume.Late == 0) result["resume"].Level = ComponentFlowBadgeLevel.Warn;
            return result;
        }

        private static void Add(IDictionary<string, ComponentFlowBadge> result, string key, Tally tally, string info)
        {
            result[key] = new ComponentFlowBadge
            {
                Count = tally.Count,
                Level = tally.Late > 0 ? ComponentFlowBadgeLevel.Alert : ComponentFlowBadgeLevel.Normal,
                Info = tally.Late > 0 ? info + " (quá ngày sản xuất: " + tally.Late + ")" : info
            };
        }

        private static string Text(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private static long Number(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToInt64(row[column]) : 0L;
        }
    }
}
