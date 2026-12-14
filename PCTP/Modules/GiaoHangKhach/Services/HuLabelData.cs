using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Dữ liệu tem (11 cột như GHEPLOT) cho HU thành phẩm đầu ra của chứng từ HU chung. Chỉ đọc / staging tem.</summary>
    public static class HuLabelData
    {
        /// <summary>Tem thùng một LOT theo QR (SL hiệu lực hiện tại); QRCODE = QR thùng.</summary>
        public static DataTable ForCartons(string site, IEnumerable<string> qrs)
        {
            return Query("MES.usp_FVN_FgHU_LabelData", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@QrList", string.Join(";", qrs));
            }).Tables[0];
        }

        /// <summary>Tem thùng ghép: chuỗi LOT-SL, một dòng. QRCODE do người gọi ghi đè bằng QR của HU mới.</summary>
        public static DataTable ForMerge(string site, string partNo, string lotChain)
        {
            string machine = "GD#" + Environment.MachineName;
            if (machine.Length > 50) machine = machine.Substring(0, 50);
            var lines = new DataTable();
            lines.Columns.Add("PartNo", typeof(string));
            lines.Columns.Add("LotChain", typeof(string));
            lines.Rows.Add(partNo, lotChain);

            Query("dbo.usp_FVN_Delivery_StageGhepLotPrint", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@MachineName", machine);
                SqlParameter p = cmd.Parameters.AddWithValue("@Lines", lines);
                p.SqlDbType = SqlDbType.Structured;
                p.TypeName = "dbo.FVN_GhepLotPrintLineType";
                cmd.Parameters.AddWithValue("@Actor", Actor());
            });
            DataTable data = Query("dbo.usp_FVN_Report_MergeLotLabel", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@MachineName", machine);
            }).Tables[0];
            if (data.Rows.Count != 1) throw new InvalidOperationException("Không dựng được dữ liệu tem ghép cho " + partNo + ".");
            return data;
        }

        private static DataSet Query(string procedure, Action<SqlCommand> bind)
        {
            var result = new DataSet();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure })
            {
                bind(cmd);
                new SqlDataAdapter(cmd).Fill(result);
            }
            return result;
        }

        private static string Actor()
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
