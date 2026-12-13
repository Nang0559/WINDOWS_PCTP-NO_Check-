using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using DevExpress.XtraReports.UI;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Labels;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Đưa các tem tách LOT / in lại tem gốc vào staging theo (Site, Máy) và lấy dataset in tem
    /// (dbo.usp_FVN_Delivery_StageTachLotPrint → dbo.usp_FVN_Report_SplitLotLabel, migration 289).
    /// Thay thủ tục thống kê tem tách LOT cũ và bảng tạm dùng chung của B7R2_FCC; không đọc / ghi bảng cũ.
    /// </summary>
    public static class TachLotPrintService
    {
        private const string YmvnCustomerCode = "0100002";

        /// <summary>Stage + lấy dataset trong cùng một kết nối. Ném lỗi SQL (đã có thông báo tiếng Việt) cho form hiển thị.</summary>
        public static DataTable StageAndLoad(string site, string machineName, IList<TachLotLine> lines)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Thiếu Site.", "site");
            if (string.IsNullOrWhiteSpace(machineName)) throw new ArgumentException("Thiếu tên máy in.", "machineName");
            if (lines == null || lines.Count == 0) throw new InvalidOperationException("Không có tem nào để in.");

            var tvp = new DataTable();
            tvp.Columns.Add("Stt", typeof(int));
            tvp.Columns.Add("PartNo", typeof(string));
            tvp.Columns.Add("LotFull", typeof(string));
            tvp.Columns.Add("Qty", typeof(int));
            tvp.Columns.Add("SourceLotNo", typeof(string));
            tvp.Columns.Add("SourceQty", typeof(int));
            foreach (TachLotLine l in lines)
                tvp.Rows.Add(l.Stt, l.PartNo, l.LotFull, l.Qty, l.SourceLotNo, l.SourceQty);

            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            {
                cn.Open();
                using (var stage = new SqlCommand("dbo.usp_FVN_Delivery_StageTachLotPrint", cn))
                {
                    stage.CommandType = CommandType.StoredProcedure;
                    stage.Parameters.AddWithValue("@SiteCode", site.Trim());
                    stage.Parameters.AddWithValue("@MachineName", machineName.Trim());
                    SqlParameter p = stage.Parameters.AddWithValue("@Lines", tvp);
                    p.SqlDbType = SqlDbType.Structured;
                    p.TypeName = "dbo.FVN_TachLotPrintLineType";
                    stage.Parameters.AddWithValue("@Actor", SafeActor());
                    stage.ExecuteNonQuery();
                }
                using (var report = new SqlCommand("dbo.usp_FVN_Report_SplitLotLabel", cn))
                {
                    report.CommandType = CommandType.StoredProcedure;
                    report.Parameters.AddWithValue("@SiteCode", site.Trim());
                    report.Parameters.AddWithValue("@MachineName", machineName.Trim());
                    new SqlDataAdapter(report).Fill(result);
                }
            }
            if (result.Rows.Count == 0)
                throw new InvalidOperationException("usp_FVN_Report_SplitLotLabel không trả dữ liệu tem. Không mở màn hình in.");
            return result;
        }

        /// <summary>Mã hàng thuộc khách YMVN (dbo.FVN_PartCustomerRule, CustomerCode 0100002, đang dùng) → in mẫu GHEPLOT_YMVN.</summary>
        public static bool IsYmvnPart(string site, string partNo)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(
                @"SELECT COUNT(1) FROM dbo.FVN_PartCustomerRule
                  WHERE SiteCode = @Site AND REPLACE(PartNo, N'-', N'') = REPLACE(@Part, N'-', N'')
                    AND CustomerCode = @Customer AND IsActive = 1", cn))
            {
                cmd.Parameters.AddWithValue("@Site", site);
                cmd.Parameters.AddWithValue("@Part", partNo ?? string.Empty);
                cmd.Parameters.AddWithValue("@Customer", YmvnCustomerCode);
                cn.Open();
                return Convert.ToInt32(cmd.ExecuteScalar()) > 0;
            }
        }

        /// <summary>Tên Gear (dbo.FVN_Gear) theo mã Gear lấy từ LOT; rỗng nếu mã 0 / không khai báo.</summary>
        public static string GearName(int gearCode)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("SELECT GearName FROM dbo.FVN_Gear WHERE GearCode = @Code AND IsActive = 1", cn))
            {
                cmd.Parameters.AddWithValue("@Code", gearCode);
                cn.Open();
                object value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? string.Empty : Convert.ToString(value).Trim();
            }
        }

        /// <summary>
        /// Kiểm các dòng ghép LOT (mã hàng, chuỗi "LOT-SL,...") TRƯỚC khi ghi chứng từ ghép / tách thùng thật và in tem.
        /// Trả true nếu là hàng YMVN (in mẫu GHEPLOT_YMVN, Gear lấy từ LOT); ném lỗi nếu một dòng không in được hoặc lẫn YMVN với khách khác.
        /// </summary>
        public static bool CheckMergeSelection(string site, IEnumerable<KeyValuePair<string, string>> partChains)
        {
            int total = 0, ymvn = 0;
            var cache = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            foreach (KeyValuePair<string, string> row in partChains)
            {
                IList<MergeLotToken> tokens = MergeLotChainRules.Validate(row.Key, row.Value);
                total++;
                string part = row.Key.Trim();
                bool isYmvn;
                if (!cache.TryGetValue(part, out isYmvn)) { isYmvn = IsYmvnPart(site, part); cache[part] = isYmvn; }
                if (!isYmvn) continue;
                ymvn++;
                MergeLotChainRules.CommonGear(part, tokens, LotNoGear);
            }
            if (total == 0) throw new InvalidOperationException("Chưa chọn dòng ghép LOT.");
            if (ymvn != 0 && ymvn != total)
                throw new InvalidOperationException("Các tem đang lẫn hàng YMVN (có Gear) và hàng khách khác. Hãy in riêng từng loại.");
            return ymvn > 0;
        }

        /// <summary>
        /// Báo cáo tem ghép LOT từ dataset của usp_FVN_Report_MergeLotLabel: khách thường dùng mẫu GHEPLOT; hàng YMVN dùng mẫu
        /// GHEPLOT_YMVN và cột Model = tên Gear (proc chỉ trả ModelCode của part nên không thay thì tem in sai Gear).
        /// </summary>
        public static string GetMergeLabelTemplateCode(string site, DataTable data)
        {
            if (data == null || data.Rows.Count == 0) throw new InvalidOperationException("Không có dữ liệu tem ghép LOT.");
            if (!data.Columns.Contains("ItemCode") || !data.Columns.Contains("ItemLotCode"))
                throw new InvalidOperationException("Dữ liệu in thiếu cột ItemCode/ItemLotCode.");

            var cache = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            int ymvn = 0;
            foreach (DataRow row in data.Rows)
            {
                string part = Convert.ToString(row["ItemCode"]).Trim();
                bool isYmvn;
                if (!cache.TryGetValue(part, out isYmvn)) { isYmvn = IsYmvnPart(site, part); cache[part] = isYmvn; }
                if (isYmvn) ymvn++;
            }
            if (ymvn == 0) return "GHEPLOT";
            if (ymvn != data.Rows.Count)
                throw new InvalidOperationException("Các tem đang lẫn hàng YMVN (có Gear) và hàng khách khác. Hãy in riêng từng loại.");
            if (!data.Columns.Contains("Model"))
                throw new InvalidOperationException("Dữ liệu in thiếu cột Model nên không điền được Gear.");
            return "GHEPLOT_YMVN";
        }

        public static XtraReport BuildMergeLabelReport(string site, DataTable data)
        {
            string templateCode = GetMergeLabelTemplateCode(site, data);
            if (templateCode == "GHEPLOT")
                return LabelReportService.CreateReport(templateCode, data);

            foreach (DataRow row in data.Rows)
            {
                string part = Convert.ToString(row["ItemCode"]).Trim();
                IList<MergeLotToken> tokens = MergeLotChainRules.Parse(Convert.ToString(row["ItemLotCode"]));
                int gear = MergeLotChainRules.CommonGear(part, tokens, LotNoGear);
                row["Model"] = GearName(gear);
            }
            return LabelReportService.CreateReport(templateCode, data);
        }

        private static string LotNoGear(string lot)
        {
            try { return PCTP.Common.LotNoLayoutAmbient.GetGearCode(lot); }
            catch (FormatException ex) { throw new InvalidOperationException("Không đọc được Gear của LOT '" + lot + "': " + ex.Message, ex); }
        }

        private static string SafeActor()
        {
            try
            {
                string actor = AuthorizationGuard.ActorCode;
                return string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor;
            }
            catch { return Environment.UserName; }
        }
    }
}
