using DevExpress.XtraReports.UI;
using DevExpress.XtraEditors;
using PCTP.Applications.Services;
using PCTP.Domain.Entities;
using PCTP.Domain.Events;
using PCTP.Infrastructure.Repositories;
using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Modules.GiaoHangKhach.SubForm;
using PCTP.Presentation.Views;
using PCTP.QRCODE_HVN.Report;
using PCTP.Shared.Models;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.Presentation.Presenters
{
    internal sealed class PhieuPresenter : IDisposable
    {
        private readonly HVNPresenterContext _c;
        private readonly IPhieuView _v;

        // Immutable UI restore snapshot for an active DOCQRCODE session.
        // TMP/DOCQRCODE is the source of truth; normal UI loads must never
        // replace this header context with the previous screen selection.
        private DateTime _qrRestoreDate = DateTime.MinValue;
        private int _qrRestoreAddNM;
        private string _qrRestoreConcreteHour = string.Empty;
        private bool _qrRestoreIsSP;
        // Initial control binding can synchronously raise context-change events.
        // Those events must not acquire _busy before the persisted QR session
        // has been restored.
        private bool _initializing;
        // Ignore header events raised before FormLoaded. DevExpress can raise
        // Date/Tab/GioXuat/LoaiPhieuChanged while controls are being created,
        // before OnFormLoaded has a chance to establish the QR session.
        private bool _formLoaded;
        internal PhieuPresenter(HVNPresenterContext context)
        {
            _c = context; _v = _c.PhieuView; var v = _v;
            v.FormLoaded += OnFormLoaded; v.DateChanged += OnDateChanged; v.GioXuatChanged += OnGioXuatChanged; v.TabChanged += OnTabChanged; v.CapNhapKhoClicked += OnCapNhapKho; v.InPhieuClicked += OnInPhieu; v.InGhepLotClicked += OnInGhepLot; v.InTachLotClicked += OnInTachLot; v.KiemTraGhepLotClicked += OnKiemTraGhepLot; v.KiemTraMaNGClicked += OnKiemTraMaNG; v.HoanThanhClicked += OnHoanThanh; v.LoaiPhieuChanged += OnLoaiPhieuChanged; v.ChonLotThuCongClicked += OnChonLotThuCong; v.XemHangThieuCaNgayClicked += OnXemHangThieuCaNgay; v.LayLaiLotNoClicked += OnLayLaiLotNo; v.CapNhapTTPHIEUClicked += OnCapNhapTTPHIEU; v.NoteEdited += OnNoteEdited; v.DeliverySessionViewRequested += OnDeliverySessionViewRequested;
            _c.Bus.Subscribe<PhieuLoadedEvent>(OnPhieuLoaded); _c.Bus.Subscribe<KhoUpdatedEvent>(OnKhoUpdated); _c.Bus.Subscribe<TinhTongCompletedEvent>(OnTinhTongCompleted);
            _c.OpenDeliverySessionExecution = () => OnDeliverySessionViewRequested(this, EventArgs.Empty);
            _c.ResolveDeliveryExecutionSession = ResolveExecutionSession;
        }
        /// <summary>
        /// Session to scan into: the active execution session, or one the user picks for the current date + MP/SP.
        /// Shared by the modal execution form and the old DOC QRCODE screen. Null when cancelled / mismatched.
        /// </summary>
        private DeliverySessionContext ResolveExecutionSession()
        {
            bool isSp = _c.Cfg.Delivery.CoConfigSP && _v.IsLoaiSP;
            string mode = isSp ? "SP" : "MP";
            if (_c.ActiveDeliveryExecutionSession == null && _c.ActiveDeliverySessionView != null)
                _c.ActiveDeliveryExecutionSession = _c.ActiveDeliverySessionView;
            DeliverySessionContext execution = _c.ActiveDeliveryExecutionSession;
            if (execution != null && (execution.SessionDate.Date != _v.SelectedDate.Date
                || !string.Equals(execution.DeliveryMode, mode, StringComparison.OrdinalIgnoreCase)))
            {
                // A changed date/category must not keep forcing an old session.
                _c.ActiveDeliveryExecutionSession = null;
                execution = null;
            }
            DataTable executionSessions = null;
            if (execution != null)
            {
                // Kiểm tra lại với DB: phiên còn OPEN/PREPARING và đúng giờ giao đang chọn.
                // Đổi giờ A -> B (hoặc phiên đã xác nhận/hủy ở máy khác) thì không được dùng lại phiên cũ.
                executionSessions = _c.PhieuSvc.ListDeliverySessions(_v.SelectedDate.Date, mode);
                if (!IsSessionOpenForCurrentHour(executionSessions, execution.DeliverySessionId, isSp))
                {
                    _c.ActiveDeliveryExecutionSession = null;
                    execution = null;
                }
            }
            if (execution == null)
            {
                if (executionSessions == null)
                    executionSessions = _c.PhieuSvc.ListDeliverySessions(_v.SelectedDate.Date, mode);
                // Tự gắn khi chỉ có đúng một session khớp ngày + MP/SP + giờ; chỉ hỏi chọn khi mơ hồ.
                var executionSelection = SelectExecutionSession(executionSessions, isSp);
                if (executionSelection == null) return null;
                execution = new DeliverySessionContext(executionSelection.DeliverySessionId,
                    executionSelection.SiteCode, executionSelection.CustomerNo,
                    executionSelection.DeliveryMode, executionSelection.SessionDate);
                _c.ActiveDeliveryExecutionSession = execution;
                _c.IsMesSessionExecutionMode = true;
            }
            if (execution.SessionDate.Date != _v.SelectedDate.Date
                || !string.Equals(execution.DeliveryMode, mode, StringComparison.OrdinalIgnoreCase))
            {
                _v.ShowWarning("MES session khác ngày hoặc MP/SP hiện tại. Chọn đúng session trước khi scan.");
                return null;
            }
            _c.IsMesSessionExecutionMode = true;
            return execution;
        }
        /// <summary>
        /// Chọn session để đọc QR, không hiện hộp chọn trong trường hợp bình thường: lấy session OPEN/PREPARING
        /// khớp ngày + MP/SP + giờ giao đang chọn (SP / LoadTheoNgay: cả ngày). Nhiều session cùng giờ (do tải lại phiếu)
        /// thì ưu tiên session PREPARING (đã có tem), nếu không thì session mới nhất.
        /// Không có session khớp giờ: báo tải lại phiếu của giờ đó (không liệt kê session giờ khác).
        /// </summary>
        private DeliverySessionSelection SelectExecutionSession(DataTable sessions, bool isSp)
        {
            if (sessions == null || sessions.Rows.Count == 0)
                return _v.PromptDeliverySession(sessions);   // chỉ hiện thông báo "không có session"

            string wantHour = ExpectedSessionHour(isSp);
            DataRow best = null;
            foreach (DataRow row in sessions.Rows)             // proc trả mới nhất trước
            {
                if (!string.Equals(SessionRowHour(sessions, row), wantHour, StringComparison.OrdinalIgnoreCase)) continue;
                if (best == null) { best = row; continue; }
                bool bestPreparing = string.Equals(Convert.ToString(best["SessionStatus"]), "PREPARING", StringComparison.OrdinalIgnoreCase);
                bool rowPreparing = string.Equals(Convert.ToString(row["SessionStatus"]), "PREPARING", StringComparison.OrdinalIgnoreCase);
                if (!bestPreparing && rowPreparing) best = row;
            }
            if (best == null)
            {
                var seen = new List<string>();
                foreach (DataRow r in sessions.Rows)
                    seen.Add(Convert.ToString(r["DeliverySessionId"]).Substring(0, 8) + "/giờ=" + SessionRowHour(sessions, r));
                _v.ShowWarning("Chưa có MES session cho ngày / giờ giao đang chọn (cần giờ='" + wantHour + "'; đang mở: "
                    + (seen.Count == 0 ? "không có" : string.Join(", ", seen)) + "). "
                    + "Session được tạo khi tải phiếu của giờ này; nếu giờ này không có đơn hàng, "
                    + "hoặc tải phiếu báo lỗi mapping/profile, thì sẽ không có session. "
                    + "Kiểm tra lại giờ giao rồi bấm DOC QRCODE.");
                return null;
            }
            try
            {
                return new DeliverySessionSelection(
                    Guid.Parse(Convert.ToString(best["DeliverySessionId"])),
                    Convert.ToString(best["SiteCode"]), Convert.ToString(best["CustomerNo"]),
                    Convert.ToDateTime(best["SessionDate"]), Convert.ToString(best["DeliveryMode"]));
            }
            catch (Exception)
            {
                return _v.PromptDeliverySession(sessions);   // dữ liệu dòng không đọc được: chọn thủ công
            }
        }
        /// <summary>Giờ giao của session: rỗng với SP hoặc khi nạp theo ngày, ngược lại là giờ đang chọn trên phiếu.</summary>
        private string ExpectedSessionHour(bool isSp)
        {
            return isSp || _c.Cfg.Delivery.LoadTheoNgay
                ? string.Empty
                : NormalizeSessionHour(_c.GioXuatHienTai == null ? null : _c.GioXuatHienTai.Ma);
        }
        private static string SessionRowHour(DataTable sessions, DataRow row)
        {
            return sessions.Columns.Contains("DeliveryHour")
                ? NormalizeSessionHour(Convert.ToString(row["DeliveryHour"])) : string.Empty;
        }
        private bool IsSessionOpenForCurrentHour(DataTable sessions, Guid sessionId, bool isSp)
        {
            if (sessions == null || !sessions.Columns.Contains("DeliverySessionId")) return false;
            string wantHour = ExpectedSessionHour(isSp);
            foreach (DataRow row in sessions.Rows)
            {
                Guid id;
                if (!Guid.TryParse(Convert.ToString(row["DeliverySessionId"]), out id) || id != sessionId) continue;
                if (string.Equals(SessionRowHour(sessions, row), wantHour, StringComparison.OrdinalIgnoreCase)) return true;
                // Session đang hiển thị trên lưới được sinh đúng ngữ cảnh hiện tại (đổi ngày/giờ/loại/nhà máy
                // đã làm nó bị bỏ): vẫn dùng, không bắt giờ lưu trong DB trùng từng ký tự với giờ trên UI.
                return !_c.IsDeliverySessionBindingStale();
            }
            return false;   // không còn OPEN/PREPARING (đã xác nhận / hủy / hết hạn)
        }
        private static string NormalizeSessionHour(string hour)
        {
            return (hour ?? string.Empty).Replace("'", string.Empty).Trim();
        }
        private void OnDeliverySessionViewRequested(object sender, EventArgs e)
        {
            bool isSp = _c.Cfg.Delivery.CoConfigSP && _v.IsLoaiSP;
            string mode = isSp ? "SP" : "MP";
            // A QR-capable machine that just loaded a MES session (IsBanQR is still false before the
            // first scan) enters the execution form too; it must not toggle back to the legacy loader.
            if (_c.IsBanQR || (_c.IsMayBanQR && _c.ActiveDeliverySessionView != null))
            {
                // QR station opens the persisted execution form. It does not
                // route scan/confirm through legacy DOCQR/TMP or CapNhapKho.
                DeliverySessionContext execution = ResolveExecutionSession();
                if (execution == null) return;
                DialogResult executionResult = _v.ShowDeliverySessionExecution(_c.PhieuSvc, execution);
                if (executionResult == DialogResult.OK)
                    _c.ActiveDeliveryExecutionSession = null; // confirmed; next open lists only OPEN/PREPARING
                return;
            }

            // The same toolbar action toggles back to legacy order loading.
            if (_c.ActiveDeliverySessionView != null)
            {
                _c.ActiveDeliverySessionView = null;
                _c.PhieuSvc.SuppressNextDeliverySessionCreation();
                _c.RunWithLoading(() => _c.LoadPhieuHienTai(), "Đang quay về nạp đơn hàng...");
                return;
            }

            string siteCode = AppSettingsSiteContext.Default.SiteCode;
            if (string.IsNullOrWhiteSpace(siteCode))
            {
                _v.ShowError("Chưa cấu hình SiteCode hiện tại.");
                return;
            }

            DataTable sessions = _c.PhieuSvc.ListDeliverySessions(_v.SelectedDate.Date, mode);
            var selection = _v.PromptDeliverySession(sessions);
            if (selection == null) return;
            if (!string.Equals(selection.SiteCode, siteCode, StringComparison.OrdinalIgnoreCase)
                || !string.Equals(selection.CustomerNo, _c.Cfg.CustomerNo, StringComparison.OrdinalIgnoreCase)
                || selection.SessionDate.Date != _v.SelectedDate.Date
                || !string.Equals(selection.DeliveryMode, mode, StringComparison.OrdinalIgnoreCase))
            {
                _v.ShowError("Session được chọn không khớp Site/khách/ngày/MP-SP hiện tại. Hãy tải lại danh sách session.");
                return;
            }

            var session = new DeliverySessionContext(
                selection.DeliverySessionId,
                selection.SiteCode,
                selection.CustomerNo,
                selection.DeliveryMode,
                selection.SessionDate);

            _c.ActiveDeliverySessionView = session;
            _c.CaptureSessionViewScope();   // session chọn tay gắn với ngày/giờ/loại đang hiển thị
            _c.RunWithLoading(() =>
            {
                try
                {
                    // LoadPhieuHienTai routes to this persisted session while the
                    // mode is active, and publishes through the normal request-id
                    // arbiter so stale legacy loads cannot overwrite the grid.
                    _c.LoadPhieuHienTai();
                }
                catch
                {
                    _c.ActiveDeliverySessionView = null;
                    throw;
                }
            }, "Đang tải MES Delivery Session...");
        }

        private void OnFormLoaded(object sender, EventArgs e)
        {
            // DevExpress binding may synchronously raise Date/Tab/GioXuat/
            // LoaiPhieuChanged while the form is being initialized. These are
            // not user changes and must not start a competing async load.
            _initializing = true;
            try
            {
                if (_c.Cfg.Delivery.CoGear)
                {
                    _c.AddNM = _c.Cfg.Delivery.AddNmMacDinh;
                    _c.LoadGioXuatYMVN();
                }
                else
                {
                    _c.AddNM = _c.Cfg.Delivery.CoNhieuNhaMay
                        ? _v.SelectedTabAddNM
                        : _c.Cfg.Delivery.AddNmMacDinh;
                }
            }
            finally
            {
                _initializing = false;
            }

            // From this point header events are real user/UI changes. Events
            // raised before this point are only control initialization noise.
            _formLoaded = true;
            XetTrangThai();
        }
        private void OnDateChanged(object sender, EventArgs e)
        {
            if (!_formLoaded || _initializing) return;

            // QR session identity = ngày + nhà máy + giờ. Không được reload TMP
            // bằng một context mới khi đang có DOCQRCODE.
            if (_c.IsBanQR) return;

            _c.RunWithLoadingLatest(() =>
            {
                if (_c.Cfg.Delivery.CoGear) _c.LoadGioXuatYMVN();
                if (_c.GioXuatHienTai.Ma == "#")
                {
                    _c.LoadPhieuGiaoDB();
                    return;
                }
                _c.LoadPhieuHienTai();
            }, "Đang chuyển ngày...");
        }
        private void OnTabChanged(object sender, EventArgs e)
        {
            if (!_formLoaded || _initializing) return;

            // MP: nhà máy là một phần của QR session identity -> không đổi tab.
            // SP: nhà máy dùng chung với MP nhưng KHÔNG thuộc hour context.
            // Cho phép chuyển HN <-> VP khi đang ở màn hình SP; phiên MP/QR
            // trước đó không được ép UI quay lại tab cũ.
            if (_c.IsBanQR && !_v.IsLoaiSP) return;
            if (!_c.Cfg.Delivery.CoNhieuNhaMay) return;

            int selectedTab = _v.SelectedTabAddNM;
            _c.RunWithLoadingLatest(() =>
            {
                _c.AddNM = selectedTab;

                if (_c.IsBanQR && _v.IsLoaiSP)
                {
                    // Rời QR session hiện tại để nạp lại SP theo nhà máy mới.
                    // Không xóa DOCQRCODE/TMP của session cũ.
                    _c.IsBanQR = false;
                    _c.ClearDeliverySession();
                    _c.DocQrView.UnlockDocQrDeliveryContext();
                    _c.QrSvc.SetCheDoBanSP(true);
                }

                _c.LoadPhieuHienTai();
            }, "Chuyển nhà máy...");
        }
        private void OnGioXuatChanged(object sender, EventArgs e)
        {
            if (!_formLoaded || _initializing) return;

            // Không cho thay đổi hour context trong một QR session đang mở.
            if (_c.IsBanQR) return;

            _c.UpdateGioXuat(_v.CurrentGioXuat);
            _c.RunWithLoadingLatest(() =>
            {
                if (_c.Cfg.Delivery.CoGear)
                {
                    _c.LoadPhieuHienTai();
                    return;
                }
                if (_c.GioXuatHienTai.Ma == "#")
                {
                    _c.UiContext.Post(_ => _c.LoadPhieuGiaoDB(), null);
                    return;
                }
                _c.UiContext.Send(_ => _c.Bus.Publish(new GioXuatChangedEvent(_c.GioXuatHienTai, _c.AddNM)), null);
                _c.LoadPhieuHienTai();
            }, "Chuyển giờ xuất...");
        }
        private void OnCapNhapKho(object sender, EventArgs e) => _c.RunWithLoadingSync(() =>
        {
            if (_c.IsMesSessionExecutionMode)
            {
                _v.ShowWarning("MES Delivery Session phải Confirm/Post từ màn hình session. Không chạy legacy Cập Nhập Kho.");
                return;
            }
            if (_c.Cfg.Delivery.CoGear)
            {
                var gs = _c.YmvnView.GetCheckedGioXuat();
                if (!gs.Any()) { _v.ShowInfo("Bạn chưa chọn giờ xuất!"); return; }
                _c.PhieuSvc.LuuGhiChuTuLuoi(_v.GetDonHangTable());
                _c.PhieuSvc.CapNhapKhoYMVN(_v.SelectedDate.ToString("MM/dd/yyyy", System.Globalization.CultureInfo.InvariantCulture),
                    string.Join(",", gs.Select(g => $"'{g}'")), _c.GetNhaMay(), _v.GetDonHangTable());
                return;
            }

            // QR terminal on IFS MP/SP now confirms through the canonical MES command.
            // Uploaded/table-order and Giao DB sessions remain on their explicitly separate legacy flows.
            bool isSpMes = _v.IsLoaiSP && _c.Cfg.Delivery.CoConfigSP;
            bool hasReadyMes = !_c.IsBanQR && _c.PhieuSvc.HasMesDeliveryReady(isSpMes);
            if ((_c.IsBanQR || hasReadyMes) && !_c.Cfg.Delivery.LoadTuBangRieng && !_c.QrSvc.IsGiaoDB && _c.GioXuatHienTai.Ma != "#")
            {
                if (!_v.CoLotDeLuuKho()) { _v.ShowInfo("Không có dữ liệu cho CNK !!!!!"); return; }
                _c.PhieuSvc.LuuGhiChuTuLuoi(_v.GetDonHangTable());
                var result = _c.PhieuSvc.ConfirmMesDeliveryStock(_c.Cfg.CustomerNo,
                    isSpMes ? "SP" : "NORMAL", "MAIN", AuthorizationGuard.ActorCode);
                if (result == null || !result.Success)
                {
                    _v.ShowWarning(result == null ? "MES không trả kết quả xác nhận giao hàng." : result.Message);
                    return;
                }
                _v.ShowInfo(result.Duplicate
                    ? (result.Message ?? "Command giao hàng đã được xử lý trước đó; không trừ tồn lần nữa.")
                    : "MES đã xác nhận giao hàng: " + result.CommittedQuantity + " pcs.");
                _c.LoadPhieuHienTai();
                return;
            }

            if (_c.Cfg.Delivery.LoadTuBangRieng)
            {
                if (!_v.CoLotDeLuuKho()) { _v.ShowInfo("Không có dữ liệu cho CNK !!!!!"); return; }
                _c.PhieuSvc.LuuGhiChuTuLuoi(_v.GetDonHangTable());
                _c.PhieuSvc.CapNhapKho("", _c.GetNhaMay());
                return;
            }
            bool isLoaiSP = _c.CategoryResolver.Resolve(new OrderLoadContext { GioFccMoTa = _c.GioXuatHienTai.MoTa }) == OrderCategory.SP;
            if (!_v.CoLotDeLuuKho()) { _v.ShowInfo("Không có dữ liệu cho CNK !!!!!"); return; }
            string nhaMay = _c.GetNhaMay();
            string ngayGiao = _v.SelectedDate.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture);
            if (isLoaiSP) _c.PhieuSvc.LuuPhieuSP(nhaMay, ngayGiao, _c.GioXuatHienTai.MoTa, _c.GioXuatHienTai.Ma);
            _c.PhieuSvc.LuuGhiChuTuLuoi(_v.GetDonHangTable());
            _c.PhieuSvc.CapNhapKho(_c.GioXuatHienTai.MoTa, nhaMay, _c.GioXuatHienTai.Ma);
        }, "Đang cập nhật kho...");
        // Lưu Ghi Chú ngay khi người dùng sửa xong ô; lỗi ở đây không chặn thao tác (CNK sẽ lưu lại lần nữa).
        private void OnNoteEdited(object sender, TTPHIEUEventArgs e)
        {
            try { _c.PhieuSvc.LuuGhiChuMotDong(e.Stt, e.GhiChu); }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine($"[OnNoteEdited] STT={e.Stt}: {ex.Message}"); }
        }
        private void OnCapNhapTTPHIEU(object sender, TTPHIEUEventArgs e) => _c.RunWithLoadingSync(() => { if (_c.CategoryResolver.Resolve(new OrderLoadContext { GioFccMoTa = _c.GioXuatHienTai.Ma }) != OrderCategory.SP) return; _c.PhieuSvc.CapNhapTTPHIEU(_c.GetNhaMay(), _v.SelectedDate.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture), _c.GioXuatHienTai.MoTa, e.Stt, e.GhiChu); }, "Đang cập nhật thông tin phiếu...");
        private void OnInPhieu(object sender, EventArgs e)
        {
            int hinhThucIn = 0; if (!_c.Cfg.Delivery.CoGear && !_c.Cfg.Delivery.LoadTuBangRieng && _c.GioXuatHienTai.Ma != "#") { hinhThucIn = _v.ShowChonHinhThucIn(); if (hinhThucIn == -1) return; }
            // Preview là dialog modal (ShowPreviewDialog chặn tới khi đóng) nên KHÔNG được mở bên trong RunWithLoadingSync:
            // wait form "Đang khởi tạo biểu mẫu in..." chỉ đóng ở finally => treo trên phiếu. Dựng dữ liệu trong loading, mở preview sau.
            Action showReport = null;
            _c.RunWithLoadingSync(() =>
            {
                string ngayDdMMyyyy = _v.SelectedDate.ToString("ddMMyyyy", System.Globalization.CultureInfo.InvariantCulture);
                if (_c.Cfg.Delivery.CoGear) { DataTable d = _c.InPhieuSvc.BuildReportDataYMVN(_v.GetDonHangTable(), _c.YmvnView.GetCheckedGioXuat()); showReport = () => _c.YmvnView.ShowReportYMVN(d); return; }
                if (_c.Cfg.Delivery.LoadTuBangRieng) { DataTable d = _c.InPhieuSvc.BuildReportDataTuBangRieng(_v.GetDonHangTable(), _v.GetAddressTable(), ngayDdMMyyyy); string cot = _c.Cfg.Delivery.LoadTheoNgay ? "PO No" : "Giờ"; showReport = () => _v.ShowReportWithGioHeader(d, cot); return; }
                if (_c.GioXuatHienTai.Ma == "#") { DataTable d = _c.InPhieuSvc.BuildReportDataGiaoDB(_v.GetDonHangTable()); showReport = () => _v.ShowReport(d); return; }
                DataTable r = _c.InPhieuSvc.BuildReportData(ngayDdMMyyyy, _c.GioXuatHienTai.Ma, _c.GioXuatHienTai.MoTa, _c.GetNhaMay(), _c.AddNM, hinhThucIn, _v.GetAddressTable());
                showReport = () => _v.ShowReport(r);
            }, "Đang khởi tạo biểu mẫu in...");
            if (showReport != null) showReport();
        }
        private void OnInGhepLot(object sender, EventArgs e)
        {
            var selectedRows = _v.GetSelectedGhepLotRows().ToList();
            DeliverySessionContext session = _c.IsDeliverySessionBound
                ? (_c.ActiveDeliveryExecutionSession ?? _c.ActiveDeliverySessionView) : null;
            if (session == null)
            {
                _v.ShowWarning("In tem ghép LOT đã chuyển sang DeliverySession MES. Luồng TMPLOTGHEP cũ không được phép in vì không có định danh và lịch sử in dùng chung. Hãy mở hoặc khôi phục phiên giao hàng MES rồi thực hiện lại.");
                return;
            }
            if (PCTP.Modules.MesPlanning.HandlingUnitOperationService.IsPhase1Active())
            {
                // Giai đoạn 1 ACTIVE: đường chứng từ giữ chỗ FVN_FgLotCombine bị DB chặn; ghép đi qua chứng từ HU chung.
                InGhepLotThroughHuOperations(session, selectedRows);
                return;
            }
            string printKey = Environment.MachineName;
            string site = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
            DataTable combineRecords = null;
            var recordedIds = new List<long>();
            var splitIds = new List<long>();
            var printRows = selectedRows;

            if (session != null)
            {
                if (selectedRows.Count == 0)
                {
                    _v.ShowInfo("Chọn (tích) các dòng LOT ghép cần in trong bảng THÔNG TIN LOT CẦN GHÉP trước.");
                    return;
                }
                string machine = Environment.MachineName ?? string.Empty;
                if (machine.Length > 15) machine = machine.Substring(0, 15);
                printKey = machine + "#" + session.DeliverySessionId.ToString("N");

                bool printable = _c.RunWithLoadingSync(
                    () => PCTP.Modules.GiaoHangKhach.Services.TachLotPrintService.CheckMergeSelection(site,
                        selectedRows.Select(x => new KeyValuePair<string, string>(x.MaHang ?? string.Empty, x.Lot ?? string.Empty))),
                    "Đang kiểm tra dữ liệu tem ghép LOT...");
                if (!printable) return;

                bool recorded = _c.RunWithLoadingSync(
                    () => combineRecords = PCTP.Modules.GiaoHangKhach.Services.FgCartonService.RecordLotCombine(session.DeliverySessionId, selectedRows),
                    "Đang ghi nhận chứng từ ghép LOT / tách thùng...");
                if (!recorded) return;

                var okKeys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                var shortLines = new List<string>();
                int splits = 0, exceed = 0;
                if (combineRecords != null)
                    foreach (DataRow r in combineRecords.Rows)
                    {
                        if (Convert.ToString(r["ResultStatus"]) == "SHORT")
                        {
                            shortLines.Add(Convert.ToString(r["Mh"]) + ": thiếu " + Convert.ToDecimal(r["ShortQty"]).ToString("N0")
                                + " – " + Convert.ToString(r["ShortDetail"]));
                            continue;
                        }
                        okKeys.Add(Convert.ToString(r["Mh"]).Trim() + "|" + Convert.ToString(r["LotChain"]).Trim());
                        long combineId = Convert.ToInt64(r["FgLotCombineId"]);
                        recordedIds.Add(combineId);
                        int splitCount = Convert.ToInt32(r["SplitCount"]);
                        if (splitCount > 0) { splits += splitCount; splitIds.Add(combineId); }
                        if (Convert.ToInt32(r["ExceedsPackQty"]) == 1) exceed++;
                    }
                printRows = selectedRows
                    .Where(x => okKeys.Contains((x.MaHang ?? string.Empty).Trim() + "|" + (x.Lot ?? string.Empty).Trim()))
                    .ToList();
                if (shortLines.Count > 0)
                    _v.ShowWarning("Chưa đủ thùng thành phẩm (HU) để ghép " + shortLines.Count + " dòng; các dòng này KHÔNG được in.\n"
                        + "Kho cần tạo thùng HU cho LOT còn thiếu, sau đó bấm KIỂM TRA GHÉP LOT rồi in lại.\n\n" + string.Join("\n", shortLines));
                if (printRows.Count == 0) return;
                if (splits > 0 || exceed > 0)
                    _v.ShowInfo("Đã ghi nhận " + recordedIds.Count + " chứng từ ghép LOT"
                        + (splits > 0 ? "; đã tách thật " + splits + " thùng." : ".")
                        + (exceed > 0 ? "\nCảnh báo: " + exceed + " dòng có tổng SL vượt quy cách đóng gói (MinCloseQty)." : string.Empty));
                if (splitIds.Count > 0)
                {
                    try
                    {
                        IList<string> cartonQrs = PCTP.Modules.GiaoHangKhach.Services.FgCartonService.CartonQrs(splitIds);
                        if (cartonQrs.Count > 0)
                        {
                            _v.ShowInfo("In " + cartonQrs.Count + " tem thùng: thùng mới và thùng gốc đã đổi số lượng. Dán tem mới thay tem cũ.");
                            PCTP.Modules.GiaoHangKhach.SubForm.FormTachLotGiaoHang.PreviewCartonLabels(cartonQrs);
                        }
                    }
                    catch (Exception ex)
                    {
                        _v.ShowWarning("Đã tách thùng nhưng in tem thùng bị lỗi: " + ex.Message
                            + "\nVào \"Tách LOT / In tem Ghép LOT\", quét QR thùng rồi IN LẠI TEM THÙNG.");
                    }
                }
            }

            DataTable reportData = null;
            bool loaded = _c.RunWithLoadingSync(
                () => reportData = _c.InPhieuSvc.InGhepLot(printRows.Count > 0 ? printRows : null, printKey),
                "Đang tổng hợp dữ liệu ghép LOT...");
            if (!loaded) return;
            if (reportData == null || reportData.Rows.Count == 0)
            {
                _v.ShowInfo("Không có dữ liệu ghép LOT để in.");
                return;
            }

            var printIds = new List<long>();
            var combinePrintQrs = new Dictionary<long, string>();
            bool hasPriorPrint = false;
            string templateCode = PCTP.Modules.GiaoHangKhach.Services.TachLotPrintService.GetMergeLabelTemplateCode(site, reportData);

            if (recordedIds.Count > 0)
            {
                if (!reportData.Columns.Contains("QRCODE"))
                    throw new InvalidOperationException("Dữ liệu tem ghép FG thiếu cột QRCODE hiện tại.");
                try
                {
                    foreach (DataRow combine in combineRecords.Rows)
                    {
                        if (Convert.ToString(combine["ResultStatus"]) == "SHORT") continue;
                        string part = Convert.ToString(combine["Mh"]).Trim();
                        string chain = Convert.ToString(combine["LotChain"]).Trim();
                        DataRow[] matches = reportData.Select("ItemCode = '" + part.Replace("'", "''") + "' AND ItemLotCode = '" + chain.Replace("'", "''") + "'");
                        if (matches.Length != 1)
                            throw new InvalidOperationException("Không ánh xạ duy nhất được dòng tem ghép " + part + " / " + chain + " sang chứng từ ghép FG.");
                        string qr = Convert.ToString(matches[0]["QRCODE"]).Trim();
                        if (qr.Length == 0) throw new InvalidOperationException("Dữ liệu tem ghép FG thiếu QR hiện tại.");
                        long id = Convert.ToInt64(combine["FgLotCombineId"], System.Globalization.CultureInfo.InvariantCulture);
                        PCTP.Modules.GiaoHangKhach.Services.FgCartonService.SetLotCombinePrintQr(id, qr, templateCode);
                        combinePrintQrs[id] = qr;

                        DataTable history = PCTP.Modules.GiaoHangKhach.Services.FgCartonService.LabelPrintHistoryForSubject("FG_LOT_COMBINE", id);
                        long? replaces = LatestPrintedLabelId(history);
                        if (replaces.HasValue || PCTP.Shared.Labels.HandlingUnitLabelService.NeedsReprint(history)) hasPriorPrint = true;
                    }
                }
                catch (Exception ex)
                {
                    _v.ShowWarning("Chứng từ ghép FG đã được ghi nhận nhưng không thể xác định / bảo toàn QR tem hiện tại: " + ex.Message
                        + "\nChưa gửi lệnh in; không tạo QR thay thế. Hãy kiểm tra dữ liệu tem trước khi in lại.");
                    return;
                }
            }

            string reason = null;
            string disposition = null;
            if (hasPriorPrint)
            {
                reason = XtraInputBox.Show(
                    "Lý do in lại tem ghép FG: DAMAGED / FADED / UNREADABLE / LOST / PRINT_ERROR / OTHER",
                    "In lại tem ghép FG", "DAMAGED");
                if (string.IsNullOrWhiteSpace(reason)) return;
                reason = reason.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" }, reason) < 0)
                    throw new InvalidOperationException("Mã lý do in lại không hợp lệ.");
                disposition = XtraInputBox.Show(
                    "Cách xử lý tem cũ: REMOVED / DESTROYED / LOST / NOT_PRESENT / LEGACY_UNKNOWN (chỉ tem legacy)",
                    "Xử lý tem ghép FG cũ", "REMOVED");
                if (string.IsNullOrWhiteSpace(disposition)) return;
                disposition = disposition.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" }, disposition) < 0)
                    throw new InvalidOperationException("Cách xử lý tem cũ không hợp lệ.");
            }

            try
            {
                if (recordedIds.Count > 0)
                {
                    foreach (DataRow combine in combineRecords.Rows)
                    {
                        if (Convert.ToString(combine["ResultStatus"]) == "SHORT") continue;
                        long id = Convert.ToInt64(combine["FgLotCombineId"], System.Globalization.CultureInfo.InvariantCulture);
                        string qr = combinePrintQrs[id];
                        DataTable history = PCTP.Modules.GiaoHangKhach.Services.FgCartonService.LabelPrintHistoryForSubject("FG_LOT_COMBINE", id);
                        long? replaces = LatestPrintedLabelId(history);
                        bool reprint = replaces.HasValue || PCTP.Shared.Labels.HandlingUnitLabelService.NeedsReprint(history);
                        DataTable request = PCTP.Modules.GiaoHangKhach.Services.FgCartonService.RequestLabelPrintForSubject(
                            "FG_LOT_COMBINE", id, qr, reprint ? "REPRINT" : "ORIGINAL",
                            reprint ? reason : null, null, reprint ? disposition : null, replaces,
                            templateCode, PCTP.Shared.Labels.LabelLayoutStore.GetVersion(templateCode), 1,
                            "FG-LOT-COMBINE-" + id.ToString(System.Globalization.CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                        if (request.Rows.Count != 1) throw new InvalidOperationException("Không tạo được yêu cầu in tem ghép " + qr + ".");
                        printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], System.Globalization.CultureInfo.InvariantCulture));
                    }
                }

                XtraReport labelReport = PCTP.Modules.GiaoHangKhach.Services.TachLotPrintService.BuildMergeLabelReport(site, reportData);
                bool printSent = false;
                labelReport.PrintingSystem.EndPrint += (s, args) => printSent = true;
                new ReportPrintTool(labelReport).ShowPreviewDialog();

                if (recordedIds.Count > 0)
                {
                    if (!printSent)
                    {
                        CompleteFgCombinePrints(printIds, "CANCELLED", null, null);
                        return;
                    }
                    if (_v.Confirm("Tem ghép LOT đã được in đủ ra giấy và QR đọc được chưa?"))
                    {
                        CompleteFgCombinePrints(printIds, "PRINTED",
                            PCTP.Shared.Labels.HandlingUnitLabelService.GetDefaultPrinterName(), null);
                        PCTP.Modules.GiaoHangKhach.Services.FgCartonService.MarkPrinted(recordedIds);
                    }
                    else
                    {
                        CompleteFgCombinePrints(printIds, "FAILED", null, "Người vận hành xác nhận tem in thiếu hoặc QR không đọc được.");
                        _v.ShowWarning("Đã ghi nhận in không đạt. Có thể in lại bằng đúng QR tem hiện tại sau khi xử lý tem cũ.");
                    }
                }
            }
            catch (Exception ex)
            {
                if (printIds.Count > 0)
                {
                    try { CompleteFgCombinePrints(printIds, "FAILED", null, ex.Message); }
                    catch { /* yêu cầu chưa kết thúc vẫn được hiển thị trong lịch sử để đối soát */ }
                }
                _v.ShowWarning("Không hoàn tất in tem ghép LOT: " + ex.Message);
            }
        }

        /// <summary>
        /// WP5: IN tem ghép ở phiếu giao qua chứng từ HU chung. Mỗi thùng chỉ lấy một phần được TÁCH THẬT (HU mới, thùng gốc khóa), rồi các thùng
        /// nguyên được GHÉP thành một HU nhiều LOT mới có tem riêng. Kiểm toàn bộ điều kiện TRƯỚC khi tách / ghép bất kỳ thùng nào.
        /// </summary>
        private void InGhepLotThroughHuOperations(DeliverySessionContext session, List<GhepLotItem> selectedRows)
        {
            if (selectedRows.Count == 0)
            {
                _v.ShowInfo("Chọn (tích) các dòng LOT ghép cần in trong bảng THÔNG TIN LOT CẦN GHÉP trước.");
                return;
            }
            string site = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
            bool printable = _c.RunWithLoadingSync(
                () => PCTP.Modules.GiaoHangKhach.Services.TachLotPrintService.CheckMergeSelection(site,
                    selectedRows.Select(x => new KeyValuePair<string, string>(x.MaHang ?? string.Empty, x.Lot ?? string.Empty))),
                "Đang kiểm tra dữ liệu tem ghép LOT...");
            if (!printable) return;

            DataTable picks = null;
            bool loaded = _c.RunWithLoadingSync(
                () => picks = PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuMergeService.LoadPicks(session.DeliverySessionId),
                "Đang lập kế hoạch thùng ghép...");
            if (!loaded) return;

            IList<PCTP.Modules.GiaoHangKhach.Services.FgDeliveryLinePlan> plans = PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Build(
                picks, selectedRows.Select(x => new KeyValuePair<string, string>(x.MaHang ?? string.Empty, x.Lot ?? string.Empty)));
            if (plans.Count == 0)
            {
                _v.ShowWarning("Các dòng đã chọn không còn khớp kế hoạch ghép của phiên (LOT / tồn đã đổi). Bấm KIỂM TRA GHÉP LOT rồi chọn lại.");
                return;
            }

            bool multiLot = PCTP.Modules.MesPlanning.HandlingUnitOperationService.IsMultiLotEnabled();
            var runnable = new List<PCTP.Modules.GiaoHangKhach.Services.FgDeliveryLinePlan>();
            var problems = new List<string>();
            foreach (PCTP.Modules.GiaoHangKhach.Services.FgDeliveryLinePlan plan in plans)
            {
                string problem = PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Problem(plan, multiLot);
                if (problem == null) runnable.Add(plan); else problems.Add(problem);
            }
            if (problems.Count > 0)
                _v.ShowWarning("Các dòng sau KHÔNG ghép được (chưa tách / ghép gì):\n\n" + string.Join("\n", problems));
            if (runnable.Count == 0) return;

            // Thùng đề xuất không lấy được (bị chèn...): quét thùng khác cùng LOT, hệ thống tính lại, không phải hủy kế hoạch.
            foreach (PCTP.Modules.GiaoHangKhach.Services.FgDeliveryLinePlan plan in runnable)
            {
                while (true)
                {
                    string missing = DevExpress.XtraEditors.XtraInputBox.Show(
                        PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Describe(plan) +
                        "\n\nThùng nào KHÔNG lấy được thì quét tem đề xuất đó. Để trống nếu lấy đủ.", "Đổi thùng cùng LOT", string.Empty);
                    if (string.IsNullOrWhiteSpace(missing)) break;
                    string other = DevExpress.XtraEditors.XtraInputBox.Show("Quét tem thùng thay (cùng LOT).", "Đổi thùng cùng LOT", string.Empty);
                    if (string.IsNullOrWhiteSpace(other)) continue;
                    try { PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuMergeService.ReplaceCarton(site, plan, missing.Trim(), other.Trim()); }
                    catch (Exception ex) { _v.ShowWarning(ex.Message); }
                }
            }

            string summary = string.Join("\n\n", runnable.Select(PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuPlanner.Describe));
            if (!_v.Confirm("Ghép bằng chứng từ HU chung: thùng cũ bị khóa (RETIRED), chỉ dùng tem mới.\n\n" + summary + "\n\nTiếp tục?")) return;

            var merged = new List<string>();
            try
            {
                foreach (PCTP.Modules.GiaoHangKhach.Services.FgDeliveryLinePlan plan in runnable)
                    merged.Add(PCTP.Modules.GiaoHangKhach.Services.FgDeliveryHuMergeService.ExecuteLine(site, session.DeliverySessionId, plan));
            }
            catch (Exception ex)
            {
                _v.ShowWarning("Không hoàn tất ghép LOT: " + ex.Message
                    + (merged.Count > 0 ? "\nĐã ghép xong " + merged.Count + " dòng trước đó." : string.Empty)
                    + "\nBấm KIỂM TRA GHÉP LOT rồi làm lại; thùng đã tách / ghép xong vẫn hợp lệ, quét giao theo tem mới.");
                return;
            }
            _v.ShowInfo("Đã ghép " + merged.Count + " dòng theo quy cách. Dán tem mới và quét giao theo QR từng thùng:\n" + string.Join("\n", merged));
        }

        private static long? LatestPrintedLabelId(DataTable history)
        {
            if (history == null || !history.Columns.Contains("LabelPrintId") || !history.Columns.Contains("PrintStatus")) return null;
            foreach (DataRow row in history.Rows)
                if (string.Equals(Convert.ToString(row["PrintStatus"]), "PRINTED", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(Convert.ToString(row["PrintStatus"]), "LEGACY_UNK", StringComparison.OrdinalIgnoreCase))
                    return Convert.ToInt64(row["LabelPrintId"], System.Globalization.CultureInfo.InvariantCulture);
            return null;
        }

        private static void CompleteFgCombinePrints(IEnumerable<long> ids, string status, string printer, string failure)
        {
            foreach (long id in ids)
                PCTP.Modules.GiaoHangKhach.Services.FgCartonService.CompleteLabelPrint(
                    id, status, printer, Environment.MachineName, failure);
        }

        private void OnInTachLot(object sender, EventArgs e) => _v.ShowTachLot();
        internal const string NoSessionGhepLotMessage =
            "Chưa có DeliverySession MES cho màn hình này nên không thể kiểm tra ghép LOT.\n\n"
            + "Hãy chọn Ngày xuất hàng, nhà máy và khung giờ, tải đơn hàng (hệ thống tạo DeliverySession khi tải đơn), "
            + "rồi bấm KIỂM TRA GHÉP LOT.\n"
            + "Luồng TMP/IFS cũ (Usp_Qrcode_gheplot) đã ngừng sử dụng.";

        private void OnKiemTraGhepLot(object sender, EventArgs e)
        {
            // Ghép LOT chỉ lấy từ DeliverySession MES (phân bổ LOT + số thùng HU thực có). Không còn fallback sang
            // hàm LoadGhepLot cũ của PhieuService: đường TMP/IFS đó gọi Usp_Qrcode_gheplot, đã nằm trong danh sách thủ tục cũ bị gỡ (118 / 209).
            // Cùng nguyên tắc với OnInGhepLot.
            DeliverySessionContext session = _c.IsDeliverySessionBound
                ? (_c.ActiveDeliveryExecutionSession ?? _c.ActiveDeliverySessionView) : null;
            if (session == null)
            {
                _v.ShowWarning(NoSessionGhepLotMessage);
                return;
            }
            _c.RunWithLoading(() =>
            {
                DataTable dt = _c.PhieuSvc.LoadDeliverySessionGhepLot(session);
                bool empty = dt == null || dt.Rows.Count == 0;
                _c.UiContext.Post(_ =>
                {
                    _v.BindGhepLot(dt ?? new DataTable());
                    if (empty)   // trước đây im lặng: người dùng không biết đã kiểm tra xong hay chưa chạy
                        _v.ShowInfo("Không có dòng nào cần ghép LOT: theo tồn thành phẩm rảnh (FIFO), mỗi dòng giao chỉ cần 1 LOT. "
                            + "Kiểm tra này lập từ đơn hàng và tồn FG, không cần quét tem trước.");
                }, null);
            }, "Đang kiểm tra ghép LOT...");
        }
        private void OnKiemTraMaNG(object sender, EventArgs e) { string ma = _v.GetFocusedDonHangMaHang(); if (!string.IsNullOrWhiteSpace(ma)) _v.ShowKiemTraMaNG(ma); }
        private void OnHoanThanh(object sender, EventArgs e)
        {
            // MES session mode: Hoàn Thành on the old DOC QRCODE screen = session Preflight + Confirm & Post.
            // Runs outside the wait form so the confirmation dialog is not covered by it.
            if (_c.IsMesSessionExecutionMode && _c.SessionDocQr != null && _c.SessionDocQr.IsActive)
            {
                _c.SessionDocQr.Complete();
                return;
            }
            HoanThanhLegacy();
        }
        private void HoanThanhLegacy() => _c.RunWithLoadingSync(() =>
        {
            if (_c.IsMesSessionExecutionMode)
            {
                _v.ShowWarning("MES Delivery Session phải Confirm/Post từ màn hình session. Không chạy legacy Hoàn Thành.");
                return;
            }
            int n = _c.QrSvc.CountChuaDG();
            if (n > 0)
            {
                // Resolve the active category's physical TMP/DOCQR pair once.
                // _c.TenBan is the MP/view binding and must not be used for SP:
                // SP candidates live in TMPPHIEUGIAOHANG_SP.
                bool isSp = _c.QrSvc.IsBanSP;
                // Giao DB: TMPPHIEUGIAOHANGDB + DOCQRCODE_DB (phiên QR riêng).
                bool isGiaoDb = _c.QrSvc.IsGiaoDB;
                string activeTmpTable = _c.Cfg.Delivery.GetTmpTable(isSp, isGiaoDb);
                string activeDocQrTable = _c.Cfg.Delivery.GetDocQRTable(isSp, isGiaoDb);

                DataTable t = _c.PhieuSvc.GetDonHangChuaLot(isSp);
                if (t != null && t.Rows.Count > 0)
                {
                    bool useMesLotTaking = _c.IsBanQR && !_c.Cfg.Delivery.CoGear &&
                        !_c.Cfg.Delivery.LoadTuBangRieng && !isGiaoDb;
                    if (useMesLotTaking)
                    {
                        // Claim the exact selected IFS order STTs, consolidate canonical QR LOT,
                        // and mirror DG to the legacy grid inside the same SQL transaction.
                        _c.PhieuSvc.TakeMesDeliveryLots(t, isSp, "MAIN");
                    }
                    else
                    {
                        _c.LotSvc.TinhTongLot(
                            t,
                            activeTmpTable,
                            activeDocQrTable,
                            activeTmpTable,
                            rows =>
                            {
                                // Đóng wait form TRƯỚC khi mở popup chọn dòng trùng (ShowDialog chặn luồng
                                // UI nên wait form nếu còn mở sẽ đè lên popup); xong thì bật lại để tiếp tục
                                // tổng hợp. ShowLoading(false) cũng hủy timer auto-close 30s trong lúc chờ chọn.
                                _v.ShowLoading(false);
                                try { return _v.ShowChonSttTrungMa(rows); }
                                finally { _v.ShowLoading(true, "Đang tổng hợp dữ liệu hoàn thành..."); }
                            });
                    }
                }
                int conLai = _c.QrSvc.CountChuaDG();
                if (conLai > 0)
                {
                    // Còn dòng QR chưa đóng gói: GIỮ khóa phiên QR (IsBanQR,
                    // DeliverySession, khóa ngày/giờ/nhà máy) nhưng vẫn phải
                    // quay về màn hình Phiếu + GridView Đơn hàng, giống nút HOME.
                    // Trước đây chỗ này chỉ `return` nên màn hình kẹt ở DocQR.
                    _v.SwitchToPhieuView();
                    DataTable dangHien = _v.GetDonHangTable();
                    DataTable moiNhat = _c.PhieuSvc.GetDonHangHienTai(activeTmpTable);
                    dangHien = MergeDocQrResultIntoOrderTable(dangHien, moiNhat);
                    _v.BindDonHang(dangHien);
                    _v.ShowInfo("Còn " + conLai + " dòng QR chưa đóng gói vào phiếu. Phiên đọc QR vẫn được giữ, bấm DOC QRCODE để quay lại đọc tiếp.");
                    return;
                }

                _c.IsBanQR = false;
                _c.QrSvc.SetCheDoBan("");
                _c.ClearDeliverySession();
                _c.DocQrView.UnlockDocQrDeliveryContext();
                if (_c.Cfg.Delivery.CoGear)
                    _c.YmvnView.UnlockCheckListYMVN();
                _v.UnlockAllRadio();
                _v.UnlockDatePicker();
                _v.SwitchToPhieuView();
                DataTable current = _v.GetDonHangTable();
                DataTable latest = _c.PhieuSvc.GetDonHangHienTai(activeTmpTable);
                current = MergeDocQrResultIntoOrderTable(current, latest);
                _v.BindDonHang(current);
                _c.SetupPhieuButtonsDefault(true, false, _c.PhieuSvc.CheckCoLotChuaCNK(current));
                return;
            }
            _c.IsBanQR = false;
            _c.QrSvc.SetCheDoBan("");
            _c.ClearDeliverySession();
            _c.DocQrView.UnlockDocQrDeliveryContext();
            if (_c.Cfg.Delivery.CoGear)
                _c.YmvnView.UnlockCheckListYMVN();
            _v.UnlockAllRadio();
            _v.UnlockDatePicker();
            if (_c.GioXuatHienTai.Ma == "#")
            {
                DataTable d = _c.LoadPhieuGiaoDB();
                _c.SetupPhieuButtonsDefault(true, false, _c.PhieuSvc.CheckCoLotChuaCNK(d));
            }
            else
            {
                _v.SwitchToPhieuView();
                _c.LoadPhieuHienTai();
            }
        }, "Đang tổng hợp dữ liệu hoàn thành...");

        private static DataTable MergeDocQrResultIntoOrderTable(DataTable current, DataTable latest)
        {
            if (latest == null || latest.Rows.Count == 0)
                return current;
            // Lưới chưa có bảng nào: dùng luôn bảng TMP đầy đủ cột thay vì bind bảng rỗng.
            if (current == null)
                return latest;
            if (current.Rows.Count == 0)
                return current;

            foreach (DataRow source in latest.Rows)
            {
                string stt = source.Table.Columns.Contains("STT") ? source["STT"]?.ToString().Trim() : "";
                if (string.IsNullOrEmpty(stt)) continue;
                DataRow target = current.AsEnumerable().FirstOrDefault(r => r.Table.Columns.Contains("STT") && string.Equals(r["STT"]?.ToString().Trim(), stt, StringComparison.OrdinalIgnoreCase));
                if (target == null) continue;
                CopyIfBothColumnsExist(source, target, "LOT");
                CopyIfBothColumnsExist(source, target, "STATUS");
                CopyIfBothColumnsExist(source, target, "STATUSDOC");
                FillMissingFromTmp(source, target);
            }
            return current;
        }

        // Bảng đang bind lên lưới có thể thiếu cột hoặc trống (vd được nạp lại từ bản rút gọn trong lúc đọc QR).
        // TMP luôn giữ đủ thông tin dòng (GIOGIAO/CUA/TRUYEN/TENHANG/GEAR/DV/SOLUONG/PO_NO/...), nên chỉ điền
        // vào cột chưa có hoặc ô đang trống; không bao giờ ghi đè ô đã có giá trị.
        private static void FillMissingFromTmp(DataRow source, DataRow target)
        {
            foreach (DataColumn column in source.Table.Columns)
            {
                object value = source[column];
                if (value == null || value == DBNull.Value) continue;
                if (string.IsNullOrWhiteSpace(Convert.ToString(value))) continue;

                string name = column.ColumnName;
                if (!target.Table.Columns.Contains(name))
                    target.Table.Columns.Add(name, column.DataType);

                object existing = target[name];
                if (existing != null && existing != DBNull.Value && !string.IsNullOrWhiteSpace(Convert.ToString(existing)))
                    continue;

                try { target[name] = value; }
                catch (Exception)
                {
                    try { target[name] = Convert.ChangeType(value, target.Table.Columns[name].DataType, System.Globalization.CultureInfo.InvariantCulture); }
                    catch (Exception) { /* kiểu không tương thích: bỏ qua ô này */ }
                }
            }
        }

        private static void CopyIfBothColumnsExist(DataRow source, DataRow target, string columnName)
        {
            if (!source.Table.Columns.Contains(columnName) || !target.Table.Columns.Contains(columnName)) return;
            target[columnName] = source[columnName] == DBNull.Value ? (object)DBNull.Value : source[columnName];
        }

        private void OnLoaiPhieuChanged(object sender, EventArgs e)
        {
            if (!_formLoaded || _initializing)
                return;

            // MP/SP is a view mode, but each mode has its own DOCQR/TMP
            // session. Re-run the same persisted-session detection whenever
            // the user switches the view:
            //
            //   MP -> check DOCQRCODE + TMPPHIEUGIAOHANG
            //   SP -> check DOCQRCODE_SP + TMPPHIEUGIAOHANG_SP
            //
            // If the selected mode has no DOCQR data, that mode is NOT in a
            // QR session: unlock Date/Plant/Hour and load its normal orders.
            // If DOCQR exists, restore its TMP context and lock exactly as
            // during FormLoaded.
            XetTrangThai();
        }
        private void OnChonLotThuCong(object sender, ChonLotThuCongEventArgs e) { if (!_c.IsMayBanQR) return; DataTable lots = _c.PhieuSvc.GetDanhSachLotTuKho(e.MaHang); ChonLotResult r = _v.ShowChonLotTuKho(e.Stt, e.MaHang, e.SoLuong, lots); if (!r.Confirmed || string.IsNullOrWhiteSpace(r.LotGhep)) return; _c.PhieuSvc.NhapLotThuCong(e.Stt, r.LotGhep, _c.TenBan);
            _v.RefreshLotRow(e.Stt, r.LotGhep);
            _c.IsBanQR = true;
            bool isSpSession = _c.Cfg.Delivery.CoLoaiSP && _v.IsLoaiSP;
            _c.BeginDeliverySession(
                _v.SelectedDate,
                _c.AddNM,
                isSpSession ? string.Empty : _c.GioXuatHienTai.Ma,
                _c.GetNhaMay(),
                isSpSession);
            _v.LockRadioExcept(_c.GioXuatHienTai.Ma);
            _v.LockDatePicker();
            _c.DocQrView.LockDocQrDeliveryContext(
                isSpSession,
                isSpSession ? string.Empty : _c.GioXuatHienTai.Ma);
            DataTable dt = _c.PhieuSvc.GetDonHangHienTai(_c.TenBan); _c.SetupPhieuButtonsDefault(_c.PhieuSvc.CheckCanCapNhapKho(dt), false, _c.PhieuSvc.CheckCoLotChuaCNK(dt)); }
        private void OnLayLaiLotNo(object sender, LayLaiLotEventArgs e) { if (!_v.Confirm($"Bạn có chắc chắn muốn reset dữ liệu LOT của dòng có STT {e.Stt} không?")) return; _c.RunWithLoadingSync(() => { _c.PhieuSvc.LayLaiLotNo(e.Stt, _c.QrSvc.IsBanSP); _c.LoadPhieuHienTai(); }, "Đang xử lý lấy lại số LOT..."); }
        private void OnXemHangThieuCaNgay(object sender, EventArgs e) => _c.RunWithLoading(() => { DataTable dt = _c.HangThieuCaNgayService.TinhHangThieuCaNgay(_v.SelectedDate, _c.GetNhaMay(), _c.AddNM, _c.Cfg); _c.UiContext.Post(_ => _v.ShowHangThieuCaNgay(dt), null); }, "Đang tính hàng thiếu cả ngày...");
        private void XetTrangThai()
        {
            System.Diagnostics.Debug.WriteLine(
             $"[XetTrangThai] ENTER Thread={System.Threading.Thread.CurrentThread.ManagedThreadId}");
            _c.RunWithLoadingSync(() => {
                System.Diagnostics.Debug.WriteLine(
            $"[XetTrangThai] INSIDE RunWithLoadingSync Thread={System.Threading.Thread.CurrentThread.ManagedThreadId}");
                if (!_c.IsMayBanQR)
                {
                    _c.IsBanQR = false; _v.UnlockAllRadio(); _v.UnlockDatePicker();
                    _c.LoadPhieuHienTai(); return;
                }
                // The selected MP/SP view owns its own DOCQR table.
                // Never fall back from one category to the other here:
                // switching MP -> SP must re-evaluate DOCQRCODE_SP, and
                // switching SP -> MP must re-evaluate DOCQRCODE.
                bool selectedIsSP = _v.IsLoaiSP && _c.Cfg.Delivery.CoConfigSP;
                var tt = selectedIsSP
                    ? _c.PhieuSvc.GetTrangThaiDangBanSP()
                    : _c.PhieuSvc.GetTrangThaiDangBan();

                if (!tt.DangBan)
                {
                    // No DOCQR in the currently selected mode means there is
                    // no immutable QR context for THIS view. Do not delete the
                    // other mode's DOCQR/TMP session. Just unlock the header
                    // and load the selected mode normally.
                    _c.IsBanQR = false;
                    _c.ClearDeliverySession();
                    _c.QrSvc.SetCheDoBanSP(selectedIsSP);
                    _v.UnlockAllRadio();
                    _v.UnlockDatePicker();
                    _c.DocQrView.UnlockDocQrDeliveryContext();
                    _c.LoadPhieuHienTai();
                    return;
                }
                if (!tt.DataKhongKhop && !_c.SessionHoursShareOneFrame(tt, selectedIsSP))
                    tt.DataKhongKhop = true;
                if (tt.DataKhongKhop)
                {
                    if (_c.DocQrView.HoiXoaDocQR()) _c.PhieuSvc.XoaDocQRCode(selectedIsSP); _c.IsBanQR = false;
                    _c.QrSvc.SetCheDoBanSP(false); _v.UnlockAllRadio(); _v.UnlockDatePicker(); _c.LoadPhieuHienTai(); return;
                }
                if (!PCTP.Shared.Helpers.DateText.TryParseApp(tt.NgayGiao, out DateTime ngay))
                {
                    _c.IsBanQR = false;
                    _c.ClearDeliverySession();
                    _c.QrSvc.SetCheDoBanSP(false);
                    _v.UnlockAllRadio();
                    _v.UnlockDatePicker();
                    _c.DocQrView.UnlockDocQrDeliveryContext();
                    _c.LoadPhieuHienTai();
                    return;
                }

                // IMPORTANT:
                // Mark QR mode BEFORE touching Date/Tab. SetDate/SetTab can
                // raise their events synchronously. If IsBanQR is still false,
                // those handlers start a normal IFS load and race the restore,
                // which can reset the context immediately after we lock it.
                _c.AddNM = _c.Cfg.Delivery.CoNhieuNhaMay ? tt.AddNM : _c.Cfg.Delivery.AddNmMacDinh;
                _c.IsBanQR = true;

                // Snapshot the TMP identity before touching any UI control.
                // This snapshot is reapplied after every PhieuLoadedEvent so a
                // later grid/header refresh cannot revert date/tab/hour to the
                // previous user context.
                _qrRestoreDate = ngay.Date;
                _qrRestoreAddNM = _c.AddNM;
                _qrRestoreConcreteHour = tt.GioGiaoFCC ?? string.Empty;

                if (_c.Cfg.Delivery.CoNhieuNhaMay)
                    _v.SetTab(_qrRestoreAddNM);
                _v.SetDate(_qrRestoreDate);

                // DIAGNOSTIC #1: đọc ngược lại control thật ngay sau khi gán.
                // Nếu dòng này in ra -> DevExpress không "nhận" giá trị gán
                // (rất có thể do control chưa HandleCreated lúc Form_Load chạy).
                if (_v.SelectedTabAddNM != _qrRestoreAddNM || _v.SelectedDate.Date != _qrRestoreDate.Date)
                {
                    System.Diagnostics.Debug.WriteLine(
                        $"[XetTrangThai] Header did not accept restore: " +
                        $"expected ADDNM={_qrRestoreAddNM}/Date={_qrRestoreDate:yyyy-MM-dd}, " +
                        $"but control now shows ADDNM={_v.SelectedTabAddNM}/Date={_v.SelectedDate:yyyy-MM-dd}.");
                }

                // SP has its own DOCQR/TMP session. Do not infer the
                // category from the currently selected MP/SP radio description:
                // the selected DOCQR table is the authoritative category.
                // SP TMP can contain multiple/blank GIOGIAO values, so its
                // immutable identity is Date + ADDNM only.
                if (selectedIsSP)
                {
                    _qrRestoreIsSP = true;
                    _c.QrSvc.SetCheDoBanSP(true);

                    // Some legacy SP sessions still have a single concrete
                    // GIOGIAO. Restore it when it maps to a real radio item,
                    // but never require an hour for an SP session.
                    if (!_c.Cfg.Delivery.CoGear && !string.IsNullOrWhiteSpace(tt.GioGiaoFCC))
                    {
                        _v.SuspendGioXuatChanged();
                        try
                        {
                            _v.SelectGioXuatByConcreteHour(tt.GioGiaoFCC);
                        }
                        finally
                        {
                            _v.ResumeGioXuatChanged();
                        }
                    }

                    _c.BeginDeliverySession(
                        ngay.Date,
                        _c.AddNM,
                        string.Empty,
                        _c.GetNhaMay(),
                        true);

                    _c.DocQrView.LockDocQrDeliveryContext(true, string.Empty);
                    _c.LoadPhieuHienTai();
                    return;
                }

                if (_c.Cfg.Delivery.CoGear)
                {
                    var gs = _c.ParseGioYMVN(tt.GioGiaoFCC);
                    _c.QrSvc.SetCheDoBanSP(false);
                    _c.BeginDeliverySession(
                        ngay.Date,
                        _c.AddNM,
                        tt.GioGiaoFCC,
                        _c.GetNhaMay(),
                        false);
                    _v.SuspendGioXuatChanged();
                    try
                    {
                        _c.YmvnView.SetCheckedGiosYMVN(gs);
                        // Phiếu đã giao: không khóa danh sách giờ nữa — cho chọn giờ để IN phiếu theo giờ.
                        _c.YmvnView.EnablePrintHourSelectionYMVN();
                    }
                    finally { _v.ResumeGioXuatChanged(); }

                    _c.DocQrView.LockDocQrDeliveryContext(false, tt.GioGiaoFCC);
                    _c.LoadPhieuHienTai();
                    return;
                }

                // TMP.GIOGIAO is a concrete delivery hour (for example "15").
                // The Radio may represent a group (for example "'15','16'").
                // Resolve the Radio by its Ma/hour-set, never by parsing MoTa.
                string gio = tt.GioGiaoFCC, ma = "", mota = "";
                var ds = _c.AddNM == 1
                    ? _c.GioXuatRepo.GetDanhSachGioVP()
                    : _c.GioXuatRepo.GetDanhSachGioHN();

                foreach (var g in ds)
                {
                    if (DeliverySessionIdentity.ContainsHour(g.Ma, gio))
                    {
                        ma = g.Ma;
                        mota = g.MoTa;
                        break;
                    }
                }

                if (string.IsNullOrWhiteSpace(ma))
                {
                    // Preserve special/non-standard hours, but do not invent a
                    // grouped radio identity when the repository has no match.
                    ma = $"'{gio.Trim().Trim('\'')}'";
                    mota = gio + "H";
                }

                bool isSpSession = _c.CategoryResolver.Resolve(
                    new OrderLoadContext { GioFccMoTa = mota }) == OrderCategory.SP;
                _qrRestoreIsSP = isSpSession;

                _c.QrSvc.SetCheDoBanSP(isSpSession);

                _v.SuspendGioXuatChanged();
                try
                {
                    // IMPORTANT: update the real DevExpress RadioGroup selection,
                    // not only HVNPresenterContext.GioXuatHienTai. TMP stores a
                    // concrete hour (15), while the Radio item can be a group
                    // ('15','16'). The header resolves the containing item and
                    // becomes the single source of truth for the visible UI.
                    bool radioRestored = _v.SelectGioXuatByConcreteHour(gio);
                    System.Diagnostics.Debug.WriteLine(
                    $"[XetTrangThai] AFTER SelectGioXuatByConcreteHour " +
                    $"gio={gio}, " +
                    $"radioRestored={radioRestored}, " +
                    $"AddNM={_c.AddNM}, " +
                    $"Time={DateTime.Now:HH:mm:ss.fff}");
                    // FIX: luôn đồng bộ GioXuatHienTai, không chỉ khi restore thất bại.
                    _c.GioXuatHienTai = new GioXuat(ma, mota);

                    if (!radioRestored)
                    {
                        // DIAGNOSTIC #2: đây chính là dấu hiệu Radio bị "kẹt" ở item
                        // mặc định (ví dụ 6H) thay vì giờ thật từ TMP.
                        System.Diagnostics.Debug.WriteLine(
                            $"[XetTrangThai] SelectGioXuatByConcreteHour('{gio}') FAILED " +
                            $"for ADDNM={_c.AddNM} — Radio still shows its default item.");
                    }
                }
                finally { _v.ResumeGioXuatChanged(); }

                // The immutable session keeps the concrete TMP hour. Validation
                // accepts the selected Radio only when that hour belongs to its
                // hour-set.
                _c.BeginDeliverySession(
                    ngay.Date,
                    _c.AddNM,
                    gio,
                    _c.GetNhaMay(),
                    isSpSession);

                // QR + TMP metadata now define the exact date/factory/hour.
                _c.DocQrView.LockDocQrDeliveryContext(
                    isSpSession,
                    isSpSession ? string.Empty : ma);
                _c.LoadPhieuHienTai();
            }, "Đang kiểm tra trạng thái phiên làm việc cũ...");
        }

        private void RestoreQrHeaderFromSnapshot()
        {
            if (!_c.IsBanQR || _qrRestoreDate == DateTime.MinValue)
                return;

            _v.SuspendGioXuatChanged();
            try
            {
                if (_c.Cfg.Delivery.CoNhieuNhaMay)
                    _v.SetTab(_qrRestoreAddNM);

                _v.SetDate(_qrRestoreDate);

                if (!_qrRestoreIsSP && !string.IsNullOrWhiteSpace(_qrRestoreConcreteHour))
                {
                    bool radioRestored = _v.SelectGioXuatByConcreteHour(_qrRestoreConcreteHour);
                    if (!radioRestored)
                    {
                        System.Diagnostics.Debug.WriteLine(
                            $"[RestoreQrHeaderFromSnapshot] SelectGioXuatByConcreteHour('{_qrRestoreConcreteHour}') " +
                            $"FAILED for ADDNM={_qrRestoreAddNM}, Date={_qrRestoreDate:yyyy-MM-dd}.");
                    }
                }
            }
            finally
            {
                _v.ResumeGioXuatChanged();
            }
        }

        /// <summary>Mô tả ngắn phiên MES cho tiêu đề form: người dùng chỉ cần nhận ra phiên, không cần GUID đầy đủ.</summary>
        private static string DescribeSession(PCTP.Modules.GiaoHangKhach.Models.DeliverySessionContext session)
        {
            if (session == null) return null;
            string id = session.DeliverySessionId.ToString("N").Substring(0, 8).ToUpperInvariant();
            return "Phiên MES " + id + " (" + (string.IsNullOrWhiteSpace(session.DeliveryMode) ? "-" : session.DeliveryMode)
                   + ", " + session.SessionDate.ToString("dd/MM/yyyy") + ")";
        }

        private void OnPhieuLoaded(PhieuLoadedEvent e)
        {
            if (e == null)
                return;

            // EventBus may publish from a worker thread. Validate and bind only
            // on the WinForms UI thread, against the latest load request.
            _c.UiContext.Post(_ =>
            {
                bool currentIsSP = _v.IsLoaiSP && _c.Cfg.Delivery.CoConfigSP;
                long latestLoadRequestId = _c.LatestLoadRequestId;

                // Category alone is insufficient for MP -> SP -> MP. The request
                // sequence makes every older non-zero result stale, even if its
                // category happens to match the current one again.
                //
                // LoadRequestId == 0 is intentionally treated as a legacy/untracked
                // event so existing PublishEmptyPhieuLoaded/other callers remain
                // backward-compatible. Such an event is still protected by IsSP.
                if ((e.LoadRequestId != 0 && e.LoadRequestId != latestLoadRequestId) ||
                    e.IsSP != currentIsSP)
                {
                    System.Diagnostics.Debug.WriteLine(
                        $"[OnPhieuLoaded] IGNORE STALE: eventId={e.LoadRequestId}, latestId={latestLoadRequestId}, eventSP={e.IsSP}, currentSP={currentIsSP}, caption='{e.Caption}'");
                    return;
                }

                DataTable data = e.DonHangTable ?? new DataTable();

                // The load service publishes PhieuLoadedEvent before the caller
                // returns from LoadPhieu and pins LatestLoadedDeliverySession.
                // Resolve that race here as well: otherwise this event can run
                // the legacy button/status setup (GetTenBan -> ValidateViewTable)
                // against TMPPHIEUGIAOHANG before the MES session is recognized.
                if (!_c.IsBanQR && _c.ActiveDeliverySessionView == null
                    && _c.PhieuSvc.LatestLoadedDeliverySession != null)
                {
                    _c.ActiveDeliverySessionView = _c.PhieuSvc.LatestLoadedDeliverySession;
                    _c.CaptureSessionViewScope();
                }

                bool sessionView = _c.ActiveDeliverySessionView != null;
                if (sessionView)
                {
                    data = PCTP.Modules.GiaoHangKhach.Services.SessionViewGridMapper.Map(data);
                    _v.SetDeliverySessionViewReadOnly(true);
                    _v.SetGridCaption(e.Caption ?? string.Empty);
                    _v.SetDeliverySessionInfo(DescribeSession(_c.ActiveDeliverySessionView));
                    _v.BindDonHang(data);
                    _c.SetupDeliverySessionViewButtons();
                }
                else if (!_c.IsMayBanQR)
                {
                    // MES is the only supported View-terminal read path. If order
                    // mapping/profile/session creation failed, show the source rows
                    // read-only and the warning; never fall back to a hostname TMP.
                    _v.SetDeliverySessionViewReadOnly(true);
                    _v.SetGridCaption(e.Caption ?? string.Empty);
                    _v.SetDeliverySessionInfo(null);
                    _v.BindDonHang(data);
                }
                else
                {
                    // QR station remains on its existing scan working state until
                    // its durable MES execution session is explicitly opened.
                    _v.SetDeliverySessionViewReadOnly(false);
                    _v.SetGridCaption(e.Caption ?? string.Empty);
                    _v.SetDeliverySessionInfo(null);
                    _v.BindDonHang(data);
                    _c.SetupPhieuButtonsDefault(true, e.CoMaNG, _c.PhieuSvc.CheckCoLotChuaCNK(data));
                }
                _c.IsLoadingPhieu = false;
                _c.AwaitingPhieuLoadedEvent = false;
                _c.HideLoadingUnlessAwaitingPhieuLoad();
                if (!string.IsNullOrWhiteSpace(e.CanhBao))
                    _v.ShowWarning(e.CanhBao);
                if (!sessionView)
                {
                    RestoreQrHeaderFromSnapshot();
                    if (_c.IsBanQR)
                        _c.UiContext.Post(__ => RestoreQrHeaderFromSnapshot(), null);
                }
            }, null);
        }
        private void OnKhoUpdated(KhoUpdatedEvent e)
        {
            if (_c.ActiveDeliverySessionView != null)
                return; // session View must never trigger a legacy TMP reload
            _c.UiContext.Post(_ =>
            {
                if (e != null && e.Errors != null && e.Errors.Rows.Count > 0)
                {
                    bool onlyFifo = true;
                    foreach (DataRow row in e.Errors.Rows)
                    {
                        string status = row.Table.Columns.Contains("STATUS") ? row["STATUS"]?.ToString() ?? string.Empty : string.Empty;
                        if (status.IndexOf("FIFO:", StringComparison.OrdinalIgnoreCase) < 0)
                        {
                            onlyFifo = false;
                            break;
                        }
                    }

                    if (onlyFifo)
                    {
                        _v.ShowWarning(BuildFifoWarning(e.Errors));
                        _c.LoadPhieuHienTai();
                        return;
                    }

                    _v.ShowLoiCapNhapKho(e.Errors);
                    return;
                }
                _c.LoadPhieuHienTai();
            }, null);
        }

        private static string BuildFifoWarning(DataTable errors)
        {
            var lines = new List<string>();
            foreach (DataRow row in errors.Rows)
            {
                string stt = row.Table.Columns.Contains("STT") ? row["STT"]?.ToString() ?? "" : "";
                string mh = row.Table.Columns.Contains("MH") ? row["MH"]?.ToString() ?? "" : "";
                string lot = row.Table.Columns.Contains("LOT") ? row["LOT"]?.ToString() ?? "" : "";
                string status = row.Table.Columns.Contains("STATUS") ? row["STATUS"]?.ToString() ?? "" : "";
                lines.Add(string.Format("STT: {0}\nMã hàng: {1}\nLOT đã chọn: {2}\n{3}", stt, mh, lot, status));
            }

            return "CẢNH BÁO FIFO – TỒN KHO ĐÃ THAY ĐỔI\n\n" +
                   string.Join("\n\n--------------------\n\n", lines) +
                   "\n\nCác dòng FIFO không hợp lệ đã được lấy lại LOT và không được đưa vào lần cập nhật kho này. Vui lòng quét/chọn lại LOT FIFO hiện tại.";
        }
        private void OnTinhTongCompleted(TinhTongCompletedEvent e)
        {
            if (_c.ActiveDeliverySessionView != null)
                return; // legacy LOT calculation must not mutate a session read model
            var results = e?.Results;
            _c.UiContext.Post(_ =>
            {
                DataTable current = _v.GetDonHangTable();
                ApplyTinhTongResults(current, results);
                _v.BindDonHang(current);
                _c.SetupPhieuButtonsDefault(true, false, _c.PhieuSvc.CheckCoLotChuaCNK(current));
            }, null);
        }

        private static void ApplyTinhTongResults(DataTable table, IReadOnlyList<(int Stt, string Lot)> results)
        {
            if (table == null || results == null || results.Count == 0 || !table.Columns.Contains("STT") || !table.Columns.Contains("LOT")) return;
            foreach (var result in results)
            {
                DataRow target = table.AsEnumerable().FirstOrDefault(r => string.Equals(r["STT"]?.ToString().Trim(), result.Stt.ToString(), StringComparison.OrdinalIgnoreCase));
                if (target != null) target["LOT"] = result.Lot ?? string.Empty;
            }
        }

        public void Dispose() { var v = _v; v.FormLoaded -= OnFormLoaded; v.DateChanged -= OnDateChanged; v.GioXuatChanged -= OnGioXuatChanged; v.TabChanged -= OnTabChanged; v.CapNhapKhoClicked -= OnCapNhapKho; v.InPhieuClicked -= OnInPhieu; v.InGhepLotClicked -= OnInGhepLot; v.InTachLotClicked -= OnInTachLot; v.KiemTraGhepLotClicked -= OnKiemTraGhepLot; v.KiemTraMaNGClicked -= OnKiemTraMaNG; v.HoanThanhClicked -= OnHoanThanh; v.LoaiPhieuChanged -= OnLoaiPhieuChanged; v.ChonLotThuCongClicked -= OnChonLotThuCong; v.XemHangThieuCaNgayClicked -= OnXemHangThieuCaNgay; v.LayLaiLotNoClicked -= OnLayLaiLotNo; v.CapNhapTTPHIEUClicked -= OnCapNhapTTPHIEU; v.NoteEdited -= OnNoteEdited; v.DeliverySessionViewRequested -= OnDeliverySessionViewRequested; _c.Bus.Unsubscribe<PhieuLoadedEvent>(OnPhieuLoaded); _c.Bus.Unsubscribe<KhoUpdatedEvent>(OnKhoUpdated); _c.Bus.Unsubscribe<TinhTongCompletedEvent>(OnTinhTongCompleted); }
    }
}
