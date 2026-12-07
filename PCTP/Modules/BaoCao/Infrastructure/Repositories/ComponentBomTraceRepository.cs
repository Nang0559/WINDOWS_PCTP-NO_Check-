using PCTP.ClassSQL;
using PCTP.Common;
using PCTP.Framework.Documents;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Security;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;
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
    public enum ComponentTraceStatus
    {
        /// <summary>Có ít nhất một LOT linh kiện đã tiêu hao cho LOT thành phẩm.</summary>
        Found,
        /// <summary>LOT thành phẩm chưa gắn MaterialLotId của MES (LOT cũ, sản xuất trước khi có BOM/genealogy).</summary>
        NotLinkedToMes,
        /// <summary>Có LOT MES nhưng chưa ghi nhận tiêu hao linh kiện nào.</summary>
        NoConsumption,
        /// <summary>Tài khoản không có quyền xem LOT linh kiện (REPORT.COMPONENT_TRACEABILITY) cho Site của LOT.</summary>
        Denied
    }

    /// <summary>Một LOT linh kiện đã tiêu hao, kèm vị trí trong cây BOM (cấp 1 = linh kiện của thành phẩm, cấp 2 = linh kiện của bán thành phẩm...).</summary>
    public sealed class ComponentBomTraceRow
    {
        public int LevelNo { get; set; }
        public long ParentLotId { get; set; }
        public long ComponentLotId { get; set; }
        public string ParentLotNo { get; set; }
        public string ParentPartNo { get; set; }
        public string ComponentLotNo { get; set; }
        public string ComponentPartNo { get; set; }
        public string ComponentName { get; set; }
        public string LotType { get; set; }
        public string SupplierCode { get; set; }
        public string SupplierName { get; set; }
        public string SupplierLotNo { get; set; }
        public decimal ConsumedQty { get; set; }
        public string UomCode { get; set; }
        /// <summary>Số lượng yêu cầu của dòng BOM trong lệnh sản xuất (cả lệnh, không phải riêng LOT).</summary>
        public decimal? RequiredQty { get; set; }
        public string OperationNo { get; set; }
        /// <summary>BTP VIRTUAL mà dòng vật tư này được bung ra từ BOM của nó (migration 190); rỗng nếu tiêu hao ở cấp sản phẩm.</summary>
        public string VirtualParentPartNo { get; set; }
        /// <summary>Công đoạn của BTP ảo trong BOM cha.</summary>
        public string VirtualOperationNo { get; set; }
        public string OrderNo { get; set; }
        public DateTime? ConsumedAt { get; set; }
        public string OperatorCode { get; set; }
        /// <summary>Thứ tự duyệt cây BOM (cha trước con, cùng cấp theo thao tác / mã linh kiện / LOT).</summary>
        public int BomSeq { get; set; }
    }

    /// <summary>Dòng BOM của lệnh sản xuất nhưng chưa có LOT linh kiện nào được ghi nhận tiêu hao cho LOT thành phẩm.</summary>
    public sealed class ComponentBomGapRow
    {
        public string OrderNo { get; set; }
        public string ComponentPartNo { get; set; }
        public string ComponentName { get; set; }
        public decimal RequiredQty { get; set; }
        public string UomCode { get; set; }
        public string OperationNo { get; set; }
        /// <summary>BTP VIRTUAL của dòng thiếu (migration 190). Cùng một mã linh kiện dưới hai BTP ảo cho ra hai dòng riêng.</summary>
        public string VirtualParentPartNo { get; set; }
        public string VirtualOperationNo { get; set; }
    }

    public sealed class ComponentBomTraceResult
    {
        public ComponentTraceStatus Status;
        public string SiteCode;
        public string FinishedLotNo;
        public string FinishedPartNo;
        public List<ComponentBomTraceRow> Rows = new List<ComponentBomTraceRow>();
        public List<ComponentBomGapRow> MissingLines = new List<ComponentBomGapRow>();

        /// <summary>MaterialLotId của LOT thành phẩm (gốc cây BOM); 0 nếu chưa gắn MES.</summary>
        public long FinishedMaterialLotId;

        /// <summary>
        /// True khi cây BOM bị cắt ở cấp tối đa (<see cref="ComponentBomTraceRepository.MaxLevels"/>) mà một số LOT ở cấp đó
        /// vẫn còn linh kiện bên dưới: cây hiển thị KHÔNG đầy đủ.
        /// </summary>
        public bool BomTruncated;
        /// <summary>Số LOT ở cấp cuối vẫn còn linh kiện chưa được bung.</summary>
        public int TruncatedLotCount;

        // Sản xuất theo MES (MES.FVN_ProductionLot) - nguồn chính; MES.vw_FVN_FgLotRegister chỉ để đối soát / LOT cũ.
        public DateTime? MesProducedAt;
        public decimal? MesGoodQty;
        public decimal? MesNgQty;
        public string MesOrderNo;
    }

    public interface IComponentBomTraceQuery
    {
        /// <summary>
        /// LOT linh kiện đã dùng cho LOT thành phẩm, theo cấu trúc BOM. Mỗi phần tử là một LOT thành phẩm khớp khóa LOT
        /// (thường 1; nhiều khi cùng khóa LOT tồn tại ở nhiều Site / mã hàng).
        /// </summary>
        Task<IReadOnlyList<ComponentBomTraceResult>> GetByFinishedLotAsync(
            string lotNo, string partNo, CancellationToken cancellationToken);
    }

    /// <summary>Tra cứu cây BOM theo khóa chính xác MaterialLotId (không theo chuỗi LOT).</summary>
    public interface IComponentBomTraceByIdQuery
    {
        Task<ComponentBomTraceResult> GetByMaterialLotIdAsync(
            string siteCode, long materialLotId, CancellationToken cancellationToken);
    }

    /// <summary>Quyền xem LOT linh kiện: cùng chức năng và phạm vi Site với màn hình Truy xuất linh kiện.</summary>
    public static class ComponentTraceAccess
    {
        public const string FunctionCode = "REPORT.COMPONENT_TRACEABILITY";

        public static IReadOnlyList<string> AllowedSites()
        {
            UserSession session = UserSession.Current;
            if (session == null || !session.HasPermission(FunctionCode, "VIEW")) return new string[0];
            return DocumentSiteResolver.Candidates(session, FunctionCode,
                () => FvnSiteDirectory.LoadUsableSites().Select(x => x.Key));
        }
    }

    /// <summary>
    /// Read-only. Đọc MES.FVN_FinishedLotGenealogy (LOT thành phẩm ← LOT linh kiện), MES.FVN_ProductionOrderMaterial (dòng BOM của lệnh)
    /// và MES.FVN_MaterialExecutionEvent (thời điểm / người tiêu hao). Cây BOM nhiều cấp: LOT linh kiện là bán thành phẩm sẽ được
    /// mở tiếp xuống các linh kiện của nó.
    /// </summary>
    public sealed class ComponentBomTraceRepository : SqlRepositoryBase, IComponentBomTraceQuery, IComponentBomTraceByIdQuery
    {
        private const int MaxBomLevels = 8;

        /// <summary>Số cấp BOM tối đa được bung ở màn truy vết.</summary>
        public const int MaxLevels = MaxBomLevels;

        private readonly Func<IReadOnlyList<string>> _allowedSites;
        private bool? _hasVirtualColumns;

        public ComponentBomTraceRepository() : this(new SQLPROVIDER(), ComponentTraceAccess.AllowedSites) { }

        public ComponentBomTraceRepository(SQLPROVIDER sql, Func<IReadOnlyList<string>> allowedSites)
            : base(
                new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
            _allowedSites = allowedSites ?? throw new ArgumentNullException("allowedSites");
        }

        public Task<IReadOnlyList<ComponentBomTraceResult>> GetByFinishedLotAsync(
            string lotNo, string partNo, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var results = new List<ComponentBomTraceResult>();
            if (string.IsNullOrWhiteSpace(lotNo))
                return Task.FromResult<IReadOnlyList<ComponentBomTraceResult>>(results);

            string lot = lotNo.Trim();
            string sql = @"
SELECT TOP (20) ml.SiteCode, ml.MaterialLotId, ml.PartNo AS PART, ml.LotNo AS LOT,
       pl.ProducedAtUtc, pl.GoodQty AS MesGoodQty, pl.NgQty AS MesNgQty, po.OrderNo AS MesOrderNo
FROM MES.FVN_MaterialLot ml
LEFT JOIN MES.FVN_ProductionLot pl ON pl.MaterialLotId = ml.MaterialLotId
LEFT JOIN MES.FVN_ProductionOrder po ON po.ProductionOrderId = pl.ProductionOrderId
WHERE " + LotCodeHelper.BuildLotMatchSql("ml.LotNo", "@Lot") + @"
  AND (pl.ProductionLotId IS NOT NULL OR ml.LotType = 'FG')
  AND (@Part IS NULL OR LTRIM(RTRIM(ml.PartNo)) = @Part)
ORDER BY pl.ProducedAtUtc DESC, ml.LotNo";
            DataTable finished = LoadData(sql,
                new SqlParameter("@Lot", SqlDbType.NVarChar, 100) { Value = lot },
                new SqlParameter("@Part", SqlDbType.NVarChar, 100)
                {
                    Value = string.IsNullOrWhiteSpace(partNo) ? (object)DBNull.Value : partNo.Trim()
                });

            IReadOnlyList<string> allowed = _allowedSites() ?? new string[0];
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow f in finished.Rows)
            {
                cancellationToken.ThrowIfCancellationRequested();
                string fgLot = Str(f, "LOT");
                if (!LotCodeHelper.AreLotKeysEquivalent(fgLot, lot)) continue;

                string site = Str(f, "SiteCode");
                long? materialLotId = f["MaterialLotId"] == DBNull.Value ? (long?)null : Convert.ToInt64(f["MaterialLotId"]);
                if (!seen.Add(site + "|" + Str(f, "PART") + "|" + fgLot)) continue;

                var result = new ComponentBomTraceResult
                {
                    SiteCode = site,
                    FinishedLotNo = fgLot,
                    FinishedPartNo = Str(f, "PART"),
                    FinishedMaterialLotId = materialLotId ?? 0L,
                    MesProducedAt = f["ProducedAtUtc"] == DBNull.Value
                        ? (DateTime?)null
                        : DateTime.SpecifyKind(Convert.ToDateTime(f["ProducedAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                    MesGoodQty = f["MesGoodQty"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(f["MesGoodQty"]),
                    MesNgQty = f["MesNgQty"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(f["MesNgQty"]),
                    MesOrderNo = Str(f, "MesOrderNo")
                };

                if (!allowed.Contains(site, StringComparer.OrdinalIgnoreCase))
                    result.Status = ComponentTraceStatus.Denied;
                else if (!materialLotId.HasValue)
                    result.Status = ComponentTraceStatus.NotLinkedToMes;
                else
                {
                    LoadTree(result, site, materialLotId.Value, cancellationToken);
                    DetectTruncation(result, site);
                    LoadGaps(result, site, materialLotId.Value);
                    result.Status = result.Rows.Count > 0 ? ComponentTraceStatus.Found : ComponentTraceStatus.NoConsumption;
                }
                results.Add(result);
            }

            return Task.FromResult<IReadOnlyList<ComponentBomTraceResult>>(results);
        }

        public Task<ComponentBomTraceResult> GetByMaterialLotIdAsync(
            string siteCode, long materialLotId, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (string.IsNullOrWhiteSpace(siteCode) || materialLotId <= 0)
                return Task.FromResult<ComponentBomTraceResult>(null);

            string site = siteCode.Trim();
            DataTable finished = LoadData(@"
SELECT ml.SiteCode, ml.MaterialLotId, ml.PartNo AS PART, ml.LotNo AS LOT,
       pl.ProducedAtUtc, pl.GoodQty AS MesGoodQty, pl.NgQty AS MesNgQty, po.OrderNo AS MesOrderNo
FROM MES.FVN_MaterialLot ml
LEFT JOIN MES.FVN_ProductionLot pl ON pl.MaterialLotId = ml.MaterialLotId
LEFT JOIN MES.FVN_ProductionOrder po ON po.ProductionOrderId = pl.ProductionOrderId
WHERE ml.SiteCode = @Site AND ml.MaterialLotId = @Id",
                new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = site },
                new SqlParameter("@Id", SqlDbType.BigInt) { Value = materialLotId });
            if (finished.Rows.Count == 0)
                return Task.FromResult<ComponentBomTraceResult>(null);

            DataRow f = finished.Rows[0];
            var result = new ComponentBomTraceResult
            {
                SiteCode = site,
                FinishedLotNo = Str(f, "LOT"),
                FinishedPartNo = Str(f, "PART"),
                FinishedMaterialLotId = materialLotId,
                MesProducedAt = f["ProducedAtUtc"] == DBNull.Value
                    ? (DateTime?)null
                    : DateTime.SpecifyKind(Convert.ToDateTime(f["ProducedAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                MesGoodQty = f["MesGoodQty"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(f["MesGoodQty"]),
                MesNgQty = f["MesNgQty"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(f["MesNgQty"]),
                MesOrderNo = Str(f, "MesOrderNo")
            };

            IReadOnlyList<string> allowed = _allowedSites() ?? new string[0];
            if (!allowed.Contains(site, StringComparer.OrdinalIgnoreCase))
                result.Status = ComponentTraceStatus.Denied;
            else
            {
                LoadTree(result, site, materialLotId, cancellationToken);
                DetectTruncation(result, site);
                LoadGaps(result, site, materialLotId);
                result.Status = result.Rows.Count > 0 ? ComponentTraceStatus.Found : ComponentTraceStatus.NoConsumption;
            }
            return Task.FromResult(result);
        }

        /// <summary>
        /// Cột VirtualParentPartNo / VirtualOperationNo của MES.FVN_ProductionOrderMaterial chỉ có sau migration 190. Trước đó trả NULL
        /// để truy vấn không lỗi trên CSDL chưa nâng cấp.
        /// </summary>
        private string VirtualColumns(string alias)
        {
            if (!_hasVirtualColumns.HasValue)
            {
                DataTable probe = LoadData("SELECT CASE WHEN COL_LENGTH(N'MES.FVN_ProductionOrderMaterial', N'VirtualParentPartNo') IS NULL THEN 0 ELSE 1 END AS HasCols");
                _hasVirtualColumns = probe.Rows.Count > 0 && probe.Rows[0][0] != DBNull.Value && Convert.ToInt32(probe.Rows[0][0]) == 1;
            }
            return _hasVirtualColumns.Value
                ? alias + ".VirtualParentPartNo, " + alias + ".VirtualOperationNo"
                : "CAST(NULL AS nvarchar(100)) AS VirtualParentPartNo, CAST(NULL AS nvarchar(40)) AS VirtualOperationNo";
        }

        private void LoadTree(ComponentBomTraceResult result, string site, long finishedLotId, CancellationToken ct)
        {
            string sql = @"
;WITH Tree AS
(
    SELECT CAST(1 AS int) AS LevelNo, g.FinishedLotId AS ParentLotId, g.ComponentLotId,
           g.ProductionOrderId, g.MaterialExecutionEventId, g.ConsumedQty, g.UomCode,
           CAST('|' + CONVERT(varchar(20), g.FinishedLotId) + '|' + CONVERT(varchar(20), g.ComponentLotId) + '|' AS varchar(1000)) AS Path
    FROM MES.FVN_FinishedLotGenealogy g
    WHERE g.FinishedLotId = @Fg AND g.SiteCode = @Site
    UNION ALL
    SELECT t.LevelNo + 1, g.FinishedLotId, g.ComponentLotId,
           g.ProductionOrderId, g.MaterialExecutionEventId, g.ConsumedQty, g.UomCode,
           CAST(t.Path + CONVERT(varchar(20), g.ComponentLotId) + '|' AS varchar(1000))
    FROM Tree t
    JOIN MES.FVN_FinishedLotGenealogy g ON g.FinishedLotId = t.ComponentLotId AND g.SiteCode = @Site
    WHERE t.LevelNo < " + MaxBomLevels + @"
      AND CHARINDEX('|' + CONVERT(varchar(20), g.ComponentLotId) + '|', t.Path) = 0
)
SELECT t.LevelNo, t.ParentLotId, t.ComponentLotId, t.ConsumedQty, t.UomCode,
       pl.LotNo AS ParentLotNo, pl.PartNo AS ParentPartNo,
       cl.LotNo AS ComponentLotNo, cl.PartNo AS ComponentPartNo, cl.LotType,
       cl.SupplierLotNo, cl.SupplierCode, sup.SupplierName,
       ip.Description AS ComponentName,
       o.OrderNo, pm.OperationNo, pm.RequiredQty, " + VirtualColumns("pm") + @",
       ev.EventAtUtc, ev.OperatorCode
FROM Tree t
JOIN MES.FVN_MaterialLot cl ON cl.MaterialLotId = t.ComponentLotId
JOIN MES.FVN_MaterialLot pl ON pl.MaterialLotId = t.ParentLotId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = cl.SiteCode AND ip.PartNo = cl.PartNo
LEFT JOIN MES.FVN_SupplierIdentity sup ON sup.SupplierCode = cl.SupplierCode
LEFT JOIN MES.FVN_MaterialExecutionEvent ev ON ev.MaterialExecutionEventId = t.MaterialExecutionEventId
LEFT JOIN MES.FVN_ProductionOrderMaterial pm ON pm.ProductionOrderMaterialId = ev.ProductionOrderMaterialId
LEFT JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId = t.ProductionOrderId
OPTION (MAXRECURSION 20);";

            DataTable table = LoadData(sql,
                new SqlParameter("@Fg", SqlDbType.BigInt) { Value = finishedLotId },
                new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = site });

            var rows = new List<ComponentBomTraceRow>();
            foreach (DataRow r in table.Rows)
            {
                ct.ThrowIfCancellationRequested();
                rows.Add(new ComponentBomTraceRow
                {
                    LevelNo = Convert.ToInt32(r["LevelNo"]),
                    ParentLotId = Convert.ToInt64(r["ParentLotId"]),
                    ComponentLotId = Convert.ToInt64(r["ComponentLotId"]),
                    ParentLotNo = Str(r, "ParentLotNo"),
                    ParentPartNo = Str(r, "ParentPartNo"),
                    ComponentLotNo = Str(r, "ComponentLotNo"),
                    ComponentPartNo = Str(r, "ComponentPartNo"),
                    ComponentName = Str(r, "ComponentName"),
                    LotType = Str(r, "LotType"),
                    SupplierCode = Str(r, "SupplierCode"),
                    SupplierName = Str(r, "SupplierName"),
                    SupplierLotNo = Str(r, "SupplierLotNo"),
                    ConsumedQty = Convert.ToDecimal(r["ConsumedQty"]),
                    UomCode = Str(r, "UomCode"),
                    RequiredQty = r["RequiredQty"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(r["RequiredQty"]),
                    OperationNo = Str(r, "OperationNo"),
                    VirtualParentPartNo = Str(r, "VirtualParentPartNo"),
                    VirtualOperationNo = Str(r, "VirtualOperationNo"),
                    OrderNo = Str(r, "OrderNo"),
                    ConsumedAt = r["EventAtUtc"] == DBNull.Value
                        ? (DateTime?)null
                        : DateTime.SpecifyKind(Convert.ToDateTime(r["EventAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                    OperatorCode = Str(r, "OperatorCode")
                });
            }

            result.Rows = OrderAsBomTree(rows, finishedLotId);
        }

        /// <summary>
        /// Cây bị cắt âm thầm khi chạm <see cref="MaxLevels"/>: kiểm tra các LOT ở cấp cuối còn có genealogy bên dưới hay không.
        /// Chỉ đánh dấu để UI cảnh báo, không đổi dữ liệu cây.
        /// </summary>
        private void DetectTruncation(ComponentBomTraceResult result, string site)
        {
            var edge = result.Rows.Where(x => x.LevelNo >= MaxBomLevels).Select(x => x.ComponentLotId).Distinct().Take(1000).ToList();
            if (edge.Count == 0) return;

            string ids = string.Join(",", edge.Select(x => x.ToString(System.Globalization.CultureInfo.InvariantCulture)));
            DataTable t = LoadData(
                "SELECT COUNT(DISTINCT g.FinishedLotId) AS Cnt FROM MES.FVN_FinishedLotGenealogy g " +
                "WHERE g.SiteCode = @Site AND g.FinishedLotId IN (" + ids + ")",
                new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = site });
            int count = t.Rows.Count > 0 && t.Rows[0][0] != DBNull.Value ? Convert.ToInt32(t.Rows[0][0]) : 0;
            result.TruncatedLotCount = count;
            result.BomTruncated = count > 0;
        }

        /// <summary>Cha trước con; cùng cấp theo thao tác BOM, mã linh kiện, LOT. Gán BomSeq theo thứ tự duyệt.</summary>
        internal static List<ComponentBomTraceRow> OrderAsBomTree(IList<ComponentBomTraceRow> rows, long rootLotId)
        {
            var byParent = rows.ToLookup(x => x.ParentLotId);
            var ordered = new List<ComponentBomTraceRow>(rows.Count);
            var visited = new HashSet<ComponentBomTraceRow>();

            Action<long, int> walk = null;
            walk = (parent, depth) =>
            {
                if (depth > MaxBomLevels + 1) return;
                foreach (ComponentBomTraceRow row in byParent[parent]
                    .OrderBy(x => x.OperationNo ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                    .ThenBy(x => x.ComponentPartNo ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                    .ThenBy(x => x.ComponentLotNo ?? string.Empty, StringComparer.OrdinalIgnoreCase))
                {
                    if (!visited.Add(row)) continue;
                    row.BomSeq = ordered.Count + 1;
                    ordered.Add(row);
                    walk(row.ComponentLotId, depth + 1);
                }
            };
            walk(rootLotId, 1);
            return ordered;
        }

        private void LoadGaps(ComponentBomTraceResult result, string site, long finishedLotId)
        {
            string sql = @"
SELECT o.OrderNo, m.ComponentPartNo, ip.Description AS ComponentName, m.RequiredQty, m.UomCode, m.OperationNo,
       " + VirtualColumns("m") + @"
FROM MES.FVN_ProductionLot pl
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId = pl.ProductionOrderId
JOIN MES.FVN_ProductionOrderMaterial m ON m.ProductionOrderId = pl.ProductionOrderId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = m.SiteCode AND ip.PartNo = m.ComponentPartNo
WHERE pl.MaterialLotId = @Fg AND pl.SiteCode = @Site
  AND NOT EXISTS
  (
      SELECT 1
      FROM MES.FVN_FinishedLotGenealogy g
      JOIN MES.FVN_MaterialExecutionEvent ev ON ev.MaterialExecutionEventId = g.MaterialExecutionEventId
      WHERE g.FinishedLotId = @Fg AND ev.ProductionOrderMaterialId = m.ProductionOrderMaterialId
  )
ORDER BY m.OperationNo, m.ComponentPartNo, m.ProductionOrderMaterialId;";

            DataTable table = LoadData(sql,
                new SqlParameter("@Fg", SqlDbType.BigInt) { Value = finishedLotId },
                new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = site });

            foreach (DataRow r in table.Rows)
                result.MissingLines.Add(new ComponentBomGapRow
                {
                    OrderNo = Str(r, "OrderNo"),
                    ComponentPartNo = Str(r, "ComponentPartNo"),
                    ComponentName = Str(r, "ComponentName"),
                    RequiredQty = r["RequiredQty"] == DBNull.Value ? 0m : Convert.ToDecimal(r["RequiredQty"]),
                    UomCode = Str(r, "UomCode"),
                    OperationNo = Str(r, "OperationNo"),
                    VirtualParentPartNo = Str(r, "VirtualParentPartNo"),
                    VirtualOperationNo = Str(r, "VirtualOperationNo")
                });
        }

        private static string Str(DataRow r, string c) =>
            r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? Convert.ToString(r[c]).Trim() : string.Empty;
    }
}