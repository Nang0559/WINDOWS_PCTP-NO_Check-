using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.XuLyHangLoi.Services
{
    /// <summary>Trạng thái yêu cầu giao bù linh kiện (MES.FVN_ComponentRequest, RequestType=REPLACEMENT) của một phiếu xử lý bất thường.</summary>
    public sealed class ComponentReplacementInfo
    {
        public long NgReturnId { get; set; }
        public string NgReturnNo { get; set; }
        /// <summary>Null nếu chưa tạo yêu cầu giao bù.</summary>
        public string RequestNo { get; set; }
        /// <summary>REQUESTED | PARTIAL | ISSUED | CANCELLED; null nếu chưa có yêu cầu.</summary>
        public string RequestStatus { get; set; }
        public bool HasRequest { get { return !string.IsNullOrEmpty(RequestNo); } }
        public bool IsFullyIssued { get { return string.Equals(RequestStatus, "ISSUED", StringComparison.Ordinal); } }
    }

    /// <summary>Cầu nối XuLyHangLoi → MES cho linh kiện NG; chỉ đọc, quyền do QTChungService (QUALITY.RETURN) kiểm trước.</summary>
    public interface IComponentReplacementGateway
    {
        /// <summary>Trả null nếu phiếu xử lý chưa có phiếu NG linh kiện.</summary>
        ComponentReplacementInfo Get(string siteCode, string defectTicketNo);
    }

    public sealed class ComponentReplacementGateway : IComponentReplacementGateway
    {
        private readonly string _cs;

        public ComponentReplacementGateway(string connectionString = null)
        {
            _cs = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public ComponentReplacementInfo Get(string siteCode, string defectTicketNo)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.");
            if (string.IsNullOrWhiteSpace(defectTicketNo)) throw new ArgumentException("Mã phiếu xử lý bất thường là bắt buộc.");
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentNgReturn_Get", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 30 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode.Trim();
                cmd.Parameters.Add("@DefectTicketNo", SqlDbType.NVarChar, 60).Value = defectTicketNo.Trim();
                var ds = new DataSet();
                using (var a = new SqlDataAdapter(cmd)) a.Fill(ds);
                if (ds.Tables.Count == 0 || ds.Tables[0].Rows.Count == 0) return null;
                DataRow r = ds.Tables[0].Rows[0];
                return new ComponentReplacementInfo
                {
                    NgReturnId = Convert.ToInt64(r["NgReturnId"]),
                    NgReturnNo = Convert.ToString(r["NgReturnNo"]),
                    RequestNo = r["ReplacementRequestNo"] == DBNull.Value ? null : Convert.ToString(r["ReplacementRequestNo"]),
                    RequestStatus = r["ReplacementStatus"] == DBNull.Value ? null : Convert.ToString(r["ReplacementStatus"])
                };
            }
        }
    }
}
