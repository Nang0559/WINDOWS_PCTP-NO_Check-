using DevExpress.DataAccess.DataFederation;
using DevExpress.Office;
using DevExpress.Pdf.Native;
using PCTP.Domain.Entities;
using PCTP.Domain.Events;
using PCTP.Domain.Interfaces;
using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;
using PCTP.Modules.GiaoHangKhach.OrderLoading;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Modules.GiaoHangKhach.OrderLoading.WorkingState;
using PCTP.Modules.GiaoHangKhach.WorkingState;
using PCTP.Shared.Common;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Enums;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public class PhieuService : IPhieuService
    {
        private readonly IPhieuRepository _phieuRepo;
        private readonly IIFSRepository _ifsRepo;
        private readonly IGioXuatRepository _gioXuatRepo;
        private readonly IEventBus _bus;
        private readonly string _tenBan;
        private readonly bool _isMayBanQR;
        private readonly CustomerConfig _cfg;
        private readonly ITableOrderRepository _tableOrderRepo;
        private readonly IOrderSourceFactory _orderSourceFactory;
        private readonly IRowCategoryFilter _rowCategoryFilter;
        private readonly IDeliveryWorkingState _workingState;
        private readonly IPhieuLoadService _loadService;
        private readonly IPhieuKhoService _khoService;
        private readonly IPhieuGiaoDbService _giaoDbService;
        private readonly IPhieuYmvnService _ymvnService;
        private readonly IStockMovementService _stockMovement;
        private bool _isBanQR;
        private bool _isLoaiSP;
        // Phiếu đang hiển thị là Giao DB (nạp từ TMPPHIEUGIAOHANGDB). LoadPhieu() (giao thường) xoá cờ này.
        private bool _isGiaoDb;
        private DataTable _ifsDataCache;
        private string _ifsLoadWarning;

        public PhieuService(IPhieuRepository phieuRepo, IIFSRepository ifsRepo, IEventBus bus, IGioXuatRepository gioXuatRepo, string tenBan, CustomerConfig cfg, bool isMayBanQR, ITableOrderRepository tableOrderRepo, IPhieuGiaoDBRepository giaoDbRepo, IOrderSourceFactory orderSourceFactory, IRowCategoryFilter rowCategoryFilter, IDeliveryWorkingState workingState = null, IPhieuLoadService loadService = null, IPhieuKhoService khoService = null, IPhieuGiaoDbService giaoDbService = null, IPhieuYmvnService ymvnService = null, IStockMovementService stockMovement = null)
        {
            _phieuRepo = phieuRepo ?? throw new ArgumentNullException(nameof(phieuRepo));
            _ifsRepo = ifsRepo ?? throw new ArgumentNullException(nameof(ifsRepo));
            _bus = bus ?? throw new ArgumentNullException(nameof(bus));
            _gioXuatRepo = gioXuatRepo ?? throw new ArgumentNullException(nameof(gioXuatRepo));
            _tenBan = tenBan;
            _cfg = cfg ?? throw new ArgumentNullException(nameof(cfg));
            _stockMovement = stockMovement;
            _isMayBanQR = isMayBanQR;
            _tableOrderRepo = tableOrderRepo ?? throw new ArgumentNullException(nameof(tableOrderRepo));
            _orderSourceFactory = orderSourceFactory ?? throw new ArgumentNullException(nameof(orderSourceFactory));
            _rowCategoryFilter = rowCategoryFilter ?? throw new ArgumentNullException(nameof(rowCategoryFilter));
            _workingState = workingState ?? new DeliveryWorkingState(_phieuRepo, _phieuRepo);
            _loadService = loadService ?? new PhieuLoadService(_phieuRepo, _ifsRepo, _orderSourceFactory, _rowCategoryFilter, _workingState, _cfg, _tenBan);
            _khoService = khoService ?? new PhieuKhoService(_phieuRepo, _bus, _cfg, stockMovement);
            _giaoDbService = new PhieuGiaoDbService(_phieuRepo, giaoDbRepo ?? throw new ArgumentNullException(nameof(giaoDbRepo)), _orderSourceFactory, _cfg, () => _isLoaiSP, stockMovement);
            _ymvnService = ymvnService ?? new PhieuYmvnService(_phieuRepo, _tableOrderRepo, _bus, _cfg, stockMovement);
        }

        public void SetTrangThaiBan(bool isBanQR, bool isLoaiSP) { _isBanQR = isBanQR; _isLoaiSP = isLoaiSP; }
        private string GetTenBan() => GetTenBan(_isLoaiSP);
        private string GetTenBan(bool isSP) => _isMayBanQR ? _cfg.Delivery.GetTmpTable(isSP, _isGiaoDb) : _tenBan;
        private string GetDocQrTableActive(bool isSP) => _cfg.Delivery.GetDocQRTable(isSP, _isGiaoDb);

        public void LoadPhieu(string ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm, bool isMayBanQR, bool isBanQR, List<string> checkedGios = null, bool isLoaiSP = false, long loadRequestId = 0)
        {
            DemandShippingSite("VIEW");
            SetTrangThaiBan(isBanQR, isLoaiSP);
            _isGiaoDb = false;
            string ngayGiaoDate = string.IsNullOrEmpty(ngayGiao) ? string.Empty : (ngayGiao.Length >= 10 ? ngayGiao.Substring(0, 10) : ngayGiao);
            if (!PCTP.Shared.Helpers.DateText.TryParseApp(ngayGiaoDate, out DateTime dt) || dt.Year < 2000) { PublishEmptyPhieuLoaded(); return; }
            try
            {
                var context = CreateOrderLoadContext(dt, nhaMay, gioFcc, gioFccMoTa, addNm, isMayBanQR, isBanQR, checkedGios, isLoaiSP, loadRequestId);
                OrderLoadResult result = _loadService.Load(context) ?? OrderLoadResult.Empty(context);
                _ifsDataCache = context.IfsDataDaLoc;
                _ifsLoadWarning = context.IfsLoadError;
                PublishPhieuLoaded(result);
            }
            catch (Exception) { PublishEmptyPhieuLoaded(); throw; }
        }

        private void PublishPhieuLoaded(OrderLoadResult result)
        {
            if (result == null) result = new OrderLoadResult { Orders = new DataTable(), HangThieu = new DataTable(), Caption = string.Empty };
            DataTable donHang = result.Orders ?? new DataTable();
            DataTable hangThieu = result.HangThieu ?? new DataTable();
            string caption = result.Caption ?? string.Empty;
            if (result.Source == OrderSourceKind.TableOrder && !string.IsNullOrWhiteSpace(result.Warning))
            {
                _bus.Publish(new PhieuLoadedEvent(donHang, hangThieu, caption, result.HasMaNG, result.Warning, result.Category == OrderCategory.SP, result.LoadRequestId));
                return;
            }
            _bus.Publish(new PhieuLoadedEvent(donHang, hangThieu, caption, result.HasMaNG, null, result.Category == OrderCategory.SP, result.LoadRequestId));
        }
        private void PublishEmptyPhieuLoaded() => _bus.Publish(new PhieuLoadedEvent(new DataTable(), new DataTable(), "", false, null, _isLoaiSP, 0));

        public void SyncIfsPhieuChoDocQR(string ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm)
        {
            DemandShippingSite("EDIT");
            if (!PCTP.Shared.Helpers.DateText.TryParseApp(ngayGiao, out DateTime dt) || dt.Year < 2000) return;
            bool isSP = _isLoaiSP;
            string ngayXuat = dt.ToString("ddMMyyyy", System.Globalization.CultureInfo.InvariantCulture);

            // SP là luồng ngày + nhà máy + dock, không phụ thuộc giờ đang chọn trên UI.
            string gioFccSP = isSP || _cfg.Delivery.LoadTheoNgay ? "" : gioFcc;
            string gioMoTaSP = isSP || _cfg.Delivery.LoadTheoNgay ? "Tất cả ca" : gioFccMoTa;

            DataTable ifs;
            bool coBangRieng = _cfg.Delivery.DanhSachAddNm != null && _cfg.Delivery.DanhSachAddNm.Count > 1;
            if (coBangRieng) ifs = _ifsRepo.GetFullCustomerOrder(ngayXuat, _cfg);
            else ifs = _ifsRepo.GetCustomerOrderJoin(ngayXuat, gioFccSP, gioMoTaSP, nhaMay, addNm, 1, _cfg);
            if (_cfg.Delivery.CoLoaiSP)
                ifs = _rowCategoryFilter.Filter(ifs, isSP ? OrderCategory.SP : OrderCategory.MP, _cfg);
            EnrichSttHop(ifs);
            var context = CreateOrderLoadContext(dt, nhaMay, gioFccSP, gioMoTaSP, addNm, true, true, null, isSP, 0);
            _workingState.SaveFromSource(context, ifs, "Usp_Qrcode_LOAD_PHIEU_DOCQR2405");
        }

        public bool KiemTraMaTrongPhieu(string maHang) { DemandShippingSite("VIEW"); return _phieuRepo.KiemTraMaTrongPhieu(maHang, GetTenBan(), _cfg.CustomerNo); }
        public bool CheckCoLotChuaCNK(DataTable donHang) { foreach (DataRow row in donHang.Rows) { string lot = row["LOT"]?.ToString().Trim() ?? ""; string status = row["STATUS"]?.ToString().Trim() ?? ""; if (lot != "" && status != "OK") return true; } return false; }
        public bool CheckCanCapNhapKho(DataTable donHang) { foreach (DataRow row in donHang.Rows) if (row["LOT"]?.ToString().Trim() != "") return true; return false; }
        public bool CheckCoMaNG() { DemandShippingSite("VIEW"); return _phieuRepo.CheckCoMaNG(GetTenBan()); }
        public DataTable TinhLechIFS(DataTable donHangBangRieng, string ngayXuatIFS) { DemandShippingSite("VIEW"); if (!_cfg.Delivery.LoadTuBangRieng || _ifsDataCache == null) return new DataTable(); return _phieuRepo.SoSanhLechIFS(donHangBangRieng, _ifsDataCache); }
        public TrangThaiBan GetTrangThaiDangBan() { DemandShippingSite("VIEW"); return _workingState.GetTrangThaiDangBan(new OrderLoadContext { Cfg = _cfg, Category = OrderCategory.MP }); }
        public TrangThaiBan GetTrangThaiDangBanSP() { DemandShippingSite("VIEW"); if (!_cfg.Delivery.CoConfigSP) return new TrangThaiBan { DangBan = false }; return _workingState.GetTrangThaiDangBan(new OrderLoadContext { Cfg = _cfg, Category = OrderCategory.SP }); }
        public bool XoaDocQRCode(bool isSP = false) { DemandShippingSite("DELETE"); _phieuRepo.XoaDocQRCode(GetDocQrTableActive(isSP)); return true; }
        public DataTable GetDonHangHienTai(string tenbang) { DemandShippingSite("VIEW"); return _phieuRepo.GetDonHangHienTai(tenbang); }
        public DataTable GetDonHangYmvnTuTmp() { DemandShippingSite("VIEW"); return _phieuRepo.LoadTmpOrderForGear(GetTenBan()); }
        public DataTable GetDonHangChuaLot(bool isSP = false) { DemandShippingSite("VIEW"); return _phieuRepo.GetDonHangChuaLot(GetTenBan(isSP), GetDocQrTableActive(isSP)); }

        public DataTable LoadGhepLot()
        {
            DemandShippingSite("VIEW");
            string tenBan = GetTenBan(_isLoaiSP);
            if (_cfg.Delivery.CoGear)
            {
                // YMVN MP uses the Gear branch inside the same Usp_Qrcode_gheplot.
                // SP keeps its separate schema/flow and is intentionally not passed to the MP Gear allocator.
                if (_isLoaiSP) return CreateEmptyGhepLotTable();
                // QR terminal reads the shared live TMP. A view-only terminal
                // reads the machine-specific snapshot populated by PhieuLoadService.
                string gearTmpTable = _isMayBanQR
                    ? _cfg.Delivery.GetTmpTable(false)
                    : tenBan;
                return _phieuRepo.LoadGhepLot(
                    gearTmpTable,
                    _cfg.Delivery.GetIfsTable(false),
                    true,
                    _cfg.Delivery.GetTmpTable(false),
                    _cfg.Delivery.ViewTablePrefix);
            }
            if (_cfg.Delivery.LoadTuBangRieng) return _phieuRepo.LoadGhepLot(tenBan, tenBan);
            string ifsTable = _isMayBanQR ? _cfg.Delivery.GetIfsTable(_isLoaiSP) : _cfg.Delivery.GetIfsViewTable(_isLoaiSP);
            return _phieuRepo.LoadGhepLot(tenBan, ifsTable);
        }
        private static DataTable CreateEmptyGhepLotTable()
        {
            var dt = new DataTable();
            dt.Columns.Add("MH", typeof(string));
            dt.Columns.Add("GG", typeof(string));
            dt.Columns.Add("LG", typeof(string));
            dt.Columns.Add("GearName", typeof(string));
            return dt;
        }
        public void LayLaiLotNo(int stt, bool isSP = false) { DemandShippingSite("EDIT"); _phieuRepo.LayLaiLotNo(stt, GetTenBan(isSP), GetDocQrTableActive(isSP)); }
        public DataTable GetDanhSachMaHangGiaoDB() => _giaoDbService.GetDanhSachMaHang();
        public int TaoPhieuVaChiTietGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet) => _giaoDbService.TaoPhieuVaChiTiet(ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);
        public void LuuGiaoDB(DataTable donHang, GioXuat gioXuat, int addNm) => _giaoDbService.LuuGiaoDB(donHang, gioXuat, addNm);
        public DataTable GetHeaderGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDbService.GetHeaderGiaoDB(ngayLap, nhaMay);
        public DataTable GetChiTietGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDbService.GetChiTietGiaoDB(ngayLap, nhaMay);
        public int LuuPhieuGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet) => _giaoDbService.LuuPhieuGiaoDB(ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);
        public int XoaPhieuGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDbService.XoaPhieuGiaoDB(ngayLap, nhaMay);
        public DataTable LoadTmpPhieuGiaoDB(DateTime ngayGiao, int addNm) { _isGiaoDb = true; return _giaoDbService.LoadTmpPhieuGiaoDB(ngayGiao, addNm); }
        public void XuLySauUploadGiaoDB() => _giaoDbService.XuLySauUpload();
        public string CanhBaoLuoiRongGiaoDB(DateTime ngayGiao, int addNm) => _giaoDbService.CanhBaoLuoiRong(ngayGiao, addNm);
        public int LuuPhieuSP(string nhaMay, string ngayGiao, string gioGiaoFcc, string loaiPhieu) { DemandShippingSite("CREATE"); return _phieuRepo.LuuPhieuSP(nhaMay, ngayGiao, gioGiaoFcc, loaiPhieu); }
        public void CapNhapTTPHIEU(string nhaMay, string ngayGiao, string gioGiaoFcc, int stt, string ghiChu) { DemandShippingSite("EDIT"); _phieuRepo.CapNhapTTPHIEU(nhaMay, ngayGiao, gioGiaoFcc, stt, ghiChu); }
        // Bảng TMP mà các luồng Cập Nhập Kho đang đọc: YMVN (CoGear) luôn dùng TmpTable;
        // các khách còn lại theo đúng cách PhieuKhoService.CapNhapKho chọn (SP / Giao DB).
        private string ResolveTmpTableForNote()
        {
            if (_cfg.Delivery.CoGear) return _cfg.Delivery.TmpTable;
            bool useGiaoDbTables = _isGiaoDb && _cfg.Delivery.CoConfigGiaoDB;
            bool isSP = useGiaoDbTables ? false : _isLoaiSP;
            return _cfg.Delivery.GetTmpTable(isSP, useGiaoDbTables);
        }

        public void LuuGhiChuTuLuoi(DataTable donHang)
        {
            DemandShippingSite("EDIT");
            _phieuRepo.LuuGhiChuVaoTmp(ResolveTmpTableForNote(), donHang);
        }

        public void LuuGhiChuMotDong(int stt, string note)
        {
            DemandShippingSite("EDIT");
            _phieuRepo.LuuGhiChuVaoTmp(ResolveTmpTableForNote(), stt, note);
        }
        public void CapNhapKho(string gioGiaoFcc, string nhaMay, string gioMa = "") => _khoService.CapNhapKho(gioGiaoFcc, nhaMay, gioMa, _isLoaiSP, _isGiaoDb);
        public DeliveryStockCommandResult ConfirmMesDeliveryStock(DeliveryStockCommand command) => _khoService.ConfirmMesDeliveryStock(command);
        public DeliveryStockCommandResult ConfirmMesDeliveryStock(string customerNo, string deliveryKind, string qrStream, string performedBy) => _khoService.ConfirmMesDeliveryStock(customerNo, deliveryKind, qrStream, performedBy);
        public void CapNhapKhoYMVN(string ngayGiao, string gioXuat, string nhaMay, DataTable donHang) => _ymvnService.CapNhapKho(ngayGiao, gioXuat, nhaMay, donHang);
        public void HoanThanhYMVN(bool isLoaiSP = false) => _ymvnService.HoanThanh(isLoaiSP);
        public List<string> GetDanhSachGioYMVN(string ngayXuatMDY) => _ymvnService.GetDanhSachGio(ngayXuatMDY);

        public List<string> GetGioDaGiao(string nhaMay, string ngayGiao)
        {
            DemandShippingSite("VIEW");
            DataTable history = _phieuRepo.LoadLuuPhieuCaNgay(nhaMay, ngayGiao);
            if (history == null || history.Rows.Count == 0) return new List<string>();
            return history.AsEnumerable()
                .Select(r => r.Table.Columns.Contains("GIOGIAO") ? r["GIOGIAO"]?.ToString().Trim() : "")
                .Where(g => !string.IsNullOrWhiteSpace(g))
                .SelectMany(g => g.Replace("H", "").Split(new[] { ',', '+' }, StringSplitOptions.RemoveEmptyEntries))
                .Select(NormalizeGio)
                .Where(g => !string.IsNullOrWhiteSpace(g))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
        }

        public void UploadMilkrunSP(DataTable donHang, string ngayGiao) => _ymvnService.UploadMilkrunSP(donHang, ngayGiao);
        public void SyncPhieuTuBangRiengChoDocQR(DataTable donHang, string ngayGiao, List<string> checkedGios = null) => _ymvnService.SyncPhieuTuBangRiengChoDocQR(donHang, ngayGiao, checkedGios);

        private static string NormalizeGio(string gio)
        {
            if (string.IsNullOrWhiteSpace(gio)) return "";
            string s = gio.Replace("H", "").Trim();
            int colon = s.IndexOf(':');
            if (colon >= 0) s = s.Substring(0, colon);
            int value;
            if (!int.TryParse(s, out value)) return "";
            return value.ToString("00");
        }

        private void EnrichSttHop(DataTable donHangIFS)
        {
            if (donHangIFS == null || donHangIFS.Rows.Count == 0) return;
            var maHangList = donHangIFS.AsEnumerable().Select(r => r["MAHANG"].ToString().Trim()).Where(m => !string.IsNullOrEmpty(m)).Distinct().ToList();
            Dictionary<string, int> qcDict = _phieuRepo.GetQcDongGoiBatch(maHangList);
            for (int i = 0; i < donHangIFS.Rows.Count; i++)
            {
                DataRow row = donHangIFS.Rows[i];
                row["STT"] = (i + 1).ToString();
                string maHang = row["MAHANG"].ToString().Trim();
                int slGiao = Convert.ToInt32(row["SOLUONG"]);
                if (qcDict.TryGetValue(maHang, out int qcDg) && qcDg > 0)
                {
                    int hop = slGiao / qcDg;
                    if (slGiao % qcDg > 0) hop++;
                    row["HOP"] = hop.ToString();
                }
            }
        }

        public static int TinhSoHop(int soLuong, int qcDongGoi) { if (qcDongGoi <= 0) return 0; int hop = soLuong / qcDongGoi; if (soLuong % qcDongGoi > 0) hop++; return hop; }
        public DataTable GetDanhSachLotTuKho(string maHang) { DemandShippingSite("VIEW"); return _phieuRepo.GetDanhSachLotTuKho(maHang); }
        public void NhapLotThuCong(int stt, string lotNo, string tenbang) { DemandShippingSite("EDIT"); _phieuRepo.CapNhapLotTmpPhieu(stt, lotNo, GetTenBan()); }

        private OrderLoadContext CreateOrderLoadContext(DateTime ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm, bool isMayBanQR, bool isBanQR, List<string> checkedGios, bool isLoaiSP, long loadRequestId)
        {
            return new OrderLoadContext
            {
                Cfg = _cfg,
                NgayGiao = ngayGiao,
                NhaMay = nhaMay,
                AddNm = addNm,
                GioFcc = gioFcc,
                GioFccMoTa = gioFccMoTa,
                Category = isLoaiSP ? OrderCategory.SP : OrderCategory.MP,
                Source = _cfg.Delivery.LoadTuBangRieng ? OrderSourceKind.TableOrder : OrderSourceKind.IFS,
                MachineRole = isMayBanQR ? MachineRole.DuocBanQR : MachineRole.ChiXem,
                IsBanQR = isBanQR,
                CheckedGios = checkedGios ?? new List<string>(),
                IfsDataDaLoc = null,
                IfsLoadError = null,
                LoadRequestId = loadRequestId
            };
        }
        private void DemandShippingSite(string action)
        {
            if (_stockMovement == null)
                throw new InvalidOperationException("Thiếu IStockMovementService để xác định SiteCode và kiểm tra phạm vi giao hàng.");
            AuthorizationGuard.DemandActionAndScope("SHIPPING.DISPATCH", action,
                "SITE", _stockMovement.SiteCode, _stockMovement.SiteCode);
        }

    }
}