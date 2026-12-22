using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
namespace PCTP.Modules.NhapKho.ComponentReceiving
{
    public sealed class ComponentSlotLookupRepository : IComponentSlotLookupRepository
    {
        private readonly string _connectionString;
        public ComponentSlotLookupRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }
        public DataTable GetActiveSlots(string siteCode)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT s.SlotId, s.SlotNumber, w.Name AS WarehouseName, r.RackName, CONVERT(varchar(10),'PART') AS AreaCode,
       CONCAT(w.Name, N' / ', r.RackName, N' / PART / Slot ', s.SlotNumber,
              N' / ', sm.LocationNo) AS SlotDisplay,
       sm.LocationNo
FROM dbo.FVN_Slot s
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId
 AND sm.IsPrimary=1 AND sm.IsActive=1
JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=s.SiteCode AND ar.SlotId=s.SlotId AND ar.AreaCode='PART' AND ar.IsActive=1
WHERE s.SiteCode=@SiteCode AND s.IsActive=1
ORDER BY w.Name,r.RackName,s.SlotNumber;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }

        /// <summary>
        /// Danh sách Slot cho màn Kiểm kê hàng về. Khác <see cref="GetActiveSlots"/>: Slot A0 của KHO_AO_PART (RACK_AO, vùng PART) luôn hiện dù Kho chưa map Location IFS,
        /// để người dùng luôn thấy A0 mặc định. IsReady = 0 nghĩa là chưa có Location primary active (proc nhận hàng 062 / sổ kho 025 cần Location) → form chặn trước khi ghi.
        /// </summary>
        public DataTable GetReceivingSlots(string siteCode)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT s.SlotId,
       CONCAT(w.Name, N' / ', r.RackName, N' / Slot ', s.SlotNumber,
              CASE WHEN loc.LocationNo IS NULL THEN N' / A0 (chưa map Location IFS)' ELSE N' / ' + loc.LocationNo END) AS SlotDisplay,
       sm.LocationNo,
       CAST(CASE WHEN loc.LocationNo IS NULL THEN 0 ELSE 1 END AS bit) AS IsReady,
       CAST(CASE WHEN w.Name = N'KHO_AO_PART' THEN 1 ELSE 0 END AS bit) AS IsVirtualA0
FROM dbo.FVN_Slot s
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
LEFT JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=s.SiteCode AND ar.SlotId=s.SlotId AND ar.IsActive=1
LEFT JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
LEFT JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
WHERE s.SiteCode=@SiteCode AND s.IsActive=1
  AND ( (ar.AreaCode='PART' AND loc.LocationNo IS NOT NULL)
        OR w.Name = N'KHO_AO_PART' )
ORDER BY CASE WHEN w.Name = N'KHO_AO_PART' THEN 0 ELSE 1 END, w.Name, r.RackName, s.SlotNumber;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }
    }
}
