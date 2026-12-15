// PCTP/Modules/GiaoHangKhach/Configuration/GiaoHangKhachCustomerOptions.cs
using PCTP.Shared.Enums;
using System.Collections.Generic;

namespace PCTP.Modules.GiaoHangKhach.Configuration
{
    /// <summary>
    /// Toàn bộ cấu hình cơ chế nạp/xử lý đơn hàng riêng của module GiaoHangKhach
    /// cho 1 khách hàng cụ thể. Tách khỏi CustomerConfig (định danh, dùng chéo module)
    /// vì các field này chỉ có ý nghĩa trong ngữ cảnh GiaoHangKhach.
    /// </summary>
    public class GiaoHangKhachCustomerOptions
    {
        public string TmpTable { get; set; }
        public string IfsTable { get; set; }
        public string DocQRTable { get; set; }

        // ── Config riêng cho hàng SP ─────────────────────────────────────
        public string TmpTableSP { get; set; } = "";
        public string IfsTableSP { get; set; } = "";
        public string DocQRTableSP { get; set; } = "";
        public bool CoConfigSP => !string.IsNullOrEmpty(DocQRTableSP);

        public string GetDocQRTable(bool isSP) => isSP && CoConfigSP ? DocQRTableSP : DocQRTable;
        public string GetTmpTable(bool isSP) => isSP && CoConfigSP ? TmpTableSP : TmpTable;
        public string GetIfsTable(bool isSP) => isSP && CoConfigSP ? IfsTableSP : IfsTable;

        // ── Config riêng cho phiên GIAO DB (giao đặc biệt) ───────────────
        // Giao DB có bảng đơn hàng riêng (TMPPHIEUGIAOHANGDB) nên phiên đọc QR
        // phải kiểm tra đơn và ghi QR trên bộ bảng riêng, không dùng chung
        // TMPPHIEUGIAOHANG/DOCQRCODE của giao thường. Khách không khai báo
        // DocQRTableGiaoDB thì tự động dùng bộ bảng MP/SP như cũ.
        public string TmpTableGiaoDB { get; set; } = "";
        public string IfsTableGiaoDB { get; set; } = "";
        public string DocQRTableGiaoDB { get; set; } = "";
        public bool CoConfigGiaoDB =>
            !string.IsNullOrWhiteSpace(TmpTableGiaoDB) &&
            !string.IsNullOrWhiteSpace(DocQRTableGiaoDB);

        /// <summary>Giao DB (nếu khách có config) được ưu tiên hơn SP.</summary>
        public string GetDocQRTable(bool isSP, bool isGiaoDB) =>
            isGiaoDB && CoConfigGiaoDB ? DocQRTableGiaoDB : GetDocQRTable(isSP);
        public string GetTmpTable(bool isSP, bool isGiaoDB) =>
            isGiaoDB && CoConfigGiaoDB ? TmpTableGiaoDB : GetTmpTable(isSP);
        public string GetIfsTable(bool isSP, bool isGiaoDB) =>
            isGiaoDB && CoConfigGiaoDB && !string.IsNullOrWhiteSpace(IfsTableGiaoDB)
                ? IfsTableGiaoDB
                : GetIfsTable(isSP);

        public string NhaMayCase { get; set; }
        // Safe data-driven plant-name strategy; never store raw SQL fragments in customer profiles.
        // EMPTY returns '', FIXED uses TenNhaMay, SHIP_ADDR_NO uses the configured numeric branch and labels.
        public string NhaMayStrategy { get; set; } = "EMPTY";
        public int NhaMayShipAddrNo { get; set; } = 1;
        public string NhaMayShipAddrNoValue { get; set; } = "";
        public string NhaMayShipAddrOtherValue { get; set; } = "";
        public string ViewTablePrefix { get; set; }

        public bool CoGear { get; set; } = false;
        public bool CoLoaiSP { get; set; } = false;
        public string DockCodeSP { get; set; } = "";
        public string CustomerNoIFS { get; set; } = "";

        public string LabelDocQR { get; set; } = "Đọc QRCode theo thứ tự: FCC → HVN";

        /// <summary>
        /// Định nghĩa cấu trúc tem FCC/tem khách theo dữ liệu (DeliveryConfigJson → Delivery.Labels).
        /// null hoặc Formats rỗng = giữ cách tách tem cứng hiện tại; có Formats = tem được tách theo cấu hình này.
        /// </summary>
        public CustomerLabelSpec Labels { get; set; }

        /// <summary>
        /// Định nghĩa tem đang hiệu lực: Delivery.Labels khi khách đã khai báo Formats; nếu chưa thì dùng định nghĩa
        /// mặc định tương đương cách tách cứng (khách không Gear). null = khách (CoGear) phải khai báo tường minh.
        /// Là phương thức, không phải thuộc tính, để mặc định không bị ghi ngược vào DeliveryConfigJson.
        /// </summary>
        public CustomerLabelSpec GetEffectiveLabels()
        {
            if (Labels != null && Labels.HasFormats) return Labels;
            return DefaultCustomerLabelSpec.Create(CoGear, CoNhieuNhaMay);
        }

        /// <summary>Tên bảng đơn hàng riêng (TableOrder) thay vì IFS Oracle. Rỗng = dùng IFS.</summary>
        public string OrderTable { get; set; } = "";
        /// <summary>Optional column storing gear code in the legacy delivery-history table; configured per customer.</summary>
        public string GearHistoryColumn { get; set; } = "";
        public bool LoadTuBangRieng => !string.IsNullOrEmpty(OrderTable);

        /// <summary>
        /// true = Cập Nhập Kho BẮT BUỘC hàng đã được PICK vào FVN_HangChoGiao (đúng LOT, đủ số lượng).
        /// CNK chỉ trừ STOCKTP (SP) và đóng chờ giao, KHÔNG trừ SlotLot nữa (SlotLot đã trừ lúc pick).
        /// Thiếu/sai/không pick -> rollback toàn phiếu và báo lỗi theo từng LOT. Mặc định false (xuất thẳng từ slot).
        /// </summary>
        public bool BatBuocPickChoGiao { get; set; } = false;

        public bool CoNhieuNhaMay { get; set; }
        public int AddNmMacDinh { get; set; }
        public string TenNhaMay { get; set; }

        public bool LoadTheoNgay { get; set; } = false;
        public bool RequirePoRelNo { get; set; } = true;
        public bool CoHoanThanhYMVN { get; set; }

        public string OrderTableGiaoDacBiet { get; set; }
        public bool CoGiaoDacBiet => !string.IsNullOrWhiteSpace(OrderTableGiaoDacBiet);

        public IfsOrderQueryMode QueryMode { get; set; }
        public string DockFilterExpr { get; set; }
        public List<int> DanhSachAddNm { get; set; } = new List<int> { 1 };

        public string GetIfsViewTable(bool isSP = false) => GetIfsTable(isSP) + "View";

        public string GetTmpViewTable(string hostName) =>
            $"{ViewTablePrefix}_{Sanitize(hostName)}";

        private static string Sanitize(string n) =>
            System.Text.RegularExpressions.Regex.Replace(n ?? "LOCAL", @"[^A-Za-z0-9_]", "_");
    }
}