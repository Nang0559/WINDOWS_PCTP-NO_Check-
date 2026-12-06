using PCTP.ClassSQL;
using PCTP.Common;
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
    /// <summary>Hàng khách trả về và hàng bị loại bỏ sau QC của MỘT LOT thành phẩm (nguồn: phiếu trả hàng / phiếu xử lý bất thường).</summary>
    public sealed class LotReconciliation
    {
        public string LotKey;
        /// <summary>Tổng SL khách trả (phiếu trả hàng Nguon = KhachTra, không tính phiếu đã hủy) có đúng một LOT khớp.</summary>
        public decimal ReturnedQty;
        public int ReturnTicketCount;
        /// <summary>Số dòng trả hàng có LOT ghép không tách được số lượng: KHÔNG cộng vào ReturnedQty.</summary>
        public int AmbiguousReturnLines;
        /// <summary>SL NG / loại bỏ / rework theo QC ban đầu đã xác nhận của phiếu xử lý bất thường (khách trả, chưa hủy).</summary>
        public decimal NgQty;
        public decimal ScrapQty;
        public decimal ReworkQty;
        public int DefectTicketCount;
    }

    public interface IComponentLotReconciliationQuery
    {
        /// <summary>
        /// Hoàn trả + loại bỏ của NHIỀU LOT trong vài truy vấn (không truy vấn từng LOT). Trả null khi các bảng phiếu chưa tồn tại
        /// hoặc không đọc được: UI phải nói rõ là chưa đối soát được, không được hiểu là "không có hoàn trả".
        /// </summary>
        Task<IReadOnlyDictionary<string, LotReconciliation>> GetAsync(
            IReadOnlyCollection<KeyValuePair<string, string>> partAndLotKeys, CancellationToken cancellationToken);
    }

    /// <summary>Read-only. Khóa kết quả là LotCodeHelper.GetSearchKey(lot) (không phân biệt hoa thường).</summary>
    public sealed class ComponentLotReconciliationRepository : SqlRepositoryBase, IComponentLotReconciliationQuery
    {
        private const int ChunkSize = 40;
        private readonly ISiteContext _site;

        protected override string AmbientSiteCode => _site.SiteCode;

        public ComponentLotReconciliationRepository() : this(new SQLPROVIDER()) { }

        public ComponentLotReconciliationRepository(SQLPROVIDER sql, ISiteContext site = null)
            : base(
                new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public Task<IReadOnlyDictionary<string, LotReconciliation>> GetAsync(
            IReadOnlyCollection<KeyValuePair<string, string>> partAndLotKeys, CancellationToken cancellationToken)
        {
            var result = new Dictionary<string, LotReconciliation>(StringComparer.OrdinalIgnoreCase);
            if (partAndLotKeys == null || partAndLotKeys.Count == 0)
                return Task.FromResult<IReadOnlyDictionary<string, LotReconciliation>>(result);

            try
            {
                if (!TablesExist())
                    return Task.FromResult<IReadOnlyDictionary<string, LotReconciliation>>(null);

                List<KeyValuePair<string, string>> wanted = partAndLotKeys
                    .Where(x => !string.IsNullOrWhiteSpace(x.Value))
                    .GroupBy(x => (x.Key ?? string.Empty).Trim() + "|" + x.Value.Trim(), StringComparer.OrdinalIgnoreCase)
                    .Select(g => g.First())
                    .ToList();
                foreach (var w in wanted)
                    result[w.Value.Trim()] = new LotReconciliation { LotKey = w.Value.Trim() };

                for (int offset = 0; offset < wanted.Count; offset += ChunkSize)
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    List<KeyValuePair<string, string>> chunk = wanted.Skip(offset).Take(ChunkSize).ToList();
                    LoadReturns(result, chunk);
                    LoadDefectQc(result, chunk);
                }
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception)
            {
                // Không đọc được nguồn đối soát: báo "chưa đối soát", không trả số liệu một phần.
                return Task.FromResult<IReadOnlyDictionary<string, LotReconciliation>>(null);
            }
            return Task.FromResult<IReadOnlyDictionary<string, LotReconciliation>>(result);
        }

        private bool TablesExist()
        {
            DataTable t = LoadData(@"
SELECT CASE WHEN OBJECT_ID(N'dbo.FVN_PhieuTraHang', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuTraHangCT', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuong', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuongAffectedLot', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuongQCInitial', N'U') IS NOT NULL THEN 1 ELSE 0 END AS Ok");
            return t.Rows.Count > 0 && Convert.ToInt32(t.Rows[0][0]) == 1;
        }

        private static string LikeEscape(string key)
        {
            return key.Replace("[", "[[]").Replace("%", "[%]").Replace("_", "[_]");
        }

        private List<SqlParameter> BuildLotPredicate(string column, List<KeyValuePair<string, string>> chunk, out string predicate)
        {
            var ps = new List<SqlParameter> { new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode } };
            var likes = new StringBuilder();
            for (int i = 0; i < chunk.Count; i++)
            {
                if (i > 0) likes.Append(" OR ");
                likes.Append(column).Append(" LIKE @K").Append(i);
                ps.Add(new SqlParameter("@K" + i, SqlDbType.NVarChar, 450) { Value = "%" + LikeEscape(chunk[i].Value.Trim()) + "%" });
            }
            predicate = "(" + likes + ")";
            return ps;
        }

        private void LoadReturns(Dictionary<string, LotReconciliation> into, List<KeyValuePair<string, string>> chunk)
        {
            string predicate;
            List<SqlParameter> ps = BuildLotPredicate("ct.LotNo", chunk, out predicate);
            // Nguon = 2 (KhachTra): hàng khách trả về nhà máy. Nguon = 1 (trả nội bộ từ kho) không phải hoàn trả từ phiếu giao.
            // Status 900 = đã hủy.
            string sql = @"
SELECT ct.PartNo, ct.LotNo, ct.SoLuong, h.Id AS HeaderId
FROM dbo.FVN_PhieuTraHangCT ct
JOIN dbo.FVN_PhieuTraHang h ON h.SiteCode = ct.SiteCode AND h.Id = ct.PhieuTraHangId
WHERE ct.SiteCode = @Site AND h.Nguon = 2 AND h.Status <> 900 AND " + predicate;
            DataTable table = LoadData(sql, ps.ToArray());

            var headersByLot = new Dictionary<string, HashSet<int>>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow r in table.Rows)
            {
                string part = Convert.ToString(r["PartNo"]).Trim();
                string raw = Convert.ToString(r["LotNo"]);
                decimal qty = Convert.ToDecimal(r["SoLuong"]);
                int header = Convert.ToInt32(r["HeaderId"]);

                List<LotAllocation> parts = LotCodeHelper.ParseCompositeLotTolerant(raw, null)
                    .Where(p => p != null && p.IsValid).ToList();
                foreach (var w in chunk)
                {
                    if (!string.IsNullOrWhiteSpace(w.Key) && !string.Equals(w.Key.Trim(), part, StringComparison.OrdinalIgnoreCase)) continue;
                    if (!parts.Any(p => LotCodeHelper.AreLotKeysEquivalent(p.LotNo, w.Value))) continue;
                    LotReconciliation rec = into[w.Value.Trim()];
                    if (parts.Count == 1)
                    {
                        rec.ReturnedQty += qty;
                        HashSet<int> set;
                        if (!headersByLot.TryGetValue(rec.LotKey, out set)) headersByLot[rec.LotKey] = set = new HashSet<int>();
                        set.Add(header);
                    }
                    else rec.AmbiguousReturnLines++;
                }
            }
            foreach (var kv in headersByLot) into[kv.Key].ReturnTicketCount = kv.Value.Count;
        }

        private void LoadDefectQc(Dictionary<string, LotReconciliation> into, List<KeyValuePair<string, string>> chunk)
        {
            string predicate;
            List<SqlParameter> ps = BuildLotPredicate("a.LotNo", chunk, out predicate);
            // Chỉ lấy phiếu khách trả (Nguon = 2), chưa hủy (Status <> 900) và đã được QC ban đầu xác nhận.
            string sql = @"
SELECT a.PartNo, a.LotNo, a.SoLuongNG, a.SoLuongLoaiBo, a.SoLuongRework, a.PhieuXuLyBatThuongId
FROM dbo.FVN_PhieuXuLyBatThuongAffectedLot a
JOIN dbo.FVN_PhieuXuLyBatThuong p ON p.SiteCode = a.SiteCode AND p.Id = a.PhieuXuLyBatThuongId
JOIN dbo.FVN_PhieuXuLyBatThuongQCInitial q ON q.SiteCode = p.SiteCode AND q.PhieuXuLyBatThuongId = p.Id
WHERE a.SiteCode = @Site AND p.Nguon = 2 AND p.Status <> 900 AND q.ConfirmedAt IS NOT NULL AND " + predicate;
            DataTable table = LoadData(sql, ps.ToArray());

            var ticketsByLot = new Dictionary<string, HashSet<int>>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow r in table.Rows)
            {
                string part = Convert.ToString(r["PartNo"]).Trim();
                string raw = Convert.ToString(r["LotNo"]);
                foreach (var w in chunk)
                {
                    if (!string.IsNullOrWhiteSpace(w.Key) && !string.Equals(w.Key.Trim(), part, StringComparison.OrdinalIgnoreCase)) continue;
                    if (!LotCodeHelper.AreLotKeysEquivalent(raw, w.Value)) continue;
                    LotReconciliation rec = into[w.Value.Trim()];
                    rec.NgQty += Convert.ToDecimal(r["SoLuongNG"]);
                    rec.ScrapQty += Convert.ToDecimal(r["SoLuongLoaiBo"]);
                    rec.ReworkQty += Convert.ToDecimal(r["SoLuongRework"]);
                    HashSet<int> set;
                    if (!ticketsByLot.TryGetValue(rec.LotKey, out set)) ticketsByLot[rec.LotKey] = set = new HashSet<int>();
                    set.Add(Convert.ToInt32(r["PhieuXuLyBatThuongId"]));
                }
            }
            foreach (var kv in ticketsByLot) into[kv.Key].DefectTicketCount = kv.Value.Count;
        }
    }
}
