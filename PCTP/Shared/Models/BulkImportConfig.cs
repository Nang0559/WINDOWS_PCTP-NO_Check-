using PCTP.Modules.KhoCore.Models;
using System;

namespace PCTP.Shared.Models
{
    /// <summary>
    /// A0 là Slot ảo của từng Area: Site → Area → Warehouse → Rack → Slot 1.
    /// dbo.FVN_Warehouse.AreaCode xác định khu vực (migration 127).
    /// </summary>
    public static class BulkImportConfig
    {
        /// <summary>A0 FG legacy: giữ tên để tồn hiện có không đổi vị trí.</summary>
        public const string WarehouseName = "KHO_AO_NHAP_LOAT";
        /// <summary>A0 PART.</summary>
        public const string PartWarehouseName = "KHO_AO_PART";
        /// <summary>A0 WIP.</summary>
        public const string WipWarehouseName = "KHO_AO_WIP";
        public const string RackName = "RACK_AO";
        public const int Capacity = 999999999;

        public static string WarehouseNameForArea(string areaCode)
        {
            switch (WarehouseAreaCodes.Normalize(areaCode))
            {
                case WarehouseAreaCodes.Fg: return WarehouseName;
                case WarehouseAreaCodes.Part: return PartWarehouseName;
                case WarehouseAreaCodes.Wip: return WipWarehouseName;
                default: return null;
            }
        }

        public static string AreaOfWarehouse(string warehouseName)
        {
            if (string.Equals(warehouseName, WarehouseName, StringComparison.OrdinalIgnoreCase)) return WarehouseAreaCodes.Fg;
            if (string.Equals(warehouseName, PartWarehouseName, StringComparison.OrdinalIgnoreCase)) return WarehouseAreaCodes.Part;
            if (string.Equals(warehouseName, WipWarehouseName, StringComparison.OrdinalIgnoreCase)) return WarehouseAreaCodes.Wip;
            return null;
        }

        public static bool IsBulkWarehouse(string warehouseName) => AreaOfWarehouse(warehouseName) != null;

        public static bool IsBulkSlot(Slot slot) =>
            slot != null &&
            IsBulkWarehouse(slot.whname) &&
            string.Equals(slot.RackName, RackName, StringComparison.OrdinalIgnoreCase);
    }
}