using DevExpress.XtraBars.Navigation;
using DevExpress.XtraEditors;
using PCTP.Modules.BaoCao.UI;
using PCTP.Modules.GiaoHangKhach.SubForm;
using PCTP.Infrastructure.Security;
using System;
using System.Data;
using System.Collections.Generic;
using System.Windows.Forms;
using System.Linq;

using PCTP.Modules.KhoCore.UI;

using PCTP.Framework.Documents;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Shell.Navigation;
using PCTP.Shared.Common;
using PCTP.Shared.Helpers;
using PCTP.Security;
using PCTP.Common;

namespace PCTP
{
    /// <summary>
    /// Menu chuẩn của Shell (accordion bên trái), tổ chức theo MODULE nghiệp vụ:
    ///   Linh kiện → Sản xuất → Thành phẩm → Giao hàng → Thiết lập master (IFS &amp; Map) → Cấu hình hệ thống
    /// Đầu mỗi module có mục "Sơ đồ chức năng" (dòng chảy các chức năng của module); ô tìm menu nằm trên cùng.
    ///
    /// Main_APP chỉ là Shell: mỗi mục menu chỉ mở đúng 1 màn hình có sẵn qua navigator /
    /// form đã có, không chứa nghiệp vụ.
    /// </summary>
    public partial class Main_APP
    {
        private AccordionControlElement _menuKho;
        private AccordionControlElement _menuKhoTonTP;
        private AccordionControlElement _menuBcLichSuKho;
        private AccordionControlElement _menuBcLichSuQC;
        private AccordionControlElement _menuXuLyLot;
        private AccordionControlElement _menuDieuChuyenNoiBo;
        private AccordionControlElement _menuUiScreens;
        private AccordionControlElement _menuLinhKien;
        private AccordionControlElement _menuKiemKe;
        private AccordionControlElement _menuSanXuat;
        private AccordionControlElement _menuQuanTri;
        private AccordionControlElement _menuIfsMap;
        private AccordionControlElement _menuThanhPham;
        private AccordionControlElement _menuGiaoCauHinh;
        private AccordionControlElement _menuDonHangKhachHang;
        private AccordionControlElement _menuNhapKhoQc;

        private void BuildStandardMenus()
        {
            // Menu chuẩn theo MODULE nghiệp vụ (mỗi module có "Sơ đồ chức năng" ở đầu nhóm):
            //   Linh kiện → Sản xuất → Thành phẩm → Giao hàng → Kiểm kê kho (toàn nhà máy) → Thiết lập master (IFS & Map) → Cấu hình hệ thống
            // Main_APP chỉ là Shell: mỗi mục chỉ mở đúng 1 màn hình có sẵn qua navigator / form đã có.
            RegisterLegacyMenuActions();

            // Gỡ toàn bộ nhóm cấp 1 của Designer trước: các mục được gắn lại vào nhóm mới bên dưới, một phần tử chỉ được
            // thuộc về một nhóm. Mỗi nhóm cũ vẫn giữ nguyên các mục con của nó.
            mainAccordionGroup.Elements.Clear();

            // ══ 1. LINH KIỆN: Đặt hàng → Nhận hàng → Kho → Yêu cầu → Xuất ═════════════════════
            _menuLinhKien = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuLinhKien",
                Text = "Linh kiện PART",
                Expanded = true
            };
            var partOverview = new AccordionControlElement(ElementStyle.Group) { Name = "menuLinhKienOverview", Text = "Tổng quan & điều hành", Expanded = true };
            partOverview.Elements.Add(CreateFlowItem(ModuleFlowCatalog.LinhKien));
            _menuLinhKien.Elements.Add(partOverview);
            // Màn hình dựng từ layout đã duyệt (Bravo style); có nút Upload Excel PO. Chuột phải để khai báo dữ liệu / layout.
            var partInbound = new AccordionControlElement(ElementStyle.Group) { Name = "menuLinhKienInbound", Text = "Đặt hàng & nhập kho", Expanded = true };
            partInbound.Elements.Add(CreateMenuItem("menuPhieuDatHangLinhKienUi", "Đặt hàng linh kiện (Upload PO)", OpenPhieuDatHangLinhKienUi));
            // "Map Slot kho ↔ MES Location (IFS)" thuộc nhóm "Thiết lập master (IFS & Map)".
            partInbound.Elements.Add(CreateMenuItem("menuNhanLinhKien", "Kiểm kê hàng về (QR)", OpenNhanLinhKien));
            partOverview.Elements.Add(CreateMenuItem("menuKhoLinhKien", "Điều hành linh kiện MES (PO / Nhận hàng / Thùng / Tồn kho)", OpenKhoLinhKien));
            // Vòng đời HU linh kiện dùng chung HandlingUnitOperationService; tách riêng điểm vào khỏi menu HU thành phẩm.
            // Cùng một khuôn menu cho cả hai kho (Tách / Ghép / Vòng đời); khác nhau chỉ ở mã quyền HU.COMPONENT.* và QR FVN|.
            _menuLinhKien.Elements.Add(partInbound);
            var partPreparation = new AccordionControlElement(ElementStyle.Group) { Name = "menuLinhKienPreparation", Text = "Chuẩn bị & cấp phát", Expanded = true };
            partPreparation.Elements.Add(CreateHuLifecycleGroup(PCTP.Shared.HuDomain.Component));
            partPreparation.Elements.Add(CreateMenuItem("menuChungTuYeuCauLinhKien", "Chứng từ kho linh kiện (cấp NO_TRACK / bổ sung / trả thừa)", OpenChungTuYeuCauLinhKien));
            partPreparation.Elements.Add(CreateMenuItem("menuSoanTheoLot", "Soạn linh kiện theo LOT (FIFO)", OpenSoanTheoLot));
            partPreparation.Elements.Add(CreateMenuItem("menuYeuCauXuatLinhKien", "Yêu cầu / Xuất linh kiện PART → WIP", OpenYeuCauXuatLinhKien));
            partPreparation.Elements.Add(CreateMenuItem("menuCorqQueue", "Yêu cầu xuất PART theo đơn khách (CORQ)", OpenCorqQueue));
            partPreparation.Elements.Add(CreateMenuItem("menuCorqIssue", "Quét xuất PART → FG theo đơn khách", OpenCorqIssue));
            _menuLinhKien.Elements.Add(partPreparation);
            var partTrace = new AccordionControlElement(ElementStyle.Group) { Name = "menuLinhKienTrace", Text = "Truy xuất & giám sát", Expanded = false };
            // Control Tower / Điều hành linh kiện được thêm ở AddMesBomNavigation (kiểm quyền riêng từng mục).
            partTrace.Elements.Add(CreateMenuItem("menuBcTruyXuatLinhKien", "Truy xuất linh kiện / LOT sản xuất", OpenBaoCaoTruyXuatLinhKien));
            _menuLinhKien.Elements.Add(partTrace);

            // ══ ĐƠN HÀNG KHÁCH HÀNG: upload tách khỏi phiếu giao hàng, có RBAC riêng ══════════════
            _menuDonHangKhachHang = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuDonHangKhachHang",
                Text = "Đơn hàng khách hàng",
                Expanded = true
            };
            _menuDonHangKhachHang.Elements.Add(CreateMenuItem(
                "menuUploadDonHangKhachHang",
                "Upload đơn hàng khách hàng",
                OpenCustomerOrderUploadCenter));
            _menuDonHangKhachHang.Elements.Add(CreateMenuItem(
                "menuQuanLyDonHangKhachHang",
                "Quản lý đơn hàng đã upload",
                OpenCustomerOrderManageCenter));
            _menuDonHangKhachHang.Elements.Add(CreateMenuItem(
                "menuLichSuUploadDonHang",
                "Lịch sử upload / kết quả kiểm tra",
                OpenCustomerOrderImportHistory));

