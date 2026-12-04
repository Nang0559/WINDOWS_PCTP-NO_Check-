using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Services;
using System;
using System.Data;
using System.Globalization;

namespace PCTP.Presentation.Presenters
{
    /// <summary>
    /// Màn hình đọc QR cũ (HVN_PGH DocQR view) chạy trên kiến trúc MES Delivery Session.
    /// Giao diện: một ô quét, lưới cặp tem, Xóa dòng / Xóa toàn bộ / Hoàn thành - như màn hình cũ.
    /// Bên trong: không ghi DOCQRCODE/TMP legacy; mọi thao tác đi qua session
    /// (ScanDeliverySessionPairAuto → Preflight → Confirm / Cancel).
    /// </summary>
    internal sealed class SessionDocQrWorkflow
    {
        private readonly HVNPresenterContext _c;
        private readonly DeliveryScanPairBuffer _pending = new DeliveryScanPairBuffer();
        private DeliverySessionContext _session;
        private int _pendingRowStt;
        private bool _busy;

        internal SessionDocQrWorkflow(HVNPresenterContext context)
        {
            _c = context;
        }

        /// <summary>true khi màn hình đọc QR đang gắn với một session MES.</summary>
        internal bool IsActive { get { return _session != null; } }

        /// <summary>Mở màn hình đọc QR cũ cho session đang chạy (hỏi chọn session nếu chưa có).</summary>
        internal void Open()
        {
            DeliverySessionContext session = _c.ResolveDeliveryExecutionSession == null
                ? null : _c.ResolveDeliveryExecutionSession();
            if (session == null) return;

            _session = session;
            _pending.Clear();
            _pendingRowStt = 0;
            _c.IsMesSessionExecutionMode = true;
            _c.ActiveDeliveryExecutionSession = session;

            bool isSP = string.Equals(session.DeliveryMode, "SP", StringComparison.OrdinalIgnoreCase);
            try
            {
                _c.DocQrView.BindDocQRCode(BuildGrid());
                _c.DocQrView.SwitchToDocQRView();
                _c.DocQrView.HideDocQrQuantityEditPanel();
                _c.DocQrView.LockDocQrDeliveryContext(
                    isSP,
                    isSP || _c.Cfg.Delivery.CoGear || _c.Cfg.Delivery.LoadTuBangRieng
                        ? string.Empty
                        : _c.GioXuatHienTai.Ma);
            }
            catch (Exception ex)
            {
                _session = null;
                _c.DocQrView.ShowError("Không mở được màn hình đọc QR của session: " + ex.Message);
            }
        }

        /// <summary>Một lần quét từ ô duy nhất: phân loại tem FCC / khách, đủ cặp thì phân bổ vào session.</summary>
        internal void HandleScan(string raw)
        {
            _c.DocQrView.ClearQRInput();
            if (_session == null || _busy) return;
            raw = (raw ?? string.Empty).Trim();
            if (raw.Length == 0) return;

            _busy = true;
            try
            {
                DeliveryScanClassification kind = _c.PhieuSvc.ClassifyDeliveryScan(raw);
                if (kind.Kind == DeliveryScanKind.Unknown)
                    throw new InvalidOperationException(kind.Error ?? "Tem không nhận dạng được.");

                _pending.Offer(kind.Kind, raw);
                if (!_pending.IsComplete)
                {
                    Rebind();      // hiện dòng "chờ tem còn lại" giống màn hình cũ
                    return;
                }

                string fcc = _pending.Fcc;
                string customer = _pending.Customer;
                _pending.Clear();
                _c.PhieuSvc.ScanDeliverySessionPairAuto(_session, fcc, customer, null,
                    AuthorizationGuard.ActorCode, Environment.MachineName);
                Rebind();
            }
            catch (Exception ex)
            {
                _pending.Clear();
                Rebind();
                ShowBlocking(ex.Message);
            }
            finally
            {
                _busy = false;
                _c.DocQrView.ClearQRInput();
                _c.DocQrView.SetDocQrScanInputEnabled(true);
            }
        }

