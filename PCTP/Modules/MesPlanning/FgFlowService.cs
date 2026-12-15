using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Kết quả một lần nạp "Dòng chảy kho thành phẩm": lưới sự kiện theo chặng + số liệu tổng hợp cho 6 thẻ.</summary>
    public sealed class FgFlowSnapshot
    {
        public DataTable Grid { get; set; }
        public DataRow Summary { get; set; }

        /// <summary>Cảnh báo khi không đọc được (đủ) đơn giao từ IFS; lưới vẫn hiển thị phần còn lại.</summary>
        public string OrderWarning { get; set; }
    }

    public interface IFgFlowRepository
    {
        DataTable GetGrid(string siteCode, DateTime? fromDate, DateTime? toDate);
        DataTable GetSummary(string siteCode, DateTime? fromDate, DateTime? toDate);

        /// <summary>Khách hàng IFS mà Site này đã khai báo và đang dùng (MES.FVN_CustomerMap theo Site, migration 092).</summary>
        DataTable GetCustomers(string siteCode);
    }

    public interface IFgFlowService
    {
        FgFlowSnapshot GetSnapshot(string siteCode, DateTime? fromDate, DateTime? toDate);

        /// <summary>Danh sách khách hàng của Site cho bộ lọc: cột CustomerNo, DisplayName, DisplayText ("mã - tên"). Chỉ đọc; cần quyền xem tại Site.</summary>
        DataTable GetCustomers(string siteCode);
    }

    /// <summary>Gọi MES.usp_FVN_FgFlow_Grid / _Summary (migration 088). Chỉ đọc.</summary>
    public sealed class FgFlowRepository : IFgFlowRepository
    {
        /// <summary>Giờ bắt đầu ngày nghiệp vụ (ca đêm sau 00:00 thuộc ngày trước). Mặc định 6; chỉnh bằng appSettings "FgFlowDayStartHour".</summary>
        public const byte DefaultDayStartHour = 6;
        private readonly string _connectionString;
        private readonly byte _dayStartHour;

        public FgFlowRepository(string connectionString = null, byte? dayStartHour = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            _dayStartHour = dayStartHour ?? ReadDayStartHour();
        }

        public static byte ReadDayStartHour()
        {
            byte hour;
            return byte.TryParse(ConfigurationManager.AppSettings["FgFlowDayStartHour"], out hour) && hour <= 23
                ? hour : DefaultDayStartHour;
        }

        public DataTable GetGrid(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            return Run("MES.usp_FVN_FgFlow_Grid", siteCode, fromDate, toDate);
        }

        public DataTable GetSummary(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            return Run("MES.usp_FVN_FgFlow_Summary", siteCode, fromDate, toDate);
        }

        public DataTable GetCustomers(string siteCode)
        {
            // Khách hàng IFS đã khai báo trong map CỦA SITE và đang dùng (migration 092); mã đã map nhưng không còn trong IFS vẫn hiện để không mất bộ lọc.
            const string sql = "SELECT CustomerNo, DisplayName, ExistsInIfs, HasDeliveryProfile FROM MES.vFVN_CustomerSetup WHERE SiteCode = @SiteCode AND MapIsActive = 1 ORDER BY CustomerNo";
            using (var cn = new SqlConnection(_connectionString))
            using (var adapter = new SqlDataAdapter(sql, cn))
            {
                adapter.SelectCommand.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (siteCode ?? string.Empty).Trim();
                var table = new DataTable();
                adapter.Fill(table);
                return table;
            }
        }

        private DataTable Run(string procedure, string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@FromDate", SqlDbType.Date).Value = (object)fromDate?.Date ?? DBNull.Value;
                cmd.Parameters.Add("@ToDate", SqlDbType.Date).Value = (object)toDate?.Date ?? DBNull.Value;
                cmd.Parameters.Add("@DayStartHour", SqlDbType.TinyInt).Value = _dayStartHour;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }
    }

    /// <summary>
    /// Ranh giới chỉ đọc của "Quản lý luồng dữ liệu kho TP" và "MES CONTROL TOWER - Dòng chảy kho thành phẩm".
    /// Cần SHIPPING.FG_TOWER / VIEW (quyền chỉ-xem riêng, migration 087) và phạm vi dữ liệu theo Site.
    /// Không có thao tác ghi: các nút XUẤT GIAO / IN TEM của form gọi lại thao tác giao hàng hiện có,
    /// tự kiểm quyền SHIPPING.DISPATCH ở đó.
    /// </summary>
    public sealed class FgFlowService : IFgFlowService
    {
        public const string Function = "SHIPPING.FG_TOWER";
        private readonly IFgFlowRepository _repository;
        private readonly IFgIfsOrderSource _ifsOrders;

        /// <param name="ifsOrders">Nguồn đọc ngầm đơn giao IFS theo khoảng ngày; null = chỉ dùng dữ liệu của proc.</param>
        public FgFlowService(IFgFlowRepository repository, IFgIfsOrderSource ifsOrders = null)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
            _ifsOrders = ifsOrders;
        }

        public FgFlowSnapshot GetSnapshot(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            if (fromDate.HasValue && toDate.HasValue && fromDate.Value.Date > toDate.Value.Date)
                throw new ArgumentException("Từ ngày không được lớn hơn đến ngày.");

            AuthorizationGuard.Demand(Function, "VIEW");
            AuthorizationGuard.DemandScope(Function, "SITE", site, site);

            DataTable grid = _repository.GetGrid(site, fromDate, toDate);
            DataTable summary = _repository.GetSummary(site, fromDate, toDate);

            // Nạp ngầm đơn giao IFS cho cả khoảng ngày (không phụ thuộc phiên / snapshot / ai đó mở màn giao hàng).
            string orderWarning = null;
            if (_ifsOrders != null)
            {
                byte dayStart = FgFlowRepository.ReadDayStartHour();
                DateTime bizToday = DateTime.Now.AddHours(-dayStart).Date;
                DateTime from = (fromDate ?? bizToday).Date;
                DateTime to = (toDate ?? from).Date;
                try
                {
                    FgIfsOrderResult ifs = _ifsOrders.Load(site, from, to);
                    grid = FgFlowIfsOrderMerger.Merge(grid, ifs, site, DateTime.Now, dayStart);
                    orderWarning = ifs.Warning;
                }
                catch (Exception ex)
                {
                    orderWarning = "Chưa nạp được đơn IFS: " + ex.GetBaseException().Message;
                }
            }
            return new FgFlowSnapshot
            {
                Grid = grid,
                Summary = summary != null && summary.Rows.Count > 0 ? summary.Rows[0] : null,
                OrderWarning = orderWarning
            };
        }

        public DataTable GetCustomers(string siteCode)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            DataTable source = _repository.GetCustomers(site) ?? new DataTable();
            var result = new DataTable("Customers");
            result.Columns.Add("CustomerNo", typeof(string));
            result.Columns.Add("DisplayName", typeof(string));
            result.Columns.Add("DisplayText", typeof(string));
            foreach (DataRow row in source.Rows)
            {
                string no = Convert.ToString(row["CustomerNo"]).Trim();
                string name = row.Table.Columns.Contains("DisplayName") && !row.IsNull("DisplayName")
                    ? Convert.ToString(row["DisplayName"]).Trim() : string.Empty;
                if (no.Length == 0) continue;
                result.Rows.Add(no, name, name.Length == 0 ? no : no + " - " + name);
            }
            return result;
        }
    }

    /// <summary>
    /// Khóa phiếu giao = Site | ngày giao (yyyyMMdd) | giờ giao | PO_NO | PO_ITEM. Phải khớp từng ký tự với
    /// dbo.FVN_fn_DeliveryKey và dbo.FVN_sys_WorkflowKeyDefinition (PHIEU_GIAO).
    /// Chỉ dùng cho đơn/phiếu giao; hàng chờ giao không gắn đơn nên không mang khóa này.
    /// </summary>
    public static class DeliveryKey
    {
        public static string Build(string siteCode, DateTime? deliveryDate, string deliveryTime, string poNo, string poItem)
        {
            return Part(siteCode) + "|" + (deliveryDate.HasValue ? deliveryDate.Value.ToString("yyyyMMdd") : string.Empty)
                + "|" + Part(deliveryTime) + "|" + Part(poNo) + "|" + Part(poItem);
        }

        private static string Part(string value)
        {
            return (value ?? string.Empty).Trim();
        }
    }

    public static class MesFgFlowComposition
    {
        public static IFgFlowService Create()
        {
            return new FgFlowService(new FgFlowRepository(), new FgIfsOrderSource());
        }
    }
}
