using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.Shell.Navigation
{
    /// <summary>Một bước trong sơ đồ chức năng: trỏ tới đúng một mục menu (theo Name) của Shell.</summary>
    public sealed class FlowStage
    {
        public FlowStage(string itemName, string caption, string hint = null)
        {
            ItemName = itemName;
            Caption = caption;
            Hint = hint;
        }

        /// <summary>Name của AccordionControlElement trong menu (vd. "menuKhoTonTP").</summary>
        public string ItemName { get; private set; }
        public string Caption { get; private set; }
        public string Hint { get; private set; }
    }

    /// <summary>Một dòng chảy (lane): các bước nối tiếp nhau từ trái sang phải.</summary>
    public sealed class FlowLane
    {
        public FlowLane(string title, params FlowStage[] stages)
        {
            Title = title;
            Stages = stages ?? new FlowStage[0];
        }

        public string Title { get; private set; }
        public IReadOnlyList<FlowStage> Stages { get; private set; }
    }

    /// <summary>Sơ đồ chức năng của một module (nhóm menu cấp 1).</summary>
    public sealed class ModuleFlowDefinition
    {
        public ModuleFlowDefinition(string key, string title, string subtitle, string source, params FlowLane[] lanes)
        {
            Key = key;
            Title = title;
            Subtitle = subtitle;
            Source = source;
            Lanes = lanes ?? new FlowLane[0];
        }

        /// <summary>Khoá module, dùng làm hậu tố tên mục menu "menuFlow_{Key}".</summary>
        public string Key { get; private set; }
        public string Title { get; private set; }
        public string Subtitle { get; private set; }
        /// <summary>Nguồn dữ liệu đầu vào hiển thị ở đầu sơ đồ (IFS, Excel, QR...).</summary>
        public string Source { get; private set; }
        public IReadOnlyList<FlowLane> Lanes { get; private set; }

        public IEnumerable<FlowStage> AllStages { get { return Lanes.SelectMany(l => l.Stages); } }
    }

    /// <summary>
    /// Danh mục sơ đồ chức năng của 7 module chuẩn (Kiểm kê kho là module dùng chung toàn nhà máy, không thuộc Linh kiện). Chỉ MÔ TẢ thứ tự và liên kết tới mục menu đã có;
    /// quyền VIEW của từng bước vẫn do chính mục menu quyết định (bước không có quyền bị làm mờ).
    /// </summary>
    public static class ModuleFlowCatalog
    {
        public const string LinhKien = "LINHKIEN";
        public const string SanXuat = "SANXUAT";
        public const string ThanhPham = "THANHPHAM";
        public const string GiaoHang = "GIAOHANG";
        public const string KiemKe = "KIEMKE";
        public const string Master = "MASTER";
        public const string HeThong = "HETHONG";

        public static string MenuItemName(string key) { return "menuFlow_" + key; }

        private static readonly Dictionary<string, ModuleFlowDefinition> Definitions =
            new Dictionary<string, ModuleFlowDefinition>(StringComparer.OrdinalIgnoreCase)
            {
                [LinhKien] = new ModuleFlowDefinition(LinhKien,
                    "Linh kiện",
                    "Dòng chảy linh kiện PART: đặt hàng → nhận hàng → kho → yêu cầu → xuất sang WIP hoặc FG (đơn khách)",
                    "IFS · Excel PO · Tem QR nhà cung cấp",
                    new FlowLane("Dòng chảy linh kiện",
                        new FlowStage("menuPhieuDatHangLinhKienUi", "Đặt hàng linh kiện", "Upload PO từ Excel"),
                        new FlowStage("menuQuyCachDongGoi", "Quy cách đóng gói", "SL / thùng, SL / palet"),
                        new FlowStage("menuNhanLinhKien", "Kiểm kê hàng về", "Quét QR tem, đối chiếu SL"),
                        new FlowStage("menuKhoLinhKien", "Kho linh kiện", "PO / Tem / Nhập / Xuất / Tồn LotNo"),
                        new FlowStage("menuChungTuYeuCauLinhKien", "Chứng từ kho", "Cấp NO_TRACK, bổ sung, trả thừa"),
                        new FlowStage("menuYeuCauXuatLinhKien", "Xuất PART → WIP", "Yêu cầu và xuất kho")),
                    new FlowLane("Xuất theo đơn khách (PART → FG)",
                        new FlowStage("menuCorqRule", "Rule PART → FG", "Khai báo slot FG đích theo khách"),
                        new FlowStage("menuCorqQueue", "Yêu cầu xuất theo đơn", "Danh sách, hủy, đối soát giao hàng"),
                        new FlowStage("menuCorqIssue", "Quét xuất PART → FG", "Quét tem, kiểm FIFO")),
                    new FlowLane("Giám sát & truy xuất",
                        new FlowStage("menuMesComponentFlow", "Control Tower", "Dòng chảy linh kiện (chỉ đọc)"),
                        new FlowStage("menuBcTruyXuatLinhKien", "Truy xuất linh kiện", "Theo LOT sản xuất"))),

                [SanXuat] = new ModuleFlowDefinition(SanXuat,
                    "Sản xuất",
                    "Theo dõi dòng chảy → kế hoạch → điều hành lệnh (gồm in tem thành phẩm, bàn giao kho) → cấu trúc sản phẩm",
                    "IFS · Excel kế hoạch theo ca",
                    new FlowLane("Dòng chảy sản xuất",
                        new FlowStage("menuMesProductionFlow", "Control Tower", "Dòng chảy sản xuất (chỉ đọc)"),
                        new FlowStage("menuUiScreen_PRODUCTION_PLAN", "Kế hoạch sản xuất", "Upload theo Site / chuyền · Kiểm tra · Chốt · Hủy"),
                        new FlowStage("menuDieuHanhSanXuat", "Điều hành sản xuất", "Tạo lệnh · LOT · Công đoạn · Tem thùng / palet · Bàn giao · Close"),
                        new FlowStage("menuMesBomGraphic", "Cấu trúc sản phẩm", "BOM IFS dạng sơ đồ (chỉ đọc)"),
                        new FlowStage("menuMesManualBom", "Part / BOM nội bộ", "Tạo Part và BOM MANUAL độc lập IFS"))),

                [ThanhPham] = new ModuleFlowDefinition(ThanhPham,
                    "Thành phẩm",
                    "Nhập thành phẩm → lưu kho theo slot → xử lý LOT / hàng lỗi → tra cứu",
                    "Tem QR thành phẩm · LOT sản xuất",
                    new FlowLane("Nhập & lưu kho FG",
                        new FlowStage("E_NhapTP", "Nhập thành phẩm", "Quét QR vào kho"),
                        new FlowStage("menuCorqReceive", "Nhận hàng từ PART", "Xác nhận hàng theo đơn khách"),
                        new FlowStage("menuKhoTonTP", "Tồn kho thành phẩm", "Tồn theo LOT / slot"),
                        new FlowStage("cmdRackControl", "Bản đồ kho", "Rack / Slot thuộc kho FG"),
                        new FlowStage("menuDieuChinhTonKhoLot", "Điều chỉnh tồn LOT", "Có kiểm soát và lưu vết"),
                        new FlowStage("menuChuyenHangNoiBo", "Chuyển nội bộ", "Sang vị trí nội bộ"),
                        new FlowStage("menuThuHoiHangNoiBo", "Thu hồi về kho", "Từ vị trí nội bộ")),
                    new FlowLane("Xử lý LOT & hàng lỗi",
                        new FlowStage("menuTachLot", "Tách HU thành phẩm", "Tạo tem HU mới qua chứng từ SPLIT"),
                        new FlowStage("menuGhepLotThuCong", "Ghép HU thành phẩm", "Ghép thủ công qua chứng từ MERGE"),
                        new FlowStage("trahangngPD", "Phiếu chờ xử lý", "Tiếp nhận hàng lỗi"),
                        new FlowStage("trahangndHVN", "Quản lý tiến trình", "QC → rework → nhập lại / loại bỏ")),
                    new FlowLane("Theo dõi & báo cáo",
                        new FlowStage("menuMesFgControlTower", "Control Tower FG", "Dòng chảy kho thành phẩm"),
                        new FlowStage("menuMesFgFlowConsole", "Luồng dữ liệu kho TP", "Quản lý luồng dữ liệu"),
                        new FlowStage("menuBcLichSuKho", "Lịch sử kho", "Tồn hiện tại và biến động"),
                        new FlowStage("menuBcLichSuQC", "Lịch sử QC", "Inspection"))),

                [GiaoHang] = new ModuleFlowDefinition(GiaoHang,
                    "Giao hàng",
                    "Giao theo khách hàng → hàng chờ giao → truy xuất; cấu hình máy giao, giờ, tem",
                    "Đơn giao khách (Oracle / IFS) · Tem QR",
                    new FlowLane("Giao hàng cho khách",
                        new FlowStage("E_GHHVN_MP", "HVN - MP", "Giao hàng khách 100001"),
                        new FlowStage("E_GHHVN_SP", "YMVN", "Giao hàng khách 100002"),
                        new FlowStage("HTDelever", "HTN", "Giao hàng khách 100003"),
                        new FlowStage("menuHangChoGiao", "Hàng chờ giao", "Hàng đã pick, huỷ để trả về kho"),
                        new FlowStage("menuBcTruyXuat", "Truy xuất giao hàng", "Theo QR / LOT")),
                    new FlowLane("Cấu hình giao hàng",
                        new FlowStage("accordionControlElement24", "Máy đọc QR", "Máy được phép đọc theo khách"),
                        new FlowStage("accordionControlElement21", "Giờ giao", "Đổi thời gian"),
                        new FlowStage("accordionControlElement19", "Layout tem ghép LOT", "Mẫu in Ghép LOT"),
                        new FlowStage("menuLabelCenter", "Thiết kế tem", "Tem thùng / palet / ghép LOT"),
                        new FlowStage("menuSalesPartManagement", "Sales Part / Cross Reference", "Đối chiếu mã khách với mã hàng nội bộ qua IFS"))),

                // Kiểm kê là nghiệp vụ CHUNG toàn nhà máy (Area PART / WIP / FG, nhiều kho), không phải của riêng Linh kiện.
                [KiemKe] = new ModuleFlowDefinition(KiemKe,
                    "Kiểm kê kho (toàn nhà máy)",
                    "Dùng chung cho PART / WIP / FG: lập đợt → đóng kho → đếm → nộp & duyệt → ghi sổ qua ledger → mở kho",
                    "Tồn MES (ledger) · Area PART / WIP / FG · Excel số đếm",
                    new FlowLane("Thao tác kiểm kê",
                        new FlowStage("menuMesStocktake", "Kiểm kê kho MES", "PART / WIP / FG: đóng kho, đếm, duyệt, ghi sổ, mở kho")),
                    new FlowLane("Giám sát (chỉ đọc)",
                        new FlowStage("menuMesStocktakeFlow", "Control Tower", "Dòng chảy kiểm kê (chỉ đọc)"),
                        new FlowStage("menuMesStocktakeFlowConsole", "Luồng dữ liệu kiểm kê", "Sơ đồ quy trình kiểm kê"))),

                [Master] = new ModuleFlowDefinition(Master,
                    "Thiết lập master (IFS & Map)",
                    "Danh mục gốc dùng chung toàn hệ thống: đồng bộ IFS rồi map vào PCTP, mỗi bước chỉ chọn mã đã khai báo ở bước trước",
                    "IFS (Oracle) → FVN_PCTP",
                    new FlowLane("Đồng bộ IFS",
                        new FlowStage("menuIfsMapCenter", "Trung tâm Map IFS", "Tổng quan tình trạng map"),
                        new FlowStage("menuIfsMasterDataSync", "Đồng bộ IFS", "IFS → FVN_PCTP")),
                    new FlowLane("Site → Work Center → Chuyền",
                        new FlowStage("menuKhaiBaoSite", "Site", "Cho phép / tạm ngưng"),
                        new FlowStage("menuMaBoPhan4", "① Mã bộ phận", "Work Center ↔ 4 ký tự"),
                        new FlowStage("menuMaChuyen5Va3", "② Mã chuyền", "5 ký tự ↔ 3 ký tự"),
                        new FlowStage("menuLienKetWorkCenter", "③ Liên kết WC", "Work Center ↔ Bộ phận"),
                        new FlowStage("menuKhaiBaoChuyenSanXuat", "④ Chuyền sản xuất", "Theo Site"),
                        new FlowStage("menuChinhSachTheoDoiBtp", "④c Theo dõi BTP", "TRACKED / VIRTUAL / NO_TRACK")),
                    new FlowLane("Kho → Slot",
                        new FlowStage("menuWarehouseIfsMap", "⑤ Đăng ký Warehouse", "Kho PCTP ↔ Kho IFS + Location"),
                        new FlowStage("menuSlotMesLocation", "⑥ Map Slot", "Slot ↔ vùng PART / WIP"))),

                [HeThong] = new ModuleFlowDefinition(HeThong,
                    "Cấu hình hệ thống",
                    "Người dùng, phân quyền, giao diện và các thiết lập chung",
                    "Tài khoản · Vai trò · Phạm vi dữ liệu",
                    new FlowLane("Người dùng & phân quyền",
                        new FlowStage("menuSecurityAdmin", "Tài khoản & phân quyền", "User / Role / Site / nhật ký"),
                        new FlowStage("menuChangePassword", "Đổi mật khẩu", "Tài khoản đang đăng nhập")),
                    new FlowLane("Quy tắc toàn hệ thống",
                        new FlowStage("accordionControlElement38", "Bắt buộc FIFO", "Site / Area / Location / Mã hàng")),
                    new FlowLane("Dữ liệu & lưu trữ 20 năm",
                        new FlowStage("menuUnifiedHistory", "Tra cứu lịch sử", "Sổ cái + quét giao, HOT/WARM/COLD"),
                        new FlowStage("menuDataLifecycle", "Vòng đời dữ liệu", "Tăng trưởng · chính sách · data hold")),
                    new FlowLane("Giao diện & thiết lập",
                        new FlowStage("menuDocumentDesigner", "UI Designer", "Thiết kế giao diện"),
                        new FlowStage("menuUiDataSourceDesigner", "CSDL giao diện", "Khai báo nguồn dữ liệu UI"),
                        new FlowStage("menuUiMenuDesigner", "Thiết kế menu", "Tuỳ chọn trình đơn"),
                        new FlowStage("acrImageControl", "Image Control", "Quản lý hình ảnh")))
            };

        public static ModuleFlowDefinition Get(string key)
        {
            ModuleFlowDefinition definition;
            return key != null && Definitions.TryGetValue(key, out definition) ? definition : null;
        }

        public static IEnumerable<ModuleFlowDefinition> All { get { return Definitions.Values; } }
    }
}
