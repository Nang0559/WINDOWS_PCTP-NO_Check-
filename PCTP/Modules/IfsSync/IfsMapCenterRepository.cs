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

        /// <summary>Gán AreaCode (PART / WIP / FG) cho Warehouse của Site.</summary>
        void SetWarehouseArea(string siteCode, int warehouseId, string areaCode);

        /// <summary>Location IFS đang hoạt động thuộc đúng một Kho IFS (IFS chỉ có Kho + Location, không có Rack / Slot).</summary>
        DataTable GetIfsLocations(string siteCode, string ifsWarehouseCode);

        /// <summary>Chọn Location IFS cho một Kho PCTP (mọi Slot của Kho kế thừa); locationNo rỗng = bỏ Location của Kho.</summary>
        void SetWarehouseLocation(string siteCode, int warehouseId, string locationNo);

        /// <summary>Đồng bộ lại Location của Kho xuống các Slot (Kho đã có Location); warehouseId null = mọi Kho của Site. Trả về số Slot đã đồng bộ.</summary>
        int SyncSlotLocations(string siteCode, int? warehouseId);

        /// <summary>Xem trước (preview = true) hoặc tạo Kho PCTP từ Kho IFS; ifsWarehouseCode rỗng = mọi Kho IFS chưa có Kho PCTP.</summary>
        DataTable CreateWarehousesFromIfs(string siteCode, string ifsWarehouseCode, bool preview);

        /// <summary>Site (dbo.vFVN_Site) để hiển thị: SiteCode, SiteName, SiteStatus. Rỗng nếu Site không có.</summary>
        DataTable GetSiteInfo(string siteCode);

        /// <summary>Tạo Kho PCTP gắn Site + Kho IFS (bắt buộc) + Location IFS (tùy chọn) trong một transaction (MES.usp_FVN_Warehouse_Create, migration 126). Trả về WarehouseId mới.</summary>
        int CreateWarehouse(string siteCode, string warehouseName, string areaCode, string ifsWarehouseCode, string locationNo);

        /// <summary>Công đoạn DÙNG CHUNG toàn công ty (SUPPLIER, CUSTOMER) - không thuộc Site: Total / Mapped / Pending (migration 090).</summary>
        DataTable GetMasterHub();

        /// <summary>Công đoạn THEO SITE của Sales Part / Sales Part Cross Reference (SALES_PART, SALES_PART_CROSS_REF): Total / Mapped / Pending (migration 099).</summary>
        DataTable GetSalesHub(string siteCode);

        /// <summary>Thẻ "12 MÃ HÀNG THEO CHUYỀN" (IFS Production Line by Part): chuyền đã map LOT nào đã có danh sách mã hàng (MES.vw_FVN_ProductionLinePartMapHub, migration 174).</summary>
        DataTable GetLinePartHub(string siteCode);

        /// <summary>Thẻ "13 NHẬP SAU SẢN XUẤT" (migration 246).</summary>
        DataTable GetPartDefaultLocationHub(string siteCode);

        /// <summary>Mã sản xuất của Site và Location / Kho nhận sau sản xuất (migration 245).</summary>
        DataTable GetPartProductionDestination(string siteCode);

        /// <summary>Mọi Sales Part của Site kèm CheckStatus (MES.vw_FVN_SalesPartStatus, migration 097).</summary>
        DataTable GetSalesPartStatus(string siteCode);

        /// <summary>Mọi cross reference còn hiệu lực của Site kèm ResolveStatus (MES.vw_FVN_CustomerPartResolve, migration 097).</summary>
        DataTable GetCustomerPartResolve(string siteCode);


        /// <summary>Mọi khách hàng IFS kèm trạng thái map PCTP CỦA SITE này (MES.vFVN_CustomerSetup, migration 092). Cần quyền xem tại Site.</summary>
        DataTable GetCustomerSetup(string siteCode);

        /// <summary>Khai báo / đổi / ngưng map một khách hàng IFS cho MỘT Site (MES.usp_FVN_CustomerMap_Save). configKey rỗng = chưa có delivery profile.</summary>
        void SaveCustomerMap(string siteCode, string customerNo, string configKey, string shortName, bool isActive);
        void DeleteCustomerMap(string siteCode, string customerNo);
        DataTable GetDeliveryCustomerProfiles(string siteCode, string customerNo);
        void SaveDeliveryCustomerProfile(string siteCode, string customerNo, string deliveryMode, string orderSource,
            string mappingPolicy, string labelProfile, bool requirePoRelease, bool requireShipment,
            bool requirePick, bool allowGearGrouping, bool isActive);
        void DeleteDeliveryCustomerProfile(string siteCode, string customerNo, string deliveryMode, string orderSource);
        string GetDeliveryCustomerConfigJson(string siteCode, string customerNo, string deliveryMode, string orderSource);
        void SaveDeliveryCustomerConfigJson(string siteCode, string customerNo, string deliveryMode, string orderSource, string configJson);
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
SELECT v.SiteCode, v.WarehouseId, v.WarehouseName, w.AreaCode, a.AreaName,
       v.IfsWarehouseCode, v.IfsDescription, v.RackCount, v.SlotCount, v.IfsLocationCount, v.MapStatus,
       v.IfsLocationNo, v.IfsLocationDescription, v.LocationMapStatus, v.SlotLocationCount
