using PCTP.Infrastructure.Security;
using DevExpress.XtraBars.Docking2010;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Domain.Entities;
using PCTP.Domain.Events;
using PCTP.Infrastructure.Repositories;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Presentation.Presenters;
using PCTP.Presentation.Views;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Data;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.Modules.GiaoHangKhach.HVN
{
    public partial class HVN_PGH : XtraForm, IHVNView
    {
    
        public int SttDangSuaSl => _sttSuaSl;
        private readonly HVN_Presenter _presenter;
        private DataTable _addressTable = new DataTable();
        private int _hinhThucIn = 1;
        private CustomerConfig _cfg;
        private readonly string _customerNo;
        private CustomerAddressService _customerAddressService;
        private IMachinePermissionService _machinePermission;
        private string _qrOwnerMachine = string.Empty;
        private bool _isMayBanQR;
        private bool _qrRegistered;
        private bool _isLoading = false;
        public bool IsLoaiSP => _phieuHeaderControl != null && _phieuHeaderControl.IsLoaiSP;
        public GioXuat CurrentGioXuat => _phieuHeaderControl != null ? _phieuHeaderControl.CurrentGioXuat : null;
        public event EventHandler LoaiPhieuChanged = delegate { };
        public event EventHandler DeliverySessionViewRequested = delegate { };
        private GioXuatRepository _gioRepo;
        private readonly IWaitFormService _waitForm;

        public HVN_PGH(string customerNo)
        {
            AuthorizationGuard.Demand("SHIPPING.DISPATCH", "VIEW");
            InitializeComponent();
            _waitForm = new WaitFormService(this);
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo không được để trống.", nameof(customerNo));
            _customerNo = customerNo.Trim();
            _presenter = BuildPresenter();
            Shown += HVN_PGH_ShownQrLockNotice;
        }

        public void ShowReportWithGioHeader(DataTable reportData, string gioHeader) => _phieuDialogControl.ShowReportWithGioHeader(reportData, gioHeader);
        public void SetupNhaMayUI(CustomerConfig cfg) { if (_phieuHeaderControl != null) _phieuHeaderControl.ConfigureCustomer(cfg); }
        public void SetCheckedGiosYMVN(List<string> checkedGios) { if (_phieuHeaderControl != null) _phieuHeaderControl.SetCheckedGiosYMVN(checkedGios); }

        private HVN_Presenter BuildPresenter()
        {
            var module = GiaoHangKhachModuleFactory.Build(_customerNo);
            _machinePermission = module.MachinePermissionService;
            _qrOwnerMachine = module.QrOwnerMachine ?? string.Empty;
            _isMayBanQR = module.IsMayBanQR;
            _qrRegistered = module.QrRegistered;

            try
            {
                _cfg = module.Cfg;
                _customerAddressService = module.CustomerAddressService;
                _gioRepo = (GioXuatRepository)module.GioXuatRepo;

                return CreatePresenter(module);
            }
            catch
            {
                // Khoá đọc QR đã giành ở Build — không được để rò khi dựng presenter lỗi.
                _machinePermission.Dispose();
                _machinePermission = null;
                throw;
            }
        }

        private HVN_Presenter CreatePresenter(GiaoHangKhachModuleFactory.Module module)
        {
            return new HVN_Presenter(
                this,
                module.PhieuService,
                module.PhieuLotService,
                module.DocQRService,
                module.InPhieuService,
                module.HangThieuCaNgayService,
                module.GioXuatRepo,
                module.Bus,
                module.IsMayBanQR,
                module.TenBan,
                module.Cfg,
                module.CategoryResolver,
                module.MachinePermissionService);
        }

        /// <summary>
        /// Mỗi khách chỉ có một máy đọc QR. Máy mở sau (không giành được khoá) chỉ ở chế độ XEM —
        /// báo rõ cho người dùng biết máy nào đang đọc, tránh tưởng nút bị lỗi.
        /// </summary>
        private void HVN_PGH_ShownQrLockNotice(object sender, EventArgs e)
        {
            Shown -= HVN_PGH_ShownQrLockNotice;
            if (_isMayBanQR) return;

            string name = _cfg != null ? _cfg.DisplayName : _customerNo;
            if (!_qrRegistered)
            {
                ShowWarning(
                    "Máy này chưa được đăng ký đọc QR cho khách hàng " + name + ".\r\n" +
                    "Máy chỉ có thể XEM phiếu giao hàng của khách này.");
                return;
            }

            string owner = string.IsNullOrWhiteSpace(_qrOwnerMachine) ? "(không xác định)" : _qrOwnerMachine;
            ShowWarning(
                "Khách hàng " + name + " đang được máy [" + owner + "] đọc QR.\r\n" +
                "Máy này chỉ có thể XEM phiếu giao hàng của khách này.");
        }

        public void BindDonHang(DataTable dt) => _phieuGridControl.Bind(dt);
        public void SetDeliverySessionViewReadOnly(bool readOnly) => _phieuGridControl.SetReadOnly(readOnly);
        public void ConfigureDeliverySessionViewActionBar() => _phieuActionBarControl?.ConfigureSessionView();
        public void ConfigureDeliverySessionExecutionActionBar() => _phieuActionBarControl?.ConfigureSessionExecution();
        public void BindHangThieu(DataTable dt) => _hangThieuControl.Bind(dt);
        public void BindLechIFS(DataTable dt) => _phieuBottomStateControl.BindLech(dt);
        public void BindDocQRCode(DataTable dt) { _docQrControl.Bind(dt); _docQrControl.MoveLastVisible(); }
        public void BindHoanThanhYMVN(DataTable dt)
        {
            if (InvokeRequired) { Invoke(new Action(() => BindHoanThanhYMVN(dt))); return; }
            if (dt == null || dt.Rows.Count == 0) { ShowInfo("Không có dữ liệu Hoàn Thành YMVN để hiển thị."); return; }
            _docQrControl.Bind(dt);
            _docQrControl.RefreshData();
        }
        public void BindGhepLot(DataTable dt) => _phieuBottomStateControl.BindGhepLot(dt);
        public void SetGridCaption(string caption) => _phieuGridControl.SetCaption(caption);

        public void SetDeliverySessionInfo(string info)
        {
            string title = $"Phiếu Giao Hàng — {_cfg.DisplayName}";
            Text = string.IsNullOrWhiteSpace(info) ? title : title + "  |  " + info;
        }
        public void RefreshLotRow(int stt, string lot) => _phieuGridControl.RefreshLotRow(stt, lot);

        private System.Threading.Timer _loadingTimeout;
        public void ShowLoading(bool show, string caption = "Đang xử lý...")
        {
            if (InvokeRequired) { Invoke(new Action(() => ShowLoading(show, caption))); return; }
            if (show)
            {
                _loadingTimeout?.Dispose(); _loadingTimeout = null;
                if (!_isLoading) { _isLoading = true; _waitForm.Show(caption); } else _waitForm.SetCaption(caption);
                _loadingTimeout = new System.Threading.Timer(_ => { try { Invoke(new Action(() => { System.Diagnostics.Debug.WriteLine("[ShowLoading] Auto-close sau 30s — có thể bị stuck"); ShowLoading(false); })); } catch { } }, null, 30000, System.Threading.Timeout.Infinite);
            }
            else
            {
                _loadingTimeout?.Dispose(); _loadingTimeout = null;
                if (!_isLoading) return;
                _isLoading = false; _waitForm.Close();
            }
        }
        public void ShowError(string msg) => XtraMessageBox.Show(msg, "Lỗi", MessageBoxButtons.OK, MessageBoxIcon.Error);
        public void ShowInfo(string msg) => XtraMessageBox.Show(msg, "Thông Báo", MessageBoxButtons.OK, MessageBoxIcon.Information);
        public void ShowWarning(string msg) => XtraMessageBox.Show(msg, "Cảnh Báo", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        public bool Confirm(string msg) => XtraMessageBox.Show(msg, "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == System.Windows.Forms.DialogResult.Yes;
        public void ShowReport(DataTable reportData) => _phieuDialogControl.ShowReport(reportData);
        public void ShowHangThieuCaNgay(DataTable dt)
        {
            if (InvokeRequired) { Invoke(new Action(() => ShowHangThieuCaNgay(dt))); return; }
            _hangThieuControl.Bind(dt);
            _hangThieuControl.ShowAndBringToFront();
        }

        /// <summary>
        /// Locks hour selection while the QR-reading workflow owns the current
        /// plant/hour context. The plant tabs remain enabled; only the hour
        /// RadioGroup inside the selected plant is disabled.
        /// </summary>
        private void SetGioXuatSelectionEnabled(bool enabled)
        {
            try
            {
                if (RDO_GXHN != null)
                    RDO_GXHN.Enabled = enabled;
                if (radioGroup2 != null)
                    radioGroup2.Enabled = enabled;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine("[SetGioXuatSelectionEnabled] " + ex.Message);
            }
        }

        public void SwitchToDocQRView()
        {
            UIButtonHOME.Visible = true;
            _phieuHeaderControl.Visible = false;
            gridCtrDONHANG.Visible = false;
            gridCtrDOCQrCODE.Visible = true;
            gridCtrDOCQrCODE.BringToFront();
            _docQrControl.Visible = true;
            _docQrControl.BringToFront();

            // QR mode must keep the plant/hour context fixed for the rows
            // already loaded into the QR session. Do not allow the user to
            // switch hour while scanning/processing QR data.
            SetGioXuatSelectionEnabled(false);

            try { _hangThieuControl.Visible = false; PN_DOCQR_SUASL1.Visible = true; PN_DOCQR_SUASL1.BringToFront(); }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine($"[SwitchToDocQRView] Lỗi set Visible: {ex.Message}"); }
            if (!IsDisposed && IsHandleCreated)
                BeginInvoke(new Action(() => { lblDocQrcode.Text = _cfg.Delivery?.LabelDocQR ?? "Đọc QRCode theo thứ tự: FCC → HVN"; }));
            _phieuBottomStateControl.SetDocQrMode(true);
            _phieuBottomStateControl.HideSuaSoLuong();
            _phieuBottomStateControl.HideGhepLot();
            _phieuBottomStateControl.HideLech();
            _phieuActionBarControl?.ConfigureDocQr();
            _docQrInputControl.FocusInput();
        }
        public void SwitchToPhieuView()
        {
            // Leaving QR mode releases the hour selector again.
            SetGioXuatSelectionEnabled(true);

            UIButtonHOME.Visible = false;
            _phieuHeaderControl.Visible = true;
            gridCtrDOCQrCODE.Visible = false;
            gridCtrDONHANG.Visible = true;
            gridCtrDONHANG.BringToFront();
            _docQrControl.Visible = false;
            _phieuGridControl.Visible = true;
            _phieuGridControl.BringToFrontGrid();
            try { PN_DOCQR_SUASL1.Visible = false; _hangThieuControl.Visible = true; _hangThieuControl.BringToFront(); }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine($"[SwitchToPhieuView] Lỗi set Visible: {ex.Message}"); }
            _phieuBottomStateControl.SetDocQrMode(false);
            _phieuBottomStateControl.HideSuaSoLuong();
            _phieuBottomStateControl.ShowGhepLot();
            _phieuBottomStateControl.HideLech();
            TXT_FCCTU.Text = ""; TXT_FCCTHANH.Text = ""; TXT_HVNTU.Text = ""; TXT_HVNTHANH.Text = ""; _sttSuaSl = 0;
            _phieuActionBarControl?.ConfigurePhieuView(_cfg.Delivery.CoGear ? "Kiểm tra ghép LOT" : (_cfg.Delivery.LoadTuBangRieng ? "Show Thông Tin Lệch IFS" : "Kiểm Tra Ghep Lot"), imageBT);
        }
        public void BindGioXuatVP(IReadOnlyList<GioXuat> danhSach) { if (_phieuHeaderControl != null) _phieuHeaderControl.BindGioXuatVP(danhSach); }
        public bool SelectGioXuatByConcreteHour(string gioGiao) => _phieuHeaderControl != null && _phieuHeaderControl.SelectGioXuatByConcreteHour(gioGiao);
        public void BindGioXuatHN(IReadOnlyList<GioXuat> danhSach) { if (_phieuHeaderControl != null) _phieuHeaderControl.BindGioXuatHN(danhSach); }
        public void SwitchToPhieuDBView() => _phieuActionBarControl?.ConfigureGiaoDb();
        public void SetupPhieuButtons(bool showCapNhapKho, bool showKiemTraMaNG, bool showGhepLot, bool showDocQRCode, bool showLayLaiLot = false, bool showStop = false, bool showHangThieuCaNgay = true, bool showOpenSession = true)
        {
            _phieuActionBarControl?.ConfigureNormal(_cfg.Delivery.CoGear ? "Kiểm tra ghép LOT" : (_cfg.Delivery.LoadTuBangRieng ? "Show Thông Tin Lệch IFS" : "Kiểm Tra Ghep Lot"), showCapNhapKho, showKiemTraMaNG, showGhepLot, showDocQRCode, showLayLaiLot, showStop, showHangThieuCaNgay, imageBT, showOpenSession);
        }
        public DateTime SelectedDate => _phieuHeaderControl != null ? _phieuHeaderControl.SelectedDate : DateTime.MinValue;
        public int SelectedTabAddNM => _phieuHeaderControl != null ? _phieuHeaderControl.SelectedTabAddNM : _cfg.Delivery.AddNmMacDinh;
        public string QRCodeInput => _docQrInputControl != null ? _docQrInputControl.Text.Trim() : string.Empty;
        public void ClearQRInput() { if (_docQrInputControl != null) _docQrInputControl.Clear(); }
        public int SelectedHinhThucIn => _hinhThucIn;
        public DataTable GetDonHangTable() => _phieuGridControl.GetDataTable();
        public DataTable GetAddressTable() => _addressTable;
        public IEnumerable<GhepLotItem> GetSelectedGhepLotRows()
        {
            foreach (DataRow row in _phieuBottomStateControl.GetSelectedGhepLotRows())
            {
                yield return new GhepLotItem { MaHang = row[0].ToString(), GioXuat = int.TryParse(row[1].ToString(), out int gio) ? gio : 0, Lot = row[2].ToString() };
            }
        }
        public int GetFocusedDocQRStt() => _docQrControl != null ? _docQrControl.GetFocusedStt() : -1;
        public (string LotFcc, int SlFcc, int SlHvn) GetFocusedDocQRTemInfo() => _docQrControl != null ? _docQrControl.GetFocusedTemInfo() : (string.Empty, 0, 0);
        public void DeleteFocusedDocQRRow() { if (_docQrControl != null) _docQrControl.DeleteFocusedRow(); }
        public void ClearDocQRRows() { if (_docQrControl != null) _docQrControl.ClearRows(); }
        public string GetFocusedDonHangMaHang() => _phieuGridControl.GetFocusedMaHang();
        public bool CoLotDeLuuKho() => _phieuGridControl.HasLotToSave();
        public void ThemDongGiaoDB(DataTable danhSachMaHang) => _phieuGridControl.ConfigureGiaoDbRow(danhSachMaHang);
        public bool CoHangChuaOK() => _phieuGridControl.HasUnconfirmedRows();
        public int ShowChonSttTrungMa(ListView danhSachTrung) => _phieuDialogControl.ShowChonSttTrungMa(danhSachTrung);

        public PCTP.Modules.GiaoHangKhach.Models.DeliverySessionSelection PromptDeliverySession(DataTable sessions)
            => PCTP.Modules.GiaoHangKhach.HVN.Controls.DeliverySessionPickerForm.ShowPicker(this, sessions);
        public DialogResult ShowDeliverySessionExecution(IPhieuService service, PCTP.Modules.GiaoHangKhach.Models.DeliverySessionContext session)
        {
            DataTable readModel = service.LoadDeliverySessionView(session);
            using (var form = new Controls.DeliverySessionExecutionForm(service, session, readModel))
                return form.ShowDialog(this);
        }
        public void ShowKiemTraMaNG(string maHang) => _phieuDialogControl.ShowKiemTraMaNG(maHang);
        public void ShowTachLot()
        {
            using (var form = new PCTP.Modules.GiaoHangKhach.SubForm.FormTachLotGiaoHang(true))
                form.ShowDialog(this);
        }
        public void ShowLoiCapNhapKho(DataTable errors) => _phieuDialogControl.ShowLoiCapNhapKho(errors, () => Enabled = false);
        public int? ShowSuaSoLuongTem(int sttBan, string lotFcc, int slFcc, int slHvn) { _sttSuaSl = sttBan; LOTFCCVN.Text = lotFcc; TXT_FCCTU.Text = slFcc.ToString(); TXT_HVNTU.Text = slHvn.ToString(); TXT_HVNTHANH.Text = ""; return null; }
        private int _sttSuaSl = 0;
        public int ShowChonHinhThucIn() { _hinhThucIn = _phieuDialogControl.ShowChonHinhThucIn(); return _hinhThucIn; }
        public event EventHandler FormLoaded = delegate { };
        public event EventHandler DateChanged = delegate { };
        public event EventHandler GioXuatChanged = delegate { };
        public event EventHandler GioXuatCheckedChanged = delegate { };
        public event EventHandler CheckGX_ItemCheck = delegate { };
        public event EventHandler TabChanged = delegate { };
        public event EventHandler CapNhapKhoClicked = delegate { };
        public event EventHandler InPhieuClicked = delegate { };
        public event EventHandler InGhepLotClicked = delegate { };
        public event EventHandler InTachLotClicked = delegate { };
        public event EventHandler GhepLotThuCongClicked = delegate { };
        public event EventHandler SoVongDoiHUClicked = delegate { };
        public event EventHandler InPhieuClicked2 = delegate { };
        public event EventHandler DocQRCodeClicked = delegate { };
        public event EventHandler KiemTraGhepLotClicked = delegate { };
        public event EventHandler KiemTraMaNGClicked = delegate { };
        public event EventHandler<string> QRCodeSubmitted = delegate { };
        public event EventHandler HoanThanhClicked = delegate { };
        public event EventHandler XoaDongQRClicked = delegate { };
        public event EventHandler XoaToanBoQRClicked = delegate { };
        public event EventHandler SuaSoLuongTemClicked = delegate { };
        public event EventHandler<LayLaiLotEventArgs> LayLaiLotNoClicked = delegate { };
        public event EventHandler UploadGiaoDBClicked = delegate { };
        public event EventHandler LuuGiaoDBClicked = delegate { };
        public event EventHandler<TTPHIEUEventArgs> CapNhapTTPHIEUClicked = delegate { };
        public event EventHandler<TTPHIEUEventArgs> NoteEdited = delegate { };
        public event EventHandler<ChonLotThuCongEventArgs> ChonLotThuCongClicked = delegate { };
        public event EventHandler HoanThanhYMVNClicked = delegate { };
        public event EventHandler UploadMilkrunSPClicked = delegate { };
        public event EventHandler XemHangThieuCaNgayClicked = delegate { };

        private void HVN_PGH_Load(object sender, EventArgs e)
        {
            SetupNhaMayUI(_cfg);
            WireSpModeUi();
            Text = $"Phiếu Giao Hàng — {_cfg.DisplayName}";
            _addressTable = _customerAddressService.GetAddress(_cfg.CustomerNo);
            BindGioXuatVP(_gioRepo.GetDanhSachGioVP());
            if (_cfg.Delivery.CoNhieuNhaMay)
                BindGioXuatHN(_gioRepo.GetDanhSachGioHN());

            // CurrentGioXuat phải phụ thuộc tab nhà máy đang thực sự được chọn.
            // Trước đây Bind VP đặt CurrentGioXuat = VP[0], sau đó Bind HN
            // không thay thế nên HN có thể hiển thị giờ của VP (ví dụ 6+7+8+9H).
            _phieuHeaderControl.SyncCurrentGioXuatWithSelectedTab();

            SetupGridDonHangYMVN(_cfg.Delivery.LoadTuBangRieng);
            _phieuGridControl.OrderView.ShowingEditor += GridViewDONHANG_ShowingEditor_LOT;
            _phieuGridControl.NoteEdited += (stt, note) => NoteEdited.Invoke(this, new TTPHIEUEventArgs(stt, note));
            if (dateNX.DateTime == DateTime.MinValue || dateNX.DateTime.Year < 2000) dateNX.DateTime = DateTime.Now;
            // Upload đơn hàng đã chuyển sang module "Đơn hàng khách hàng" có phân quyền riêng.
            btnUploadMilkrun.Visible = false;
            FormLoaded.Invoke(this, EventArgs.Empty);
            try
            {
                gridCtrDOCQrCODE.Visible = false;
                gridCtrDONHANG.Visible = true;
                gridCtrDONHANG.BringToFront();
                PN_DOCQR_SUASL1.Visible = false;
                _hangThieuControl.Visible = true;
            }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine($"[HVN_PGH_Load] Lỗi set trạng thái grid: {ex.Message}"); }
        }
        public void SetupGridDonHangYMVN(bool bangrieng) => _phieuGridControl.SetupForCustomer(bangrieng);
    }
}
