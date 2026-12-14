using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Xml.Linq;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Ghép LOT thủ công từ tồn thùng FG (migration 305). Không cần đơn hàng / phiên giao.</summary>
    public static class FgManualCombineService
    {
        /// <summary>Tables[0]: tóm tắt (Problem, FifoWarning, LotChain...). Tables[1] (khi chưa ghi): từng thùng với TakeQty.</summary>
        public static DataSet Run(string site, IEnumerable<KeyValuePair<string, decimal>> cartons, decimal? targetQty,
            bool commit, string idempotencyKey)
        {
            var xml = new XElement("r");
            foreach (KeyValuePair<string, decimal> c in cartons)
                xml.Add(new XElement("c", new XAttribute("qr", c.Key),
                    new XAttribute("qty", c.Value.ToString(CultureInfo.InvariantCulture))));

            return Query("MES.usp_FVN_FgManualCombine", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.Add("@CartonsXml", SqlDbType.Xml).Value = xml.ToString(SaveOptions.DisableFormatting);
                cmd.Parameters.AddWithValue("@TargetQty", targetQty.HasValue ? (object)targetQty.Value : DBNull.Value);
                cmd.Parameters.AddWithValue("@Commit", commit);
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
                cmd.Parameters.AddWithValue("@IdempotencyKey", (object)idempotencyKey ?? DBNull.Value);
            });
        }

        public static DataTable ListOpen(string site)
        {
            return Query("MES.usp_FVN_FgManualCombine_List", cmd => cmd.Parameters.AddWithValue("@SiteCode", site)).Tables[0];
        }

        public static void Void(long combineId, string reason)
        {
            Query("MES.usp_FVN_FgLotCombine_Void", cmd =>
            {
                cmd.Parameters.AddWithValue("@FgLotCombineId", combineId);
                cmd.Parameters.AddWithValue("@Reason", reason);
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
            });
        }

        /// <summary>Dữ liệu tem ghép: cùng thủ tục và định dạng QR với ghép tự động (migration 171).</summary>
        public static DataTable LabelData(string site, string partNo, string lotChain)
        {
            string machine = "GM#" + Environment.MachineName;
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
            return Query("dbo.usp_FVN_Report_MergeLotLabel", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@MachineName", machine);
            }).Tables[0];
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
