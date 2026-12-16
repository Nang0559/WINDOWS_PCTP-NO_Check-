using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Text;

namespace PCTP.AI
{
    internal enum AiReportKind { None, ReceivingByPart, PoBySupplier, PoByMonth, UnsupportedPeriod }

    internal sealed class AiReport
    {
        public string Title;
        public string Text;
        public DataTable Table;
        public string ArgumentColumn;
        public string[] ChartColumns;
        public string ChartType;
        public string[] PercentColumns;
        public int MaxChartRows;
        public System.Collections.Generic.List<System.Collections.Generic.KeyValuePair<string, string>> Kpis;
    }

    /// <summary>
    /// Báo cáo số liệu linh kiện cho trợ lý. Số liệu do C# tính từ dịch vụ nghiệp vụ (đã kiểm quyền và Site),
    /// không đi qua model và không có SQL do AI sinh.
    /// </summary>
    internal static class PctpAiDataReports
    {
        private const string Part = "Mã vật tư", Unit = "ĐVT", Site = "Site", Ordered = "SL đặt", Received = "SL đã nhận", Remaining = "SL còn lại";
        private const string Waiting = "Chờ nhận", Partial = "Đang nhận", Full = "Đã nhận đủ", Closed = "Đã đóng";

        public static AiReportKind Detect(string question)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            Func<string[], bool> has = list => list.Any(x => q.Contains(" " + x + " "));

            if (!has(new[] { "linh kien", "po", "vat tu" })) return AiReportKind.None;
            if (has(new[] { "quy trinh", "cach", "lam sao", "huong dan", "cac buoc", "luu do", "so do", "loi" })) return AiReportKind.None;
            if (has(new[] { "xuat", "ton", "cap linh kien", "cap phat" })) return AiReportKind.None;   // chưa có báo cáo xuất / tồn

            bool stats = has(new[] { "thong ke", "bieu do", "bao cao", "tong hop" });
            bool status = has(new[] { "dang nhap", "nhap xong", "nhan xong", "chua nhap", "chua nhan", "con thieu", "dang nhan", "cho nhan", "tinh hinh nhap" });
            if (!stats && !status) return AiReportKind.None;

            // Chưa lọc theo khoảng thời gian: báo rõ thay vì trả số của toàn bộ dữ liệu.
            if (has(new[] { "hom nay", "hom qua", "tuan", "thang nay", "thang truoc", "nam nay", "nam ngoai", "quy", "ngay" }))
                return AiReportKind.UnsupportedPeriod;

            if (has(new[] { "nha cung cap", "ncc" })) return AiReportKind.PoBySupplier;
            if (has(new[] { "theo thang", "hang thang" })) return AiReportKind.PoByMonth;
            return AiReportKind.ReceivingByPart;
        }

        public static bool IsOpen(DataRow request)
        {
            string status = Convert.ToString(request["Status"]);
            return status == "RELEASED" || status == "PARTIALLY_RECEIVED";
        }

        /// <param name="lots">Các dòng tem/LOT (ListLots) của mọi PO đang mở.</param>
        public static AiReport ReceivingByPart(DataTable lots, int openPoCount)
        {
            var table = NewTable(new[] { Part, Unit, Site }, new[] { Ordered, Received, Remaining });
            var rows = lots.Rows.Cast<DataRow>()
                .GroupBy(r => Tuple.Create(Convert.ToString(r["PartNo"]), Convert.ToString(r["UnitCode"]), Convert.ToString(r["SiteCode"])))
                .Select(g => new
                {
                    g.Key,
                    // OrderQty là số của dòng PO, lặp lại trên từng tem: chỉ cộng một lần mỗi dòng.
                    Ordered = g.GroupBy(r => Convert.ToInt64(r["PurchaseOrderLineId"])).Sum(line => Number(line.First()["OrderQty"])),
                    Received = g.Sum(r => Number(r["ReceivedQty"]))
                })
                .OrderByDescending(x => x.Ordered - x.Received).ThenBy(x => x.Key.Item1)
                .ToList();
            foreach (var x in rows)
                table.Rows.Add(x.Key.Item1, x.Key.Item2, x.Key.Item3, x.Ordered, x.Received, Math.Max(0m, x.Ordered - x.Received));

            var text = new StringBuilder();
            if (openPoCount == 0)
                text.AppendLine("Không có PO linh kiện nào đang chờ nhận hoặc đang nhận.");
            else
            {
                var pending = rows.Where(x => x.Received < x.Ordered).ToList();
                text.AppendLine("PO chưa đóng việc nhận: " + openPoCount);
                text.AppendLine("Mã còn thiếu: " + pending.Count + " / " + rows.Count);
                foreach (var x in pending.Take(10))
                    text.AppendLine("- " + x.Key.Item1 + " (" + x.Key.Item3 + "): " + x.Received.ToString("#,##0.###") + " / " +
                        x.Ordered.ToString("#,##0.###") + " " + x.Key.Item2);
                if (pending.Count > 10) text.AppendLine("... xem đủ trong bảng.");
            }
            return new AiReport
            {
                Title = "Linh kiện đang chờ / đang nhận",
                Text = text.ToString().TrimEnd(),
                Table = table,
                ArgumentColumn = Part,
                ChartColumns = new[] { Ordered, Received }
            };
        }

        /// <summary>Đếm số PO (không cộng số lượng vì các mã khác đơn vị tính).</summary>
        public static AiReport PoSummary(DataTable requests, AiReportKind kind)
        {
            bool byMonth = kind == AiReportKind.PoByMonth;
            string key = byMonth ? "Tháng đặt PO" : "Nhà cung cấp";
            var table = NewTable(new[] { key }, new[] { Waiting, Partial, Full, Closed });
            var groups = requests.Rows.Cast<DataRow>().GroupBy(r => byMonth
                ? Convert.ToDateTime(r["OrderDate"]).ToString("yyyy-MM")
                : Convert.ToString(r["SupplierName"]));
            var ordered = byMonth ? groups.OrderBy(g => g.Key) : groups.OrderByDescending(g => g.Count());
            foreach (var g in ordered)
                table.Rows.Add(g.Key,
                    g.Count(r => Convert.ToString(r["Status"]) == "RELEASED"),
                    g.Count(r => Convert.ToString(r["Status"]) == "PARTIALLY_RECEIVED"),
                    g.Count(r => Convert.ToString(r["Status"]) == "RECEIVED"),
                    g.Count(r => Convert.ToString(r["Status"]) == "CLOSED"));
            string title = "Số PO linh kiện theo " + (byMonth ? "tháng đặt" : "nhà cung cấp");
            return new AiReport
            {
                Title = title,
                Text = title + Environment.NewLine + "Tổng PO đã phát hành: " + requests.Rows.Count +
                    Environment.NewLine + "Đang chờ / đang nhận: " + requests.Rows.Cast<DataRow>().Count(IsOpen),
                Table = table,
                ArgumentColumn = key,
                ChartColumns = new[] { Waiting, Partial, Full, Closed }
            };
        }

        private static DataTable NewTable(string[] text, string[] numbers)
        {
            var table = new DataTable();
            foreach (string name in text) table.Columns.Add(name, typeof(string));
            foreach (string name in numbers) table.Columns.Add(name, typeof(decimal));
            return table;
        }

        private static decimal Number(object value)
        {
            return value == null || value == DBNull.Value ? 0m : Convert.ToDecimal(value);
        }
    }
}
