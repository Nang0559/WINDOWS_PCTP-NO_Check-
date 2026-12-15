using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Text;
using System.Threading;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Common;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Đối soát yêu cầu xuất 20-PART (CORQ) với bảng đơn hàng của một khách: gọi MES.usp_FVN_CustomerOrderPartRequest_Import.
    /// Dùng ở mọi nơi làm thay đổi dòng đơn mà không đi qua màn Upload:
    ///   - Quản lý đơn đã upload (thêm / sửa / xóa dòng): chạy ĐỒNG BỘ, báo kết quả cho người dùng;
    ///   - Giao hàng đánh dấu IsDelivered (Cập nhật kho, quét từng dòng): chạy NỀN, gộp nhiều yêu cầu liên tiếp thành một lần.
    /// Import là idempotent theo SourceRowId. Lỗi ở bước này KHÔNG được làm hỏng thao tác gốc (lưu đơn / giao hàng đã commit),
    /// nên không method nào ở đây ném ngoại lệ ra ngoài.
    /// </summary>
    public static class CustomerOrderPartReconciler
    {
        /// <summary>Các ResultCode cần người xử lý (khớp FRM_UploadMikrun.ActionResultCodes).</summary>
        public static readonly string[] ActionResultCodes =
        { "NO_RULE", "CODE_NOT_FOUND", "MULTIPLE_STOCK_PART", "QTY_CONVERSION", "CHANGE_BLOCKED", "ORPHAN_BLOCKED" };

        private const string SystemActor = "SYSTEM_GIAOHANG_CORQ_SYNC";
        private static readonly System.Text.RegularExpressions.Regex SafeIdent =
            new System.Text.RegularExpressions.Regex("^[A-Za-z_][A-Za-z0-9_]{0,127}$");

        public sealed class Result
        {
            public bool Ran { get; set; }
            public string Error { get; set; }
            public bool NeedsAction { get; set; }
            public string Summary { get; set; }
            public IDictionary<string, int> Counts { get; set; } = new Dictionary<string, int>();
            public bool Succeeded { get { return Ran && string.IsNullOrEmpty(Error); } }
        }

        /// <summary>Chạy đối soát ngay trên luồng gọi. Không ném ngoại lệ; lỗi nằm trong <see cref="Result.Error"/>.</summary>
        public static Result Run(string site, string customerNo, string orderTable, string actor)
        {
            var result = new Result();
            try
            {
                if (string.IsNullOrWhiteSpace(site) || string.IsNullOrWhiteSpace(customerNo) || !SafeIdent.IsMatch(orderTable ?? string.Empty))
                    return result;   // thiếu cấu hình: coi như không áp dụng (Ran = false)

                var ds = new DataSet();
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand("MES.usp_FVN_CustomerOrderPartRequest_Import", cn))
                {
                    cmd.CommandType = CommandType.StoredProcedure;
                    cmd.CommandTimeout = 120;
                    cmd.Parameters.AddWithValue("@SiteCode", site.Trim());
                    cmd.Parameters.AddWithValue("@CustomerNo", customerNo.Trim());
                    cmd.Parameters.AddWithValue("@OrderTableName", orderTable.Trim());
                    cmd.Parameters.AddWithValue("@ActorCode", string.IsNullOrWhiteSpace(actor) ? SystemActor : actor.Trim());
                    cn.Open();
                    new SqlDataAdapter(cmd).Fill(ds);
                }
                result.Ran = true;
                if (ds.Tables.Count == 0) { result.Summary = "Không có kết quả kiểm tra."; return result; }

                var sb = new StringBuilder();
                foreach (DataRow r in ds.Tables[ds.Tables.Count - 1].Rows)
                {
                    string code = Convert.ToString(r["ResultCode"]);
                    int n = Convert.ToInt32(r["RowCount"]);
                    result.Counts[code] = n;
                    if (sb.Length > 0) sb.Append('\n');
                    sb.Append("  • ").Append(code).Append(": ").Append(n);
                    if (Array.IndexOf(ActionResultCodes, code) >= 0) result.NeedsAction = true;
                }
                result.Summary = sb.ToString();
            }
            catch (Exception ex)
            {
                result.Error = ex.GetBaseException().Message;
                System.Diagnostics.Debug.WriteLine("[CORQ reconcile] " + customerNo + "/" + orderTable + ": " + result.Error);
            }
            return result;
        }

        // ── Chạy nền, gộp yêu cầu ───────────────────────────────────────────────────────────
        // Giao hàng quét từng dòng có thể commit hàng chục lần liền nhau; mỗi lần import quét cả bảng đơn của khách.
        // Mỗi (Site, Khách, Bảng) chỉ có tối đa MỘT lần chạy đang diễn ra; yêu cầu đến trong lúc đó chỉ đặt cờ "cần chạy
        // thêm một lần nữa" (trạng thái cuối luôn được đối soát, nhưng không chạy chồng chéo).
        private sealed class Slot { public bool Running; public bool Pending; public string Actor; }
        private static readonly Dictionary<string, Slot> Slots = new Dictionary<string, Slot>(StringComparer.OrdinalIgnoreCase);
        private static readonly object Gate = new object();

        /// <summary>Lần chạy nền gần nhất có lỗi (null nếu thành công / chưa chạy). Chỉ để chẩn đoán.</summary>
        public static string LastBackgroundError { get; private set; }

        /// <summary>Yêu cầu đối soát sau khi giao hàng. Trả về ngay, không ném ngoại lệ.</summary>
        public static void RequestBackground(string site, string customerNo, string orderTable)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(site) || string.IsNullOrWhiteSpace(customerNo) || !SafeIdent.IsMatch(orderTable ?? string.Empty))
                    return;
                string actor = SafeActor();   // lấy ở luồng giao diện: phiên đăng nhập không có ở luồng nền
                string key = site.Trim() + "|" + customerNo.Trim() + "|" + orderTable.Trim();
                lock (Gate)
                {
                    Slot s;
                    if (!Slots.TryGetValue(key, out s)) { s = new Slot(); Slots[key] = s; }
                    s.Actor = actor;
                    if (s.Running) { s.Pending = true; return; }
                    s.Running = true;
                }
                string siteCopy = site.Trim(), customerCopy = customerNo.Trim(), tableCopy = orderTable.Trim();
                ThreadPool.QueueUserWorkItem(_ => Drain(key, siteCopy, customerCopy, tableCopy));
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine("[CORQ reconcile] queue: " + ex.Message);
            }
        }

        private static void Drain(string key, string site, string customerNo, string table)
        {
            while (true)
            {
                string actor;
                lock (Gate) { Slot s = Slots[key]; actor = s.Actor; s.Pending = false; }
                Result r = Run(site, customerNo, table, actor);
                LastBackgroundError = r.Error;
                lock (Gate)
                {
                    Slot s = Slots[key];
                    if (!s.Pending) { s.Running = false; return; }
                }
            }
        }

        /// <summary>Tên người thao tác; không có phiên đăng nhập thì dùng tài khoản hệ thống (không ném lỗi).</summary>
        public static string SafeActor()
        {
            try
            {
                string actor = AuthorizationGuard.ActorCode;
                return string.IsNullOrWhiteSpace(actor) ? SystemActor : actor;
            }
            catch { return SystemActor; }
        }

        /// <summary>Thông điệp hiển thị cho người dùng sau một lần chạy đồng bộ; null nếu không cần nói gì.</summary>
        public static string DescribeForUser(Result r, string customerNo)
        {
            if (r == null || (!r.Ran && string.IsNullOrEmpty(r.Error))) return null;
            if (!string.IsNullOrEmpty(r.Error))
                return "Đơn đã lưu, nhưng chưa đối soát được yêu cầu xuất 20-PART của khách " + customerNo + ":\n" + r.Error
                       + "\n\nMở \"Lịch sử upload / kết quả kiểm tra\" hoặc thử lại sau.";
            if (!r.NeedsAction) return null;
            return "Đơn đã lưu. Đối soát yêu cầu xuất 20-PART của khách " + customerNo + " có dòng cần xử lý:\n" + r.Summary
                   + "\n\nChi tiết xem ở \"Lịch sử upload / kết quả kiểm tra\".";
        }
    }
}
