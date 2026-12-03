using PCTP.ClassSQL;
using PCTP.Domain.Events;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Modules.GiaoHangKhach.SubForm;
using PCTP.Presentation.Views;
using System;

namespace PCTP.Presentation.Presenters
{
    internal sealed class YmvnPresenter : IDisposable
    {
        private readonly HVNPresenterContext _c;
        private readonly IYmvnView _v;
        private bool _qrSessionLocked;

        internal YmvnPresenter(HVNPresenterContext context)
        {
            _c = context;
            _v = _c.YmvnView;
            _v.HoanThanhYMVNClicked += OnHoanThanhYMVN;
            _v.UploadMilkrunSPClicked += OnUploadMilkrunSP;
            _v.GioXuatCheckedChanged += OnGioXuatCheckedChanged;
            _c.DocQrView.DocQRCodeClicked += OnDocQrStarted;
            _c.DocQrView.XoaToanBoQRClicked += OnDocQrCancelled;
            _c.Bus.Subscribe<HoanThanhYMVNCompletedEvent>(OnHoanThanhYMVNCompleted);
        }

        private void OnDocQrStarted(object sender, EventArgs e)
        {
            if (!_c.Cfg.Delivery.CoGear || _qrSessionLocked)
                return;

            _v.LockCheckListYMVN();
            _qrSessionLocked = true;
        }

        private void OnDocQrCancelled(object sender, EventArgs e)
        {
            UnlockQrSession();
        }

        private void OnGioXuatCheckedChanged(object sender, EventArgs e)
        {
            if (_qrSessionLocked)
                return;

            // Bỏ chọn toàn bộ là một lựa chọn hợp lệ: phải tải tập rỗng và
            // đồng bộ xóa TMP cũ, không được giữ lại phiên giờ trước.
            var list = _v.GetCheckedGioXuat();
            _c.UpdateGioXuatFromCheckList(list);
            _c.LoadPhieuHienTai();
        }

        private void OnHoanThanhYMVN(object sender, EventArgs e)
        {
            // MES session: Hoàn Thành trên màn hình Đọc QRCode = Preflight / Confirm / quay về Phiếu của session.
            // Chạy ngoài wait form để hộp thoại xác nhận không bị che.
            if (_c.IsMesSessionExecutionMode && _c.SessionDocQr != null && _c.SessionDocQr.IsActive)
            {
                _c.SessionDocQr.Complete();
                return;
            }
            _c.RunWithLoading(() =>
            {
                if (!_c.Cfg.Delivery.CoGear)
                {
                    _c.PhieuSvc.HoanThanhYMVN(_c.PhieuView.IsLoaiSP);
                    return;
                }

                string validationError;
                // Đối chiếu với TMP của phiên (đúng tập dòng đã nạp để bắn QR), không dùng lưới Phiếu.
                if (!YmvnGearQuantityValidator.ValidateCompletion(
                    _c.PhieuSvc.GetDonHangYmvnTuTmp(),
                    _c.QrSvc.LoadAll(),
                    out validationError,
                    code => _c.QrSvc.GetGearName(code)))
                {
                    // Thiếu/sai số lượng theo Gear: hiện thông báo (OK) rồi quay về màn
                    // hình Phiếu như HVN (100001).
                    //  - Chưa có tem nào trong phiên QR: nhả phiên (mở lại chọn giờ/ngày),
                    //    giống "Xóa Toàn Bộ Dữ Liệu" nhưng không xóa gì.
                    //  - Đã có tem: GIỮ phiên QR (checklist giờ vẫn khóa) vì đổi giờ sẽ làm
                    //    lệch dữ liệu đã bắn; bấm DOC QRCODE đọc tiếp hoặc xóa toàn bộ để nhả.
                    bool coDuLieuQr = _c.QrSvc.CoDocQRNao();
                    _c.UiContext.Post(_ =>
                    {
                        if (coDuLieuQr)
                        {
                            _v.ShowWarning(validationError +
                                "\r\n\r\nPhiên đọc QR vẫn được giữ, bấm DOC QRCODE để quay lại đọc tiếp.");
                            _c.PhieuView.SwitchToPhieuView();
                            return;
                        }

                        _v.ShowWarning(validationError +
                            "\r\n\r\nChưa có tem nào được đọc, quay lại màn hình Phiếu.");
                        _c.PhieuView.SwitchToPhieuView();
                        _c.IsBanQR = false;
                        _c.QrSvc.SetCheDoBan("");
                        _c.ClearDeliverySession();
                        _c.DocQrView.UnlockDocQrDeliveryContext();
                        UnlockQrSession();
                        _c.PhieuView.UnlockAllRadio();
                        _c.PhieuView.UnlockDatePicker();
                    }, null);
                    return;
                }

                _c.PhieuSvc.HoanThanhYMVN(_c.PhieuView.IsLoaiSP);
                _c.UiContext.Post(_ =>
                {
                    // Reload history while the QR session is still locked. This lets
                    // SetCheckedGiosYMVN restore the newly delivered hours before the
                    // checklist becomes interactive again.
                    _c.LoadPhieuHienTai();
                    UnlockQrSession();
                    _c.QrSvc.SetCheDoBanSP(false);
                    _c.PhieuView.UnlockAllRadio();
                    _c.PhieuView.SwitchToPhieuView();
                }, null);
            }, "Đang xử lý hoàn thành...");
        }

        private void OnUploadMilkrunSP(object sender, EventArgs e)
        {
            if (_c.Cfg.Delivery.CoGear)
            {
                using (var frm = new FRM_UploadMikrun(new SQLPROVIDER(), _c.Cfg))
                    frm.ShowDialog();
            }
            else if (_c.CustomerBehavior.UsesDateBasedOrderUpload)
            {
                using (var frm = new FRM_UploadMikrun(
                    new SQLPROVIDER(),
                    _c.Cfg,
                    targetTable: _c.CustomerBehavior.GetOrderUploadTable(),
                    title: _c.CustomerBehavior.GetOrderUploadTitle()))
                    frm.ShowDialog();
            }
            else return;

            _v.ShowLoading(true);
            try
            {
                _c.LoadPhieuHienTai();
            }
            catch (Exception ex)
            {
                _v.ShowError("Lỗi reload sau upload: " + ex.Message);
            }
            finally
            {
                _c.HideLoadingUnlessAwaitingPhieuLoad();
            }
        }

        private void OnHoanThanhYMVNCompleted(HoanThanhYMVNCompletedEvent e)
        {
            _v.BindHoanThanhYMVN(e.Result);
        }

        private void UnlockQrSession()
        {
            if (!_qrSessionLocked)
                return;

            _v.UnlockCheckListYMVN();
            _qrSessionLocked = false;
        }

        public void Dispose()
        {
            _v.HoanThanhYMVNClicked -= OnHoanThanhYMVN;
            _v.UploadMilkrunSPClicked -= OnUploadMilkrunSP;
            _v.GioXuatCheckedChanged -= OnGioXuatCheckedChanged;
            _c.DocQrView.DocQRCodeClicked -= OnDocQrStarted;
            _c.DocQrView.XoaToanBoQRClicked -= OnDocQrCancelled;
            _c.Bus.Unsubscribe<HoanThanhYMVNCompletedEvent>(OnHoanThanhYMVNCompleted);
        }
    }
}