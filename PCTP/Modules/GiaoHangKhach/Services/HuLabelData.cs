using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Shared.Labels;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Dữ liệu tem HU từ QR v3 và snapshot nội dung; không gọi report/staging SQL legacy.</summary>
    public static class HuLabelData
    {
        /// <summary>Dựng bảng tem FVN chuẩn cho các HU theo QR. FVN3R được phân giải bằng nội dung HU trong DB.</summary>
        public static DataTable ForCartons(string site, IEnumerable<string> qrs)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Thiếu Site.", "site");
            if (qrs == null) throw new ArgumentNullException("qrs");
            List<string> payloads = qrs.Select(q => (q ?? string.Empty).Trim())
                .Where(q => q.Length > 0).Distinct(StringComparer.Ordinal).ToList();
            if (payloads.Count == 0) throw new InvalidOperationException("Không có QR HU để dựng tem.");
            if (payloads.Any(q => q.Length > FvnLabelCodec.MaxQrLength))
                throw new InvalidOperationException("QR HU vượt " + FvnLabelCodec.MaxQrLength + " ký tự.");

            var parameters = new List<SqlParameter>
            {
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = site.Trim().ToUpperInvariant() }
            };
            var names = new List<string>();
            for (int i = 0; i < payloads.Count; i++)
            {
                string name = "@Qr" + i.ToString(CultureInfo.InvariantCulture);
                names.Add(name);
                parameters.Add(new SqlParameter(name, SqlDbType.NVarChar, FvnLabelCodec.MaxQrLength) { Value = payloads[i] });
            }

            string sql = @"
SELECT h.QrPayload,h.LabelId,h.SiteCode,MAX(c.PartNo) AS PartNo,
       STUFF((
           SELECT NCHAR(10)+c2.LotNo+NCHAR(9)+CONVERT(nvarchar(40),c2.Quantity)+NCHAR(9)+COALESCE(NULLIF(c2.Uom,N''),ip.UnitMeas,N'')
           FROM MES.vw_FVN_HandlingUnitLabelContent c2
           LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=h.SiteCode AND ip.PartNo=c2.PartNo
           WHERE c2.HandlingUnitId=h.HandlingUnitId
           ORDER BY c2.MaterialLotId
           FOR XML PATH(N''),TYPE).value('.', 'nvarchar(max)'),1,1,N'') AS ContentLines
FROM MES.FVN_HandlingUnit h
JOIN MES.vw_FVN_HandlingUnitLabelContent c ON c.HandlingUnitId=h.HandlingUnitId
WHERE h.SiteCode=@SiteCode AND h.QrPayload IN (" + string.Join(",", names) + @")
GROUP BY h.HandlingUnitId,h.QrPayload,h.LabelId,h.SiteCode;";

            var raw = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.AddRange(parameters.ToArray());
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(raw);
            }
            if (raw.Rows.Count != payloads.Count)
                throw new InvalidOperationException("Chỉ tìm thấy " + raw.Rows.Count + "/" + payloads.Count + " HU đúng Site để dựng tem.");
            return HandlingUnitLabelData.Prepare(raw);
        }

    }
}
