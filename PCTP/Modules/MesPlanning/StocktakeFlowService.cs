using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Ảnh chụp dòng chảy kiểm kê của một Site: mỗi dòng lưới là một ĐỢT kiểm kê (MES.FVN_StocktakeHeader).</summary>
    public sealed class StocktakeFlowSnapshot
    {
        public DataTable Grid { get; set; }
    }

    public interface IStocktakeFlowService
    {
        StocktakeFlowSnapshot GetSnapshot(string siteCode, DateTime? fromDate, DateTime? toDate);
    }

    public interface IStocktakeFlowRepository
    {
        DataTable GetDocuments(string siteCode, IList<string> areas, IList<int> warehouseIds, bool restrictByWarehouse, DateTime? fromDate, DateTime? toDate);
    }

    /// <summary>Mã chặng của dòng chảy kiểm kê (cột StageCode của lưới).</summary>
    public static class StocktakeStage
    {
        public const string Freeze = "FREEZE";   // 01 Chờ đóng kho (chính sách bắt buộc đóng kho trước khi đếm)
        public const string Count = "COUNT";     // 02 Đang đếm (kể cả bị từ chối, quay lại đếm)
        public const string Review = "REVIEW";   // 03 Chờ duyệt / đã duyệt chờ ghi sổ
        public const string Post = "POST";       // 04 Đã ghi sổ nhưng kho còn đóng → cần mở kho
        public const string Done = "DONE";       // 05 Hoàn tất (ghi sổ + mở kho) hoặc đã huỷ

        public static readonly string[] All = { Freeze, Count, Review, Post, Done };

        public static string Name(string stage)
        {
            switch (stage)
            {
                case Freeze: return "01 Đóng kho";
                case Count: return "02 Đang đếm";
                case Review: return "03 Duyệt";
                case Post: return "04 Ghi sổ & mở kho";
                case Done: return "05 Hoàn tất";
                default: return stage;
            }
        }
    }

    /// <summary>
    /// Ranh giới CHỈ ĐỌC của "MES CONTROL TOWER - Dòng chảy kiểm kê" và "Quản lý luồng dữ liệu kiểm kê". Không có thao tác ghi:
    /// mọi thao tác (tạo, đóng kho, đếm, duyệt, ghi sổ) vẫn ở màn hình Kiểm kê kho MES và được SQL kiểm quyền ở đó.
    /// Quyền xem: WAREHOUSE.STOCK_VIEW / VIEW + phạm vi dữ liệu AREA (và WAREHOUSE nếu tài khoản bị giới hạn theo kho) — cùng quy tắc với màn Kiểm kê.
    /// Số lệch / drift / thiếu lý do chỉ hiện cho tài khoản có WAREHOUSE.STOCK_ADJUST / APPROVE trong Area (giữ nguyên nguyên tắc đếm mù);
    /// người đếm chỉ thấy tiến độ đếm, "cần đếm lại" và trạng thái đóng kho.
    /// </summary>
    public sealed class StocktakeFlowService : IStocktakeFlowService
    {
        public const string Function = "WAREHOUSE.STOCK_VIEW";
        private const string StockAdjust = "WAREHOUSE.STOCK_ADJUST";
        private static readonly string[] Areas = { "PART", "WIP", "FG" };
        private readonly IStocktakeFlowRepository _repository;

        public StocktakeFlowService(IStocktakeFlowRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public StocktakeFlowSnapshot GetSnapshot(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            if (fromDate.HasValue && toDate.HasValue && fromDate.Value.Date > toDate.Value.Date)
                throw new ArgumentException("Từ ngày không được lớn hơn đến ngày.");

            UserSession session = AuthorizationGuard.Demand(Function, "VIEW");
            AuthorizationGuard.DemandScope(Function, "SITE", site, site);

            var allowedAreas = Areas.Where(a => session.HasDataScope(Function, "AREA", a, site)).ToList();
            if (allowedAreas.Count == 0)
                throw new UnauthorizedAccessException("Bạn chưa được cấp phạm vi Area (PART / WIP / FG) để xem kiểm kê tại Site " + site + ".");

            // Tài khoản bị giới hạn theo kho: chỉ thấy đợt thuộc kho được cấp; đợt toàn Area (WarehouseId NULL) bị ẩn (khớp màn Kiểm kê).
            bool restrictByWarehouse = session.DataScopes.Any(scope =>
                string.Equals(scope.FunctionCode, Function, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(scope.ScopeType, "WAREHOUSE", StringComparison.OrdinalIgnoreCase));
            var warehouseIds = new List<int>();
            if (restrictByWarehouse)
            {
                ScopeValueSet warehouses = session.ResolveScopeValues(Function, "WAREHOUSE", site);
                if (warehouses.Unrestricted) restrictByWarehouse = false;
                else
                    foreach (string value in warehouses.Values)
                    {
                        int id;
                        if (int.TryParse(value, out id)) warehouseIds.Add(id);
                    }
            }

            DataTable grid = _repository.GetDocuments(site, allowedAreas, warehouseIds, restrictByWarehouse, fromDate, toDate) ?? new DataTable();
            var reviewerAreas = new HashSet<string>(allowedAreas.Where(a =>
                session.HasPermission(StockAdjust, "APPROVE") && session.HasDataScope(StockAdjust, "AREA", a, site)), StringComparer.OrdinalIgnoreCase);
            Decorate(grid, reviewerAreas);
            return new StocktakeFlowSnapshot { Grid = grid };
        }

        /// <summary>Thêm cột dẫn xuất (chặng, trạng thái tiếng Việt, tiến độ, cảnh báo) và che số lệch với người không có quyền duyệt.</summary>
        internal static void Decorate(DataTable grid, ISet<string> reviewerAreas)
        {
            foreach (string name in new[] { "StageCode", "StageText", "StatusText", "AreaText", "FrozenText", "WarnText", "AgeText" })
                if (!grid.Columns.Contains(name)) grid.Columns.Add(name, typeof(string));
            foreach (string name in new[] { "IsOpen", "HasWarning", "CanSeeVariance" })
                if (!grid.Columns.Contains(name)) grid.Columns.Add(name, typeof(bool));
            if (!grid.Columns.Contains("ProgressPct")) grid.Columns.Add("ProgressPct", typeof(decimal));

            DateTime now = DateTime.UtcNow;
            foreach (DataRow row in grid.Rows)
            {
                string status = Text(row, "Status");
                string area = Text(row, "AreaCode");
                bool frozen = Bool(row, "IsFrozen");
                bool requireFreeze = !row.Table.Columns.Contains("RequireFreeze") || row.IsNull("RequireFreeze") || Bool(row, "RequireFreeze");
                int lines = Int(row, "LineCount");
                int counted = Int(row, "CountedLineCount");
                int recount = Int(row, "RecountRequiredLineCount");
                bool canSee = reviewerAreas != null && reviewerAreas.Contains(area);

                string stage = Stage(status, frozen, requireFreeze);
                row["StageCode"] = stage;
                row["StageText"] = StocktakeStage.Name(stage);
                row["StatusText"] = StatusName(status);
                row["AreaText"] = area;
                row["FrozenText"] = frozen ? "Kho đang đóng" : (requireFreeze ? "Kho chưa đóng" : "Không bắt buộc đóng");
                row["IsOpen"] = status == "COUNTING" || status == "REJECTED" || status == "SUBMITTED" || status == "APPROVED";
                row["ProgressPct"] = lines == 0 ? 0m : Math.Round(counted * 100m / lines, 1);
                row["CanSeeVariance"] = canSee;

                var warnings = new List<string>();
                if (stage == StocktakeStage.Freeze) warnings.Add("Chưa đóng kho: người có quyền đóng kho phải đóng trước khi đếm");
                if (status == "REJECTED") warnings.Add("Bị từ chối: đếm lại theo lý do từ chối");
                if (recount > 0 && (status == "COUNTING" || status == "REJECTED" || status == "SUBMITTED")) warnings.Add(recount + " dòng cần đếm lại");
                if (stage == StocktakeStage.Post) warnings.Add("Đã ghi sổ nhưng kho còn đóng: cần mở kho");
                if (canSee)
                {
                    int drift = Int(row, "DriftLineCount");
                    int missing = Int(row, "ReasonMissingLineCount");
                    if (drift > 0 && (status == "COUNTING" || status == "REJECTED")) warnings.Add(drift + " dòng drift: Đồng bộ lại tồn rồi đếm lại");
                    if (missing > 0 && (status == "SUBMITTED" || status == "COUNTING")) warnings.Add(missing + " dòng thiếu lý do lệch");
                }
                else
                {
                    // Đếm mù: người không duyệt không được thấy số dòng lệch / drift / thiếu lý do.
                    foreach (string hidden in new[] { "VarianceLineCount", "DriftLineCount", "ReasonMissingLineCount" })
                        if (grid.Columns.Contains(hidden)) row[hidden] = DBNull.Value;
                }
                row["WarnText"] = string.Join(" · ", warnings);
                row["HasWarning"] = warnings.Count > 0;

                DateTime created;
                if (grid.Columns.Contains("CreatedAtUtc") && !row.IsNull("CreatedAtUtc") && DateTime.TryParse(Convert.ToString(row["CreatedAtUtc"]), out created))
                {
                    TimeSpan age = now - DateTime.SpecifyKind(created, DateTimeKind.Utc);
                    row["AgeText"] = age.TotalHours < 48 ? Math.Max(0, (int)age.TotalHours) + " giờ" : (int)age.TotalDays + " ngày";
                }
            }
        }

        internal static string Stage(string status, bool frozen, bool requireFreeze)
        {
            switch (status)
            {
                case "COUNTING":
                    return requireFreeze && !frozen ? StocktakeStage.Freeze : StocktakeStage.Count;
                case "REJECTED":
                    return StocktakeStage.Count;
                case "SUBMITTED":
                case "APPROVED":
                    return StocktakeStage.Review;
                case "POSTED":
                    return frozen ? StocktakeStage.Post : StocktakeStage.Done;
                default:
                    return StocktakeStage.Done;   // CANCELLED
            }
        }

        internal static string StatusName(string status)
        {
            switch (status)
            {
                case "COUNTING": return "Đang đếm";
                case "REJECTED": return "Bị từ chối";
                case "SUBMITTED": return "Chờ duyệt";
                case "APPROVED": return "Đã duyệt";
                case "POSTED": return "Đã ghi sổ";
                case "CANCELLED": return "Đã huỷ";
                default: return status;
            }
        }

        private static string Text(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private static bool Bool(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) && Convert.ToBoolean(row[column]);
        }

        private static int Int(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToInt32(row[column]) : 0;
        }
    }

    /// <summary>
    /// Đọc danh sách đợt kiểm kê từ MES.FVN_StocktakeHeader + dòng (MES.vw_FVN_StocktakeLineControl / LineDrift của migration 206 / 205), chính sách hiệu lực
    /// và số dòng drift / ngoài snapshot, theo cùng định nghĩa số liệu với MES.vw_FVN_StocktakeSummary. Chỉ SELECT; Area / kho lọc bằng tham số (không ghép chuỗi người dùng).
    /// </summary>
    public sealed class StocktakeFlowRepository : IStocktakeFlowRepository
    {
        private readonly string _connectionString;

        public StocktakeFlowRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetDocuments(string siteCode, IList<string> areas, IList<int> warehouseIds, bool restrictByWarehouse, DateTime? fromDate, DateTime? toDate)
        {
            if (areas == null || areas.Count == 0) throw new ArgumentException("Cần ít nhất một Area.");

            // Truy vấn dưới đây dùng cột / hàm của migration 206 (IsFrozen, FrozenAtUtc, FrozenBy, RecountRequiredLineCount, fn_FVN_StocktakePolicy...).
            // CSDL chưa cài 206 thì báo rõ phải cài gì thay vì để SqlException "Invalid column name 'IsFrozen'" nổ ra.
            string schemaReason;
            if (!new PCTP.Modules.KhoCore.Repositories.MesStocktakeRepository(_connectionString).IsSchemaReady(out schemaReason))
                throw new InvalidOperationException(schemaReason);

            var table = new DataTable("StocktakeFlow");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand { Connection = cn, CommandTimeout = 90 })
            {
                var areaNames = new List<string>();
                for (int i = 0; i < areas.Count; i++)
                {
                    string name = "@a" + i;
                    areaNames.Add(name);
                    cmd.Parameters.Add(name, SqlDbType.VarChar, 8).Value = areas[i];
                }
                string warehouseFilter = string.Empty;
                if (restrictByWarehouse)
                {
                    if (warehouseIds == null || warehouseIds.Count == 0) warehouseFilter = " AND 1=0";
                    else
                    {
                        var names = new List<string>();
                        for (int i = 0; i < warehouseIds.Count; i++)
                        {
                            string name = "@w" + i;
                            names.Add(name);
                            cmd.Parameters.Add(name, SqlDbType.Int).Value = warehouseIds[i];
                        }
                        warehouseFilter = " AND h.WarehouseId IN (" + string.Join(",", names) + ")";
                    }
                }
                cmd.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@from", SqlDbType.Date).Value = (object)fromDate?.Date ?? DBNull.Value;
                cmd.Parameters.Add("@to", SqlDbType.Date).Value = (object)toDate?.Date ?? DBNull.Value;
                // Đợt đang mở hoặc kho còn đóng luôn hiện, không phụ thuộc khoảng ngày; đợt đã đóng chỉ hiện trong khoảng ngày (theo ngày tạo, UTC).
                // Đi từ HEADER (lọc Site / Area / kho / trạng thái / ngày trước) rồi mới gộp dòng của đúng các đợt đó. Không dùng MES.vw_FVN_StocktakeSummary:
                // view đó GROUP BY toàn bộ lịch sử của Site (IsFrozen là cột gộp nên điều kiện lọc không đẩy xuống được) và quét mọi dòng của mọi đợt cũ.
                // Cùng định nghĩa số liệu với view (migration 206): đã đếm, chưa đếm, dòng lệch, cần đếm lại, thiếu lý do, IsFrozen.
                cmd.CommandText = @"
SELECT h.StocktakeId,h.StocktakeNo,h.SiteCode,h.AreaCode,h.WarehouseId,w.Name AS WarehouseName,h.Status,h.CreatedAtUtc,h.CreatedBy,
 h.SubmittedAtUtc,h.SubmittedBy,h.ApprovedAtUtc,h.ApprovedBy,h.PostedAtUtc,
 ISNULL(a.LineCount,0) AS LineCount,ISNULL(a.CountedLineCount,0) AS CountedLineCount,ISNULL(a.PendingLineCount,0) AS PendingLineCount,
 ISNULL(a.VarianceLineCount,0) AS VarianceLineCount,
 CAST(CASE WHEN fz.FreezeId IS NULL THEN 0 ELSE 1 END AS bit) AS IsFrozen,fz.FrozenAtUtc,fz.FrozenBy,
 ISNULL(a.RecountRequiredLineCount,0) AS RecountRequiredLineCount,ISNULL(a.ReasonMissingLineCount,0) AS ReasonMissingLineCount,
 CAST(p.RequireFreeze AS bit) AS RequireFreeze,
 ISNULL(a.DriftLineCount,0) AS DriftLineCount,ISNULL(a.UnexpectedLineCount,0) AS UnexpectedLineCount
FROM MES.FVN_StocktakeHeader h
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=h.SiteCode AND w.WarehouseId=h.WarehouseId
LEFT JOIN MES.FVN_StocktakeFreeze fz ON fz.StocktakeId=h.StocktakeId AND fz.UnfrozenAtUtc IS NULL
CROSS APPLY MES.fn_FVN_StocktakePolicy(h.SiteCode,h.AreaCode) p
OUTER APPLY
(
 SELECT COUNT(*) AS LineCount,
  SUM(CASE WHEN l.CountedQty IS NOT NULL THEN 1 ELSE 0 END) AS CountedLineCount,
  SUM(CASE WHEN l.CountedQty IS NULL THEN 1 ELSE 0 END) AS PendingLineCount,
  SUM(CASE WHEN l.CountedQty IS NOT NULL AND l.VarianceQty<>0 THEN 1 ELSE 0 END) AS VarianceLineCount,
  SUM(CASE WHEN c.RecountRequired=1 THEN 1 ELSE 0 END) AS RecountRequiredLineCount,
  SUM(CASE WHEN c.ReasonMissing=1 THEN 1 ELSE 0 END) AS ReasonMissingLineCount,
  SUM(CASE WHEN l.IsUnexpected=1 THEN 1 ELSE 0 END) AS UnexpectedLineCount,
  SUM(CASE WHEN l.InventoryTransactionId IS NULL AND d.DriftQty<>0 THEN 1 ELSE 0 END) AS DriftLineCount
 FROM MES.FVN_StocktakeLine l
 LEFT JOIN MES.vw_FVN_StocktakeLineControl c ON c.StocktakeLineId=l.StocktakeLineId
 LEFT JOIN MES.vw_FVN_StocktakeLineDrift d ON d.StocktakeLineId=l.StocktakeLineId
 WHERE l.StocktakeId=h.StocktakeId
) a
WHERE h.SiteCode=@site AND h.AreaCode IN (" + string.Join(",", areaNames) + ")" + warehouseFilter + @"
 AND (h.Status IN ('COUNTING','REJECTED','SUBMITTED','APPROVED') OR fz.FreezeId IS NOT NULL
      OR ((@from IS NULL OR h.CreatedAtUtc>=@from) AND (@to IS NULL OR h.CreatedAtUtc<DATEADD(DAY,1,CAST(@to AS datetime2)))))
ORDER BY CASE WHEN h.Status IN ('COUNTING','REJECTED','SUBMITTED','APPROVED') THEN 0 ELSE 1 END,h.CreatedAtUtc DESC,h.StocktakeId DESC;";
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
            }
            return table;
        }
    }

    public static class MesStocktakeFlowComposition
    {
        public static IStocktakeFlowService Create()
        {
            return new StocktakeFlowService(new StocktakeFlowRepository());
        }
    }
}
