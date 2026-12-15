using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.Modules.BaoCao.Infrastructure.Repositories
{
    public sealed class ComponentLotReplacementLink
    {
        public string SiteCode { get; set; }
        public long ReturnTicketId { get; set; }
        public int? ReturnLineId { get; set; }
        public string LinkScope { get; set; }
        public string PartNo { get; set; }
        public List<long> OriginalMaterialLotIds { get; set; }
        public List<string> OriginalLotNos { get; set; }
        public List<long> ReplacementMaterialLotIds { get; set; }
        public List<string> ReplacementLotNos { get; set; }
        public decimal ReturnedQty { get; set; }
        public decimal ReplacementQty { get; set; }
        public string Confidence { get; set; }
        public DateTime? EventAt { get; set; }
        public string DeliveryReference { get; set; }
    }

    public interface IComponentLotReplacementQuery
    {
        Task<IReadOnlyList<ComponentLotReplacementLink>> GetAsync(
            string siteCode, IReadOnlyCollection<long> materialLotIds, CancellationToken cancellationToken);
    }

    /// <summary>
    /// Đọc liên kết giao bù theo ReturnLineId khi có khóa dòng; nếu không có khóa thì gom ở ReturnTicketId + PartNo.
    /// Không tạo cạnh LOT gốc x LOT thay thế; tập LOT hai phía được gom riêng trước khi timeline dựng node.
    /// </summary>
    public sealed class ComponentLotReplacementRepository : SqlRepositoryBase, IComponentLotReplacementQuery
    {
        private const int ChunkSize = 400;

        public ComponentLotReplacementRepository() : this(new SQLPROVIDER()) { }

        public ComponentLotReplacementRepository(SQLPROVIDER sql)
            : base(new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                   new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
        }

        public Task<IReadOnlyList<ComponentLotReplacementLink>> GetAsync(
            string siteCode, IReadOnlyCollection<long> materialLotIds, CancellationToken cancellationToken)
        {
            var result = new List<ComponentLotReplacementLink>();
            if (string.IsNullOrWhiteSpace(siteCode) || materialLotIds == null || materialLotIds.Count == 0)
                return Task.FromResult<IReadOnlyList<ComponentLotReplacementLink>>(result);

            DataTable probe = LoadData("SELECT CASE WHEN OBJECT_ID(N'MES.vw_FVN_LotReplacementTicketLot', N'V') IS NULL THEN 0 ELSE 1 END AS HasView");
            if (probe.Rows.Count == 0 || Convert.ToInt32(probe.Rows[0]["HasView"]) != 1)
                return Task.FromResult<IReadOnlyList<ComponentLotReplacementLink>>(null);

            List<long> ids = materialLotIds.Where(x => x > 0).Distinct().ToList();
            for (int offset = 0; offset < ids.Count; offset += ChunkSize)
            {
                cancellationToken.ThrowIfCancellationRequested();
                List<long> chunk = ids.Skip(offset).Take(ChunkSize).ToList();
                var ps = new List<SqlParameter>
                {
                    new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = siteCode.Trim() }
                };
                var names = new StringBuilder();
                for (int i = 0; i < chunk.Count; i++)
                {
                    if (i > 0) names.Append(",");
                    names.Append("@L").Append(i);
                    ps.Add(new SqlParameter("@L" + i, SqlDbType.BigInt) { Value = chunk[i] });
                }

                string sql = @"
;WITH Tickets AS
(
    SELECT DISTINCT v.SiteCode, v.ReturnTicketId, v.ReturnLineId, v.LinkScope, v.PartNo
    FROM MES.vw_FVN_LotReplacementTicketLot v
    WHERE v.SiteCode = @Site AND v.MaterialLotId IN (" + names + @")
)
SELECT v.SiteCode,v.ReturnTicketId,v.ReturnLineId,v.LinkScope,v.PartNo,v.LinkRole,v.MaterialLotId,v.LotNo,v.Quantity,
       v.NgayGiao,v.DinhDanhPhieuGiao
FROM MES.vw_FVN_LotReplacementTicketLot v
JOIN Tickets t ON t.SiteCode=v.SiteCode AND t.ReturnTicketId=v.ReturnTicketId AND t.PartNo=v.PartNo
 AND t.LinkScope=v.LinkScope AND ((t.ReturnLineId IS NULL AND v.ReturnLineId IS NULL) OR t.ReturnLineId=v.ReturnLineId)
ORDER BY v.ReturnTicketId,v.PartNo,v.LinkScope,v.ReturnLineId,v.LinkRole,v.MaterialLotId;";
                DataTable table = LoadData(sql, ps.ToArray());
                var groups = new Dictionary<string, List<DataRow>>(StringComparer.OrdinalIgnoreCase);
                foreach (DataRow row in table.Rows)
                {
                    string key = Convert.ToInt64(row["ReturnTicketId"]).ToString() + "|" + Convert.ToString(row["PartNo"]).Trim() + "|" + Convert.ToString(row["LinkScope"]).Trim() + "|" + (row.IsNull("ReturnLineId") ? "TICKET" : Convert.ToInt32(row["ReturnLineId"]).ToString());
                    List<DataRow> rowsForTicket;
                    if (!groups.TryGetValue(key, out rowsForTicket))
                        groups[key] = rowsForTicket = new List<DataRow>();
                    rowsForTicket.Add(row);
                }

                foreach (List<DataRow> ticketRows in groups.Values)
                {
                    DataRow first = ticketRows[0];
                    var originals = ticketRows.Where(r => string.Equals(Convert.ToString(r["LinkRole"]), "ORIGINAL", StringComparison.OrdinalIgnoreCase))
                        .GroupBy(r => Convert.ToInt64(r["MaterialLotId"]))
                        .Select(g => new { Id = g.Key, Lot = Convert.ToString(g.First()["LotNo"]).Trim(), Qty = g.Sum(r => Convert.ToDecimal(r["Quantity"])) })
                        .ToList();
                    var replacements = ticketRows.Where(r => string.Equals(Convert.ToString(r["LinkRole"]), "REPLACEMENT", StringComparison.OrdinalIgnoreCase))
                        .GroupBy(r => Convert.ToInt64(r["MaterialLotId"]))
                        .Select(g => new { Id = g.Key, Lot = Convert.ToString(g.First()["LotNo"]).Trim(), Qty = g.Sum(r => Convert.ToDecimal(r["Quantity"])) })
                        .ToList();
                    if (originals.Count == 0 || replacements.Count == 0) continue;

                    result.Add(new ComponentLotReplacementLink
                    {
                        SiteCode = Convert.ToString(first["SiteCode"]).Trim(),
                        ReturnTicketId = Convert.ToInt64(first["ReturnTicketId"]),
                        ReturnLineId = first.IsNull("ReturnLineId") ? (int?)null : Convert.ToInt32(first["ReturnLineId"]),
                        LinkScope = Convert.ToString(first["LinkScope"]).Trim(),
                        PartNo = Convert.ToString(first["PartNo"]).Trim(),
                        OriginalMaterialLotIds = originals.Select(x => x.Id).ToList(),
                        OriginalLotNos = originals.Select(x => x.Lot).Where(x => !string.IsNullOrWhiteSpace(x)).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
                        ReplacementMaterialLotIds = replacements.Select(x => x.Id).ToList(),
                        ReplacementLotNos = replacements.Select(x => x.Lot).Where(x => !string.IsNullOrWhiteSpace(x)).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
                        ReturnedQty = originals.Sum(x => x.Qty),
                        ReplacementQty = replacements.Sum(x => x.Qty),
                        Confidence = ComponentLotLineagePolicy.ReplacementConfidence(originals.Count, replacements.Count),
                        EventAt = first.IsNull("NgayGiao") ? (DateTime?)null : Convert.ToDateTime(first["NgayGiao"]),
                        DeliveryReference = first.IsNull("DinhDanhPhieuGiao") ? string.Empty : Convert.ToString(first["DinhDanhPhieuGiao"]).Trim()
                    });
                }
            }
            return Task.FromResult<IReadOnlyList<ComponentLotReplacementLink>>(result
                .GroupBy(x => x.SiteCode + "|" + x.ReturnTicketId + "|" + x.PartNo + "|" + x.LinkScope + "|" + (x.ReturnLineId.HasValue ? x.ReturnLineId.Value.ToString() : "TICKET"), StringComparer.OrdinalIgnoreCase)
                .Select(g => g.First()).ToList());
        }
    }
}