            // ══ 2. SẢN XUẤT: Control Tower → Kế hoạch → Điều hành → BOM (OrderProductionMenu) ══════════════
            _menuSanXuat = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuSanXuat",
                Text = "Sản xuất MES",
                Expanded = true
            };
            _menuSanXuat.Elements.Add(CreateFlowItem(ModuleFlowCatalog.SanXuat));
            // Upload kế hoạch nằm trên màn hình "Kế hoạch sản xuất" (menuUiScreen_PRODUCTION_PLAN: Upload Excel, Tải template, Kiểm tra, Chốt, Hủy).
            // Không còn mục menu riêng cho form upload cũ: một chỗ upload, một chỗ duyệt.
            // Khai báo Site / Work Center / chuyền thuộc nhóm "Thiết lập master (IFS & Map)".
            _menuSanXuat.Elements.Add(CreateMenuItem("menuDieuHanhSanXuat", "Điều hành sản xuất MES (Live Execution Console)", OpenDieuHanhSanXuat));
            // Control Tower dòng chảy sản xuất và BOM được thêm ở AddMesBomNavigation.

            // ══ 3. THÀNH PHẨM: Nhập → Kho / Slot FG → LOT & hàng lỗi → Tra cứu ═════════════════
            _menuThanhPham = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuThanhPham",
                Text = "Kho thành phẩm",
                Expanded = true
            };

            // 3a. Nhập thành phẩm (QC đã chuyển sang "Xử lý hàng lỗi" - NormalizeHangLoiNavigation).
            NHAccordionControlElement.Text = "Nhập thành phẩm";
            // "Nhập thành phẩm - Không QR": chưa có màn hình nhập tương ứng (đều dựa trên quét QR) → ẩn.
            E_NhapTP_0QR.Visible = false;

            // 3b. Kho & Slot thành phẩm: bản đồ kho, tồn kho, điều chỉnh tồn LOT (vật lý).
            _menuKho = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuKho",
                Text = "Kho & Slot thành phẩm",
                Expanded = true
            };
            // "Bản đồ kho" từng nằm ở Công Cụ và Giao Hàng (trùng) → gom về đây.
            accordionControlElement20.Elements.Remove(cmdRackControl);
            accordionControlElement22.Elements.Remove(accordionControlElement36);
            accordionControlElement36.Visible = false;
            _menuKho.Elements.Add(cmdRackControl);
            _menuKhoTonTP = CreateMenuItem("menuKhoTonTP", "Tồn kho thành phẩm", OpenTonKhoThanhPham);
            _menuKho.Elements.Add(_menuKhoTonTP);
            _menuKho.Elements.Add(CreateMenuItem(
                "menuDieuChinhTonKhoLot",
                "Điều chỉnh tồn kho LOT",
                OpenDieuChinhTonKhoLot));

            // 3c. Điều chuyển nội bộ (chuyển / thu hồi hàng giữa kho và vị trí nội bộ).
            _menuDieuChuyenNoiBo = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuDieuChuyenNoiBo",
                Text = "Điều chuyển nội bộ",
                Expanded = true
            };
            _menuDieuChuyenNoiBo.Elements.Add(CreateMenuItem("menuChuyenHangNoiBo", "Chuyển hàng sang vị trí nội bộ", OpenChuyenHangNoiBo));
            _menuDieuChuyenNoiBo.Elements.Add(CreateMenuItem("menuThuHoiHangNoiBo", "Thu hồi hàng từ vị trí nội bộ về kho", OpenThuHoiHangNoiBo));

            // 3d. Tách / Ghép LOT: form tự chọn mẫu in Ghép LOT theo CustomerCode.
            _menuXuLyLot = CreateHuLifecycleGroup(PCTP.Shared.HuDomain.FinishedGood);

            // 3e. Tra cứu & báo cáo thành phẩm. Designer còn mục cũ E_Tracuulotno / E_TKTK: xoá trước khi thêm màn hình
            // hiện hành, nếu không hai thế hệ menu cùng hiện và mở hai điểm vào báo cáo khác nhau.
            accordionControlElement28.Elements.Clear();
            accordionControlElement28.Text = "Tra cứu & Báo cáo";
            _menuBcLichSuKho = CreateMenuItem("menuBcLichSuKho", "Lịch sử kho / Tồn hiện tại", OpenBaoCaoLichSuKho);
            _menuBcLichSuQC = CreateMenuItem("menuBcLichSuQC", "Lịch sử QC / Inspection", OpenBaoCaoLichSuQC);
            accordionControlElement28.Elements.Add(_menuBcLichSuKho);
            accordionControlElement28.Elements.Add(_menuBcLichSuQC);
            // Tra cứu chỉ đọc tập trung; không tạo thùng/tem tại menu này.
            accordionControlElement28.Elements.Add(CreateMenuItem(
                "menuHandlingUnitLabelHistoryComponent",
                "Tra cứu thùng & lịch sử in tem HU",
                OpenHandlingUnitLabelHistory));
            // Control Tower kho thành phẩm được thêm vào nhóm này ở AddMesBomNavigation.

            _menuThanhPham.Elements.Add(CreateFlowItem(ModuleFlowCatalog.ThanhPham));
            // Nhập thành phẩm được gom với các luồng nhập kho/QC ở nhóm riêng bên dưới.
            _menuThanhPham.Elements.Add(_menuKho);                    // Kho & Slot thành phẩm
            _menuThanhPham.Elements.Add(_menuDieuChuyenNoiBo);        // Điều chuyển nội bộ
            _menuThanhPham.Elements.Add(_menuXuLyLot);                // Tách / Ghép LOT
            _menuThanhPham.Elements.Add(CreateMenuItem("menuCorqReceive", "Nhận hàng PART → FG theo đơn khách", OpenCorqReceive));
            // Xử lý hàng lỗi được gom với Nhập kho & QC ở nhóm riêng.

            // ══ 4. GIAO HÀNG: giao theo khách → hàng chờ giao → truy xuất; cấu hình máy / giờ / tem ═
            accordionControlElement22.Text = "Giao hàng";
            accordionControlElement22.Elements.Clear();   // gồm cả mục cũ đã ẩn (Bản đồ kho, Quản lý tiến trình)
            var menuGiaoKhach = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuGiaoKhach",
                Text = "Giao hàng theo khách hàng",
                Expanded = true
            };
            // Một điểm vào duy nhất cho phiếu giao hàng. Customer picker đọc danh sách
            // khách hàng đang active theo Site; HVN/YMVN/HTN chỉ là profile dữ liệu,
            // không phải ba menu/form riêng trỏ cùng một handler.
            menuGiaoKhach.Elements.Add(CreateMenuItem(
                "menuDeliveryCustomerPicker",
                "Phiếu giao hàng (chọn khách hàng)",
                (s, e) => WarehouseProcessNavigator.OpenGiaoHangCustomerPicker(this)));

            // Cấu hình giao hàng: trước đây rải ở "Công Cụ" (Đổi thời gian, Layout Ghép LOT, máy bắn QR, FIFO, Compare Part)
            // và "Quản trị hệ thống" (Thiết kế layout tem). Gom lại đúng module sử dụng.
            _menuGiaoCauHinh = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuGiaoCauHinh",
                Text = "Cấu hình giao hàng",
                Expanded = true
            };
            accordionControlElement20.Elements.Remove(accordionControlElement24);
            accordionControlElement20.Elements.Remove(accordionControlElement21);
            accordionControlElement20.Elements.Remove(accordionControlElement19);
            accordionControlElement20.Elements.Remove(accordionControlElement38);
            accordionControlElement21.Text = "Cấu hình giờ (đổi thời gian)";
            accordionControlElement19.Text = "Cấu hình tem: Layout Ghép LOT";
            _menuGiaoCauHinh.Elements.Add(accordionControlElement24);   // máy đọc QR / máy giao
            _menuGiaoCauHinh.Elements.Add(accordionControlElement21);   // giờ
            _menuGiaoCauHinh.Elements.Add(accordionControlElement19);   // tem: layout ghép LOT
            _menuGiaoCauHinh.Elements.Add(CreateMenuItem(
                "menuLabelCenter",
                "Thiết kế layout tem (tem thùng / palet / ghép LOT)",
                OpenLabelCenter));

            accordionControlElement22.Elements.Add(CreateFlowItem(ModuleFlowCatalog.GiaoHang));
            accordionControlElement22.Elements.Add(_menuDonHangKhachHang); // Upload / quản lý đơn hàng khách hàng
            accordionControlElement22.Elements.Add(menuGiaoKhach);
            // Hàng đã pick chờ giao (+ huỷ để hàng quay về kho khi giao lỗi / huỷ giao) thuộc luồng Giao hàng.
            accordionControlElement22.Elements.Add(CreateMenuItem(
                "menuHangChoGiao",
                "Hàng chờ giao",
                OpenHangChoGiao));
            accordionControlElement22.Elements.Add(CreateMenuItem(
                "menuBcTruyXuat",
                "Truy xuất giao hàng (QR / LOT)",
                (s, e) => OpenFromMenu(() => BaoCaoNavigator.OpenTraceability(this, null), "Truy xuất giao hàng")));
            accordionControlElement22.Elements.Add(_menuGiaoCauHinh);

            // ══ 4b. KIỂM KÊ KHO (TOÀN NHÀ MÁY): nghiệp vụ dùng chung cho PART / WIP / FG, không thuộc riêng Linh kiện ═════
            // Các mục (Kiểm kê kho MES, Control Tower, Quản lý luồng dữ liệu kiểm kê) được thêm ở AddMesBomNavigation
            // vì mỗi mục tự kiểm quyền WAREHOUSE.STOCK_VIEW + phạm vi AREA / WAREHOUSE.
            _menuKiemKe = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuKiemKe",
                Text = "Kiểm kê kho",
                Expanded = true
            };
            _menuKiemKe.Elements.Add(CreateFlowItem(ModuleFlowCatalog.KiemKe));
            // Báo cáo kho / QC / lịch sử thùng là tra cứu dùng chung; giữ quyền riêng của từng màn hình.
            _menuKiemKe.Elements.Add(accordionControlElement28);
            _menuNhapKhoQc = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuNhapKhoQc",
                Text = "Nhập kho & QC / Xử lý hàng lỗi",
                Expanded = true
            };
            _menuNhapKhoQc.Elements.Add(NHAccordionControlElement);
            _menuNhapKhoQc.Elements.Add(E_Trahang);


            // ══ 5. THIẾT LẬP MASTER (IFS & MAP): đồng bộ IFS + đăng ký danh mục dùng chung toàn hệ thống ═
            // Thứ tự theo chuỗi IFS → Site → Work Center → Chuyền → Kho → Location → Slot.
            _menuIfsMap = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuIfsMap",
                Text = "Thiết lập Master (IFS & Map)",
                Expanded = true
            };
            _menuIfsMap.Elements.Add(CreateFlowItem(ModuleFlowCatalog.Master));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuIfsMapCenter", "Trung tâm đồng bộ & Map IFS", OpenIfsMapCenter));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuCustomerDeliveryProfiles", "Khách hàng & Delivery Profile theo Site", OpenCustomerDeliveryProfiles));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuQuyCachDongGoi", "Quy cách đóng gói linh kiện (thùng / palet)", OpenQuyCachDongGoi));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuCorqRule", "Rule PART → FG theo khách (đơn hàng)", OpenCorqRules));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuSalesPartInventoryVariant", "⑦ Quản lý biến thể Inventory Part theo Sales Part", OpenSalesPartInventoryVariant));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuSalesPartManagement", "⑧ Mã bán / Mã khách IFS (Sales Part, Cross Reference)", OpenSalesPartManagement));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuIfsMasterDataSync", "Đồng bộ dữ liệu IFS → FVN_PCTP", OpenIfsMasterDataSync));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuKhaiBaoSite", "Khai báo Site MES (cho phép / tạm ngưng)", OpenKhaiBaoSite));
            // Thứ tự khai báo dữ liệu gốc (mỗi bước chỉ chọn mã đã khai báo ở bước trước): ① → ② → ③ → ④.
            _menuIfsMap.Elements.Add(CreateMenuItem("menuMaBoPhan4", "① Work Center IFS ↔ mã bộ phận 4 ký tự (LOT)", OpenMaBoPhan4));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuMaChuyen5Va3", "② Mã chuyền 5 ký tự ↔ 3 ký tự (LOT)", OpenMaChuyen5Va3));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuLienKetWorkCenter", "③ Liên kết Work Center IFS ↔ Bộ phận", OpenLienKetWorkCenter));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuKhaiBaoChuyenSanXuat", "④ Khai báo chuyền sản xuất theo Site", OpenKhaiBaoChuyenSanXuat));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuKhaiBaoCaSanXuat", "④a Khai báo Ca sản xuất & Gear (đồng bộ Bravo)", OpenKhaiBaoCaSanXuat));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuMaHangTheoChuyen", "④b Mã hàng theo chuyền (IFS Production Line by Part)", OpenMaHangTheoChuyen));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuChinhSachTheoDoiBtp", "④c Chính sách theo dõi bán thành phẩm (TRACKED / VIRTUAL / NO_TRACK)", OpenChinhSachTheoDoiBtp));
            _menuIfsMap.Elements.Add(CreateMenuItem("menuWarehouseIfsMap", "⑤ Đăng ký Warehouse: Map Kho PCTP ↔ Kho IFS + Location IFS", OpenWarehouseIfsMap));
            // Khu vực (Area) PART / WIP / FG của Site: gán từng Kho vào khu vực; Rack chỉ hiện trên bản đồ kho khi Kho đã có khu vực.
            _menuIfsMap.Elements.Add(CreateMenuItem("menuWarehouseAreaSetup", "⑤b Khu vực (Area): gán Kho vào PART / WIP / FG", OpenWarehouseAreaSetup));
            // Khai báo Slot (MES) nào là kho PART / WIP; Location IFS đã chọn ở cấp Kho (bước ⑤, IFS không có Rack / Slot): điều kiện để Kiểm kê hàng về có Slot nhập kho.
            _menuIfsMap.Elements.Add(CreateMenuItem("menuSlotMesLocation", "⑥ Vùng ↔ Kho ↔ Rack (PART / WIP / FG)", OpenSlotMesLocation));

            // ══ 6. CẤU HÌNH HỆ THỐNG: người dùng, phân quyền, giao diện, thiết lập chung ═════════
            _menuQuanTri = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuQuanTri",
                Text = "Cấu hình hệ thống",
                Expanded = true
            };
            _menuQuanTri.Elements.Add(CreateFlowItem(ModuleFlowCatalog.HeThong));
            // HU v3 is a shared PART/COMPONENT, WIP and FG contract; keep its existing item tag and permission for saved menu profiles.
            var mesSharedTools = new AccordionControlElement(ElementStyle.Group)
            {
                Name = "menuMesSharedTools",
                Text = "Công cụ MES dùng chung",
                Expanded = false
            };
            mesSharedTools.Elements.Add(CreateMenuItem("menuFvnHuQrInspector", "Kiểm tra QR / JSON tem HU FVN v3", OpenFvnHuQrInspector));
            _menuQuanTri.Elements.Add(mesSharedTools);
            _menuQuanTri.Elements.Add(CreateMenuItem("menuSecurityAdmin", "Quản trị tài khoản & phân quyền", OpenSecurityAdministration));
            _menuQuanTri.Elements.Add(CreateMenuItem("menuDocumentDesigner", "Thiết kế chứng từ", OpenDocumentDesigner));
            _menuQuanTri.Elements.Add(CreateMenuItem("menuUiDataSourceDesigner", "Thiết kế nguồn dữ liệu", OpenUiDataSourceDesigner));
            _menuQuanTri.Elements.Add(CreateMenuItem("menuUiMenuDesigner", "Thiết kế menu (Tùy chọn trình đơn)", OpenUiMenuDesigner));
            // Quy tắc mã Lô nghiệp vụ (ProductionLotCode) theo Site / loại LOT / mã hàng / bộ phận / chuyền; cấu trúc LotNo nội bộ được quản trị riêng bên dưới.
            _menuQuanTri.Elements.Add(CreateMenuItem("menuLotCodeRule", "Quy tắc mã LOT / Lô sản xuất", OpenLotCodeRuleAdmin));
            _menuQuanTri.Elements.Add(CreateMenuItem("menuLotNoLayout", "Cấu trúc LOT nội bộ (Layout / Gear / Plant)", OpenLotNoLayoutAdmin));
            // Vòng đời dữ liệu 20 năm: tra cứu lịch sử thống nhất + tăng trưởng / chính sách / data hold.
            _menuQuanTri.Elements.Add(CreateMenuItem("menuUnifiedHistory", "Tra cứu lịch sử thống nhất (HOT/WARM/COLD)", OpenUnifiedHistory));
            _menuQuanTri.Elements.Add(CreateMenuItem("menuDataLifecycle", "Vòng đời dữ liệu: tăng trưởng, chính sách, data hold", OpenDataLifecycleAdmin));
            // FIFO là quy tắc toàn hệ thống (Site / Area / Location / Mã hàng), không thuộc riêng Giao hàng.
            accordionControlElement38.Text = "Cấu hình bắt buộc FIFO";
            _menuQuanTri.Elements.Add(accordionControlElement38);
            accordionControlElement20.Elements.Remove(acrImageControl);
            _menuQuanTri.Elements.Add(acrImageControl);
            // Cấu hình PCTP AI: chỉ tài khoản quản trị nhìn thấy.
            _menuQuanTri.Elements.Add(CreateAiMenuItem("menuAiModel", "PCTP AI: Model", () =>
            {
                using (var dialog = new PCTP.AI.FormAiSettings())
                    if (dialog.ShowDialog(this) == DialogResult.OK) _aiAssistant?.ReloadSettings();
            }));
            _menuQuanTri.Elements.Add(CreateAiMenuItem("menuAiSql", "PCTP AI: Kết nối SQL & mã nguồn", () =>
            {
                using (var dialog = new PCTP.AI.FormAiDataSettings()) dialog.ShowDialog(this);
            }));
            _menuQuanTri.Elements.Add(CreateAiMenuItem("menuAiKnowledge", "PCTP AI: Tài liệu kiến thức", () =>
            {
                using (var dialog = new PCTP.AI.FormAiKnowledgeAdmin()) dialog.ShowDialog(this);
            }));
            _menuQuanTri.Elements.Add(CreateMenuItem("menuChangePassword", "Đổi mật khẩu đăng nhập", OpenChangePassword));
            _menuQuanTri.Elements.Add(CreateMenuItem("menuSignOut", "Đăng xuất", OpenSignOut));

            // ── Thứ tự nhóm cấp 1 ───────────────────────────────────────
            // "Công Cụ" cũ không còn: toàn bộ mục của nó đã chuyển về module sử dụng. "Màn hình UI" (RefreshUiScreenMenu)
            // được chèn trước "Thiết lập master".
            // Đơn hàng khách hàng đã được đưa vào nhóm Giao hàng.
            mainAccordionGroup.Elements.Add(_menuLinhKien);               // Linh kiện
            mainAccordionGroup.Elements.Add(_menuSanXuat);                // Sản xuất
            mainAccordionGroup.Elements.Add(_menuThanhPham);              // Thành phẩm
            mainAccordionGroup.Elements.Add(accordionControlElement22);   // Giao hàng
            // Tra cứu & Báo cáo được đưa vào nhóm Kiểm kê kho.
            mainAccordionGroup.Elements.Add(_menuKiemKe);                 // Kiểm kê kho
            mainAccordionGroup.Elements.Add(_menuNhapKhoQc);               // Nhập kho & QC / Xử lý hàng lỗi
            mainAccordionGroup.Elements.Add(_menuIfsMap);                 // Thiết lập master (IFS & Map)
            mainAccordionGroup.Elements.Add(_menuQuanTri);                // Cấu hình hệ thống
        }

        private void OpenCustomerOrderUploadCenter(object sender, EventArgs e)
        {
            try
            {
                AuthorizationGuard.Demand("SHIPPING.ORDER_UPLOAD", "VIEW");
                FormWindowManager.ShowSingle(this,
                    () => new FormCustomerOrderUploadCenter(CustomerOrderCenterMode.Upload),
                    "CustomerOrderUploadCenter");
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message,
                    "Đơn hàng khách hàng", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void OpenCustomerOrderManageCenter(object sender, EventArgs e)
        {
            try
            {
                AuthorizationGuard.Demand("SHIPPING.ORDER_MANAGE", "VIEW");
                FormWindowManager.ShowSingle(this,
                    () => new FormCustomerOrderUploadCenter(CustomerOrderCenterMode.Manage),
                    "CustomerOrderManageCenter");
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message,
                    "Đơn hàng khách hàng", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void OpenCustomerOrderImportHistory(object sender, EventArgs e)
        {
            try
            {
                AuthorizationGuard.Demand("SHIPPING.ORDER_UPLOAD_HISTORY", "VIEW");
                FormWindowManager.ShowSingle(this,
                    () => new FormCustomerOrderImportHistory(),
                    "CustomerOrderImportHistory");
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message,
                    "Đơn hàng khách hàng", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        /// <summary>Mục đầu mỗi module: mở sơ đồ chức năng (dòng chảy) của module đó.</summary>
        private AccordionControlElement CreateFlowItem(string moduleKey)
        {
            return CreateMenuItem(ModuleFlowCatalog.MenuItemName(moduleKey), "Sơ đồ chức năng", (s, e) => OpenModuleFlow(moduleKey));
        }

        private static bool IsFlowItem(AccordionControlElement element)
        {
            return element != null && element.Name != null && element.Name.StartsWith("menuFlow_", StringComparison.Ordinal);
        }

        // Hành động của từng mục menu theo Name: sơ đồ chức năng dùng để mở đúng màn hình mà không cần giả lập click.
        private readonly Dictionary<string, EventHandler> _menuActions =
            new Dictionary<string, EventHandler>(StringComparer.OrdinalIgnoreCase);

        /// <summary>Mục thiết kế cũ (Designer) chưa đi qua CreateMenuItem: đăng ký cùng handler mà click thật chạy.</summary>
        private void RegisterLegacyMenuActions()
        {
            _menuActions["E_NhapTP"] = E_NhapTP_Click;
            _menuActions["cmdRackControl"] = cmdRackControl_Click;
            _menuActions["trahangngPD"] = trahangngPD_Click;
            _menuActions["trahangndHVN"] = trahangndHVN_Click;
            _menuActions["E_GHHVN_MP"] = E_GHHVN_MP_Click;
            _menuActions["E_GHHVN_SP"] = E_GHHVN_SP_Click;
            _menuActions["HTDelever"] = HTDelever_Click;
            _menuActions["accordionControlElement19"] = accordionControlElement19_Click;
            _menuActions["accordionControlElement21"] = accordionControlElement21_Click;
            _menuActions["accordionControlElement24"] = accordionControlElement24_Click;
            _menuActions["accordionControlElement38"] = accordionControlElement38_Click;
            _menuActions["acrImageControl"] = acrImageControl_Click;
        }

        /// <summary>Bước của sơ đồ có mở được không: mục menu còn tồn tại, đang hiện (đã qua phân quyền) và có hành động.</summary>
        private bool IsMenuItemAvailable(string itemName)
        {
            var element = FindMenuItem(accordionControl.Elements.Cast<AccordionControlElement>(), itemName);
            return element != null && element.Visible && _menuActions.ContainsKey(itemName);
        }

        private void OpenMenuItemByName(string itemName)
        {
            EventHandler action;
            var element = FindMenuItem(accordionControl.Elements.Cast<AccordionControlElement>(), itemName);
            if (element == null || !element.Visible || !_menuActions.TryGetValue(itemName, out action))
            {
                XtraMessageBox.Show(this, "Bạn không có quyền truy cập chức năng này.",
                    "MES - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            action(element, EventArgs.Empty);   // handler của CreateMenuItem tự kiểm quyền VIEW lần nữa
        }

        private void OpenModuleFlow(string moduleKey)
        {
            // Không đi qua OpenFromMenu: nó đoán quyền theo tiêu đề và sẽ nhầm "Sơ đồ ... Linh kiện" thành quyền xuất linh kiện.
            try
            {
                var definition = ModuleFlowCatalog.Get(moduleKey);
                if (definition == null) return;
                FormWindowManager.ShowSingle(this,
                    () => new FormModuleFlow(definition, IsMenuItemAvailable, OpenMenuItemByName),
                    "ModuleFlow:" + moduleKey);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không thể mở sơ đồ chức năng.\r\n\r\n" + ex.Message,
                    "Sơ đồ chức năng", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static readonly HashSet<string> AutoHiddenGroups =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase)
            {
                "menuDonHangKhachHang", "menuLinhKien", "menuSanXuat", "menuThanhPham", "menuQuanTri", "menuIfsMap", "menuKiemKe", "menuNhapKhoQc",
                "menuKho", "menuDieuChuyenNoiBo", "menuXuLyLot", "menuXuLyHuLinhKien", "menuGiaoKhach", "menuGiaoCauHinh",
                "NHAccordionControlElement", "E_Trahang", "accordionControlElement22", "accordionControlElement28"
            };

        private static readonly Dictionary<string, string> MenuFunctionMap =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                ["menuUnifiedHistory"] = "SYSTEM.DATA_HISTORY",
                ["menuDataLifecycle"] = "SYSTEM.DATA_LIFECYCLE",
                ["menuChuyenHangNoiBo"] = "WAREHOUSE.MOVE",
                ["menuThuHoiHangNoiBo"] = "WAREHOUSE.MOVE",
                ["menuKhoTonTP"] = "WAREHOUSE.STOCK_VIEW",
                ["menuKhoLinhKien"] = "WAREHOUSE.COMPONENT_STOCK",
                ["menuSlotMesLocation"] = "WAREHOUSE.SLOT_MES_LOCATION",
                ["menuIfsMapCenter"] = "MES.IFS_MAP_CENTER",
                ["menuLotCodeRule"] = "MES.LOT_CODE_RULE",
                ["menuLotNoLayout"] = "MES.IFS_MAP_CENTER",
                ["menuCustomerDeliveryProfiles"] = "MES.IFS_MAP_CENTER",
                ["menuDeliveryCustomerPicker"] = "SHIPPING.DISPATCH",
                ["menuUploadDonHangKhachHang"] = "SHIPPING.ORDER_UPLOAD",
                ["menuQuanLyDonHangKhachHang"] = "SHIPPING.ORDER_MANAGE",
                ["menuLichSuUploadDonHang"] = "SHIPPING.ORDER_UPLOAD_HISTORY",
                ["menuWarehouseIfsMap"] = "WAREHOUSE.WAREHOUSE_IFS_MAP",
                ["menuWarehouseAreaSetup"] = "WAREHOUSE.WAREHOUSE_IFS_MAP",
                ["menuNhanLinhKien"] = "WAREHOUSE.COMPONENT_RECEIPT",
                ["menuUploadKeHoachSanXuat"] = "MES.PLAN_UPLOAD",
                ["menuKhaiBaoChuyenSanXuat"] = "MES.PRODUCTION_LINE_SETUP",
                ["menuChinhSachTheoDoiBtp"] = "MES.PRODUCTION_LINE_SETUP",
                ["menuKhaiBaoCaSanXuat"] = "MES.PRODUCTION_SHIFT_SETUP",
                ["menuKhaiBaoSite"] = "MES.SITE_SETUP",
                ["menuLienKetWorkCenter"] = "MES.SITE_DEPARTMENT_LINE",
                ["menuDieuHanhSanXuat"] = "MES.PRODUCTION_EXECUTION",
                ["menuYeuCauXuatLinhKien"] = "MES.COMPONENT_DEMAND",
                ["menuChungTuYeuCauLinhKien"] = "MES.COMPONENT_DEMAND",
                ["menuSoanTheoLot"] = "MES.COMPONENT_ISSUE",
                ["menuDocumentDesigner"] = "ADMIN.DOCUMENT_DESIGNER",
                ["menuUiDataSourceDesigner"] = "ADMIN.DOCUMENT_DESIGNER",
                ["menuUiMenuDesigner"] = "ADMIN.DOCUMENT_DESIGNER",
                ["menuLabelCenter"] = "ADMIN.DOCUMENT_DESIGNER",
                ["menuPhieuDatHangLinhKienUi"] = PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoFunctionCode,
                ["menuQuyCachDongGoi"] = PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoFunctionCode,
                ["menuCorqRule"] = PCTP.Modules.CustomerOrderPart.CustomerOrderPartService.RuleFn,
                ["menuCorqQueue"] = PCTP.Modules.CustomerOrderPart.CustomerOrderPartService.QueueFn,
                ["menuCorqIssue"] = PCTP.Modules.CustomerOrderPart.CustomerOrderPartService.IssueFn,
                ["menuCorqReceive"] = PCTP.Modules.CustomerOrderPart.CustomerOrderPartService.ReceiveFn,
                ["menuDieuChinhTonKhoLot"] = "WAREHOUSE.STOCK_ADJUST",
                ["menuHangChoGiao"] = "SHIPPING.DISPATCH",
                ["menuIfsMasterDataSync"] = "MASTERDATA.IFS_SYNC",
                // Các mục trước đây không có trong bản đồ nên luôn hiện dù tài khoản không có quyền (chỉ bị chặn khi bấm).
                // Mã chức năng khớp với chức năng mà handler của chính mục đó kiểm khi mở.
                ["menuSalesPartInventoryVariant"] = "MES.IFS_MAP_CENTER",
                ["menuSalesPartManagement"] = "MES.SALES_PART_OVERRIDE",
                ["menuMaBoPhan4"] = "MES.SITE_DEPARTMENT_LINE",
                ["menuMaChuyen5Va3"] = "MES.SITE_DEPARTMENT_LINE",
                ["menuMaHangTheoChuyen"] = "MES.PRODUCTION_LINE_PART",
                ["menuTachLot"] = "HU.FG.SPLIT",
                ["menuGhepLotThuCong"] = "HU.FG.MERGE",
                ["menuTachHuLinhKien"] = "HU.COMPONENT.SPLIT",
                ["menuGhepHuLinhKien"] = "HU.COMPONENT.MERGE",
                ["menuVongDoiHuFg"] = "HU.FG",
                ["menuVongDoiHuLinhKien"] = "HU.COMPONENT",
                ["menuHandlingUnitLabelHistoryComponent"] = "REPORT.TRACEABILITY",
                ["menuBcTruyXuat"] = "REPORT.TRACEABILITY",
                ["menuBcTruyXuatLinhKien"] = "REPORT.COMPONENT_TRACEABILITY",
                ["menuFvnHuQrInspector"] = "REPORT.COMPONENT_TRACEABILITY",
                ["menuBcLichSuKho"] = "REPORT.STOCK_HISTORY",
                ["menuBcLichSuQC"] = "REPORT.QUALITY_HISTORY",
                ["menuMesBomGraphic"] = "MES.BOM_VIEW",
                ["E_NhapTP"] = "WAREHOUSE.RECEIPT",
                ["accordionControlElement_QCDinhHuong"] = "QUALITY.RETURN",
                ["accordionControlElement_QCXacNhanCuoi"] = "QUALITY.RETURN",
                ["trahangngPD"] = "QUALITY.RETURN",
                ["trahangndHVN"] = "QUALITY.RETURN",
                ["accordionControlElement21"] = "SYSTEM.TIME_CONFIG",
                ["accordionControlElement19"] = "LOT.MERGE",
                ["accordionControlElement24"] = "SYSTEM.QR_READER_ADMIN",
                ["acrImageControl"] = "SYSTEM.IMAGE_CONTROL",
                ["cmdRackControl"] = "WAREHOUSE.STOCK_VIEW",
                ["accordionControlElement38"] = "SYSTEM.FIFO_CONFIG",
                ["E_GHHVN_MP"] = "SHIPPING.DISPATCH",
                ["E_GHHVN_SP"] = "SHIPPING.DISPATCH",
                ["HTDelever"] = "SHIPPING.DISPATCH",
                ["accordionControlElement36"] = "WAREHOUSE.STOCK_VIEW",
                ["accordionControlElement37"] = "QUALITY.RETURN",
                ["E_Tracuulotno"] = "REPORT.TRACEABILITY",
                ["E_TKTK"] = "REPORT.STOCK_HISTORY"
            };

        /// <summary>
        /// Mục dùng dữ liệu RIÊNG của nhà máy (handler gọi <c>ResolveDocumentSite</c>). Tài khoản không có Site nào trong phạm vi
        /// quyền thì không mở được mục này, nên ẩn khỏi menu thay vì hiện rồi báo lỗi khi bấm. Mục dùng chung
        /// (Khai báo Site, Đồng bộ IFS, quản trị, đổi mật khẩu, đăng xuất) không nằm ở đây.
        /// </summary>
        private static readonly HashSet<string> SiteScopedMenuItems =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase)
            {
                "menuUploadDonHangKhachHang", "menuPhieuDatHangLinhKienUi", "menuQuyCachDongGoi", "menuHandlingUnitPacking", "menuSlotMesLocation",
                "menuIfsMapCenter", "menuLotCodeRule", "menuLotNoLayout", "menuCustomerDeliveryProfiles",
                "menuSalesPartInventoryVariant", "menuSalesPartManagement", "menuWarehouseIfsMap", "menuWarehouseAreaSetup",
                "menuKhaiBaoChuyenSanXuat", "menuChinhSachTheoDoiBtp", "menuKhaiBaoCaSanXuat", "menuMaHangTheoChuyen",
                "menuLienKetWorkCenter", "menuMaChuyen5Va3", "menuMaBoPhan4", "menuTachLot", "menuGhepLotThuCong",
                "menuTachHuLinhKien", "menuGhepHuLinhKien", "menuVongDoiHuFg", "menuVongDoiHuLinhKien", "accordionControlElement38"
            };

        /// <summary>Thao tác của chính tài khoản đang đăng nhập: luôn hiện, không tính là "việc nghiệp vụ" của nhóm.</summary>
        private static bool IsAccountMenuItem(AccordionControlElement element)
        {
            string name = element == null ? null : element.Name;
            return string.Equals(name, "menuChangePassword", StringComparison.OrdinalIgnoreCase) ||
                   string.Equals(name, "menuSignOut", StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>Số Site tài khoản được cấp (hợp theo mọi chức năng có VIEW) lúc đăng nhập; -1 khi chưa biết / không đọc được.</summary>
        private int _accountSiteCount = -1;

        private AccordionControlElement CreateAiMenuItem(string name, string text, Action open)
        {
            var item = CreateMenuItem(name, text, (s, e) =>
            {
                if (CanOpenSecurityAdministration()) open();
            });
            item.Visible = CanOpenSecurityAdministration();
            return item;
        }

        private AccordionControlElement CreateMenuItem(string name, string text, EventHandler onClick)
        {
            var item = new AccordionControlElement(ElementStyle.Item) { Name = name, Text = text };
            string functionCode;
            EventHandler handler;
            if (string.Equals(name, "menuSecurityAdmin", StringComparison.OrdinalIgnoreCase))
            {
                item.Visible = CanOpenSecurityAdministration();
                handler = (s, e) =>
                {
                    if (!CanOpenSecurityAdministration())
                    {
                        XtraMessageBox.Show(this, "Bạn không có quyền quản trị tài khoản, vai trò hoặc nhật ký.",
                            "PCTP - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return;
                    }
                    onClick?.Invoke(s, e);
                };
            }
            else if (string.Equals(name, "menuYeuCauXuatLinhKien", StringComparison.OrdinalIgnoreCase))
            {
                item.Visible = HasComponentDemandAndIssueAccess();
                handler = (s, e) =>
                {
                    if (!HasComponentDemandAndIssueAccess())
                    {
                        XtraMessageBox.Show(this, "Cần đồng thời quyền xem nhu cầu linh kiện và quyền xem chức năng xuất PART → WIP.",
                            "PCTP - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return;
                    }
                    onClick?.Invoke(s, e);
                };
            }
            else if (MenuFunctionMap.TryGetValue(name, out functionCode))
            {
                item.Visible = UserSession.Current != null && UserSession.Current.HasPermission(functionCode, "VIEW");
                handler = (s, e) =>
                {
                    var session = UserSession.Current;
                    if (session == null || !session.HasPermission(functionCode, "VIEW"))
                    {
                        XtraMessageBox.Show(this, "Bạn không có quyền truy cập chức năng này.",
                            "PCTP - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return;
                    }
                    onClick?.Invoke(s, e);
                };
            }
            else handler = onClick;

            item.Click += handler;
            _menuActions[name] = handler;   // để sơ đồ chức năng mở đúng màn hình (cùng đường kiểm quyền như click thật)
            return item;
        }

        private void ApplyAuthorizationToNavigation()
        {
            foreach (AccordionControlElement root in accordionControl.Elements)
                ApplyAuthorizationElement(root);
        }

        private void ApplyAuthorizationElement(AccordionControlElement item)
        {
            string functionCode;
            if (string.Equals(item.Name, "menuSecurityAdmin", StringComparison.OrdinalIgnoreCase))
                item.Visible = CanOpenSecurityAdministration();
            else if ((item.Name ?? string.Empty).StartsWith("menuAi", StringComparison.Ordinal))
                item.Visible = CanOpenSecurityAdministration();
            else if (string.Equals(item.Name, "menuYeuCauXuatLinhKien", StringComparison.OrdinalIgnoreCase))
                item.Visible = HasComponentDemandAndIssueAccess();
            else if (MenuFunctionMap.TryGetValue(item.Name ?? string.Empty, out functionCode))
                item.Visible = UserSession.Current != null && UserSession.Current.HasPermission(functionCode, "VIEW");

            // Tài khoản không có Site nào trong phạm vi quyền: mục dùng dữ liệu riêng nhà máy không thể mở được.
            if (_accountSiteCount == 0 && SiteScopedMenuItems.Contains(item.Name ?? string.Empty))
                item.Visible = false;

            if (item.Elements.Count > 0)
            {
                foreach (AccordionControlElement child in item.Elements)
                    ApplyAuthorizationElement(child);
                // Groups we own disappear when the user may open nothing inside them. "Sơ đồ chức năng" chỉ là lối vào các mục
                // khác của module nên không tự giữ nhóm; mục đổi mật khẩu / đăng xuất giữ nhóm nhưng không giữ "Sơ đồ chức năng".
                if (AutoHiddenGroups.Contains(item.Name ?? string.Empty))
                {
                    var children = item.Elements.Cast<AccordionControlElement>().ToList();
                    bool hasBusinessItem = children.Any(child => child.Visible && !IsFlowItem(child) && !IsAccountMenuItem(child));
                    foreach (AccordionControlElement flow in children.Where(IsFlowItem))
                        flow.Visible = hasBusinessItem;
                    item.Visible = children.Any(child => child.Visible && !IsFlowItem(child));
                }
            }
        }

        private bool HasComponentDemandAndIssueAccess()
        {
            var session = UserSession.Current;
            return session != null &&
                session.HasPermission("MES.COMPONENT_DEMAND", "VIEW") &&
                session.HasPermission("MES.COMPONENT_ISSUE", "VIEW");
        }

        private bool CanOpenSecurityAdministration()
        {
            var session = UserSession.Current;
            return session != null &&
                (session.HasPermission("ADMIN.USER_MANAGEMENT", "VIEW") ||
                 session.HasPermission("ADMIN.ROLE_MANAGEMENT", "VIEW") ||
                 session.HasPermission("ADMIN.AUDIT", "VIEW"));
        }

        private void OpenSecurityAdministration(object sender, EventArgs e)
        {
            if (!CanOpenSecurityAdministration())
            {
                XtraMessageBox.Show(this, "Bạn không có quyền mở màn hình quản trị.",
                    "PCTP - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new FormSecurityAdministration()), "Quản trị tài khoản & phân quyền");
        }

        private void OpenDocumentDesigner(object sender, EventArgs e)
        {
            // VIEW is checked by the menu map; EDIT / APPROVE are demanded again by DocumentDesignerService and by SQL.
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Framework.Documents.UI.DocumentDesignerForm(
                    PCTP.Modules.MesPlanning.Documents.MesDocumentModule.CreateDesigner(),
                    PCTP.Modules.MesPlanning.Documents.MesDocumentModule.CreateMenuDesigner())),
                "Thiết kế giao diện");
        }

        /// <summary>Tra cứu chỉ đọc lịch sử in tem theo QR HU; in lại vẫn thực hiện từ luồng nghiệp vụ sở hữu tem.</summary>
        private void OpenHandlingUnitLabelHistory(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Shared.Labels.FormHandlingUnitLabelHistory()),
                "Lịch sử in tem HU");
        }

        /// <summary>Trung tâm layout tem dùng chung (Report Designer + xem trước / in thử). VIEW kiểm theo menu; EDIT kiểm lại khi thiết kế / khôi phục.</summary>
        private void OpenLabelCenter(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new PCTP.Shared.Labels.FormLabelCenter()),
                "Thiết kế layout tem");
        }

        /// <summary>Mở công cụ dùng chung kiểm tra JSON/compact QR FVN v3 cho PART/COMPONENT, WIP và FG.</summary>
        private void OpenFvnHuQrInspector(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Shared.Labels.FormFvnLabelInspector()),
                "Kiểm tra QR HU FVN v3");
        }

        /// <summary>
        /// Quy cách đóng gói chuẩn FVN v3. VIEW kiểm theo menu; Site chọn theo phạm vi
        /// của tài khoản (như màn hình PO); thêm / sửa / upload / đồng bộ cần CREATE và được service + SQL kiểm lại.
        /// </summary>
        private void OpenQuyCachDongGoi(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite(PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoFunctionCode);
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Shared.Labels.FormFvnPackagingSpec(site),
                    "PackSpec:" + site);
            }, "Quy cách đóng gói");
        }

        /// <summary>Phiếu đặt hàng linh kiện vẽ từ layout đã duyệt. VIEW + SITE được kiểm lại trong UiScreenRuntime và SQL.</summary>
        private void OpenPhieuDatHangLinhKienUi(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite(PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoFunctionCode);
                if (site == null) return; // user cancelled the site chooser
                string screen = PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoScreenCode;
                FormWindowManager.ShowSingle(this,
                    () => PCTP.Framework.UiLayout.UiLayoutModule.CreateScreenForm(screen, site,
                        ComponentPoActions()),
                    "UiScreen:" + screen);
            }, "Phiếu đặt hàng linh kiện");
        }

        /// <summary>Upload Excel PO + các nút workflow (Kiểm tra / Phát hành / Đóng PO / Hủy PO) của màn hình PO.</summary>
        private static System.Collections.Generic.IEnumerable<PCTP.Framework.UiLayout.UiScreenAction> ComponentPoActions()
        {
            var actions = new System.Collections.Generic.List<PCTP.Framework.UiLayout.UiScreenAction>
            {
                PCTP.Modules.KhoLinhKien.ComponentPoUploadAction.Create(),
                PCTP.Modules.KhoLinhKien.ComponentPoTemplateAction.Create()
            };
            actions.AddRange(PCTP.Modules.KhoLinhKien.ComponentPoWorkflowActions.CreateSteps());
            actions.AddRange(PCTP.Modules.KhoLinhKien.ComponentPoLabelActions.Create());
            actions.Add(PCTP.Modules.KhoLinhKien.ComponentPoShortfallAction.Create());
            actions.Add(PCTP.Modules.KhoLinhKien.ComponentPackSpecAction.Create());
            return actions;
        }

        /// <summary>Khai báo cơ sở dữ liệu (view đã duyệt, tạo màn hình). APPROVE được SQL kiểm lại ở từng thao tác.</summary>
        private void OpenUiDataSourceDesigner(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                using (var form = new PCTP.Framework.UiLayout.UiDataSourceForm(
                    PCTP.Framework.UiLayout.UiLayoutModule.CreateDesigner()))
                    form.ShowDialog(this);
                RefreshUiScreenMenu();   // a screen created in the dialog appears without restarting the app
                AssignDefaultMenuIcons(accordionControl.Elements.Cast<AccordionControlElement>());   // màn mới cũng có icon cùng bộ
            }, "Khai báo cơ sở dữ liệu UI");
        }

        /// <summary>
        /// Rebuilds the "Màn hình UI" group from the approved-screen catalogue (migration 057). Every item calls the same
        /// C# handler with a validated code, so a SQL row cannot supply code or a navigation target. If the catalogue
        /// cannot be read (e.g. migration 057 not applied) the standard menu is left untouched.
        /// </summary>
        private void RefreshUiScreenMenu()
        {
            try
            {
                if (UserSession.Current == null) return;
                var screens = PCTP.Framework.UiLayout.UiLayoutModule.CreateCatalog().List()
                    .Where(x => !string.Equals(x.ScreenCode,
                        PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoScreenCode, StringComparison.Ordinal))   // has its own menu item
                    .Where(x => !PCTP.Framework.UiLayout.UiMenuScreenKey.IsRetired(x.ScreenCode))
                    .OrderBy(x => PCTP.Framework.UiLayout.UiMenuScreenKey.ProductionOrder(x.ScreenCode))
                    .ToList();
                // Màn hình sản xuất được gắn vào nhóm "Sản xuất": gỡ bản cũ trước khi dựng lại để không bị nhân đôi.
                if (_menuSanXuat != null)
                    foreach (var stale in _menuSanXuat.Elements.Cast<AccordionControlElement>()
                        .Where(x => x.Name != null && x.Name.StartsWith(PCTP.Framework.UiLayout.UiMenuScreenKey.Prefix, StringComparison.Ordinal))
                        .ToList())
                        _menuSanXuat.Elements.Remove(stale);
                if (_menuUiScreens == null)
                    _menuUiScreens = new AccordionControlElement(ElementStyle.Group)
                    {
                        Name = "menuUiScreens",
                        Text = "Màn hình UI",
                        Expanded = true
                    };
                _menuUiScreens.Elements.Clear();
                foreach (var screen in screens)
                {
                    string code = screen.ScreenCode;
                    // A menu profile may already have moved this item elsewhere: do not create a second copy.
                    if (FindMenuItem(accordionControl.Elements.Cast<AccordionControlElement>(), "menuUiScreen_" + code) != null) continue;
                    var item = CreateMenuItem("menuUiScreen_" + code, screen.Title, (s, e) => OpenUiScreenByCode(code));
                    if (_menuSanXuat != null && PCTP.Framework.UiLayout.UiMenuScreenKey.IsProductionScreen(code))
                    {
                        // Chèn tạm trước "Điều hành sản xuất MES"; thứ tự cuối cùng do OrderProductionMenu quyết định.
                        int slot = ProductionInsertIndex();
                        if (slot >= 0) _menuSanXuat.Elements.Insert(slot, item); else _menuSanXuat.Elements.Add(item);
                    }
                    else _menuUiScreens.Elements.Add(item);
                }
                bool attached = _menuUiScreens.OwnerElement == mainAccordionGroup;
                if (_menuUiScreens.Elements.Count > 0 && !attached)
                {
                    // "Màn hình UI" đứng trước hai nhóm thiết lập: re-append "Thiết lập master" và "Cấu hình hệ thống" sau nó.
                    mainAccordionGroup.Elements.Remove(_menuIfsMap);
                    mainAccordionGroup.Elements.Remove(_menuQuanTri);
                    mainAccordionGroup.Elements.Add(_menuUiScreens);
                    mainAccordionGroup.Elements.Add(_menuIfsMap);
                    mainAccordionGroup.Elements.Add(_menuQuanTri);
                }
                else if (_menuUiScreens.Elements.Count == 0 && attached) mainAccordionGroup.Elements.Remove(_menuUiScreens);
                OrderProductionMenu();
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("UI screen menu skipped: " + ex.GetBaseException().Message);
            }
        }

        /// <summary>
        /// Thứ tự cố định của nhóm Sản xuất (không phụ thuộc thứ tự chèn theo tên): Sơ đồ chức năng, Control Tower,
        /// Kế hoạch, Điều hành (sở hữu chuyển trạng thái lệnh), BOM. Mục lạ giữ nguyên thứ tự tương đối, đứng cuối.
        /// Chạy trước ApplyMenuProfile nên thứ tự do menu designer lưu vẫn được ưu tiên.
        /// </summary>
        private static readonly string[] ProductionMenuOrder =
        {
            "menuMesProductionFlow",
            "menuUiScreen_PRODUCTION_PLAN",
            "menuDieuHanhSanXuat",
            "menuMesBomGraphic"
        };

        private void OrderProductionMenu()
        {
            if (_menuSanXuat == null) return;
            string flowName = ModuleFlowCatalog.MenuItemName(ModuleFlowCatalog.SanXuat);
            var kids = _menuSanXuat.Elements.Cast<AccordionControlElement>().ToList();
            Func<AccordionControlElement, int> rank = x =>
            {
                if (x.Name == flowName) return 0;
                int i = Array.IndexOf(ProductionMenuOrder, x.Name);
                return i < 0 ? int.MaxValue : i;
            };
            var sorted = kids.Select((x, i) => new { x, i }).OrderBy(t => rank(t.x)).ThenBy(t => t.i).Select(t => t.x).ToList();
            if (sorted.SequenceEqual(kids)) return;
            _menuSanXuat.Elements.Clear();
            foreach (var item in sorted) _menuSanXuat.Elements.Add(item);
        }

        /// <summary>Vị trí chèn màn hình sản xuất: ngay trước mục Điều hành; -1 nếu không tìm thấy (thêm cuối nhóm).</summary>
        private int ProductionInsertIndex()
        {
            var kids = _menuSanXuat.Elements.Cast<AccordionControlElement>().ToList();
            return kids.FindIndex(x => string.Equals(x.Name, "menuDieuHanhSanXuat", StringComparison.Ordinal));
        }

        /// <summary>
        /// Generic "open UI screen by code". The code must be in the catalogue SQL lists for this user; Site scope for the
        /// screen's own function code is chosen/checked like every other screen, and SQL re-checks VIEW on load.
        /// Deliberately does not go through OpenFromMenu: its title-to-permission guess must never see a screen title.
        /// </summary>
        private void OpenUiScreenByCode(string screenCode)
        {
            try
            {
                var info = PCTP.Framework.UiLayout.UiLayoutModule.CreateCatalog().Find(screenCode);
                string site = ResolveDocumentSite(info.ViewFunctionCode);
                if (site == null) return; // user cancelled the site chooser
                // Kế hoạch / Lệnh sản xuất (migration 066) có nút riêng: upload Excel, workflow, in tem thùng / palet.
                System.Collections.Generic.IEnumerable<PCTP.Framework.UiLayout.UiScreenAction> actions =
                    PCTP.Modules.MesPlanning.ProductionScreenActions.Handles(info.ScreenCode)
                        ? PCTP.Modules.MesPlanning.ProductionScreenActions.For(info.ScreenCode)
                        : null;
                FormWindowManager.ShowSingle(this,
                    () => PCTP.Framework.UiLayout.UiLayoutModule.CreateScreenForm(info.ScreenCode, site, actions),
                    "UiScreen:" + info.ScreenCode);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không thể mở màn hình.\r\n\r\n" + ex.Message,
                    "Màn hình UI", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void OpenChangePassword(object sender, EventArgs e)
        {
            using (var dialog = new ChangePasswordDialog(false))
            {
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                try
                {
                    var auth = new AuthenticationService(new AuthenticationRepository());
                    var current = UserSession.Current;
                    auth.ChangePassword(current, dialog.CurrentPassword, dialog.NewPassword);
                    UserSession.SignIn(auth.Authenticate(current.UserName, dialog.NewPassword));
                    XtraMessageBox.Show(this, "Đã cập nhật mật khẩu.", "MES",
                        MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
                catch (Exception ex)
                {
                    XtraMessageBox.Show(this, ex.Message, "Đổi mật khẩu",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            }
        }

        private void OpenSignOut(object sender, EventArgs e)
        {
            if (XtraMessageBox.Show(this, "Bạn muốn đăng xuất khỏi MES?", "Đăng xuất",
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            UserSession.SignOut();
            Application.Restart();
            Close();
        }

        /// <summary>Mở 1 màn hình từ menu; lỗi hiển thị thông báo thay vì làm sập Shell.</summary>
        private void OpenFromMenu(Action open, string title)
        {
            try
            {
                string functionCode = ResolveFunctionCodeFromTitle(title);
                if (!string.IsNullOrWhiteSpace(functionCode))
                    (UserSession.Current ?? throw new UnauthorizedAccessException("Chưa đăng nhập."))
                        .DemandPermission(functionCode, "VIEW");
                open();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this,
                    "Không thể mở màn hình.\r\n\r\n" + ex.Message,
                    title,
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Warning);
            }
        }

        private static string ResolveFunctionCodeFromTitle(string title)
        {
            if (string.IsNullOrWhiteSpace(title)) return null;
            if (title.IndexOf("Trung tâm đồng bộ", StringComparison.OrdinalIgnoreCase) >= 0) return "MES.IFS_MAP_CENTER";
            if (title.IndexOf("Map Kho PCTP", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.WAREHOUSE_IFS_MAP";
            if (title.IndexOf("Khu vực (Area)", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.WAREHOUSE_IFS_MAP";
            if (title.IndexOf("Map Slot", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.SLOT_MES_LOCATION";
            if (title.IndexOf("Kho linh kiện", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.COMPONENT_STOCK";
            if (title.IndexOf("Điều hành sản xuất", StringComparison.OrdinalIgnoreCase) >= 0) return "MES.PRODUCTION_EXECUTION";
            if (title.IndexOf("Upload kế hoạch", StringComparison.OrdinalIgnoreCase) >= 0) return "MES.PLAN_UPLOAD";
            if (title.IndexOf("Khai báo chuyền", StringComparison.OrdinalIgnoreCase) >= 0) return "MES.PLAN_UPLOAD";
            if (title.IndexOf("Nhận linh kiện", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.RECEIPT";
            if (title.IndexOf("Phiếu đặt hàng", StringComparison.OrdinalIgnoreCase) >= 0) return PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoFunctionCode;
            if (title.IndexOf("Quy cách đóng gói", StringComparison.OrdinalIgnoreCase) >= 0) return PCTP.Framework.UiLayout.UiLayoutModule.ComponentPoFunctionCode;
            if (title.IndexOf("linh kiện", StringComparison.OrdinalIgnoreCase) >= 0 && title.IndexOf("Truy xuất", StringComparison.OrdinalIgnoreCase) < 0) return "MES.COMPONENT_ISSUE";
            if (title.IndexOf("Tách LOT", StringComparison.OrdinalIgnoreCase) >= 0) return "LOT.SPLIT";
            if (title.IndexOf("Ghép LOT", StringComparison.OrdinalIgnoreCase) >= 0) return "LOT.MERGE";
            if (title.IndexOf("Truy xuất", StringComparison.OrdinalIgnoreCase) >= 0 || title.IndexOf("Tra cứu LOT", StringComparison.OrdinalIgnoreCase) >= 0) return "REPORT.TRACEABILITY";
            if (title.IndexOf("Lịch sử kho", StringComparison.OrdinalIgnoreCase) >= 0) return "REPORT.STOCK_HISTORY";
            if (title.IndexOf("Lịch sử QC", StringComparison.OrdinalIgnoreCase) >= 0) return "REPORT.QUALITY_HISTORY";
            if (title.IndexOf("điều chuyển", StringComparison.OrdinalIgnoreCase) >= 0 || title.IndexOf("thu hồi hàng", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.MOVE";
            if (title.IndexOf("Tồn kho", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.STOCK_VIEW";
            if (title.IndexOf("Điều chỉnh tồn", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.STOCK_ADJUST";
            if (title.IndexOf("IFS", StringComparison.OrdinalIgnoreCase) >= 0) return "MASTERDATA.IFS_SYNC";
            if (title.IndexOf("Hàng chờ giao", StringComparison.OrdinalIgnoreCase) >= 0) return "SHIPPING.DISPATCH";
            if (title.IndexOf("Nhập kho", StringComparison.OrdinalIgnoreCase) >= 0) return "WAREHOUSE.RECEIPT";
            return null;
        }

        // ── Handlers ────────────────────────────────────────────────────

        private void OpenNhapThanhPhamQr()
        {
            OpenFromMenu(OpenNhapKhoFromDashboard, "Nhập kho");
        }

        private void OpenTachLot(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new FormTachLotGiaoHang(true)), "Tách HU / In tem mới");
        }

        private void OpenGhepLotThuCong(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new FormGhepLotThuCong()), "Ghép HU thủ công");
        }

        private void OpenTraCuuLot()
        {
            OpenFromMenu(() => BaoCaoNavigator.OpenTraceability(this, null), "Tra cứu LOT");
        }

        private void OpenBaoCaoTongHop()
        {
            OpenFromMenu(() => BaoCaoNavigator.OpenMain(this), "Thống kê / báo cáo");
        }

        private void OpenDieuHanhSanXuat(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new FormDieuHanhSanXuat()), "Điều hành sản xuất MES");
        }

        private void OpenBaoCaoTruyXuatLinhKien(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new FormTruyXuatLinhKien()), "Truy xuất linh kiện / LOT sản xuất");
        }

        private void OpenBaoCaoLichSuKho(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new FormBaoCaoStockHistory()), "Lịch sử kho");
        }

        private void OpenBaoCaoLichSuQC(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new FormBaoCaoQualityHistory()), "Lịch sử QC");
        }

        private void OpenChuyenHangNoiBo(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new PCTP.Modules.XuatKho.FormChuyenHangNoiBo()), "Chuyển hàng sang vị trí nội bộ");
        }

        private void OpenThuHoiHangNoiBo(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new PCTP.Modules.XuatKho.FormThuHoiHangNoiBo()), "Thu hồi hàng từ vị trí nội bộ về kho");
        }

        private void OpenTonKhoThanhPham(object sender, EventArgs e)
        {
            // lotFilter rỗng → chế độ xem "Tồn kho hiện tại" (không phải điều chỉnh 1 LOT).
            OpenFromMenu(() => TONKHOTP.ShowForLot(this, string.Empty), "Tồn kho thành phẩm");
        }

        private void OpenKhoLinhKien(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.KhoLinhKien.UI.FormKhoLinhKien()),
                "Kho linh kiện PART");
        }

        /// <summary>
        /// Khuôn menu DUY NHẤT cho vòng đời HU: Tách / Ghép / Vòng đời. Hiển thị theo quyền của từng miền (HU.FG* hoặc HU.COMPONENT*),
        /// tên nhóm giữ nguyên (menuXuLyLot / menuXuLyHuLinhKien) để cơ chế tự ẩn nhóm rỗng vẫn chạy.
        /// </summary>
        private AccordionControlElement CreateHuLifecycleGroup(PCTP.Shared.HuDomain domain)
        {
            var p = PCTP.Shared.HuDomainProfile.For(domain);
            bool fg = domain == PCTP.Shared.HuDomain.FinishedGood;
            var group = new AccordionControlElement(ElementStyle.Group)
            {
                Name = fg ? "menuXuLyLot" : "menuXuLyHuLinhKien",
                Text = p.GroupText,
                Expanded = true
            };
            group.Elements.Add(CreateMenuItem(fg ? "menuTachLot" : "menuTachHuLinhKien", p.MenuText(PCTP.Shared.HuOperation.Split),
                (s, e) => OpenHuOperation(domain, PCTP.Shared.HuOperation.Split)));
            group.Elements.Add(CreateMenuItem(fg ? "menuGhepLotThuCong" : "menuGhepHuLinhKien", p.MenuText(PCTP.Shared.HuOperation.Merge),
                (s, e) => OpenHuOperation(domain, PCTP.Shared.HuOperation.Merge)));
            group.Elements.Add(CreateMenuItem(fg ? "menuVongDoiHuFg" : "menuVongDoiHuLinhKien", p.MenuText(PCTP.Shared.HuOperation.Lifecycle),
                (s, e) => OpenHuOperation(domain, PCTP.Shared.HuOperation.Lifecycle)));
            return group;
        }

        /// <summary>Một điểm vào cho mọi thao tác HU; kiểm quyền hành động (VIEW/CREATE) + phạm vi Site theo hồ sơ miền trước khi mở.</summary>
        private void OpenHuOperation(PCTP.Shared.HuDomain domain, PCTP.Shared.HuOperation op)
        {
            var p = PCTP.Shared.HuDomainProfile.For(domain);
            string title = p.MenuText(op);
            OpenFromMenu(() =>
            {
                // Menu chỉ cần VIEW để hiện; thao tác Tách/Ghép cần thêm CREATE. Phạm vi Site do từng màn đích kiểm (cùng cách cũ).
                var session = UserSession.Current ?? throw new UnauthorizedAccessException("Chưa đăng nhập.");
                if (!session.HasPermission(p.FunctionFor(op), p.ActionFor(op)))
                    throw new UnauthorizedAccessException("Bạn không có quyền " + p.ActionFor(op) + " cho chức năng \"" + title + "\".");
                if (op == PCTP.Shared.HuOperation.Lifecycle)
                {
                    // Sổ vòng đời theo QR dùng CHUNG một form cho hai miền (lọc theo loại LOT); quyền VIEW + phạm vi Site theo hồ sơ miền.
                    string site = AppSettingsSiteContext.Default.SiteCode;
                    AuthorizationGuard.DemandActionAndScope(p.FunctionFor(op), "VIEW", "SITE", site, site);
                    using (var form = new PCTP.Modules.GiaoHangKhach.SubForm.FormHuLifecycle(domain, site)) form.ShowDialog(this);
                }
                else if (domain == PCTP.Shared.HuDomain.FinishedGood)
                {
                    if (op == PCTP.Shared.HuOperation.Split) OpenTachLot(null, EventArgs.Empty);
                    else OpenGhepLotThuCong(null, EventArgs.Empty);
                }
                else
                {
                    if (op == PCTP.Shared.HuOperation.Split) OpenTachHuLinhKien(null, EventArgs.Empty);
                    else OpenGhepHuLinhKien(null, EventArgs.Empty);
                }
            }, title);
        }

        /// <summary>Mở màn tách tem linh kiện dùng chung HU service; Site lấy từ phạm vi HU.COMPONENT.</summary>
        private void OpenTachHuLinhKien(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("HU.COMPONENT.SPLIT");
                if (site == null) return;
                var service = new PCTP.Modules.MesPlanning.ComponentDemandService(
                    new PCTP.Modules.MesPlanning.ComponentDemandRepository());
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.MesPlanning.UI.FormTachTemLinhKien(service, site),
                    "Tách HU linh kiện");
            }, "Tách HU linh kiện");
        }

        /// <summary>Mở điểm vào chuyên dụng để chọn PO rồi thao tác ghép tại sổ Vòng đời HU; không mở console điều hành kho.</summary>
        private void OpenGhepHuLinhKien(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.KhoLinhKien.UI.FormGhepHuLinhKien()),
                "Ghép HU linh kiện");
        }

        /// <summary>Vùng PART / WIP / FG gán cho Kho, Rack / Slot kế thừa (màn từng Slot: nút "Chi tiết Slot…"; Location IFS do Kho quyết định). Quyền WAREHOUSE.SLOT_MES_LOCATION (VIEW/EDIT + SITE).</summary>
        private void OpenSlotMesLocation(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("WAREHOUSE.SLOT_MES_LOCATION");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.KhoLinhKien.UI.FormWarehouseRackArea(site),
                    "WarehouseRackArea:" + site);
            }, "Vùng ↔ Kho ↔ Rack");
        }

        /// <summary>Trung tâm đồng bộ &amp; map IFS (hub): số liệu map từng công đoạn của một Site. Quyền MES.IFS_MAP_CENTER (VIEW + SITE).</summary>
        private void OpenIfsMapCenter(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.IFS_MAP_CENTER");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormIfsMapCenter(site),
                    "IfsMapCenter:" + site);
            }, "Trung tâm đồng bộ & Map IFS");
        }

        /// <summary>Quy tắc mã LOT / Lô sản xuất theo Site (Draft → Validated → Published → Retired). Quyền MES.LOT_CODE_RULE (VIEW/EDIT + SITE).</summary>
        private void OpenLotCodeRuleAdmin(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.LOT_CODE_RULE");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormLotCodeRuleAdmin(site),
                    "LotCodeRule:" + site);
            }, "Quy tắc mã LOT / Lô sản xuất");
        }

        /// <summary>Cấu trúc LotNo nội bộ theo Site + LotType; tách biệt mã LOT nghiệp vụ. Quyền MES.IFS_MAP_CENTER (VIEW/EDIT + SITE).</summary>
        private void OpenLotNoLayoutAdmin(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.IFS_MAP_CENTER");
                if (site == null) return;
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormLotNoLayoutAdmin(site),
                    "LotNoLayout:" + site);
            }, "Cấu trúc LOT nội bộ");
        }

        /// <summary>Mở trực tiếp danh sách khách hàng theo Site để khai báo Customer Map và Delivery Profile.</summary>
        private void OpenCustomerDeliveryProfiles(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.IFS_MAP_CENTER");
                if (site == null) return;
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormCustomerIfsMap(site),
                    "CustomerDeliveryProfiles:" + site);
            }, "Khách hàng & Delivery Profile theo Site");
        }

        /// <summary>Quản lý các Inventory Part biến thể do MES cho phép giao theo CatalogNo; IFS default vẫn do IFS quản lý.</summary>
        private void OpenSalesPartInventoryVariant(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.IFS_MAP_CENTER");
                if (site == null) return;
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormSalesPartInventoryVariant(site),
                    "SalesPartInventoryVariant:" + site);
            }, "Quản lý biến thể Inventory Part theo Sales Part");
        }

        /// <summary>Xem IFS Sales Part / Cross Reference đã đồng bộ và điều chỉnh riêng ở PC-TP (không ghi ngược IFS). Quyền MES.SALES_PART_OVERRIDE (VIEW/CREATE + SITE).</summary>
        private void OpenSalesPartManagement(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.SALES_PART_OVERRIDE");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormSalesPartManagement(site),
                    "SalesPartManagement:" + site);
            }, "Mã bán / Mã khách IFS");
        }

        /// <summary>Map Kho PCTP (dbo.FVN_Warehouse) ↔ Kho IFS của một Site. Quyền WAREHOUSE.WAREHOUSE_IFS_MAP (VIEW/EDIT + SITE).</summary>
        private void OpenWarehouseIfsMap(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("WAREHOUSE.WAREHOUSE_IFS_MAP");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormWarehouseIfsMap(site),
                    "WarehouseIfsMap:" + site);
            }, "Map Kho PCTP ↔ Kho IFS");
        }

        /// <summary>Khu vực (Area) PART / WIP / FG của một Site: gán Kho vào khu vực. Quyền WAREHOUSE.WAREHOUSE_IFS_MAP (VIEW xem / EDIT gán + SITE).</summary>
        private void OpenWarehouseAreaSetup(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("WAREHOUSE.WAREHOUSE_IFS_MAP");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormWarehouseAreaSetup(site),
                    "WarehouseAreaSetup:" + site);
            }, "Khu vực (Area): gán Kho vào PART / WIP / FG");
        }

        private void OpenNhanLinhKien(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.KhoLinhKien.UI.FormKiemKeHangVeList()),
                "Kiểm kê hàng về");
        }

        /// <summary>Gán IFS.FVN_ProductionLine (SiteCode + ProductionLineCode) sang mã LOT 3 ký tự / bộ phận 4 ký tự. Quyền riêng MES.PRODUCTION_LINE_SETUP (VIEW/CREATE + SITE).</summary>
        private void OpenKhaiBaoChuyenSanXuat(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.PRODUCTION_LINE_SETUP");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.MesPlanning.UI.FormProductionLineSetup(site),
                    "ProductionLineSetup:" + site);
            }, "Khai báo chuyền sản xuất");
        }

        /// <summary>Chính sách theo dõi bán thành phẩm theo Site/Chuyền/Công đoạn/Mã (TRACKED = theo dõi tại WIP; VIRTUAL = không theo dõi, bung BOM xuống linh kiện; NO_TRACK = kho chủ động cấp). Dùng quyền MES.PRODUCTION_LINE_SETUP.</summary>
        private void OpenChinhSachTheoDoiBtp(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.PRODUCTION_LINE_SETUP");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.MesPlanning.UI.FormProductionPartTrackingPolicy(site),
                    "ProductionPartTrackingPolicy:" + site);
            }, "Chính sách theo dõi bán thành phẩm");
        }

        /// <summary>Ca sản xuất theo Site (MES.FVN_ProductionShift, nguồn Bravo B20Shift) và Gear dùng chung (dbo.FVN_Gear, nguồn Bravo B20Gear). Ca cần có trước khi upload kế hoạch sản xuất. Quyền MES.PRODUCTION_SHIFT_SETUP (Site) và MES.GEAR_SETUP.</summary>
        private void OpenKhaiBaoCaSanXuat(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.PRODUCTION_SHIFT_SETUP");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.MesPlanning.UI.FormShiftGearSetup(site),
                    "ShiftGearSetup:" + site);
            }, "Khai báo ca sản xuất & Gear");
        }

        /// <summary>Xem Production Line by Part đã đồng bộ từ IFS và điều chỉnh riêng ở PC-TP (không ghi ngược IFS). Quyền MES.PRODUCTION_LINE_PART (VIEW/CREATE + SITE).</summary>
        private void OpenMaHangTheoChuyen(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.PRODUCTION_LINE_PART");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.MesPlanning.UI.FormProductionLinePart(site),
                    "ProductionLinePart:" + site);
            }, "Mã hàng theo chuyền");
        }

        /// <summary>Danh sách Site PCTP được phép (dbo.FVN_PCTPSite): cho phép / bật / tạm ngưng / đổi tên. Quyền MES.SITE_SETUP; Site chỉ cho phép khi đã đồng bộ từ IFS.</summary>
        private void OpenKhaiBaoSite(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.IfsSync.FormSiteSetup(),
                "SiteSetup"),
                "Khai báo Site MES");
        }

        /// <summary>Liên kết Work Center IFS với bộ phận PCTP của Site; SQL chặn khi lệch chuyền IFS với mapping. Quyền MES.SITE_DEPARTMENT_LINE (VIEW/EDIT + SITE).</summary>
        private void OpenLienKetWorkCenter(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.SITE_DEPARTMENT_LINE");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormWorkCenterDepartmentLink(site),
                    "WorkCenterLink:" + site);
            }, "Liên kết Work Center");
        }

        /// <summary>Đối chiếu và sinh mã chuyền 5 ký tự (tham chiếu) ↔ 3 ký tự (LOT). Quyền MES.SITE_DEPARTMENT_LINE (VIEW/EDIT + SITE).</summary>
        private void OpenMaChuyen5Va3(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.SITE_DEPARTMENT_LINE");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormLineCodeCrossRef(site),
                    "LineCodeCrossRef:" + site);
            }, "Mã chuyền 5 ký tự ↔ 3 ký tự");
        }

        private void OpenMaBoPhan4(object sender, EventArgs e)
        {
            OpenFromMenu(() =>
            {
                string site = ResolveDocumentSite("MES.SITE_DEPARTMENT_LINE");
                if (site == null) return; // user cancelled the site chooser
                FormWindowManager.ShowSingle(this,
                    () => new PCTP.Modules.IfsSync.FormDepartmentCodeCrossRef(site),
                    "DepartmentCodeCrossRef:" + site);
            }, "Work Center IFS ↔ mã bộ phận 4 ký tự");
        }

        private void OpenUnifiedHistory(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Modules.DataLifecycle.FormUnifiedHistory()), "Tra cứu lịch sử thống nhất");
        }

        private void OpenDataLifecycleAdmin(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Modules.DataLifecycle.FormDataLifecycleAdmin()), "Vòng đời dữ liệu 20 năm");
        }

        private void OpenCorqRules(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Modules.CustomerOrderPart.FormCustomerOrderPartRules()), "Rule PART → FG theo khách (đơn hàng)");
        }

        private void OpenCorqQueue(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Modules.CustomerOrderPart.FormCustomerOrderPartQueue()), "Yêu cầu xuất PART theo đơn khách (CORQ)");
        }

        private void OpenCorqReceive(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this,
                () => new PCTP.Modules.CustomerOrderPart.FormCustomerOrderPartReceive()), "Nhận hàng PART → FG theo đơn khách");
        }

        /// <summary>Mở danh sách CORQ; người dùng chọn request rồi bấm "Quét xuất PART → FG" (màn quét luôn gắn với một request).</summary>
        private void OpenCorqIssue(object sender, EventArgs e)
        {
            OpenCorqQueue(sender, e);
        }

        private void OpenSoanTheoLot(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.MesPlanning.UI.FormLotPlanPicking()),
                "Soạn linh kiện theo LOT");
        }

        private void OpenYeuCauXuatLinhKien(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.MesPlanning.UI.FormYeuCauVaXuatLinhKien()),
                "Yêu cầu / Xuất linh kiện");
        }

        /// <summary>
        /// Chứng từ kho linh kiện TỰ KHAI BÁO (migration 196): cấp mã NO_TRACK, cấp bổ sung ngoài BOM, trả thừa về PART.
        /// Không còn liệt kê nhu cầu BOM sinh từ Firm (phần đó nằm ở Control Tower và màn "Yêu cầu / Xuất linh kiện PART → WIP").
        /// </summary>
        private void OpenChungTuYeuCauLinhKien(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.MesPlanning.UI.FormChungTuKhoLinhKien()),
                "Chứng từ kho linh kiện");
        }

        // SQL menu metadata can only reposition this explicit C# allow-list of existing shell items.
        // A database row cannot create a new navigation target or supply an event handler.
        private static readonly Dictionary<string, string> DocumentMenuItemMap =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                [PCTP.Modules.MesPlanning.Documents.ComponentDemandDefinition.ModuleCode] = "menuChungTuYeuCauLinhKien"
            };

        private AccordionControlElement ResolveMenuGroup(string menuGroup)
        {
            switch (menuGroup)
            {
                case "NHAPKHO": return NHAccordionControlElement;       // Thành phẩm › Nhập thành phẩm
                case "KHO": return _menuKho;                            // Thành phẩm › Kho & Slot thành phẩm
                case "GIAOHANG": return accordionControlElement22;      // Giao hàng
                case "BAOCAO": return accordionControlElement28;        // Thành phẩm › Tra cứu & Báo cáo
                case "CONGCU": return _menuQuanTri;                     // Cấu hình hệ thống (nhóm "Công Cụ" cũ đã giải thể)
                default: return null;
            }
        }

        private static AccordionControlElement FindMenuItem(IEnumerable<AccordionControlElement> elements, string name)
        {
            foreach (AccordionControlElement element in elements)
            {
                if (string.Equals(element.Name, name, StringComparison.OrdinalIgnoreCase)) return element;
                var child = FindMenuItem(element.Elements.Cast<AccordionControlElement>(), name);
                if (child != null) return child;
            }
            return null;
        }

        /// <summary>
        /// Applies presentation configuration only to known C# menu items and preserves the prior authorization result.
        /// </summary>
        private void ApplyDocumentMenuConfiguration()
        {
            var session = UserSession.Current;
            if (session == null) return;
            var entries = PCTP.Modules.MesPlanning.Documents.MesDocumentModule.ResolveShellMenu(
                functionCode => session.HasPermission(functionCode, "VIEW"));
            var touched = new Dictionary<AccordionControlElement, List<KeyValuePair<AccordionControlElement, int>>>();
            foreach (var entry in entries)
            {
                string itemName;
                if (!DocumentMenuItemMap.TryGetValue(entry.ModuleCode, out itemName)) continue;
                var item = FindMenuItem(accordionControl.Elements.Cast<AccordionControlElement>(), itemName);
                var target = ResolveMenuGroup(entry.MenuGroup);
                if (item == null || target == null) continue;

                // Never turn a hidden (unauthorized) item visible again.
                item.Visible = item.Visible && entry.IsActive;
                if (item.OwnerElement != target)
                {
                    if (item.OwnerElement != null) item.OwnerElement.Elements.Remove(item);
                    target.Elements.Add(item);
                }
                List<KeyValuePair<AccordionControlElement, int>> groupItems;
                if (!touched.TryGetValue(target, out groupItems))
                    touched[target] = groupItems = new List<KeyValuePair<AccordionControlElement, int>>();
                groupItems.Add(new KeyValuePair<AccordionControlElement, int>(item, entry.SequenceNo));
            }

            foreach (var group in touched)
                foreach (var item in group.Value.OrderBy(x => x.Value))
                {
                    group.Key.Elements.Remove(item.Key);
                    group.Key.Elements.Add(item.Key);
                }
        }

        /// <summary>
        /// Site to open a site-specific screen for. One source for the whole session (<see cref="ActiveSiteStore"/>): the working
        /// Site is reused when the user may read it for this function; the only allowed Site is used without asking; otherwise
        /// the user is asked once and the choice becomes the working Site everywhere. Returns null when the chooser is cancelled.
        /// Reads site from SiteCode, from ScopeValue of SITE scopes, and expands ALL scopes to the active sites
        /// (see <see cref="DocumentSiteResolver"/>).
        /// </summary>
        private string ResolveDocumentSite(string functionCode)
        {
            var session = UserSession.Current ?? throw new UnauthorizedAccessException("Chưa đăng nhập.");
            var sites = DocumentSiteResolver.Candidates(session, functionCode, LoadActiveSites);
            if (sites.Count == 0)
                throw new UnauthorizedAccessException("Tài khoản chưa được gán Site cho chức năng " + functionCode +
                    ". Cần cấp phạm vi dữ liệu SITE (hoặc ALL) cho chức năng này ở màn hình phân quyền.");

            string active = ActiveSiteStore.Current;
            if (!string.IsNullOrWhiteSpace(active) && sites.Contains(active, StringComparer.OrdinalIgnoreCase))
                return sites.First(x => string.Equals(x, active, StringComparison.OrdinalIgnoreCase));

            if (sites.Count == 1)
            {
                if (string.IsNullOrWhiteSpace(active)) ActiveSiteStore.Set(sites[0]);
                return sites[0];
            }

            string chosen = PickSite(sites, functionCode);
            if (chosen != null) ActiveSiteStore.Set(chosen);
            return chosen;
        }

        private static IEnumerable<string> LoadActiveSites()
        {
            string connectionString = System.Configuration.ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            var sites = new List<string>();
            using (var cn = new System.Data.SqlClient.SqlConnection(connectionString))
            using (var cmd = new System.Data.SqlClient.SqlCommand(
                "SELECT SiteCode FROM dbo.vFVN_Site WHERE SiteStatus = N'OK' ORDER BY SiteCode", cn))
            {
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                    while (rd.Read()) sites.Add(rd.GetString(0));
            }
            return sites;
        }

        /// <summary>
        /// Không hỏi Site khi mở phần mềm: ba nhà máy dùng chung nhiều dữ liệu nên Site không phải "chế độ" của cả phiên.
        /// Chỉ (1) tự đặt Site khi tài khoản có đúng một Site hợp lệ và (2) đăng ký <see cref="ActiveSiteStore.Resolver"/> để
        /// hỏi MỘT lần, đúng lúc một chức năng cần dữ liệu riêng của nhà máy. Site không gắn theo máy (máy dùng chung nhiều nhà máy): chỉ theo quyền SITE của tài khoản.
        /// </summary>
        private void EnsureActiveSite()
        {
            ActiveSiteStore.ChangeGuard = null;   // gỡ chốt của phiên trước trước khi Clear
            ActiveSiteStore.Clear();
            ActiveSiteStore.Resolver = null;
            _accountSiteCount = -1;
            try
            {
                var session = UserSession.Current;
                if (session == null) return;
                // Site làm việc không gắn với một màn hình: lấy hợp các Site tài khoản được cấp ở MỌI chức năng mà nó có quyền xem
                // (trước đây chỉ xét WAREHOUSE.STOCK_VIEW nên tài khoản chỉ được cấp Giao hàng / MES bị coi là chưa có Site nào).
                var sites = DocumentSiteResolver.CandidatesAcrossFunctions(session, LoadActiveSites);
                _accountSiteCount = sites.Count;   // menu ẩn các mục dữ liệu riêng nhà máy khi tài khoản không có Site nào
                if (sites.Count == 1)
                {
                    ActiveSiteStore.Set(sites[0]);
                }
                else if (sites.Count > 1)
                {
                    // Nhiều Site: dùng lại Site làm việc gần nhất CỦA TÀI KHOẢN NÀY (máy dùng chung nên nhớ theo tài khoản),
                    // chỉ khi Site đó vẫn nằm trong quyền hiện tại. Không có thì để trống - KHÔNG hỏi khi mở phần mềm.
                    string saved = SitePreferenceStore.Load(session.UserName);
                    string match = saved == null ? null : sites.FirstOrDefault(x => string.Equals(x, saved, StringComparison.OrdinalIgnoreCase));
                    if (match != null) ActiveSiteStore.Set(match);
                }
                ActiveSiteStore.Resolver = ResolveSiteOnDemand;
                ActiveSiteStore.ChangeGuard = GuardSiteChange;   // mọi đường đổi Site (nút Site, ô chọn Site trong form...) đều qua chốt này
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("EnsureActiveSite: " + ex.Message);
            }
        }

        /// <summary>Hỏi Site một lần khi dữ liệu riêng nhà máy cần (gọi từ tầng dịch vụ/repository kho). Luôn chạy trên luồng UI.</summary>
        private string ResolveSiteOnDemand(string functionCode)
        {
            if (IsDisposed) return null;
            if (InvokeRequired)
                return (string)Invoke(new Func<string, string>(ResolveSiteOnDemand), functionCode);
            // Nhiều luồng nền có thể cùng yêu cầu Site: yêu cầu đến sau thấy Site đã chọn thì dùng luôn, không hỏi lại.
            string already = ActiveSiteStore.Current;
            if (!string.IsNullOrWhiteSpace(already)) return already;
            var session = UserSession.Current;
            if (session == null) return null;
            // SITE_CONTEXT = chưa biết chức năng cụ thể: xét mọi chức năng tài khoản được xem. Có mã chức năng thì chỉ Site của chức năng đó.
            bool anyFunction = string.Equals(functionCode, "SITE_CONTEXT", StringComparison.Ordinal) || string.IsNullOrWhiteSpace(functionCode);
            var sites = anyFunction
                ? DocumentSiteResolver.CandidatesAcrossFunctions(session, LoadActiveSites)
                : DocumentSiteResolver.Candidates(session, functionCode, LoadActiveSites);
            if (sites.Count == 0) return null;
            return sites.Count == 1 ? sites[0] : PickSite(sites, "dữ liệu riêng của nhà máy");
        }

        private string PickSite(IReadOnlyList<string> sites, string functionCode)
        {
            using (var dialog = new XtraForm())
            {
                dialog.Text = "Chọn Site";
                dialog.StartPosition = FormStartPosition.CenterParent;
                dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
                dialog.MaximizeBox = false;
                dialog.MinimizeBox = false;
                dialog.ClientSize = new System.Drawing.Size(360, 130);
                var label = new LabelControl { Text = "Chọn Site cho " + functionCode + ":", Left = 14, Top = 14, AutoSizeMode = LabelAutoSizeMode.Default };
                // Site chuẩn: lookup dbo.vFVN_Site (FVN_PCTPSite liên kết IFS.FVN_Site), giới hạn theo danh sách đã lọc quyền.
                var combo = new PCTP.Shared.MesControls.FvnSiteLookupEdit { Left = 14, Top = 40, Width = 330, SyncActiveSite = false };
                combo.LoadCodes(sites);
                var ok = new SimpleButton { Text = "MỞ", Left = 154, Top = 84, Width = 90, Height = 30, DialogResult = DialogResult.OK };
                var cancel = new SimpleButton { Text = "HỦY", Left = 254, Top = 84, Width = 90, Height = 30, DialogResult = DialogResult.Cancel };
                dialog.Controls.AddRange(new Control[] { label, combo, ok, cancel });
                dialog.AcceptButton = ok;
                dialog.CancelButton = cancel;
                if (dialog.ShowDialog(this) != DialogResult.OK) return null;
                return string.IsNullOrEmpty(combo.SiteCode) ? null : combo.SiteCode;
            }
        }

        private void OpenHangChoGiao(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(
                this,
                () => new PCTP.Modules.KhoVatLy.FormHangChoGiao(
                    PCTP.Modules.KhoVatLy.MainStockModuleFactory.Build().ExportService)),
                "Hàng chờ giao");
        }

        private void OpenDieuChinhTonKhoLot(object sender, EventArgs e)
        {
            OpenFromMenu(() => FormWindowManager.ShowSingle(this, () => new FormDieuChinhTonKhoLot()), "Điều chỉnh tồn kho LOT");
        }

        private void OpenIfsMasterDataSync(object sender, EventArgs e)
        {
            OpenFromMenu(
                () => FormWindowManager.ShowSingle(
                    this,
                    () => new PCTP.Modules.IfsSync.FormIfsSync()),
                "Đồng bộ dữ liệu IFS");
        }
    }

}
