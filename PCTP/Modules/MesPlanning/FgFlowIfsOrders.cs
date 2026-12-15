using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach.Configuration;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Một dòng đơn giao đọc thẳng từ IFS (CUSTOMER_ORDER_JOIN), không qua phiên / snapshot.</summary>
    public sealed class FgIfsOrderLine
    {
        public string CustomerNo { get; set; }
        public string OrderNo { get; set; }
        public string PartNo { get; set; }        // MAHANG (mã hàng của khách)
        public string Description { get; set; }
        public decimal Qty { get; set; }
        public string Cua { get; set; }
        public string Truyen { get; set; }
        public DateTime DeliveryDate { get; set; }
        public string Hour { get; set; }          // HH24, ví dụ "06"
        public string Minute { get; set; }        // MI, ví dụ "30"
    }

    /// <summary>Dòng phiếu giao đã lưu (FVN_LUUPHIEUGIAOHANG) dùng để biết dòng IFS nào đã giao.</summary>
    public sealed class FgIfsSavedRow
    {
        public string PartNo { get; set; }
        public string Cua { get; set; }
        public string Truyen { get; set; }
        public DateTime DeliveryDate { get; set; }
        public string Hour { get; set; }
        public string StatusDoc { get; set; }     // OK / NG / khác = đã lưu (đã xuất kho)
    }

    public sealed class FgIfsOrderResult
    {
        public FgIfsOrderResult()
        {
            Lines = new List<FgIfsOrderLine>();
            Saved = new List<FgIfsSavedRow>();
            LoadedCustomers = new List<string>();
        }

        public IList<FgIfsOrderLine> Lines { get; private set; }
        public IList<FgIfsSavedRow> Saved { get; private set; }
        /// <summary>Khách IFS đã hỏi IFS thành công (kể cả khi không có dòng nào).</summary>
        public IList<string> LoadedCustomers { get; private set; }
        public string Warning { get; set; }
    }

    public interface IFgIfsOrderSource
    {
        FgIfsOrderResult Load(string siteCode, DateTime fromDate, DateTime toDate);
    }

    /// <summary>
    /// Nạp ngầm đơn giao IFS cho mọi khách có Delivery Profile OrderSource = IFS của Site, cho CẢ khoảng ngày,
    /// không cần ai mở màn Phiếu giao hàng. Chỉ đọc. Lỗi IFS không làm hỏng lưới: trả về Warning.
    /// Bộ lọc giống màn giao hàng: trạng thái Released / Partially Delivered, SHIP_ADDR_NO theo DanhSachAddNm,
    /// bắt PO release khi profile yêu cầu.
    /// </summary>
    public sealed class FgIfsOrderSource : IFgIfsOrderSource
    {
        private readonly string _sqlConnection;

        public FgIfsOrderSource(string sqlConnection = null)
        {
            _sqlConnection = sqlConnection ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_sqlConnection))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public FgIfsOrderResult Load(string siteCode, DateTime fromDate, DateTime toDate)
        {
            var result = new FgIfsOrderResult();
            var warnings = new List<string>();
            List<string> customers = ReadIfsCustomers(siteCode);
            if (customers.Count == 0) return result;

            IFSPROVIDER ifs;
            try { ifs = new IFSPROVIDER(); }
            catch (Exception ex)
            {
                result.Warning = "Chưa nạp được đơn IFS: " + ex.GetBaseException().Message;
                return result;
            }

            var resolver = new CustomerDeliveryProfileResolver(_sqlConnection);
            foreach (string customer in customers)
            {
                try
                {
                    CustomerDeliveryProfile profile = resolver.ResolveAny(siteCode, customer);
                    var addNm = profile.Customer?.Delivery?.DanhSachAddNm ?? new List<int>();
                    DataTable table = ifs.ExecuteQueryStrict(BuildSql(customer, fromDate, toDate, addNm, profile.RequirePoRelease));
                    foreach (DataRow row in table.Rows) result.Lines.Add(ToLine(customer, row));
                    result.LoadedCustomers.Add(customer);
                }
                catch (Exception ex)
                {
                    warnings.Add(customer + ": " + ex.GetBaseException().Message);
                }
            }

            try { LoadSaved(siteCode, fromDate, toDate, result.Saved); }
            catch (Exception ex) { warnings.Add("phiếu đã lưu: " + ex.GetBaseException().Message); }

            if (warnings.Count > 0) result.Warning = "Chưa nạp đủ đơn IFS (" + string.Join("; ", warnings) + ")";
            return result;
        }

        private List<string> ReadIfsCustomers(string siteCode)
        {
            var list = new List<string>();
            using (var cn = new SqlConnection(_sqlConnection))
            using (var cmd = new SqlCommand(
                "SELECT DISTINCT CustomerNo FROM MES.FVN_DeliveryCustomerProfile WHERE SiteCode = @SiteCode AND IsActive = 1 AND OrderSource = N'IFS' ORDER BY CustomerNo", cn))
            {
                cmd.CommandTimeout = 60;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                    while (reader.Read()) list.Add(Convert.ToString(reader[0]).Trim());
            }
            return list;
        }

        private void LoadSaved(string siteCode, DateTime fromDate, DateTime toDate, IList<FgIfsSavedRow> target)
        {
            using (var cn = new SqlConnection(_sqlConnection))
            using (var cmd = new SqlCommand(
                "SELECT MAHANG, CUA, TRUYEN, CONVERT(date, NGAYGIAO) AS D, GIOGIAO, UPPER(LTRIM(RTRIM(ISNULL(STATUSDOC, N'')))) AS ST " +
                "FROM dbo.FVN_LUUPHIEUGIAOHANG WHERE SiteCode = @SiteCode AND CONVERT(date, NGAYGIAO) BETWEEN @From AND @To", cn))
            {
                cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@From", SqlDbType.Date).Value = fromDate.Date;
                cmd.Parameters.Add("@To", SqlDbType.Date).Value = toDate.Date;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                    while (reader.Read())
                    {
                        if (reader.IsDBNull(3)) continue;
                        target.Add(new FgIfsSavedRow
                        {
                            PartNo = Str(reader[0]), Cua = Str(reader[1]), Truyen = Str(reader[2]),
                            DeliveryDate = Convert.ToDateTime(reader[3]).Date, Hour = Str(reader[4]), StatusDoc = Str(reader[5])
                        });
                    }
            }
        }

        internal static string BuildSql(string customerNo, DateTime fromDate, DateTime toDate, IList<int> addNm, bool requirePoRelease)
        {
            string customer = (customerNo ?? string.Empty).Replace("'", "''");
            string from = fromDate.Date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            string toExclusive = toDate.Date.AddDays(1).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            string sql =
                "SELECT col.ORDER_NO, col.CUSTOMER_PART_NO AS MAHANG, col.CATALOG_DESC AS TENHANG, col.BUY_QTY_DUE AS SOLUONG, " +
                "col.SUB_DOCK_CODE AS CUA, col.DOCK_CODE AS TRUYEN, " +
                "TO_CHAR(col.WANTED_DELIVERY_DATE, 'YYYY-MM-DD') AS NGAYGIAO, " +
                "TO_CHAR(col.WANTED_DELIVERY_DATE, 'HH24') AS GIO, TO_CHAR(col.WANTED_DELIVERY_DATE, 'MI') AS PHUT " +
                "FROM CUSTOMER_ORDER_JOIN col " +
                "WHERE col.CUSTOMER_NO = '" + customer + "' " +
                "AND (col.OBJSTATE = (SELECT CUSTOMER_ORDER_LINE_API.FINITE_STATE_ENCODE__('Released') FROM DUAL) " +
                "  OR col.OBJSTATE = (SELECT CUSTOMER_ORDER_LINE_API.FINITE_STATE_ENCODE__('Partially Delivered') FROM DUAL)) " +
                "AND col.WANTED_DELIVERY_DATE >= TO_DATE('" + from + "', 'YYYY-MM-DD') " +
                "AND col.WANTED_DELIVERY_DATE < TO_DATE('" + toExclusive + "', 'YYYY-MM-DD') ";
            if (requirePoRelease) sql += "AND col.CUSTOMER_PO_REL_NO IS NOT NULL ";
            if (addNm != null && addNm.Count > 0)
                sql += "AND col.SHIP_ADDR_NO IN (" + string.Join(",", addNm.Select(n => n.ToString(CultureInfo.InvariantCulture))) + ") ";
            sql += "ORDER BY col.WANTED_DELIVERY_DATE, col.SUB_DOCK_CODE, col.CUSTOMER_PART_NO, col.BUY_QTY_DUE";
            return sql;
        }

        private static FgIfsOrderLine ToLine(string customer, DataRow row)
        {
            decimal qty;
            if (row["SOLUONG"] == DBNull.Value || !decimal.TryParse(Convert.ToString(row["SOLUONG"], CultureInfo.InvariantCulture),
                    NumberStyles.Any, CultureInfo.InvariantCulture, out qty)) qty = 0;
            return new FgIfsOrderLine
            {
                CustomerNo = customer,
                OrderNo = Str(row["ORDER_NO"]),
                PartNo = Str(row["MAHANG"]),
                Description = Str(row["TENHANG"]),
                Qty = qty,
                Cua = Str(row["CUA"]),
                Truyen = Str(row["TRUYEN"]),
                DeliveryDate = DateTime.ParseExact(Str(row["NGAYGIAO"]), "yyyy-MM-dd", CultureInfo.InvariantCulture),
                Hour = Str(row["GIO"]),
                Minute = Str(row["PHUT"])
            };
        }

        private static string Str(object value)
        {
            return value == null || value == DBNull.Value ? string.Empty : Convert.ToString(value).Trim();
        }
    }

    /// <summary>Ghép các dòng đơn IFS đọc ngầm vào lưới của proc usp_FVN_FgFlow_Grid. Thuần logic, không truy cập CSDL.</summary>
    public static class FgFlowIfsOrderMerger
    {
        public static DataTable Merge(DataTable grid, FgIfsOrderResult ifs, string siteCode, DateTime now, byte dayStartHour)
        {
            if (grid == null || ifs == null || !grid.Columns.Contains("FlowStage") || !grid.Columns.Contains("RowKey")) return grid;
            var loaded = new HashSet<string>(ifs.LoadedCustomers, StringComparer.OrdinalIgnoreCase);
            if (loaded.Count == 0) return grid;

            // Khách mà bảng snapshot IFS đã có đơn (proc trả RowKey IFS: / IFS_SP:) giữ nguyên, không thêm đơn đọc ngầm để tránh đếm trùng.
            var hasSnapshot = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow r in grid.Rows)
            {
                string key = Text(r, "RowKey");
                if (Text(r, "FlowStage") == "ORDER" && (key.StartsWith("IFS:", StringComparison.Ordinal) || key.StartsWith("IFS_SP:", StringComparison.Ordinal)))
                    hasSnapshot.Add(Text(r, "CustomerNo"));
            }

            var result = grid.Clone();
            foreach (DataRow r in grid.Rows)
            {
                // Dòng phiên (SESSION:) của khách đã đọc IFS ngầm bị thay bằng dữ liệu đầy đủ theo ngày.
                if (Text(r, "FlowStage") == "ORDER" && Text(r, "RowKey").StartsWith("SESSION:", StringComparison.Ordinal)
                    && loaded.Contains(Text(r, "CustomerNo")) && !hasSnapshot.Contains(Text(r, "CustomerNo"))) continue;
                result.ImportRow(r);
            }

            var saved = new Dictionary<string, Queue<string>>();
            foreach (var s in ifs.Saved)
            {
                string k = SavedKey(s.PartNo, s.Cua, s.Truyen, s.DeliveryDate, s.Hour);
                Queue<string> q;
                if (!saved.TryGetValue(k, out q)) saved[k] = q = new Queue<string>();
                q.Enqueue(s.StatusDoc);
            }

            var added = new List<DataRow>();
            var perDoc = new Dictionary<string, int[]>();   // DocKey -> { tổng dòng, dòng OK }
            int seq = 0;
            foreach (var line in ifs.Lines)
            {
                if (hasSnapshot.Contains(line.CustomerNo)) continue;
                string state = "PENDING";
                Queue<string> q;
                if (saved.TryGetValue(SavedKey(line.PartNo, line.Cua, line.Truyen, line.DeliveryDate, line.Hour), out q) && q.Count > 0)
                {
                    string st = q.Dequeue();
                    state = st == "NG" ? "NG" : st == "OK" ? "OK" : "ISSUED";
                }

                int h, m;
                int.TryParse(line.Hour, out h);
                int.TryParse(line.Minute, out m);
                DateTime due = line.DeliveryDate.Date.AddHours(h).AddMinutes(m);
                if (h < dayStartHour) due = due.AddDays(1);   // ca đêm sau 00:00 thuộc ngày nghiệp vụ trước (như proc)
                bool late = state == "PENDING" && due < now;
                string docKey = line.CustomerNo + "|" + line.DeliveryDate.ToString("yyyyMMdd", CultureInfo.InvariantCulture) + "|" + line.Hour;

                DataRow row = result.NewRow();
                Set(row, "FlowStage", "ORDER");
                Set(row, "RowKey", "IFS_LIVE:" + line.CustomerNo + ":" + line.OrderNo + ":" + (++seq).ToString(CultureInfo.InvariantCulture));
                Set(row, "SiteCode", siteCode);
                Set(row, "CustomerNo", line.CustomerNo);
                Set(row, "DeliveryDate", line.DeliveryDate.Date);
                Set(row, "DueAt", due);
                Set(row, "PartNo", line.PartNo);
                Set(row, "PartDescription", line.Description);
                Set(row, "Qty", line.Qty);
                Set(row, "StatusCode", state);
                Set(row, "StatusText", state == "OK" ? "Giao OK" : state == "NG" ? "Giao NG" : state == "ISSUED" ? "Đã xuất kho" : "Chưa giao");
                Set(row, "IsLate", late);
                Set(row, "DocKey", docKey);
                Set(row, "Warning", late ? "Trễ giờ giao " + due.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture)
                                   : state == "NG" ? "Dòng giao NG" : null);
                added.Add(row);
                int[] counts;
                if (!perDoc.TryGetValue(docKey, out counts)) perDoc[docKey] = counts = new int[2];
                counts[0]++;
                if (state == "OK") counts[1]++;
            }
            foreach (DataRow row in added)
            {
                int[] counts = perDoc[Convert.ToString(row["DocKey"])];
                Set(row, "DocLines", counts[0]);
                Set(row, "DocOkLines", counts[1]);
                Set(row, "DocOkPercent", counts[0] == 0 ? 0m : Math.Round(100m * counts[1] / counts[0], 1));
                result.Rows.Add(row);
            }

            // Thứ tự như proc: chặng, trễ giờ trước, theo hạn giao.
            var ordered = result.Rows.Cast<DataRow>()
                .OrderBy(r => Rank(Text(r, "FlowStage")))
                .ThenByDescending(r => Text(r, "IsLate") == "True")
                .ThenBy(r => r.Table.Columns.Contains("DueAt") && !r.IsNull("DueAt") ? Convert.ToDateTime(r["DueAt"]) : DateTime.MinValue)
                .ThenBy(r => Text(r, "RowKey"), StringComparer.Ordinal)
                .ToList();
            var final = grid.Clone();
            foreach (DataRow r in ordered) final.ImportRow(r);
            return final;
        }

        private static int Rank(string stage)
        {
            switch (stage)
            {
                case "ORDER": return 1;
                case "FIFO": return 2;
                case "QUEUE": return 3;
                case "ISSUED": return 4;
                case "RETURN": return 5;
                default: return 6;
            }
        }

        private static string SavedKey(string part, string cua, string truyen, DateTime date, string hour)
        {
            return (part ?? string.Empty).Trim().ToUpperInvariant() + "|" + (cua ?? string.Empty).Trim().ToUpperInvariant() + "|" +
                   (truyen ?? string.Empty).Trim().ToUpperInvariant() + "|" + date.ToString("yyyyMMdd", CultureInfo.InvariantCulture) + "|" + (hour ?? string.Empty).Trim();
        }

        private static string Text(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private static void Set(DataRow row, string column, object value)
        {
            if (!row.Table.Columns.Contains(column)) return;
            row[column] = value ?? DBNull.Value;
        }
    }
}
