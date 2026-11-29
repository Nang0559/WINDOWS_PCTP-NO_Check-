using System;

namespace PCTP.Modules.XuLyHangLoi.Models
{
    /// <summary>SlotLot có thể bị loại bỏ (scrap): hàng đang hoạt động (0) hoặc NG cách ly (3).</summary>
    public sealed class ScrapSourceLot
    {
        public int SlotLotId { get; set; }
        public int SlotId { get; set; }
        public string ViTri { get; set; }
        public string ItemCode { get; set; }
        public string LotNo { get; set; }
        public int Quantity { get; set; }
        public byte PhieuStatus { get; set; }
    }

    /// <summary>Bộ phận lấy từ dbo.FVN_ProductionDepartment (FVN_PCTP, theo Site) — dùng cho LookupEdit (Code + Name).</summary>
    public sealed class DeptLookupItem
    {
        public string Code { get; set; }
        public string Name { get; set; }

        /// <summary>Text hiển thị trên ô đã chọn: "Code - Name".</summary>
        public string Display
        {
            get
            {
                if (string.IsNullOrWhiteSpace(Code)) return Name ?? string.Empty;
                if (string.IsNullOrWhiteSpace(Name)) return Code;
                return Code + " - " + Name;
            }
        }
    }

    /// <summary>Mã hàng đang có trong Slot (kèm tên từ dbo.vFVN_PCTP_ItemCatalog).</summary>
    public sealed class ItemLookupItem
    {
        public string ItemCode { get; set; }
        public string ItemName { get; set; }
    }

    /// <summary>Một dòng Slot đang chứa hàng (Slot + LOT) để chọn làm Slot nguồn.</summary>
    public sealed class SlotNguonLookupItem
    {
        public int SlotLotId { get; set; }
        public int SlotId { get; set; }

        /// <summary>Kho / Rack / Slot n.</summary>
        public string ViTri { get; set; }

        public string ItemCode { get; set; }
        public string TenHang { get; set; }
        public string LotNo { get; set; }
        public int Quantity { get; set; }
        public string TemCode { get; set; }
    }

    /// <summary>
    /// Kết quả "chọn nhanh từ Slot" (FormChonSlotNoiBo) trả về cho form tạo phiếu:
    /// chỉ gồm khóa SlotLot + số lượng + lý do NG. Mọi thông tin còn lại (Slot, mã hàng,
    /// tên hàng, LOT) do form tạo phiếu tự lấy từ lookup của nó để luôn cùng định dạng.
    /// </summary>
    public sealed class SlotNguonChon
    {
        public int SlotLotId { get; set; }
        public int SoLuong { get; set; }
        public string LyDoNg { get; set; }
    }

    /// <summary>
    /// Một dòng lookup "Khách hàng trả": Mã + Tên lấy từ CustomerTableConfig
    /// (nguồn duy nhất, không nhân bản dữ liệu khách hàng).
    /// </summary>
    public sealed class KhachHangLookupItem
    {
        /// <summary>CustomerNo trong CustomerTableConfig (100001...).</summary>
        public string CustomerNo { get; set; }

        public string TenKhachHang { get; set; }

        /// <summary>Text hiển thị trên ô đã chọn: "100001 - Honda Việt Nam".</summary>
        public string Display
        {
            get { return string.IsNullOrWhiteSpace(TenKhachHang) ? CustomerNo : CustomerNo + " - " + TenKhachHang; }
        }
    }

    /// <summary>Một cặp (Mã hàng, LOT) lấy từ chứng từ (phiếu giao / phiếu xử lý hàng lỗi).</summary>
    public sealed class ItemLotRef
    {
        public string ItemCode { get; set; }
        public string LotNo { get; set; }
    }
}