        /// <summary>
        /// Nút "Hoàn Thành". Luôn cho phép quay về màn hình Phiếu giao hàng (như logic cũ):
        /// - Đủ điều kiện (Preflight đạt) và người dùng đồng ý: Confirm &amp; Post ISSUE ledger.
        /// - Chưa quét gì / chưa đủ hàng / không xác nhận: hỏi quay về Phiếu để làm chuyến hoặc giờ khác.
        ///   Có tem đã quét thì hỏi tiếp: GIỮ phiên (giữ tồn) để quét tiếp sau, hay NHẢ tồn và hủy phiên.
        /// Không chạy legacy Cập Nhập Kho.
        /// </summary>
        internal void Complete()
        {
            if (_session == null) return;
            bool hasPendingTem = _pending.Fcc != null || _pending.Customer != null;

            try
            {
                int scanCount = _c.PhieuSvc.LoadDeliverySessionScanGrid(_session).Rows.Count;
                if (scanCount == 0)
                {
                    // Chưa có cặp tem nào: không chạy Preflight (chỉ ra lỗi kỹ thuật khó hiểu), cho quay về Phiếu.
                    LeaveToPhieu(hasPendingTem
                        ? "Chưa có cặp tem nào được phân bổ (còn một tem đang chờ cặp sẽ bị bỏ)."
                        : "Chưa đọc cặp tem nào trong phiên này.", 0);
                    return;
                }

                DataSet preflight = _c.PhieuSvc.PreflightDeliverySession(_session);
                DataRow summary = preflight != null && preflight.Tables.Count > 0 && preflight.Tables[0].Rows.Count > 0
                    ? preflight.Tables[0].Rows[0] : null;
                bool canConfirm = summary != null && Convert.ToBoolean(summary["CanConfirm"], CultureInfo.InvariantCulture);

                if (canConfirm && !hasPendingTem)
                {
                    if (_c.DocQrView.Confirm("Preflight đã đạt. Xác nhận và post ISSUE ledger cho session này?"))
                    {
                        _c.PhieuSvc.ConfirmDeliverySession(_session, AuthorizationGuard.ActorCode);
                        _c.DocQrView.ShowInfo("MES session đã xác nhận.");
                        Finish();
                        return;
                    }
                    LeaveToPhieu(string.Empty, scanCount);   // chọn "không xác nhận" => vẫn cho quay về Phiếu
                    return;
                }

                string why;
                if (hasPendingTem)
                {
                    why = "Còn một tem đang chờ cặp (sẽ bị bỏ nếu quay về). Muốn xác nhận giao: bấm Xóa Dòng Được Chọn để bỏ tem chờ rồi Hoàn Thành lại.";
                }
                else if (summary == null)
                {
                    why = "Preflight không trả kết quả.";
                }
                else
                {
                    string issues = string.Empty;
                    if (preflight != null && preflight.Tables.Count > 1)
                        foreach (DataRow row in preflight.Tables[1].Rows)
                            issues += Convert.ToString(row["Message"], CultureInfo.InvariantCulture) + Environment.NewLine;
                    why = summary["IssueCount"] + " vấn đề, chưa thể xác nhận giao:" + Environment.NewLine + issues;
                }
                LeaveToPhieu(why, scanCount);
            }
            catch (Exception ex)
            {
                _c.DocQrView.ShowError(ex.Message);
            }
        }

        /// <summary>
        /// Quay về màn hình Phiếu giao hàng mà không xác nhận giao (chuyến chưa đủ hàng, đổi sang giờ khác...).
        /// scanCount = 0: phiên chưa giữ tồn nào, chỉ rời màn hình.
        /// scanCount &gt; 0: tồn đang được giữ cho phiên; người dùng chọn giữ (quét tiếp sau) hoặc nhả tồn + hủy phiên.
        /// </summary>
        private void LeaveToPhieu(string why, int scanCount)
        {
            string text = (why.Length > 0 ? why + Environment.NewLine + Environment.NewLine : string.Empty)
                + "Quay về màn hình Phiếu giao hàng (chưa xác nhận giao)?";
            if (!_c.DocQrView.Confirm(text)) return;

            if (scanCount > 0)
            {
                bool keep = _c.DocQrView.Confirm("Phiên đã quét " + scanCount.ToString(CultureInfo.InvariantCulture)
                    + " tem và đang giữ tồn kho." + Environment.NewLine + Environment.NewLine
                    + "Yes: GIỮ phiên và tồn kho để quét tiếp / giao sau (mở lại DOC QRCODE đúng ngày + giờ này)." + Environment.NewLine
                    + "No: NHẢ tồn kho và hủy phiên (các tem đã quét phải quét lại).");
                if (!keep)
                {
                    _c.PhieuSvc.CancelDeliverySession(_session, AuthorizationGuard.ActorCode,
                        "Nhả tồn khi quay về Phiếu giao hàng, chưa xác nhận giao");
                    _c.DocQrView.ShowInfo("Đã nhả tồn kho và hủy phiên.");
                }
            }
            Finish();
        }

