using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.KhoLinhKien
{
    public interface ISlotMesLocationRepository
    {
        /// <summary>
        /// Mọi Slot đang hoạt động của Site (Kho › Rack › Slot của MES) kèm vùng (PART / WIP), Kho IFS + Location IFS kế thừa từ Kho và MapStatus
        /// (READY / NO_AREA / NO_LOCATION / LOCATION_INACTIVE). WarehouseMapStatus: OK / NO_IFS_MAP / NO_WH_LOCATION / OUT_OF_SYNC / WAREHOUSE_MISMATCH.
        /// </summary>
        DataTable GetStatus(string siteCode);

        /// <summary>
        /// Gán vùng cho các Slot; trả về số Slot đã gán, lỗi từng Slot nằm trong failures. areaCode = PART / WIP / FG, hoặc null / rỗng = lấy theo vùng của Kho
        /// (migration 212; bắt buộc với Kho A0 vì vùng đã cố định). Location IFS do Kho quyết định, không gán ở Slot.
        /// </summary>
        int Assign(string siteCode, IEnumerable<int> slotIds, string areaCode, IList<string> failures);

        /// <summary>Gỡ vùng của các Slot (giữ lịch sử). Location IFS vẫn thuộc Kho.</summary>
        int Clear(string siteCode, IEnumerable<int> slotIds, IList<string> failures);
    }

    /// <summary>
    /// Vùng PART / WIP của Slot kho MES. IFS chỉ có Kho + Location (không có Rack / Slot): Location IFS chọn ở cấp Kho (FVN_Warehouse.IfsLocationNo,
    /// màn Map Kho PCTP ↔ Kho IFS) và Slot kế thừa. Nhận hàng (Tab 3 của PO), đối soát nhập kho, tra cứu tồn và Part → WIP chỉ thấy Slot đã có vùng lẫn Location của Kho.
    /// Quyền WAREHOUSE.SLOT_MES_LOCATION (VIEW xem, EDIT gán / gỡ vùng, theo Site); ghi qua MES.usp_FVN_SlotMesLocation_Assign / _Clear (083, sửa ở 086).
    /// </summary>
    public sealed class SlotMesLocationRepository : ISlotMesLocationRepository
    {
        public const string FunctionCode = "WAREHOUSE.SLOT_MES_LOCATION";

        private readonly string _connectionString;

        public SlotMesLocationRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetStatus(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(FunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, SlotId, WarehouseName, RackName, SlotNumber, AreaCode, LocationNo, LocationWarehouseCode, LocationGroupCode, LocationDescription, MapStatus,
       WarehouseIfsCode, WarehouseLocationNo, WarehouseMapStatus, WarehouseAreaCode, IsVirtualA0
FROM MES.vw_FVN_SlotMesLocationStatus
WHERE SiteCode = @SiteCode
ORDER BY WarehouseName, RackName, SlotNumber;", site);
        }

        public int Assign(string siteCode, IEnumerable<int> slotIds, string areaCode, IList<string> failures)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(FunctionCode, "EDIT", "SITE", site, site).ActorCode;
            string area = (areaCode ?? string.Empty).Trim().ToUpperInvariant();
            if (area.Length > 0 && area != "PART" && area != "WIP" && area != "FG")
                throw new ArgumentException("Vùng kho phải là PART, WIP hoặc FG (hoặc để trống = theo vùng của Kho).", "areaCode");
            return Run(site, slotIds, failures, (cmd, slotId) =>
            {
                cmd.CommandText = "MES.usp_FVN_SlotMesLocation_Assign";
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@SlotId", SqlDbType.Int).Value = slotId;
                cmd.Parameters.Add("@AreaCode", SqlDbType.VarChar, 8).Value = area.Length == 0 ? (object)DBNull.Value : area;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public int Clear(string siteCode, IEnumerable<int> slotIds, IList<string> failures)
        {
            string site = RequireSite(siteCode);
            string actor = AuthorizationGuard.DemandActionAndScope(FunctionCode, "EDIT", "SITE", site, site).ActorCode;
            return Run(site, slotIds, failures, (cmd, slotId) =>
            {
                cmd.CommandText = "MES.usp_FVN_SlotMesLocation_Clear";
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@SlotId", SqlDbType.Int).Value = slotId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        /// <summary>Mỗi Slot một transaction riêng trong proc: Slot lỗi không làm hỏng các Slot còn lại.</summary>
        private int Run(string site, IEnumerable<int> slotIds, IList<string> failures, Action<SqlCommand, int> bind)
        {
            int done = 0;
            using (var cn = new SqlConnection(_connectionString))
            {
                cn.Open();
                foreach (int slotId in slotIds)
                {
                    using (var cmd = new SqlCommand { Connection = cn, CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
                    {
                        bind(cmd, slotId);
                        try { cmd.ExecuteNonQuery(); done++; }
                        catch (SqlException ex)
                        {
                            if (ex.Number < 50000 || ex.Number > 59999) throw;
                            if (failures != null) failures.Add("Slot " + slotId + ": " + ex.Message);
                        }
                    }
                }
            }
            return done;
        }

        private DataTable Query(string sql, string site)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        /// <summary>
        /// Vì sao màn Kiểm kê hàng về không có Slot PART nào: đọc <see cref="GetStatus"/> và nêu đúng khâu còn thiếu (vùng của Slot, Kho IFS, Location của Kho, đồng bộ).
        /// Trả null khi đã có ít nhất một Slot PART sẵn sàng hoặc không đọc được bảng trạng thái.
        /// </summary>
        public static string DescribePartShortage(DataTable status)
        {
            if (status == null) return null;
            bool hasWhArea = status.Columns.Contains("WarehouseAreaCode");
            int part = 0, ready = 0, noIfs = 0, noLoc = 0, outOfSync = 0, inactive = 0, mismatch = 0;
            var khos = new System.Collections.Generic.SortedSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow r in status.Rows)
            {
                string area = Text(r, "AreaCode");
                if (area.Length == 0 && hasWhArea) area = Text(r, "WarehouseAreaCode");
                if (!string.Equals(area, "PART", StringComparison.OrdinalIgnoreCase)) continue;
                part++;
                if (Text(r, "AreaCode").Length > 0 && Text(r, "MapStatus") == "READY") { ready++; continue; }
                string wh = Text(r, "WarehouseMapStatus");
                if (wh == "NO_IFS_MAP") noIfs++;
                else if (wh == "NO_WH_LOCATION") noLoc++;
                else if (wh == "OUT_OF_SYNC") outOfSync++;
                else if (wh == "WAREHOUSE_MISMATCH") mismatch++;
                else if (Text(r, "MapStatus") == "LOCATION_INACTIVE") inactive++;
                string name = Text(r, "WarehouseName");
                if (name.Length > 0) khos.Add(name);
            }
            if (ready > 0) return null;
            if (part == 0)
                return "Chưa có Slot nào thuộc vùng PART. Mở Map Slot ↔ Vùng kho, chọn Slot (kể cả Slot RACK_AO của KHO_AO_PART) rồi bấm \"Gán vùng…\".";
            var why = new System.Collections.Generic.List<string>();
            if (noIfs > 0) why.Add(noIfs + " Slot thuộc Kho chưa map Kho IFS");
            if (noLoc > 0) why.Add(noLoc + " Slot thuộc Kho chưa chọn Location IFS");
            if (outOfSync > 0) why.Add(outOfSync + " Slot chưa đồng bộ Location từ Kho");
            if (mismatch > 0) why.Add(mismatch + " Slot có Location khác Kho IFS của Kho");
            if (inactive > 0) why.Add(inactive + " Slot có Location đã ngừng trong IFS");
            if (why.Count == 0) why.Add("Slot chưa gán vùng PART");
            string list = khos.Count == 0 ? string.Empty : " (Kho: " + string.Join(", ", khos) + ")";
            return "Có " + part + " Slot PART nhưng chưa sẵn sàng nhận hàng: " + string.Join("; ", why) + list
                 + ". Vào Map Slot ↔ Vùng kho → \"Map Kho ↔ Location IFS…\" để chọn Kho IFS + Location (kể cả Kho A0).";
        }

        private static string Text(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private static string RequireSite(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            return siteCode.Trim().ToUpperInvariant();
        }
    }
}
