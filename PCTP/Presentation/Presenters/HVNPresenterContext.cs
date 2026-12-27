using PCTP.Applications.Services;
using PCTP.Domain.Entities;
using PCTP.Domain.Events;
using PCTP.Domain.Interfaces;
using PCTP.Infrastructure.Repositories;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Presentation.Views;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.Presentation.Presenters
{
    internal sealed class HVNPresenterContext
    {
        internal readonly IHVNView View;
        internal readonly IPhieuView PhieuView;
        internal readonly IDocQrView DocQrView;
        internal readonly IGiaoDbView GiaoDbView;
        internal readonly IYmvnView YmvnView;
        internal readonly IPhieuService PhieuSvc;
        internal readonly IPhieuLotService LotSvc;
        internal readonly IDocQRService QrSvc;
        internal readonly IInPhieuService InPhieuSvc;
        internal readonly IHangThieuCaNgayService HangThieuCaNgayService;
        internal readonly IGioXuatRepository GioXuatRepo;

        /// <summary>
        /// Session QR có thể chứa nhiều giờ giao cụ thể (khung (17+18+19)H có dòng giờ 17 và 19).
        /// Hợp lệ khi tất cả các giờ đó thuộc cùng MỘT khung giờ của nhà máy đang bắn.
        /// </summary>
        internal bool SessionHoursShareOneFrame(TrangThaiBan tt, bool isSP)
        {
            if (tt == null || tt.GioGiaoTatCa == null || tt.GioGiaoTatCa.Count <= 1)
                return true;
            if (isSP || Cfg.Delivery.CoGear || Cfg.Delivery.LoadTuBangRieng)
                return true;

            int addNm = Cfg.Delivery.CoNhieuNhaMay ? tt.AddNM : Cfg.Delivery.AddNmMacDinh;
            var frames = addNm == 1 ? GioXuatRepo.GetDanhSachGioVP() : GioXuatRepo.GetDanhSachGioHN();
            foreach (var frame in frames)
            {
                if (DeliverySessionIdentity.ContainsAllHours(frame.Ma, tt.GioGiaoTatCa))
                    return true;
            }

            return false;
        }
        internal readonly IEventBus Bus;
        internal readonly CustomerConfig Cfg;
        internal readonly IOrderCategoryResolver CategoryResolver;
        internal readonly CustomerDeliveryBehavior CustomerBehavior;
        internal readonly bool IsMayBanQR;
        /// <summary>Khoá đọc QR theo khách; null khi dựng presenter trong test/không có khoá.</summary>
        internal readonly IMachinePermissionService MachinePermission;
        internal readonly string TenBan;
        internal readonly SynchronizationContext UiContext;
        internal GioXuat GioXuatHienTai = new GioXuat("'06'", "(6H)");
        internal int AddNM = 1;
        internal bool IsBanQR;
        internal bool IsLoadingPhieu;
        internal bool AwaitingPhieuLoadedEvent;

        // ── LoadRequestId: "trọng tài" duy nhất chọn kết quả tải phiếu nào
        // được áp dụng lên UI. LoadPhieuHienTai() KHÔNG chặn lệnh gọi chồng
        // (không còn early-return khi IsLoadingPhieu=true) — mọi lệnh gọi đều
        // được phép bắn PhieuSvc.LoadPhieu(...), và OnPhieuLoaded (bên
        // PhieuPresenter) chỉ bind lên UI kết quả có LoadRequestId khớp với
        // LatestLoadRequestId tại thời điểm event đến; kết quả trễ của yêu cầu
        // cũ bị bỏ qua. Đánh đổi: 2 (hoặc hơn) lệnh SQL có thể chạy THẬT SỰ
        // song song trên cùng 1 PhieuService/SQLPROVIDER — nếu SQLPROVIDER
        // không thread-safe, đây là đường mở lại nguy cơ "already open
        // DataReader" khi 2 connection cùng lúc đụng pool. Cân nhắc thêm hàng
        // đợi tuần tự (channel/queue) ở tầng PhieuService nếu vẫn còn gặp lỗi
        // connection sau khi đã xác nhận LoadRequestId hoạt động đúng.
        private long _loadRequestSequence;
        internal long BeginLoadRequest() => Interlocked.Increment(ref _loadRequestSequence);
        internal long LatestLoadRequestId => Interlocked.Read(ref _loadRequestSequence);

        internal DeliverySessionIdentity DeliverySession { get; private set; }
        /// <summary>Persisted MES session currently displayed in the delivery grid; null means legacy order loading.</summary>
        internal DeliverySessionContext ActiveDeliverySessionView { get; set; }
        internal DeliverySessionContext ActiveDeliveryExecutionSession { get; set; }
        internal bool IsMesSessionExecutionMode { get; set; }

        private int _busy;

        internal HVNPresenterContext(IHVNView view, IPhieuService phieuSvc, IPhieuLotService lotSvc, IDocQRService qrSvc, IInPhieuService inPhieuSvc, IHangThieuCaNgayService hangThieuCaNgayService, IGioXuatRepository gioXuatRepo, IEventBus bus, bool isMayBanQR, string tenBan, CustomerConfig cfg, IOrderCategoryResolver categoryResolver, IMachinePermissionService machinePermission = null)
        {
            View = view ?? throw new ArgumentNullException(nameof(view));
            PhieuView = View;
            DocQrView = View;
            GiaoDbView = View;
            YmvnView = View;
            PhieuSvc = phieuSvc ?? throw new ArgumentNullException(nameof(phieuSvc));
            LotSvc = lotSvc ?? throw new ArgumentNullException(nameof(lotSvc));
            QrSvc = qrSvc ?? throw new ArgumentNullException(nameof(qrSvc));
            InPhieuSvc = inPhieuSvc ?? throw new ArgumentNullException(nameof(inPhieuSvc));
            HangThieuCaNgayService = hangThieuCaNgayService ?? throw new ArgumentNullException(nameof(hangThieuCaNgayService));
            GioXuatRepo = gioXuatRepo ?? throw new ArgumentNullException(nameof(gioXuatRepo));
            Bus = bus ?? throw new ArgumentNullException(nameof(bus));
            Cfg = cfg ?? throw new ArgumentNullException(nameof(cfg));
            CategoryResolver = categoryResolver ?? throw new ArgumentNullException(nameof(categoryResolver));
            CustomerBehavior = new CustomerDeliveryBehavior(cfg);
            IsMayBanQR = isMayBanQR;
            MachinePermission = machinePermission;
            TenBan = tenBan;
            UiContext = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
        }

        internal void UpdateGioXuat(GioXuat gio)
        {
            GioXuatHienTai = gio;
        }

        internal void BeginDeliverySession(DateTime ngayGiao, int addNM, string gioGiao, string nhaMay, bool isSP)
        {
            DeliverySession = new DeliverySessionIdentity(addNM, ngayGiao, gioGiao, nhaMay, isSP);
        }

        internal void ClearDeliverySession()
        {
            DeliverySession = null;

            // Phiên đọc QR kết thúc => nhả khoá MP/SP để máy khác (đã đăng ký) đọc được khách này.
            // Chỉ có tác dụng nếu máy này đang giữ khoá; lỗi DB đã được CustomerQrLockService nuốt (TTL sẽ tự hết hạn).
            MachinePermission?.ReleaseScanLock();
        }

        internal bool IsCurrentDeliverySessionValid()
        {
            if (!IsBanQR)
                return true;

            if (DeliverySession == null)
                return false;

            return DeliverySession.Matches(
                View.SelectedDate,
                AddNM,
                GioXuatHienTai != null ? GioXuatHienTai.Ma : string.Empty,
                GetNhaMay(),
                Cfg.Delivery.CoGear || Cfg.Delivery.CoLoaiSP && PhieuView.IsLoaiSP);
        }

        internal string GetNhaMay() => !Cfg.Delivery.CoNhieuNhaMay ? Cfg.Delivery.TenNhaMay : (AddNM == 1 ? "HON DA - VIET NAM(NHA MAY VP)" : "HON DA - VIET NAM(NHA MAY HA NAM)");

        private readonly object _pendingLoadingLock = new object();
        private Action _pendingLoading;

        internal void RunWithLoading(Action action, string caption = "Đang xử lý...")
        {
            if (Interlocked.CompareExchange(ref _busy, 1, 0) != 0)
            {
                // Trước đây lệnh bị nuốt im lặng (người dùng tưởng đã chạy). Báo như RunWithLoadingSync.
                UiContext.Post(_ => View.ShowWarning("Đang có thao tác khác chạy dở, thao tác này chưa được thực hiện. Vui lòng thử lại sau ít giây."), null);
                return;
            }
            StartBusyRun(action, caption);
        }

        /// <summary>
        /// Dành cho thay đổi NGỮ CẢNH (đổi ngày / giờ giao / nhà máy): nếu đang bận thì KHÔNG bỏ lệnh mà xếp hàng
        /// (chỉ giữ lệnh mới nhất) và chạy ngay khi lệnh hiện tại xong. Nếu bỏ, giờ trên UI đã đổi nhưng
        /// lưới/session vẫn của giờ cũ => DOC QRCODE đọc nhầm session.
        /// </summary>
        internal void RunWithLoadingLatest(Action action, string caption = "Đang xử lý...")
        {
            lock (_pendingLoadingLock)
            {
                if (Interlocked.CompareExchange(ref _busy, 1, 0) != 0)
                {
                    _pendingLoading = action;
                    return;
                }
            }
            StartBusyRun(action, caption);
        }

        // Gọi khi _busy đã được chiếm. Chạy action, rồi chạy lệnh đang chờ (nếu có) trước khi nhả _busy.
        private void StartBusyRun(Action action, string caption)
        {
            View.ShowLoading(true, caption);
            Task.Run(() =>
            {
                Action current = action;
                while (current != null)
                {
                    try { current(); }
                    catch (Exception ex) { UiContext.Post(_ => View.ShowError("Lỗi hệ thống: " + ex.Message), null); }
                    lock (_pendingLoadingLock)
                    {
                        current = _pendingLoading;
                        _pendingLoading = null;
                        if (current == null) Interlocked.Exchange(ref _busy, 0);
                    }
                }
                UiContext.Post(_ => View.ShowLoading(false), null);
            });
        }

        /// <returns>true nếu action đã chạy xong không lỗi; false nếu bị bỏ qua (đang bận) hoặc có lỗi
        /// (cả hai trường hợp đều đã báo cho người dùng).</returns>
        internal bool RunWithLoadingSync(Action action, string caption = "Đang xử lý...")
        {
            if (Interlocked.CompareExchange(ref _busy, 1, 0) != 0)
            {
                // đang có thao tác khác chạy dở -> bỏ qua để tránh chồng lệnh SQL, nhưng PHẢI báo
                // (trước đây im lặng nên người dùng tưởng thao tác đã chạy).
                View.ShowWarning("Đang có thao tác khác chạy dở, thao tác này chưa được thực hiện. Vui lòng thử lại sau ít giây.");
                return false;
            }

            try
            {
                View.ShowLoading(true, caption);
                action();
                return true;
            }
            catch (Exception ex) { View.ShowError("Lỗi: " + ex.Message); return false; }
            finally
            {
                Interlocked.Exchange(ref _busy, 0);
                HideLoadingUnlessAwaitingPhieuLoad();
            }
        }

        internal void HideLoadingUnlessAwaitingPhieuLoad() { if (!AwaitingPhieuLoadedEvent) View.ShowLoading(false); }

        internal void LoadGioXuatYMVN()
        {
            // This method may run on a Task.Run thread (RunWithLoading): read UI state on the UI thread.
            DateTime selectedDate = DateTime.MinValue;
            if (UiContext == SynchronizationContext.Current) selectedDate = View.SelectedDate;
            else UiContext.Send(_ => selectedDate = View.SelectedDate, null);

            var danhSachGio = PhieuSvc.GetDanhSachGioYMVN(PCTP.Shared.Helpers.DateText.ToMdy(selectedDate));
            View.BindGioXuatCheckList(danhSachGio);

            var delivered = PhieuSvc.GetGioDaGiao(GetNhaMay(), PCTP.Shared.Helpers.DateText.ToIso(selectedDate));
            var deliveredSet = new HashSet<string>(
                (delivered ?? new List<string>()).Select(NormalizeYmvTime).Where(g => !string.IsNullOrEmpty(g)),
                StringComparer.OrdinalIgnoreCase);
            var deliveredDisplay = danhSachGio
                .Where(g => deliveredSet.Contains(NormalizeYmvTime(g)))
                .ToList();
            View.SetCheckedGiosYMVN(deliveredDisplay);

            // Keep the internal hour context in sync with the actual checked
            // items. The UI checklist is the single source of truth; do not
            // calculate a different set by excluding delivered slots here.
            var selected = View.GetCheckedGioXuat();
            UpdateGioXuatFromCheckList(selected);
        }

        internal void UpdateGioXuatFromCheckList(List<string> danhSachGio)
        {
            // YMVN checkbox represents a concrete delivery slot (HH:mm), not
            // only an integer hour. Preserve minutes in the QR session identity
            // so two slots such as 11:20 and 11:40 cannot be treated as one.
            var slots = (danhSachGio ?? new List<string>())
                .Select(NormalizeYmvTime)
                .Where(h => !string.IsNullOrEmpty(h))
                .Distinct()
                .OrderBy(h => h, StringComparer.OrdinalIgnoreCase)
                .ToList();

            GioXuatHienTai = new GioXuat(
                string.Join(",", slots.Select(h => $"'{h}'")),
                slots.Count == 0 ? string.Empty : string.Join("+", slots) + "H");
        }

        internal List<string> ParseGioYMVN(string gioDonTuDB)
        {
            if (string.IsNullOrWhiteSpace(gioDonTuDB)) return new List<string>();
            return gioDonTuDB.Replace("H", "").Split(new[] { ',', '+' }, StringSplitOptions.RemoveEmptyEntries).Select(g => g.Trim()).Where(g => !string.IsNullOrEmpty(g)).ToList();
        }

        private static string NormalizeYmvTime(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return string.Empty;

            string text = value.Replace("H", string.Empty).Trim().Trim('\'');
            TimeSpan time;
            if (text.IndexOf(':') >= 0 && TimeSpan.TryParse(text, out time))
                return time.ToString(@"hh\:mm", System.Globalization.CultureInfo.InvariantCulture);

            int hour;
            return int.TryParse(text, out hour) && hour >= 0 && hour <= 23
                ? hour.ToString("00")
                : string.Empty;
        }

        private static string NormalizeHour(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return "";
            string s = value.Replace("H", "").Trim(); int colon = s.IndexOf(':'); if (colon >= 0) s = s.Substring(0, colon);
            int hour; return int.TryParse(s, out hour) ? hour.ToString("00") : "";
        }

        // Phạm vi (ngày + MP/SP + giờ giao + nhà máy) mà ActiveDeliverySessionView được sinh ra.
        // Đổi bất kỳ thành phần nào => session cũ không còn đúng, phải sinh/tải lại session mới.
        private string _sessionViewScopeKey;

        /// <summary>Đọc UI (gọi qua RunOnUi): khoá phạm vi giao hàng hiện tại của màn hình.</summary>
        private string BuildSessionScopeKey()
        {
            bool isSp = Cfg.Delivery.CoConfigSP && PhieuView.IsLoaiSP;
            string hour;
            if (isSp || Cfg.Delivery.LoadTheoNgay) hour = string.Empty;
            else if (Cfg.Delivery.CoGear)
                hour = string.Join(",", (View.GetCheckedGioXuat() ?? new List<string>()).OrderBy(x => x, StringComparer.Ordinal));
            else hour = NormalizeHour(GioXuatHienTai != null ? GioXuatHienTai.Ma : string.Empty);
            return View.SelectedDate.Date.ToString("yyyyMMdd") + "|" + (isSp ? "SP" : "MP") + "|" + hour + "|" + AddNM;
        }

        /// <summary>Ghi nhớ phạm vi hiện tại cho session vừa gắn (gọi trên UI thread).</summary>
        internal void CaptureSessionViewScope() { _sessionViewScopeKey = BuildSessionScopeKey(); }

        /// <summary>Bỏ session View/Execution đang gắn để lần nạp tiếp theo sinh (hoặc dùng lại) session đúng ngữ cảnh mới.</summary>
        internal void DropDeliverySessionBinding()
        {
            ActiveDeliverySessionView = null;
            ActiveDeliveryExecutionSession = null;
            IsMesSessionExecutionMode = false;
            _sessionViewScopeKey = null;
        }

        /// <summary>true khi session đang gắn không còn đúng ngày/giờ/loại/nhà máy đang chọn trên UI.</summary>
        internal bool IsDeliverySessionBindingStale() { return SessionViewScopeChanged(); }

        /// <summary>
        /// Session đã kết thúc (xác nhận giao / hủy / rời màn hình đọc QR): bỏ liên kết với session cũ và nạp lại phiếu.
        /// Nếu không, lưới và nhánh "sticky" vẫn bám session đã CONFIRMED/CANCELLED, DOC QRCODE kế tiếp báo
        /// "chưa có session" và tải lại phiếu cũng chỉ nạp lại session chết thay vì sinh/tiếp tục session mới.
        /// </summary>
        internal void EndSessionAndReload()
        {
            DropDeliverySessionBinding();
            RunWithLoadingLatest(() => LoadPhieuHienTai(), "Đang nạp lại phiếu giao hàng...");
        }

        private bool SessionViewScopeChanged()
        {
            DeliverySessionContext session = ActiveDeliverySessionView;
            if (session == null) return false;
            bool changed = false;
            RunOnUi(() =>
            {
                string current = BuildSessionScopeKey();
                bool isSp = Cfg.Delivery.CoConfigSP && PhieuView.IsLoaiSP;
                changed = session.SessionDate.Date != View.SelectedDate.Date
                    || !string.Equals(isSp ? "SP" : "MP", session.DeliveryMode, StringComparison.OrdinalIgnoreCase)
                    || (_sessionViewScopeKey != null && !string.Equals(_sessionViewScopeKey, current, StringComparison.Ordinal));
            });
            return changed;
        }

        internal void LoadPhieuHienTai()
        {
            // Chế độ QR sở hữu 1 "phiên giao hàng" bất biến. Không được tải
            // lại TMP/DOCQR nếu UI đã trôi sang ngày/nhà máy/giờ/loại khác so
            // với phiên đang khoá.
            if (IsBanQR && !IsCurrentDeliverySessionValid())
            {
                System.Diagnostics.Debug.WriteLine(
                    "[LoadPhieuHienTai] BLOCKED: UI context does not match active QR delivery session.");
                return;
            }

            // Đổi ngày / giờ giao / MP-SP / nhà máy => session đang gắn thuộc ngữ cảnh cũ.
            // Bỏ nó để nhánh nạp bình thường bên dưới sinh session mới (hoặc dùng lại session
            // PREPARING của giờ đó) cho ngữ cảnh mới, sẵn sàng cho DOC QRCODE.
            // Đang mở màn hình đọc QR của session thì KHÔNG được bỏ session (đang quét vào nó).
            if (!IsBanQR && !(SessionDocQr != null && SessionDocQr.IsActive) && SessionViewScopeChanged())
                DropDeliverySessionBinding();

            // Persisted MES session View is sticky for plain refreshes (same date/hour/type):
            // they must not silently fall back to legacy TMP/hostname snapshots.
            if (ActiveDeliverySessionView != null)
            {
                long sessionLoadId = BeginLoadRequest();
                IsLoadingPhieu = true;
                AwaitingPhieuLoadedEvent = true;
                try
                {
                    var activeSession = ActiveDeliverySessionView;
                    DateTime selectedSessionDate = DateTime.MinValue;
                    bool selectedSessionIsSp = false;
                    RunOnUi(() =>
                    {
                        selectedSessionDate = View.SelectedDate.Date;
                        selectedSessionIsSp = Cfg.Delivery.CoConfigSP && PhieuView.IsLoaiSP;
                    });
                    if (selectedSessionDate != activeSession.SessionDate.Date)
                        throw new InvalidOperationException("MES session cố định theo ngày. Nhấn Mở MES Session để thoát/chọn lại session cho ngày đang xem.");
                    if (!string.Equals(selectedSessionIsSp ? "SP" : "MP", activeSession.DeliveryMode, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("MP/SP đang chọn khác DeliveryMode của session. Thoát session View hoặc chọn đúng loại phiếu.");
                    DataTable readModel = PhieuSvc.LoadDeliverySessionView(activeSession);
                    Bus.Publish(new PhieuLoadedEvent(
                        readModel ?? new DataTable(),
                        new DataTable(),
                        "MES Delivery Session | " + activeSession.DeliverySessionId.ToString("D") +
                            " | " + activeSession.SessionDate.ToString("yyyy-MM-dd"),
                        false,
                        null,
                        activeSession.DeliveryMode == "SP",
                        sessionLoadId));
                }
                catch
                {
                    IsLoadingPhieu = false;
                    AwaitingPhieuLoadedEvent = false;
                    throw;
                }
                return;
            }

            // Không chặn lệnh gọi mới chỉ vì còn 1 kết quả cũ đang chờ bind lên
            // UI — LoadRequestId sẽ quyết định kết quả nào là "chính thức".
            IsLoadingPhieu = true;

            string ngayGiao = "";
            string nhaMay = "";
            List<string> checkedGios = null;
            bool isLoaiSP = false;

            // Do NOT snapshot GioXuatHienTai before reading the category.
            // For customer 100001, MP owns the hour (e.g. 14H/15H), while
            // SP is date-only. When the user clicks XEM SP, CurrentGioXuat
            // must be removed from this load context before PhieuService
            // creates OrderLoadContext.
            string gioMa = string.Empty;
            string gioMoTa = string.Empty;
            long loadRequestId = BeginLoadRequest();

            Action readUiAction = () =>
            {
                ngayGiao = Cfg.Delivery.CoGear
                    ? PCTP.Shared.Helpers.DateText.ToMdy(View.SelectedDate)
                    : PCTP.Shared.Helpers.DateText.ToIso(View.SelectedDate);

                if (Cfg.Delivery.CoGear)
                    checkedGios = View.GetCheckedGioXuat();
                else
                    nhaMay = GetNhaMay();

                if (Cfg.Delivery.CoGear || Cfg.Delivery.CoLoaiSP)
                    isLoaiSP = View.IsLoaiSP;

                if (Cfg.Delivery.CoLoaiSP && isLoaiSP)
                {
                    // SP has no delivery-hour identity.
                    gioMa = string.Empty;
                    gioMoTa = string.Empty;
                    GioXuatHienTai = new GioXuat(string.Empty, string.Empty);
                }
                else
                {
                    gioMa = GioXuatHienTai != null ? GioXuatHienTai.Ma : string.Empty;
                    gioMoTa = GioXuatHienTai != null ? GioXuatHienTai.MoTa : string.Empty;
                }

                System.Diagnostics.Debug.WriteLine(
                    $"[LoadPhieuHienTai] category={(isLoaiSP ? "SP" : "MP")}, " +
                    $"gioMa='{gioMa}', gioMoTa='{gioMoTa}', " +
                    $"ngay='{ngayGiao}', nhaMay='{nhaMay}', addNM={AddNM}");
            };

            if (UiContext == SynchronizationContext.Current)
                readUiAction();
            else
                UiContext.Send(_ => readUiAction(), null);

            try
            {
                AwaitingPhieuLoadedEvent = true;
                PhieuSvc.LoadPhieu(
                    ngayGiao,
                    nhaMay,
                    gioMa,
                    gioMoTa,
                    AddNM,
                    IsMayBanQR,
                    IsBanQR,
                    checkedGios,
                    isLoaiSP,
                    loadRequestId);

                // On a VIEW terminal, the load pipeline may have created a
                // durable session from the exact order rows using IFS cross-ref.
                // Pin it before the asynchronous PhieuLoadedEvent is bound.
                if (!IsBanQR && PhieuSvc.LatestLoadedDeliverySession != null)
                {
                    ActiveDeliverySessionView = PhieuSvc.LatestLoadedDeliverySession;
                    RunOnUi(CaptureSessionViewScope);
                }
                if (IsBanQR && PhieuSvc.LatestLoadedDeliverySession != null)
                {
                    ActiveDeliveryExecutionSession = PhieuSvc.LatestLoadedDeliverySession;
                    IsMesSessionExecutionMode = true;
                }
            }
            catch (Exception ex)
            {
                AwaitingPhieuLoadedEvent = false;
                IsLoadingPhieu = false;

                UiContext.Post(_ =>
                {
                    View.ShowLoading(false);
                    // Phiếu bị chặn (đã giao luồng cũ / đơn upload không có phiên MES) là cảnh báo nghiệp vụ, không phải lỗi kỹ thuật.
                    if (ex is PCTP.Modules.GiaoHangKhach.Services.DeliveryLoadBlockedException)
                        View.ShowWarning(ex.Message);
                    else
                        View.ShowError($"Lỗi tải phiếu: {ex.Message}");
                }, null);
            }
        }

        internal void SetupDeliverySessionViewButtons()
        {
            // Session View is strictly read-only. Do not call CheckCoMaNG(),
            // which probes the legacy snapshot table.
            RunOnUi(() =>
            {
                // Keep the familiar toolbar (DOC QRCODE, Kiểm tra ghép LOT, In phiếu, In ghép/tách lot).
                // Only the legacy write actions (Cập Nhập Kho, Hoàn Thành, Lấy lại lot) stay hidden: the
                // session form owns scan / preflight / confirm. DOC QRCODE opens that form on a scanner machine.
                SetupSessionToolbar(showOpenSession: !IsMayBanQR);
            });
        }

        /// <summary>
        /// Toolbar for MES session mode = the old toolbar minus the legacy write actions.
        /// Ghép LOT / print buttons read the persisted session, never the hostname TMP tables.
        /// </summary>
        private void SetupSessionToolbar(bool showOpenSession)
        {
            View.SetupPhieuButtons(
                showCapNhapKho: false,
                showKiemTraMaNG: false,
                showGhepLot: true,
                showDocQRCode: IsMayBanQR,
                showLayLaiLot: false,
                showStop: false,
                showHangThieuCaNgay: false,
                showOpenSession: showOpenSession);
        }

        /// <summary>Set by PhieuPresenter: opens the persisted MES session scan/confirm form.</summary>
        internal Action OpenDeliverySessionExecution { get; set; }

        /// <summary>Set by PhieuPresenter: resolves (or asks the user to pick) the MES session to scan into; null when cancelled.</summary>
        internal Func<DeliverySessionContext> ResolveDeliveryExecutionSession { get; set; }

        /// <summary>Set by DocQrPresenter: the old DOC QRCODE screen running on the MES session architecture.</summary>
        internal SessionDocQrWorkflow SessionDocQr { get; set; }

        /// <summary>True while the screen is bound to a persisted MES delivery session.</summary>
        internal bool IsDeliverySessionBound
        {
            get { return IsMesSessionExecutionMode || ActiveDeliverySessionView != null || ActiveDeliveryExecutionSession != null; }
        }

        internal void SetupPhieuButtonsDefault(bool showCapNhapKho = false, bool showKiemTraMaNG = false, bool showLayLaiLot = false, bool showStop = false)
        {
            if (IsMesSessionExecutionMode)
            {
                RunOnUi(() => SetupSessionToolbar(showOpenSession: false));
                return;
            }
            bool coMaNG = showKiemTraMaNG || PhieuSvc.CheckCoMaNG();
            // YMVN ghép LOT is a planning/check action, not a QR-scanner-only action.
            // Keep it available for MP on read-only/view terminals as well; SP has
            // a different schema and LoadGhepLot() intentionally returns an empty table.
            bool showGhepLot = IsMayBanQR || (Cfg.Delivery.CoGear && !PhieuView.IsLoaiSP);
            // Có thể được gọi từ thread nền → đổi nút phải chạy trên UI thread.
            RunOnUi(() => View.SetupPhieuButtons(
                showCapNhapKho && IsMayBanQR,
                coMaNG && IsMayBanQR,
                showGhepLot,
                IsMayBanQR,
                showLayLaiLot && IsMayBanQR && !IsBanQR,
                showStop,
                !Cfg.Delivery.LoadTuBangRieng));
        }

        /// <summary>Chạy action trên UI thread: gọi thẳng nếu đang ở UI thread, ngược lại Send (đồng bộ, lỗi được ném lại cho bên gọi).</summary>
        internal void RunOnUi(Action action)
        {
            if (UiContext == SynchronizationContext.Current) action();
            else UiContext.Send(_ => action(), null);
        }

        /// <summary>
        /// Có thể được gọi từ thread nền (RunWithLoading = Task.Run, vd đổi ngày khi đang ở giờ GIAO DB):
        /// DB đọc ở thread hiện tại, còn đọc ngày chọn + nạp lưới + đổi thanh nút PHẢI chạy trên UI thread
        /// (nếu không sẽ lỗi "Cross-thread operation not valid ... gridCtrDONHANG").
        /// </summary>
        internal DataTable LoadPhieuGiaoDB()
        {
            DateTime ngay = DateTime.MinValue;
            RunOnUi(() => ngay = View.SelectedDate);

            DataTable dt = PhieuSvc.LoadTmpPhieuGiaoDB(ngay, AddNM);

            RunOnUi(() =>
            {
                View.BindDonHang(dt);
                GiaoDbView.SwitchToPhieuDBView();
            });
            return dt;
        }
    }
}