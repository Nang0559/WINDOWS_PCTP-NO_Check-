using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.KhoLinhKien
{
    public interface IWarehouseRackAreaRepository
    {
        /// <summary>Mỗi dòng một Rack (Kho chưa có Rack vẫn có một dòng) của Site: vùng của Kho, số Slot / Slot có vùng / Slot sẵn sàng, RackStatus (migration 249).</summary>
        DataTable GetStatus(string siteCode);

        /// <summary>Gán vùng PART / WIP / FG cho cả Kho: Rack và Slot của Kho theo vùng này (MES.usp_FVN_Warehouse_SetAreaCode, 249). Lỗi từng Kho nằm trong failures.</summary>
        int AssignWarehouseArea(string siteCode, IEnumerable<int> warehouseIds, string areaCode, IList<string> failures);

        /// <summary>Tạo rack ảo A0 (Slot 1) cho Kho còn thiếu (MES.usp_FVN_Warehouse_EnsureA0Rack).</summary>
        int EnsureA0Rack(string siteCode, IEnumerable<int> warehouseIds, IList<string> failures);

        /// <summary>Chiếu lại Location IFS của Kho xuống mọi Slot của Kho (MES.usp_FVN_Warehouse_SyncSlotLocations, 086).</summary>
        int SyncSlotLocations(string siteCode, IEnumerable<int> warehouseIds, IList<string> failures);
    }

    /// <summary>
    /// Vùng PART / WIP / FG là thuộc tính của KHO; Rack và Slot kế thừa (migration 249), nên màn hình làm việc ở cấp Kho › Rack, không liệt kê từng Slot.
    /// Quyền WAREHOUSE.SLOT_MES_LOCATION (VIEW xem, EDIT ghi, theo Site).
    /// </summary>
    public sealed class WarehouseRackAreaRepository : IWarehouseRackAreaRepository
    {
        private readonly string _connectionString;

        public WarehouseRackAreaRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetStatus(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(SlotMesLocationRepository.FunctionCode, "SITE", site, site);
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT SiteCode, WarehouseId, WarehouseName, WarehouseAreaCode, IfsWarehouseCode, WarehouseLocationNo, RackId, RackName,
       IsA0Rack, IsSystemA0Warehouse, WarehouseHasA0Rack, SlotCount, SlotWithAreaCount, SlotReadyCount, RackStatus
FROM MES.vw_FVN_WarehouseRackAreaStatus
WHERE SiteCode = @SiteCode
ORDER BY ISNULL(WarehouseAreaCode, N'~'), WarehouseName, CASE WHEN IsA0Rack = 1 THEN 0 ELSE 1 END, RackName;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public int AssignWarehouseArea(string siteCode, IEnumerable<int> warehouseIds, string areaCode, IList<string> failures)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(SlotMesLocationRepository.FunctionCode, "EDIT", "SITE", site, site).ActorCode;
            string area = (areaCode ?? string.Empty).Trim().ToUpperInvariant();
            if (area != "PART" && area != "WIP" && area != "FG")
                throw new ArgumentException("Vùng kho phải là PART, WIP hoặc FG.", "areaCode");
            return Run(warehouseIds, failures, (cmd, id) =>
            {
                cmd.CommandText = "MES.usp_FVN_Warehouse_SetAreaCode";
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = id;
                cmd.Parameters.Add("@AreaCode", SqlDbType.VarChar, 8).Value = area;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public int EnsureA0Rack(string siteCode, IEnumerable<int> warehouseIds, IList<string> failures)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(SlotMesLocationRepository.FunctionCode, "EDIT", "SITE", site, site).ActorCode;
            return Run(warehouseIds, failures, (cmd, id) =>
            {
                cmd.CommandText = "MES.usp_FVN_Warehouse_EnsureA0Rack";
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = id;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public int SyncSlotLocations(string siteCode, IEnumerable<int> warehouseIds, IList<string> failures)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(SlotMesLocationRepository.FunctionCode, "EDIT", "SITE", site, site).ActorCode;
            return Run(warehouseIds, failures, (cmd, id) =>
            {
                cmd.CommandText = "MES.usp_FVN_Warehouse_SyncSlotLocations";
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = id;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        /// <summary>Mỗi Kho một lệnh riêng (proc tự mở transaction): Kho lỗi không làm hỏng các Kho còn lại.</summary>
        private int Run(IEnumerable<int> warehouseIds, IList<string> failures, Action<SqlCommand, int> bind)
        {
            int done = 0;
            using (var cn = new SqlConnection(_connectionString))
            {
                cn.Open();
                foreach (int id in warehouseIds)
                {
                    using (var cmd = new SqlCommand { Connection = cn, CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
                    {
                        bind(cmd, id);
                        try { cmd.ExecuteNonQuery(); done++; }
                        catch (SqlException ex)
                        {
                            if (ex.Number < 50000 || ex.Number > 59999) throw;
                            if (failures != null) failures.Add("Kho " + id + ": " + ex.Message);
                        }
                    }
                }
            }
            return done;
        }

        private static string RequireSite(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            return siteCode.Trim().ToUpperInvariant();
        }
    }
}
