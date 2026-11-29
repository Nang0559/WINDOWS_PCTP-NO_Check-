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
    }

    public interface IFgFlowRepository
    {
        DataTable GetGrid(string siteCode, DateTime? fromDate, DateTime? toDate);
        DataTable GetSummary(string siteCode, DateTime? fromDate, DateTime? toDate);
    }

    public interface IFgFlowService
    {
        FgFlowSnapshot GetSnapshot(string siteCode, DateTime? fromDate, DateTime? toDate);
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

        private static byte ReadDayStartHour()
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

        public FgFlowService(IFgFlowRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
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
            return new FgFlowSnapshot
            {
                Grid = grid,
                Summary = summary != null && summary.Rows.Count > 0 ? summary.Rows[0] : null
            };
        }
    }

    /// <summary>
    /// Khóa phiếu giao = Site | ngày giao (yyyyMMdd) | giờ giao | PO_NO | PO_ITEM. Phải khớp từng ký tự với
    /// dbo.FVN_fn_DeliveryKey và dbo.FVN_sys_WorkflowKeyDefinition (PHIEU_GIAO / HANG_CHO_GIAO).
    /// Code đưa hàng vào FVN_HangChoGiao dùng hàm này để ghi cột DeliveryKey.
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
            return new FgFlowService(new FgFlowRepository());
        }
    }
}
