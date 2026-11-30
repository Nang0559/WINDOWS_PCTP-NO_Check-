using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.IfsSync
{
    public interface IIfsMapCenterRepository
    {
        /// <summary>Một dòng mỗi công đoạn (SITE, WORK_CENTER, PRODUCTION_LINE, WAREHOUSE, LOCATION, SLOT): Total / Mapped / Pending của Site.</summary>
        DataTable GetHub(string siteCode);

        /// <summary>Kho PCTP (dbo.FVN_Warehouse) và Kho IFS chưa có Kho PCTP, kèm MapStatus MAPPED / NO_IFS_MAP / IFS_ONLY / IFS_INACTIVE.</summary>
        DataTable GetWarehouseMap(string siteCode);

        /// <summary>Kho IFS đang hoạt động của Site (để chọn khi map).</summary>
        DataTable GetIfsWarehouses(string siteCode);

        /// <summary>Map một Kho PCTP sang Kho IFS; ifsWarehouseCode rỗng = gỡ map. Đổi / gỡ Kho IFS làm Location của Kho (nếu không còn thuộc Kho IFS mới) bị bỏ.</summary>
        void MapWarehouse(string siteCode, int warehouseId, string ifsWarehouseCode);

        /// <summary>Location IFS đang hoạt động thuộc đúng một Kho IFS (IFS chỉ có Kho + Location, không có Rack / Slot).</summary>
        DataTable GetIfsLocations(string siteCode, string ifsWarehouseCode);

        /// <summary>Chọn Location IFS cho một Kho PCTP (mọi Slot của Kho kế thừa); locationNo rỗng = bỏ Location của Kho.</summary>
        void SetWarehouseLocation(string siteCode, int warehouseId, string locationNo);

        /// <summary>Đồng bộ lại Location của Kho xuống các Slot (Kho đã có Location); warehouseId null = mọi Kho của Site. Trả về số Slot đã đồng bộ.</summary>
        int SyncSlotLocations(string siteCode, int? warehouseId);

        /// <summary>Xem trước (preview = true) hoặc tạo Kho PCTP từ Kho IFS; ifsWarehouseCode rỗng = mọi Kho IFS chưa có Kho PCTP.</summary>
        DataTable CreateWarehousesFromIfs(string siteCode, string ifsWarehouseCode, bool preview);

        /// <summary>Công đoạn DÙNG CHUNG toàn công ty (SUPPLIER, CUSTOMER) - không thuộc Site: Total / Mapped / Pending (migration 090).</summary>
        DataTable GetMasterHub();

        /// <summary>Công đoạn THEO SITE của Sales Part / Sales Part Cross Reference (SALES_PART, SALES_PART_CROSS_REF): Total / Mapped / Pending (migration 099).</summary>
        DataTable GetSalesHub(string siteCode);

        /// <summary>Mọi Sales Part của Site kèm CheckStatus (MES.vw_FVN_SalesPartStatus, migration 097).</summary>
        DataTable GetSalesPartStatus(string siteCode);

        /// <summary>Mọi cross reference còn hiệu lực của Site kèm ResolveStatus (MES.vw_FVN_CustomerPartResolve, migration 097).</summary>
        DataTable GetCustomerPartResolve(string siteCode);

        /// <summary>Đối chiếu bảng cũ tbl_QR_ComparePart với IFS (MES.vw_FVN_ComparePartReconcile, migration 098); gồm dòng chỉ có ở bảng cũ.</summary>
        DataTable GetComparePartReconcile(string siteCode);

        /// <summary>Mọi khách hàng IFS kèm trạng thái map PCTP CỦA SITE này (MES.vFVN_CustomerSetup, migration 092). Cần quyền xem tại Site.</summary>
        DataTable GetCustomerSetup(string siteCode);

        /// <summary>Khai báo / đổi / ngưng map một khách hàng IFS cho MỘT Site (MES.usp_FVN_CustomerMap_Save). configKey rỗng = chưa có delivery profile.</summary>
        void SaveCustomerMap(string siteCode, string customerNo, string configKey, string shortName, bool isActive);
    }

    /// <summary>
    /// Trung tâm đồng bộ &amp; map IFS: đọc MES.vw_FVN_IfsMapHub / MES.vw_FVN_WarehouseIfsMapStatus (migration 085) và ghi map Kho qua
    /// MES.usp_FVN_Warehouse_MapIfs / _CreateFromIfs / _SetLocation / _SyncSlotLocations (086). Xem hub: MES.IFS_MAP_CENTER (VIEW). Map Kho: WAREHOUSE.WAREHOUSE_IFS_MAP (VIEW / EDIT theo Site).
    /// </summary>
    public sealed class IfsMapCenterRepository : IIfsMapCenterRepository
    {
        public const string HubFunctionCode = "MES.IFS_MAP_CENTER";
        public const string WarehouseMapFunctionCode = "WAREHOUSE.WAREHOUSE_IFS_MAP";

        private readonly string _connectionString;

        public IfsMapCenterRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetHub(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc
FROM MES.vw_FVN_IfsMapHub
WHERE SiteCode = @SiteCode
ORDER BY StageOrder;", site);
        }

        public DataTable GetWarehouseMap(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(WarehouseMapFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, WarehouseId, WarehouseName, IfsWarehouseCode, IfsDescription, RackCount, SlotCount, IfsLocationCount, MapStatus,
       IfsLocationNo, IfsLocationDescription, LocationMapStatus, SlotLocationCount
FROM MES.vw_FVN_WarehouseIfsMapStatus
WHERE SiteCode = @SiteCode
ORDER BY CASE MapStatus WHEN 'NO_IFS_MAP' THEN 0 WHEN 'IFS_ONLY' THEN 1 WHEN 'IFS_INACTIVE' THEN 2 ELSE 3 END, WarehouseName, IfsWarehouseCode;", site);
        }

        public DataTable GetIfsWarehouses(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(WarehouseMapFunctionCode, "SITE", site, site);
            return Query(@"
SELECT WarehouseCode, Description
FROM MES.FVN_IfsWarehouse
WHERE SiteCode = @SiteCode AND IsActive = 1
ORDER BY WarehouseCode;", site);
        }

        public DataTable GetIfsLocations(string siteCode, string ifsWarehouseCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(WarehouseMapFunctionCode, "SITE", site, site);
            if (string.IsNullOrWhiteSpace(ifsWarehouseCode)) throw new ArgumentException("Kho IFS là bắt buộc.", "ifsWarehouseCode");
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT LocationNo, LocationGroupCode, LocationType, Description
FROM MES.FVN_IfsInventoryLocation
WHERE SiteCode = @SiteCode AND WarehouseCode = @WarehouseCode AND IsActive = 1
ORDER BY LocationNo;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseCode", SqlDbType.NVarChar, 60).Value = ifsWarehouseCode.Trim();
                new SqlDataAdapter(cmd).Fill(table);
            }
            return table;
        }

        public void SetWarehouseLocation(string siteCode, int warehouseId, string locationNo)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(WarehouseMapFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Warehouse_SetLocation", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = warehouseId;
                cmd.Parameters.Add("@LocationNo", SqlDbType.NVarChar, 100).Value =
                    string.IsNullOrWhiteSpace(locationNo) ? (object)DBNull.Value : locationNo.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        public int SyncSlotLocations(string siteCode, int? warehouseId)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(WarehouseMapFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Warehouse_SyncSlotLocations", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = warehouseId.HasValue ? (object)warehouseId.Value : DBNull.Value;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                try { return Convert.ToInt32(cmd.ExecuteScalar() ?? 0); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        public void MapWarehouse(string siteCode, int warehouseId, string ifsWarehouseCode)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(WarehouseMapFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Warehouse_MapIfs", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = warehouseId;
                cmd.Parameters.Add("@IfsWarehouseCode", SqlDbType.NVarChar, 60).Value =
                    string.IsNullOrWhiteSpace(ifsWarehouseCode) ? (object)DBNull.Value : ifsWarehouseCode.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        public DataTable CreateWarehousesFromIfs(string siteCode, string ifsWarehouseCode, bool preview)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(WarehouseMapFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Warehouse_CreateFromIfs", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@IfsWarehouseCode", SqlDbType.NVarChar, 60).Value =
                    string.IsNullOrWhiteSpace(ifsWarehouseCode) ? (object)DBNull.Value : ifsWarehouseCode.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Preview", SqlDbType.Bit).Value = preview;
                var table = new DataTable();
                try { new SqlDataAdapter(cmd).Fill(table); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
                return table;
            }
        }

        private static string RequireSite(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            return siteCode.Trim().ToUpperInvariant();
        }

        public DataTable GetMasterHub()
        {
            AuthorizationGuard.Demand(HubFunctionCode, "VIEW");
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc
FROM MES.vw_FVN_IfsMasterMapHub
ORDER BY StageOrder;", cn) { CommandTimeout = 60 })
            {
                new SqlDataAdapter(cmd).Fill(table);
            }
            return table;
        }

        public DataTable GetSalesHub(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc
FROM MES.vw_FVN_IfsSalesMapHub
WHERE SiteCode = @SiteCode
ORDER BY StageOrder;", site);
        }

        public DataTable GetSalesPartStatus(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT CatalogNo, InventoryPartNo, Description, SalesUnitMeas, ConvFactor, CatalogType, ActivePart,
       InventoryPartExists, SameCodeAsInventory, CustomerRefCount, CheckStatus, SyncedAtUtc
FROM MES.vw_FVN_SalesPartStatus
WHERE SiteCode = @SiteCode AND IsPresentInIfs = 1
ORDER BY CASE CheckStatus WHEN 'OK' THEN 1 ELSE 0 END, CheckStatus, CatalogNo;", site);
        }

        public DataTable GetCustomerPartResolve(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT CustomerNo, CustomerPartNo, CatalogNo, InventoryPartNo, CustomerUnitMeas, CustomerConvFactor,
       SalesUnitMeas, SalesConvFactor, ResolveStatus, SyncedAtUtc
FROM MES.vw_FVN_CustomerPartResolve
WHERE SiteCode = @SiteCode
ORDER BY CASE ResolveStatus WHEN 'UNIQUE' THEN 1 ELSE 0 END, ResolveStatus, CustomerNo, CustomerPartNo;", site);
        }

        public DataTable GetComparePartReconcile(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            // View chỉ có khi migration 098 đã chạy VÀ dbo.tbl_QR_ComparePart tồn tại trong DB (098 không tạo view khi thiếu bảng cũ).
            // Thiếu view là "chưa áp dụng", không phải lỗi tải dữ liệu: form hiển thị thông báo trung tính thay vì "Invalid object name".
            if (!ViewExists("MES.vw_FVN_ComparePartReconcile"))
                throw new ComparePartReconcileUnavailableException(
                    "Chưa có MES.vw_FVN_ComparePartReconcile: chạy migration 098 trong FVN_PCTP; view chỉ được tạo khi có dbo.tbl_QR_ComparePart. Tab này chỉ để đối chiếu bảng cũ, không ảnh hưởng mã bán / mã khách.");
            // Dòng chỉ có ở bảng cũ (ONLY_LEGACY) không thuộc Site nào nên luôn được liệt kê.
            return Query(@"
SELECT LegacyCustomerPart, PartName, LegacyFactoryPart, SiteCode, CustomerNo, CatalogNo, IfsFactoryPart, ReconcileStatus
FROM MES.vw_FVN_ComparePartReconcile
WHERE SiteCode = @SiteCode OR SiteCode IS NULL
ORDER BY CASE ReconcileStatus WHEN 'AGREE' THEN 1 ELSE 0 END, ReconcileStatus, LegacyCustomerPart;", site);
        }

        public DataTable GetCustomerSetup(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT CustomerNo, CustomerName, DisplayName, Country, CustomerCategory, ExistsInIfs, ConfigKey, IsMapped, MapIsActive, HasDeliveryProfile, SyncedAtUtc
FROM MES.vFVN_CustomerSetup
WHERE SiteCode = @SiteCode
ORDER BY CASE WHEN IsMapped = 1 THEN 0 ELSE 1 END, CustomerNo;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                new SqlDataAdapter(cmd).Fill(table);
            }
            return table;
        }

        public void SaveCustomerMap(string siteCode, string customerNo, string configKey, string shortName, bool isActive)
        {
            string site = RequireSite(siteCode);
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo là bắt buộc.", "customerNo");
            string key = string.IsNullOrWhiteSpace(configKey) ? null : configKey.Trim();
            // ConfigKey phải là delivery profile có thật trong code; SQL không biết danh sách này nên kiểm ở đây.
            if (key != null && !PCTP.Shared.Models.CustomerTableConfig.IsConfigured(key))
                throw new InvalidOperationException("Delivery profile \"" + key + "\" chưa có trong code (CustomerTableConfig). Để trống nếu khách hàng chưa có cấu hình giao hàng.");
            string actor = AuthorizationGuard.DemandActionAndScope(HubFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerMap_Save", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                cmd.Parameters.Add("@ConfigKey", SqlDbType.NVarChar, 30).Value = key == null ? (object)DBNull.Value : key;
                cmd.Parameters.Add("@ShortName", SqlDbType.NVarChar, 60).Value =
                    string.IsNullOrWhiteSpace(shortName) ? (object)DBNull.Value : shortName.Trim();
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = isActive;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        private bool ViewExists(string name)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("SELECT CASE WHEN OBJECT_ID(@Name, N'V') IS NULL THEN 0 ELSE 1 END", cn) { CommandTimeout = 30 })
            {
                cmd.Parameters.Add("@Name", SqlDbType.NVarChar, 256).Value = name;
                cn.Open();
                return Convert.ToInt32(cmd.ExecuteScalar()) == 1;
            }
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
    }

    /// <summary>Đối chiếu bảng cũ không áp dụng được (thiếu MES.vw_FVN_ComparePartReconcile). Không phải lỗi dữ liệu.</summary>
    public sealed class ComparePartReconcileUnavailableException : InvalidOperationException
    {
        public ComparePartReconcileUnavailableException(string message) : base(message) { }
    }
}
