using PCTP.ClassSQL;
using PCTP.Common;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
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

        /// <summary>Số dòng trả hàng đã cộng vào ReturnedQty nhờ khớp MaterialLotId (chắc chắn).</summary>
        public int ReturnLinesByMaterialLotId;
        /// <summary>Số dòng trả hàng đã cộng vào ReturnedQty nhờ khớp chuỗi LOT (dòng chưa có MaterialLotId: dữ liệu cũ / chưa resolve).</summary>
        public int ReturnLinesByLotText;
        /// <summary>Số dòng LOT bị ảnh hưởng (phiếu xử lý bất thường) khớp theo MaterialLotId.</summary>
        public int DefectLinesByMaterialLotId;
        /// <summary>Số dòng LOT bị ảnh hưởng khớp theo chuỗi LOT (chưa có MaterialLotId).</summary>
        public int DefectLinesByLotText;

        /// <summary>Tổng số dòng đối soát được liên kết chắc chắn bằng khóa MaterialLotId (trả hàng + QC).</summary>
        public int LinkedByMaterialLotId
        {
            get { return ReturnLinesByMaterialLotId + DefectLinesByMaterialLotId; }
        }

        /// <summary>Tổng số dòng chỉ khớp chuỗi LOT, không phải liên kết MaterialLotId.</summary>
        public int LinkedByLotText
        {
            get { return ReturnLinesByLotText + DefectLinesByLotText; }
        }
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

    /// <summary>
    /// Read-only. Khóa kết quả là LotCodeHelper.GetSearchKey(lot) (không phân biệt hoa thường).
    /// Thứ tự khớp cho mỗi khóa LOT:
    ///   1) Khóa trùng đúng một LotNo trong MES.FVN_MaterialLot => khớp theo MaterialLotId (dòng đã có MaterialLotId),
    ///      dòng chưa có MaterialLotId (NULL) mới dùng khớp chuỗi LOT như cũ.
    ///   2) Khóa không resolve được (khóa legacy 13 ký tự, LOT chưa có trong MES) => giữ nguyên khớp chuỗi LOT như cũ.
    /// Chạy được cả khi chưa áp migration 225 / 129 (thiếu cột MaterialLotId => dùng khớp chuỗi LOT).
    /// </summary>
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

        private sealed class Capabilities
        {
            public bool Tables;
            public bool ReturnLineHasLotId;
            public bool AffectedLotHasLotId;
            public bool MaterialLotTable;
            public bool MaterialLotResolver;
        }

        public Task<IReadOnlyDictionary<string, LotReconciliation>> GetAsync(
            IReadOnlyCollection<KeyValuePair<string, string>> partAndLotKeys, CancellationToken cancellationToken)
        {
            var result = new Dictionary<string, LotReconciliation>(StringComparer.OrdinalIgnoreCase);
            if (partAndLotKeys == null || partAndLotKeys.Count == 0)
                return Task.FromResult<IReadOnlyDictionary<string, LotReconciliation>>(result);

            try
            {
                Capabilities caps = ReadCapabilities();
                if (!caps.Tables)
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
                    Dictionary<string, HashSet<long>> ids = ResolveMaterialLotIds(chunk, caps);
                    LoadReturns(result, chunk, ids, caps.ReturnLineHasLotId);
                    LoadDefectQc(result, chunk, ids, caps.AffectedLotHasLotId);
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

        private Capabilities ReadCapabilities()
        {
            DataTable t = LoadData(@"
SELECT CASE WHEN OBJECT_ID(N'dbo.FVN_PhieuTraHang', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuTraHangCT', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuong', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuongAffectedLot', N'U') IS NOT NULL
             AND OBJECT_ID(N'dbo.FVN_PhieuXuLyBatThuongQCInitial', N'U') IS NOT NULL THEN 1 ELSE 0 END AS Tables,
       CASE WHEN COL_LENGTH(N'dbo.FVN_PhieuTraHangCT', N'MaterialLotId') IS NOT NULL THEN 1 ELSE 0 END AS CtLot,
       CASE WHEN COL_LENGTH(N'dbo.FVN_PhieuXuLyBatThuongAffectedLot', N'MaterialLotId') IS NOT NULL THEN 1 ELSE 0 END AS AlLot,
       CASE WHEN OBJECT_ID(N'MES.FVN_MaterialLot', N'U') IS NOT NULL THEN 1 ELSE 0 END AS MlTable,
       CASE WHEN OBJECT_ID(N'dbo.ufn_FVN_ResolveMaterialLotId', N'FN') IS NOT NULL THEN 1 ELSE 0 END AS LotResolver");
            var caps = new Capabilities();
            if (t.Rows.Count == 0) return caps;
            DataRow r = t.Rows[0];
            caps.Tables = Convert.ToInt32(r["Tables"]) == 1;
            caps.ReturnLineHasLotId = Convert.ToInt32(r["CtLot"]) == 1;
            caps.AffectedLotHasLotId = Convert.ToInt32(r["AlLot"]) == 1;
            caps.MaterialLotTable = Convert.ToInt32(r["MlTable"]) == 1;
            caps.MaterialLotResolver = Convert.ToInt32(r["LotResolver"]) == 1;
            return caps;
        }

        /// <summary>
        /// Khóa LOT (đã qua GetSearchKey) -> các MaterialLotId có LotNo TRÙNG ĐÚNG khóa (và đúng mã hàng nếu có).
        /// Khóa legacy 13 ký tự thường không trùng LotNo nào nên không có trong kết quả: khóa đó dùng khớp chuỗi LOT.
        /// </summary>
        private Dictionary<string, HashSet<long>> ResolveMaterialLotIds(List<KeyValuePair<string, string>> chunk, Capabilities caps)
        {
            var map = new Dictionary<string, HashSet<long>>(StringComparer.OrdinalIgnoreCase);
            if (!caps.MaterialLotTable || (!caps.ReturnLineHasLotId && !caps.AffectedLotHasLotId))
                return map;

            var ps = new List<SqlParameter> { new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode } };
            var selects = new List<string>();
            for (int i = 0; i < chunk.Count; i++)
            {
                string part = (chunk[i].Key ?? string.Empty).Trim();
                string lot = chunk[i].Value.Trim();
                ps.Add(new SqlParameter("@L" + i, SqlDbType.NVarChar, 400) { Value = lot });
                ps.Add(new SqlParameter("@P" + i, SqlDbType.NVarChar, 100)
                    { Value = string.IsNullOrWhiteSpace(part) ? (object)DBNull.Value : part });

                // Dùng đúng resolver của migration 129: exact LOT trước, sau đó legacy key 20/13
                // chỉ khi ánh xạ tới đúng một MaterialLotId. Không tự suy diễn khi mơ hồ.
                if (caps.MaterialLotResolver)
                    selects.Add("SELECT @P" + i + " AS PartNo, @L" + i + " AS LotNo, dbo.ufn_FVN_ResolveMaterialLotId(@Site, @P" + i + ", @L" + i + ", 1) AS MaterialLotId");
                else
                    selects.Add("SELECT @P" + i + " AS PartNo, @L" + i + " AS LotNo, (SELECT CASE WHEN COUNT(*) = 1 THEN MIN(MaterialLotId) END FROM MES.FVN_MaterialLot WHERE SiteCode=@Site AND PartNo=@P" + i + " AND LotNo=@L" + i + ") AS MaterialLotId");
            }

            DataTable table = LoadData(string.Join(" UNION ALL ", selects), ps.ToArray());
            foreach (DataRow r in table.Rows)
            {
                if (r.IsNull("MaterialLotId")) continue;
                string key = MakeLotKey(Convert.ToString(r["PartNo"]), Convert.ToString(r["LotNo"]));
                long id = Convert.ToInt64(r["MaterialLotId"]);
                map[key] = new HashSet<long> { id };
            }
            return map;
        }

        private static string MakeLotKey(string partNo, string lotNo)
        {
            return (partNo ?? string.Empty).Trim() + "|" + (lotNo ?? string.Empty).Trim();
        }

        private static string LikeEscape(string key)
        {
            return key.Replace("[", "[[]").Replace("%", "[%]").Replace("_", "[_]");
        }

        private static string JoinIds(HashSet<long> ids)
        {
            return string.Join(",", ids.Select(x => x.ToString(CultureInfo.InvariantCulture)));
        }

        /// <summary>
        /// Vị từ cho một chunk. Khóa đã resolve: (MaterialLotId IN (...)) OR (MaterialLotId IS NULL AND LotNo LIKE ...).
        /// Khóa chưa resolve: chỉ dòng MaterialLotId IS NULL mới được LIKE; không kéo các dòng đã liên kết LOT khác vào đối soát.
        /// </summary>
        private List<SqlParameter> BuildPredicate(
            string lotCol, string idCol, List<KeyValuePair<string, string>> chunk,
            Dictionary<string, HashSet<long>> ids, bool hasLotId, out string predicate)
        {
            var ps = new List<SqlParameter> { new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode } };
            var parts = new List<string>();
            for (int i = 0; i < chunk.Count; i++)
            {
                string lot = chunk[i].Value.Trim();
                string key = MakeLotKey(chunk[i].Key, lot);
                ps.Add(new SqlParameter("@K" + i, SqlDbType.NVarChar, 450) { Value = "%" + LikeEscape(lot) + "%" });
                HashSet<long> set;
                if (hasLotId)
                {
                    if (ids.TryGetValue(key, out set) && set.Count > 0)
                        parts.Add("(" + idCol + " IN (" + JoinIds(set) + ") OR (" + idCol + " IS NULL AND " + lotCol + " LIKE @K" + i + "))");
                    else
                        parts.Add("(" + idCol + " IS NULL AND " + lotCol + " LIKE @K" + i + ")");
                }
                else
                    parts.Add(lotCol + " LIKE @K" + i);
            }
            predicate = "(" + string.Join(" OR ", parts) + ")";
            return ps;
        }

        private static bool IsResolved(Dictionary<string, HashSet<long>> ids, bool hasLotId, string partNo, string lotNo, out HashSet<long> set)
        {
            set = null;
            return hasLotId && ids.TryGetValue(MakeLotKey(partNo, lotNo), out set) && set != null && set.Count > 0;
        }

        private void LoadReturns(
            Dictionary<string, LotReconciliation> into, List<KeyValuePair<string, string>> chunk,
            Dictionary<string, HashSet<long>> ids, bool hasLotId)
        {
            string predicate;
            List<SqlParameter> ps = BuildPredicate("ct.LotNo", "ct.MaterialLotId", chunk, ids, hasLotId, out predicate);
            // Nguon = 2 (KhachTra): hàng khách trả về nhà máy. Nguon = 1 (trả nội bộ từ kho) không phải hoàn trả từ phiếu giao.
            // Status 900 = đã hủy.
            string sql = @"
SELECT ct.PartNo, ct.LotNo, ct.SoLuong, h.Id AS HeaderId, " +
(hasLotId ? "ct.MaterialLotId AS MaterialLotId" : "CAST(NULL AS bigint) AS MaterialLotId") + @"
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
                long? rowLotId = r.IsNull("MaterialLotId") ? (long?)null : Convert.ToInt64(r["MaterialLotId"]);

                List<LotAllocation> parts = null;   // chỉ parse khi cần khớp chuỗi
                foreach (var w in chunk)
                {
                    if (!string.IsNullOrWhiteSpace(w.Key) && !string.Equals(w.Key.Trim(), part, StringComparison.OrdinalIgnoreCase)) continue;
                    string key = w.Value.Trim();
                    LotReconciliation rec = into[key];

                    HashSet<long> set;
                    bool resolved = IsResolved(ids, hasLotId, w.Key, key, out set);
                    if (resolved && rowLotId.HasValue)
                    {
                        // Dòng đã gắn MES lot: chỉ tính cho khóa này nếu đúng lot; không bao giờ rơi về khớp chuỗi.
                        if (!set.Contains(rowLotId.Value)) continue;
                        rec.ReturnedQty += qty;
                        rec.ReturnLinesByMaterialLotId++;
                        AddHeader(headersByLot, rec.LotKey, header);
                        continue;
                    }

                    // Chỉ dòng chưa có MaterialLotId mới được khớp chuỗi LOT để đếm AmbiguousReturnLines.
                    if (parts == null)
                        parts = LotCodeHelper.ParseCompositeLotTolerant(raw, null).Where(p => p != null && p.IsValid).ToList();
                    if (!parts.Any(p => LotCodeHelper.AreLotKeysEquivalent(p.LotNo, w.Value))) continue;
                    if (parts.Count == 1)
                    {
                        rec.ReturnedQty += qty;
                        rec.ReturnLinesByLotText++;
                        AddHeader(headersByLot, rec.LotKey, header);
                    }
                    else rec.AmbiguousReturnLines++;
                }
            }
            foreach (var kv in headersByLot) into[kv.Key].ReturnTicketCount = kv.Value.Count;
        }

        private static void AddHeader(Dictionary<string, HashSet<int>> headersByLot, string lotKey, int header)
        {
            HashSet<int> set;
            if (!headersByLot.TryGetValue(lotKey, out set)) headersByLot[lotKey] = set = new HashSet<int>();
            set.Add(header);
        }

        private void LoadDefectQc(
            Dictionary<string, LotReconciliation> into, List<KeyValuePair<string, string>> chunk,
            Dictionary<string, HashSet<long>> ids, bool hasLotId)
        {
            string predicate;
            List<SqlParameter> ps = BuildPredicate("a.LotNo", "a.MaterialLotId", chunk, ids, hasLotId, out predicate);
            // Chỉ lấy phiếu khách trả (Nguon = 2), chưa hủy (Status <> 900) và đã được QC ban đầu xác nhận.
            string sql = @"
SELECT a.PartNo, a.LotNo, a.SoLuongNG, a.SoLuongLoaiBo, a.SoLuongRework, a.PhieuXuLyBatThuongId, " +
(hasLotId ? "a.MaterialLotId AS MaterialLotId" : "CAST(NULL AS bigint) AS MaterialLotId") + @"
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
                long? rowLotId = r.IsNull("MaterialLotId") ? (long?)null : Convert.ToInt64(r["MaterialLotId"]);
                foreach (var w in chunk)
                {
                    if (!string.IsNullOrWhiteSpace(w.Key) && !string.Equals(w.Key.Trim(), part, StringComparison.OrdinalIgnoreCase)) continue;
                    string key = w.Value.Trim();
                    LotReconciliation rec = into[key];

                    HashSet<long> set;
                    bool resolved = IsResolved(ids, hasLotId, w.Key, key, out set);
                    if (resolved && rowLotId.HasValue)
                    {
                        if (!set.Contains(rowLotId.Value)) continue;
                        rec.DefectLinesByMaterialLotId++;
                    }
                    else
                    {
                        if (!LotCodeHelper.AreLotKeysEquivalent(raw, w.Value)) continue;
                        rec.DefectLinesByLotText++;
                    }

                    rec.NgQty += Convert.ToDecimal(r["SoLuongNG"]);
                    rec.ScrapQty += Convert.ToDecimal(r["SoLuongLoaiBo"]);
                    rec.ReworkQty += Convert.ToDecimal(r["SoLuongRework"]);
                    HashSet<int> tickets;
                    if (!ticketsByLot.TryGetValue(rec.LotKey, out tickets)) ticketsByLot[rec.LotKey] = tickets = new HashSet<int>();
                    tickets.Add(Convert.ToInt32(r["PhieuXuLyBatThuongId"]));
                }
            }
            foreach (var kv in ticketsByLot) into[kv.Key].DefectTicketCount = kv.Value.Count;
        }
    }
}
