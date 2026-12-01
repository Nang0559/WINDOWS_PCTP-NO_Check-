using System;

namespace PCTP.Shared.Models
{
    /// <summary>
    /// Mã khu vực kho trong cấu trúc Site → Area → Warehouse → Rack (dbo.FVN_Area, migration 127).
    /// Cùng miền giá trị với dbo.FVN_InventoryAreaSlot.AreaCode: PART = Kho linh kiện, WIP = Kho sản xuất, FG = Kho thành phẩm.
    /// </summary>
    public static class WarehouseAreaCodes
    {
        public const string Part = "PART";
        public const string Wip = "WIP";
        public const string Fg = "FG";

        /// <summary>
        /// Nhóm ảo trên Bản đồ kho: các Kho chưa gán khu vực (dbo.FVN_Warehouse.AreaCode IS NULL).
        /// Chỉ tài khoản có phạm vi AREA toàn Site mới thấy nhóm này.
        /// </summary>
        public const string Unassigned = "UNASSIGNED";

        /// <summary>Chuẩn hoá mã khu vực (cắt khoảng trắng, chữ hoa); rỗng thì trả về null.</summary>
        public static string Normalize(string code)
        {
            return string.IsNullOrWhiteSpace(code) ? null : code.Trim().ToUpperInvariant();
        }

        /// <summary>Tên hiển thị mặc định khi DB chưa có tên.</summary>
        public static string DefaultName(string code)
        {
            switch (Normalize(code))
            {
                case Part: return "Kho linh kiện";
                case Wip: return "Kho sản xuất";
                case Fg: return "Kho thành phẩm";
                case Unassigned: return "Chưa gán khu vực";
                default: return code;
            }
        }
    }

    /// <summary>Một khu vực kho của Site kèm số Kho đang hoạt động trong khu vực đó.</summary>
    public sealed class WarehouseAreaInfo
    {
        public string AreaCode { get; set; }
        public string AreaName { get; set; }
        public int WarehouseCount { get; set; }

        /// <summary>Hiển thị trong ô chọn khu vực của Bản đồ kho.</summary>
        public override string ToString()
        {
            return string.IsNullOrWhiteSpace(AreaName) ? WarehouseAreaCodes.DefaultName(AreaCode) : AreaName;
        }
    }
}