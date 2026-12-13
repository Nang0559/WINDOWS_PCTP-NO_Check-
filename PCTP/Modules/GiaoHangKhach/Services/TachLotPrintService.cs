using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;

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
