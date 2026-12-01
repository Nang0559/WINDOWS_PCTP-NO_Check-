using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.IfsSync
{
    /// <summary>Kết quả (hoặc kết quả chạy thử) của MES.usp_FVN_ProductionLotItemId_ImportBravo.</summary>
    public sealed class ProductionLotItemIdImportResult
    {
        public int TotalParts { get; set; }
        public int InsertRows { get; set; }
        public int UnchangedRows { get; set; }
        public int SkippedRows { get; set; }
        public bool DryRun { get; set; }
        /// <summary>Các mã nhà máy không tự gán được, kèm lý do (không đoán).</summary>
        public DataTable Skipped { get; set; }
    }

    /// <summary>
    /// ItemId5 (5 số của LOT sản xuất 20 ký tự: YYMMDD + ItemId5 + Shift2 + Line3 + Machine4) theo Site + Inventory Part.
    /// Nguồn chuẩn là Bravo B20Item.Id (đã nằm sẵn trong LOT của StockTP / SlotLot). Ghi qua MES.usp_FVN_ProductionLotItemCodeMap_Save
    /// (migration 120) và MES.usp_FVN_ProductionLotItemId_ImportBravo (migration 121; so khớp cả mã nhà máy / mã bán / mã khách từ migration 122). Permission: MES.IFS_MAP_CENTER (VIEW / EDIT theo Site).
    /// </summary>
    public sealed class ProductionLotItemIdRepository
    {
        private readonly string _connectionString;

        public ProductionLotItemIdRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        /// <summary>Số liệu thẻ "11 ITEM ID LOT" cho trung tâm Map IFS (cùng cột với MES.vw_FVN_IfsSalesMapHub).</summary>
        public DataTable GetHub(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc
FROM MES.vw_FVN_ProductionLotItemIdMapHub
WHERE SiteCode = @SiteCode
ORDER BY StageOrder;", site);
        }

        public DataTable GetStatus(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, PartNo, Description, CatalogNo, CatalogCount, CustomerCount, CustomerPartNos,
       LegacyItemId5, StockLotItemId5, StockLotItemIdCount,
       MapStatus, Reason, ModifiedBy, ModifiedAtUtc
FROM MES.vw_FVN_ProductionLotItemIdStatus
WHERE SiteCode = @SiteCode
ORDER BY CASE MapStatus WHEN 'OK' THEN 1 ELSE 0 END, PartNo;", site);
        }

        public void Save(string siteCode, string partNo, string itemId5, string reason)
        {
            string site = RequireSite(siteCode);
            var grant = AuthorizationGuard.DemandActionAndScope(
                IfsMapCenterRepository.HubFunctionCode, "EDIT", "SITE", site, site);
            if (string.IsNullOrWhiteSpace(partNo)) throw new ArgumentException("Inventory PartNo là bắt buộc.", "partNo");
            string id5 = (itemId5 ?? string.Empty).Trim();
            if (id5.Length != 5 || id5.Trim('0', '1', '2', '3', '4', '5', '6', '7', '8', '9').Length != 0)
                throw new InvalidOperationException("ItemId5 phải đúng 5 chữ số (kể cả số 0 đứng đầu).");
            if (string.IsNullOrWhiteSpace(reason))
                throw new InvalidOperationException("Cần ghi lý do / nguồn của ItemId5 (vd: Bravo B20Item.Id).");

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionLotItemCodeMap_Save", cn)
            {
                CommandType = CommandType.StoredProcedure,
                CommandTimeout = 60
            })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo.Trim();
                cmd.Parameters.Add("@LegacyItemId5", SqlDbType.VarChar, 5).Value = id5;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value = reason.Trim();
                cmd.Parameters.Add("@UserName", SqlDbType.NVarChar, 100).Value = grant.ActorCode;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        /// <summary>
        /// Lấy Bravo B20Item.Id cho các mã nhà máy của Site (database Bravo lấy từ appSettings "BravoDatabase", mặc định B7R2_FCC).
        /// dryRun = true chỉ báo cáo; dryRun = false cần quyền EDIT theo Site và chỉ ghi các mã không mơ hồ.
        /// </summary>
        public ProductionLotItemIdImportResult ImportBravo(string siteCode, bool dryRun)
        {
            string site = RequireSite(siteCode);
            string actor;
            if (dryRun)
            {
                AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
                actor = AuthorizationGuard.ActorCode;
            }
            else
            {
                actor = AuthorizationGuard.DemandActionAndScope(
                    IfsMapCenterRepository.HubFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            }
            string database = ConfigurationManager.AppSettings["BravoDatabase"];
            if (string.IsNullOrWhiteSpace(database)) database = "B7R2_FCC";

            var data = new DataSet();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionLotItemId_ImportBravo", cn)
            {
                CommandType = CommandType.StoredProcedure,
                CommandTimeout = 180
            })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@BravoDatabase", SqlDbType.NVarChar, 128).Value = database.Trim();
                cmd.Parameters.Add("@DryRun", SqlDbType.Bit).Value = dryRun;
                try { new SqlDataAdapter(cmd).Fill(data); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
            if (data.Tables.Count < 1 || data.Tables[0].Rows.Count == 0)
                throw new InvalidOperationException("Thủ tục lấy Item ID từ Bravo không trả kết quả.");
            DataRow s = data.Tables[0].Rows[0];
            return new ProductionLotItemIdImportResult
            {
                TotalParts = Convert.ToInt32(s["TotalParts"]),
                InsertRows = Convert.ToInt32(s["InsertRows"]),
                UnchangedRows = Convert.ToInt32(s["UnchangedRows"]),
                SkippedRows = Convert.ToInt32(s["SkippedRows"]),
                DryRun = Convert.ToBoolean(s["DryRun"]),
                Skipped = data.Tables.Count > 1 ? data.Tables[1] : new DataTable()
            };
        }

        /// <summary>
        /// Bảng so sánh (chỉ đọc, migration 124): mỗi mã nhà máy khớp B20Item.Id nào theo mã nhà máy / mã bán / mã khách.
        /// partNo = null thì lấy mọi mã của Site. Không ghi dữ liệu.
        /// </summary>
        public DataTable CompareWithBravo(string siteCode, string partNo)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
            string database = ConfigurationManager.AppSettings["BravoDatabase"];
            if (string.IsNullOrWhiteSpace(database)) database = "B7R2_FCC";

            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionLotItemId_BravoCompare", cn)
            {
                CommandType = CommandType.StoredProcedure,
                CommandTimeout = 180
            })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@BravoDatabase", SqlDbType.NVarChar, 128).Value = database.Trim();
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value =
                    string.IsNullOrWhiteSpace(partNo) ? (object)DBNull.Value : partNo.Trim();
                try { new SqlDataAdapter(cmd).Fill(table); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
            return table;
        }

        private DataTable Query(string sql, string site)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                new SqlDataAdapter(cmd).Fill(table);
            }
            return table;
        }

        private static string RequireSite(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            return siteCode.Trim().ToUpperInvariant();
        }
    }
}
