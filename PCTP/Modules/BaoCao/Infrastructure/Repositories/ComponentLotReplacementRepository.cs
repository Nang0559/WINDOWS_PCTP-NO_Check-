using PCTP.ClassSQL;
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
    /// Đọc liên kết giao bù theo ReturnTicketId + PartNo. Không tạo cạnh LOT gốc x LOT thay thế:
    /// tập LOT hai phía được gom riêng trước khi timeline dựng node.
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

            DataTable probe = LoadData("SELECT CASE WHEN OBJECT_ID(N'MES.vw_FVN_LotReplacementLink', N'V') IS NULL THEN 0 ELSE 1 END AS HasView");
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
    SELECT DISTINCT v.SiteCode, v.ReturnTicketId, v.PartNo
    FROM MES.vw_FVN_LotReplacementLink v
    WHERE v.SiteCode = @Site
      AND (v.OriginalMaterialLotId IN (" + names + @")
           OR v.ReplacementMaterialLotId IN (" + names + @"))
)
SELECT DISTINCT v.SiteCode, v.ReturnTicketId, v.PartNo,
       v.OriginalMaterialLotId, v.OriginalLotNo, v.ReturnedQty,
       v.ReplacementMaterialLotId, v.ReplacementLotNo, v.ReplacementQty,
       v.NgayGiao, v.DinhDanhPhieuGiao
FROM MES.vw_FVN_LotReplacementLink v
JOIN Tickets t ON t.SiteCode = v.SiteCode AND t.ReturnTicketId = v.ReturnTicketId AND t.PartNo = v.PartNo
ORDER BY v.ReturnTicketId, v.PartNo, v.OriginalMaterialLotId, v.ReplacementMaterialLotId;";
                DataTable table = LoadData(sql, ps.ToArray());
                foreach (var group in table.AsEnumerable().GroupBy(r =>
                    Convert.ToInt64(r["ReturnTicketId"]).ToString() + "|" + Convert.ToString(r["PartNo"]).Trim(),
                    StringComparer.OrdinalIgnoreCase))
                {
                    DataRow first = group.First();
                    var originals = group.Where(r => !r.IsNull("OriginalMaterialLotId"))
                        .GroupBy(r => Convert.ToInt64(r["OriginalMaterialLotId"]))
                        .Select(g => new
                        {
                            Id = g.Key,
                            Lot = Convert.ToString(g.First()["OriginalLotNo"]).Trim(),
                            Qty = Convert.ToDecimal(g.First()["ReturnedQty"])
                        }).ToList();
                    var replacements = group.Where(r => !r.IsNull("ReplacementMaterialLotId"))
                        .GroupBy(r => Convert.ToInt64(r["ReplacementMaterialLotId"]))
                        .Select(g => new
                        {
                            Id = g.Key,
                            Lot = Convert.ToString(g.First()["ReplacementLotNo"]).Trim(),
                            Qty = Convert.ToDecimal(g.First()["ReplacementQty"])
                        }).ToList();
                    if (originals.Count == 0 || replacements.Count == 0) continue;

                    result.Add(new ComponentLotReplacementLink
                    {
                        SiteCode = Convert.ToString(first["SiteCode"]).Trim(),
                        ReturnTicketId = Convert.ToInt64(first["ReturnTicketId"]),
                        PartNo = Convert.ToString(first["PartNo"]).Trim(),
                        OriginalMaterialLotIds = originals.Select(x => x.Id).ToList(),
                        OriginalLotNos = originals.Select(x => x.Lot).Where(x => !string.IsNullOrWhiteSpace(x)).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
                        ReplacementMaterialLotIds = replacements.Select(x => x.Id).ToList(),
                        ReplacementLotNos = replacements.Select(x => x.Lot).Where(x => !string.IsNullOrWhiteSpace(x)).Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
                        ReturnedQty = originals.Sum(x => x.Qty),
                        ReplacementQty = replacements.Sum(x => x.Qty),
                        Confidence = originals.Count == 1 || replacements.Count == 1 ? "EXACT" : "TICKET_LEVEL_AMBIGUOUS",
                        EventAt = first.IsNull("NgayGiao") ? (DateTime?)null : Convert.ToDateTime(first["NgayGiao"]),
                        DeliveryReference = first.IsNull("DinhDanhPhieuGiao") ? string.Empty : Convert.ToString(first["DinhDanhPhieuGiao"]).Trim()
                    });
                }
            }
            return Task.FromResult<IReadOnlyList<ComponentLotReplacementLink>>(result
                .GroupBy(x => x.SiteCode + "|" + x.ReturnTicketId + "|" + x.PartNo, StringComparer.OrdinalIgnoreCase)
                .Select(g => g.First()).ToList());
        }
    }
}