        /// <summary>Nút "Xóa Toàn Bộ Dữ Liệu" (đã được màn hình xác nhận): hủy session, nhả toàn bộ phân bổ/giữ tồn.</summary>
        internal void CancelAll()
        {
            if (_session == null) return;
            try
            {
                // Màn hình đã hỏi "Toàn bộ dữ liệu đọc sẽ bị xóa. Bạn chắc chắn?" trước khi phát sự kiện này
                // (và đã mở khóa ngày/giờ), nên ở đây không hỏi lại.
                DataSet cancelled = _c.PhieuSvc.CancelDeliverySession(_session, AuthorizationGuard.ActorCode,
                    "Hủy thủ công từ màn hình đọc QR");
                DataRow row = cancelled != null && cancelled.Tables.Count > 0 && cancelled.Tables[0].Rows.Count > 0
                    ? cancelled.Tables[0].Rows[0] : null;
                _c.DocQrView.ShowInfo(row == null ? "Đã hủy phiên."
                    : "Đã hủy phiên; giải phóng " + Convert.ToString(row["ReleasedAllocationCount"], CultureInfo.InvariantCulture) + " phân bổ.");
                Finish();
            }
            catch (Exception ex)
            {
                _c.DocQrView.ShowError(ex.Message);
            }
        }

        /// <summary>
        /// Nút "Xóa Dòng Được Chọn": bỏ tem đang chờ cặp. Gỡ một cặp đã phân bổ cần lệnh SQL riêng
        /// (nhả đúng allocation của cặp đó) - chưa có, nên không tự xóa trực tiếp bảng.
        /// </summary>
        internal void RemoveFocusedRow()
        {
            if (_session == null) return;
            int stt = _c.DocQrView.GetFocusedDocQRStt();
            if (_pendingRowStt > 0 && stt == _pendingRowStt && (_pending.Fcc != null || _pending.Customer != null))
            {
                _pending.Clear();
                Rebind();
                return;
            }
            _c.DocQrView.ShowWarning("Cặp tem đã phân bổ vào session MES chưa thể xóa riêng từng dòng. "
                + "Dùng Xóa Toàn Bộ Dữ Liệu để hủy phiên và quét lại.");
        }

        private void Finish()
        {
            _session = null;
            _pending.Clear();
            _pendingRowStt = 0;
            _c.ActiveDeliveryExecutionSession = null;     // next open lists only OPEN/PREPARING sessions
            _c.DocQrView.ClearDocQRRows();
            // Mở khóa ngày/giờ/nhà máy TRƯỚC khi view xử lý HoanThanhClicked: view chỉ quay về màn Phiếu khi context đã mở khóa.
            _c.DocQrView.UnlockDocQrDeliveryContext();
            if (_c.Cfg.Delivery.CoGear)
                _c.YmvnView.UnlockCheckListYMVN();
            _c.PhieuView.UnlockAllRadio();
            _c.PhieuView.UnlockDatePicker();
            _c.ClearDeliverySession();
            // Session vừa kết thúc (hoặc được giữ PREPARING để quét tiếp): nạp lại phiếu để lưới gắn đúng session hiện hành.
            _c.EndSessionAndReload();
        }

        private void Rebind()
        {
            _c.DocQrView.BindDocQRCode(BuildGrid());
        }

        private DataTable BuildGrid()
        {
            DataTable grid = _c.PhieuSvc.LoadDeliverySessionScanGrid(_session);
            _pendingRowStt = 0;
            if (_pending.Fcc == null && _pending.Customer == null) return grid;

            DataRow row = grid.NewRow();
            _pendingRowStt = grid.Rows.Count + 1;
            row["STT"] = _pendingRowStt;
            CustomerLabelSpec spec = _c.Cfg.Delivery == null ? null : _c.Cfg.Delivery.GetEffectiveLabels();
            if (_pending.Fcc != null)
            {
                FillFromLabel(spec, _pending.Fcc, row, "LOTFCC", "MAHANGFCC", "SLTEMFCC");
                row["STATUS"] = "Chờ tem khách";
            }
            else
            {
                FillFromLabel(spec, _pending.Customer, row, "LOTHVN", "MAHANGHVN", "SLTEMHVN");
                row["STATUS"] = "Chờ tem FCC";
            }
            grid.Rows.Add(row);
            return grid;
        }

        private static void FillFromLabel(CustomerLabelSpec spec, string raw, DataRow row, string lotColumn, string partColumn, string qtyColumn)
        {
            ParsedLabel label;
            string error;
            if (spec == null || !spec.TryParse(raw, out label, out error)) return;
            if (label.Has(LabelKey.LotNo)) row[lotColumn] = label.Get(LabelKey.LotNo);
            if (label.Has(LabelKey.PartNo)) row[partColumn] = label.Get(LabelKey.PartNo);
            int qty;
            if (label.Has(LabelKey.Qty) && label.TryGetInt(LabelKey.Qty, out qty)) row[qtyColumn] = qty;
        }

        private void ShowBlocking(string message)
        {
            _c.DocQrView.SetDocQrScanInputEnabled(false);
            try { DirectClickBlockingAlertDialog.Show(message); }
            finally { _c.DocQrView.SetDocQrScanInputEnabled(true); }
        }
    }
}