FROM MES.vw_FVN_WarehouseIfsMapStatus v
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=v.SiteCode AND w.WarehouseId=v.WarehouseId
LEFT JOIN dbo.FVN_Area a ON a.SiteCode=w.SiteCode AND a.AreaCode=w.AreaCode
WHERE v.SiteCode = @SiteCode
ORDER BY CASE v.MapStatus WHEN 'NO_IFS_MAP' THEN 0 WHEN 'IFS_ONLY' THEN 1 WHEN 'IFS_INACTIVE' THEN 2 ELSE 3 END, v.WarehouseName, v.IfsWarehouseCode;", site);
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

        public void SetWarehouseArea(string siteCode, int warehouseId, string areaCode)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(WarehouseMapFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            if (warehouseId <= 0) throw new ArgumentException("WarehouseId không hợp lệ.", nameof(warehouseId));
            if (string.IsNullOrWhiteSpace(areaCode)) throw new ArgumentException("AreaCode là bắt buộc.", nameof(areaCode));
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Warehouse_SetAreaCode", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = warehouseId;
                cmd.Parameters.Add("@AreaCode", SqlDbType.VarChar, 8).Value = areaCode.Trim().ToUpperInvariant();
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

        public DataTable GetSiteInfo(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(WarehouseMapFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, SiteName, SiteStatus
FROM dbo.vFVN_Site
WHERE SiteCode = @SiteCode;", site);
        }

        public int CreateWarehouse(string siteCode, string warehouseName, string areaCode, string ifsWarehouseCode, string locationNo)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(WarehouseMapFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Warehouse_Create", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@Name", SqlDbType.NVarChar, 200).Value = (warehouseName ?? string.Empty).Trim();
                cmd.Parameters.Add("@AreaCode", SqlDbType.VarChar, 8).Value = (areaCode ?? string.Empty).Trim().ToUpperInvariant();
                cmd.Parameters.Add("@IfsWarehouseCode", SqlDbType.NVarChar, 60).Value =
                    string.IsNullOrWhiteSpace(ifsWarehouseCode) ? (object)DBNull.Value : ifsWarehouseCode.Trim();
                cmd.Parameters.Add("@LocationNo", SqlDbType.NVarChar, 100).Value =
                    string.IsNullOrWhiteSpace(locationNo) ? (object)DBNull.Value : locationNo.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                try
                {
                    object id = null;
                    using (var rd = cmd.ExecuteReader())
                        if (rd.Read()) id = rd["WarehouseId"];
                    int warehouseId = id == null || id == DBNull.Value ? 0 : Convert.ToInt32(id);
                    if (warehouseId <= 0) throw new InvalidOperationException("Không tạo được Kho PCTP.");
                    return warehouseId;
                }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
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

        public DataTable GetLinePartHub(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc
FROM MES.vw_FVN_ProductionLinePartMapHub
WHERE SiteCode = @SiteCode
ORDER BY StageOrder;", site);
        }

        public DataTable GetPartDefaultLocationHub(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, StageCode, StageOrder, TotalCount, MappedCount, PendingCount, LastSyncUtc
FROM MES.vw_FVN_PartDefaultLocationMapHub
WHERE SiteCode = @SiteCode;", site);
        }

        public DataTable GetPartProductionDestination(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT PartNo, ReceiptStatus, ReceiptLocationNo, ReceiptIfsWarehouseCode, ReceiptWarehouseName,
       ReceiptAreaCode, PickingLocationNo, SyncedAtUtc
FROM MES.vw_FVN_PartProductionReceiptDestination
WHERE SiteCode = @SiteCode AND IsManufacturedPart = 1
ORDER BY CASE ReceiptStatus WHEN 'READY' THEN 1 ELSE 0 END, ReceiptStatus, PartNo;", site);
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

        public void DeleteCustomerMap(string siteCode, string customerNo)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(HubFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo là bắt buộc.", nameof(customerNo));
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_CustomerMap_Delete", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        public DataTable GetDeliveryCustomerProfiles(string siteCode, string customerNo)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo là bắt buộc.", nameof(customerNo));
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT SiteCode,CustomerNo,DeliveryMode,OrderSource,PartMappingPolicy,LabelProfile,
       RequirePoRelease,RequireShipment,RequirePick,AllowGearGrouping,IsActive,UpdatedBy,UpdatedAtUtc
FROM MES.FVN_DeliveryCustomerProfile
WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo
ORDER BY DeliveryMode,OrderSource;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                new SqlDataAdapter(cmd).Fill(table);
            }
            return table;
        }

        public void SaveDeliveryCustomerProfile(string siteCode, string customerNo, string deliveryMode, string orderSource,
            string mappingPolicy, string labelProfile, bool requirePoRelease, bool requireShipment,
            bool requirePick, bool allowGearGrouping, bool isActive)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(HubFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo là bắt buộc.", nameof(customerNo));
            if (string.IsNullOrWhiteSpace(labelProfile)) throw new ArgumentException("LabelProfile là bắt buộc.", nameof(labelProfile));
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_DeliveryCustomerProfile_Save", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                cmd.Parameters.Add("@DeliveryMode", SqlDbType.VarChar, 10).Value = deliveryMode;
                cmd.Parameters.Add("@OrderSource", SqlDbType.VarChar, 20).Value = orderSource;
                cmd.Parameters.Add("@PartMappingPolicy", SqlDbType.VarChar, 40).Value = mappingPolicy;
                cmd.Parameters.Add("@LabelProfile", SqlDbType.NVarChar, 80).Value = labelProfile.Trim();
                cmd.Parameters.Add("@RequirePoRelease", SqlDbType.Bit).Value = requirePoRelease;
                cmd.Parameters.Add("@RequireShipment", SqlDbType.Bit).Value = requireShipment;
                cmd.Parameters.Add("@RequirePick", SqlDbType.Bit).Value = requirePick;
                cmd.Parameters.Add("@AllowGearGrouping", SqlDbType.Bit).Value = allowGearGrouping;
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = isActive;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 128).Value = actor;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        public void DeleteDeliveryCustomerProfile(string siteCode, string customerNo, string deliveryMode, string orderSource)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(HubFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_DeliveryCustomerProfile_Delete", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                cmd.Parameters.Add("@DeliveryMode", SqlDbType.VarChar, 10).Value = deliveryMode;
                cmd.Parameters.Add("@OrderSource", SqlDbType.VarChar, 20).Value = orderSource;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 128).Value = actor;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        public string GetDeliveryCustomerConfigJson(string siteCode, string customerNo, string deliveryMode, string orderSource)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(HubFunctionCode, "SITE", site, site);
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo là bắt buộc.", nameof(customerNo));
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT DeliveryConfigJson FROM MES.FVN_DeliveryCustomerProfile
WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND DeliveryMode=@DeliveryMode AND OrderSource=@OrderSource;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                cmd.Parameters.Add("@DeliveryMode", SqlDbType.VarChar, 10).Value = deliveryMode;
                cmd.Parameters.Add("@OrderSource", SqlDbType.VarChar, 20).Value = orderSource;
                cn.Open();
                object value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value) throw new InvalidOperationException("Không tìm thấy Delivery Profile.");
                return Convert.ToString(value);
            }
        }

        public void SaveDeliveryCustomerConfigJson(string siteCode, string customerNo, string deliveryMode, string orderSource, string configJson)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(HubFunctionCode, "EDIT", "SITE", site, site).ActorCode;
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo là bắt buộc.", nameof(customerNo));
            if (string.IsNullOrWhiteSpace(configJson)) configJson = "{}";
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_DeliveryCustomerConfig_Save", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                cmd.Parameters.Add("@DeliveryMode", SqlDbType.VarChar, 10).Value = deliveryMode;
                cmd.Parameters.Add("@OrderSource", SqlDbType.VarChar, 20).Value = orderSource;
                cmd.Parameters.Add("@DeliveryConfigJson", SqlDbType.NVarChar, -1).Value = configJson;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 128).Value = actor;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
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

}
