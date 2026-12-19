using System;
using PCTP.Domain.Events;
using PCTP.Modules.GiaoHangKhach.HVN.Controls;


namespace PCTP.Modules.GiaoHangKhach.HVN
{
    partial class HVN_PGH
    {
        private void PhieuActionBarControl_ActionClicked(
            object sender,
            PhieuActionBarEventArgs e)
        {
            switch (e.Action)
            {
                case PhieuActionBarAction.DocQRCode:
                    DocQRCodeClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.OpenDeliverySessionView:
                    DeliverySessionViewRequested.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.KiemTraGhepLot:
                    // Chỉ khách có bảng đơn hàng riêng (LoadTuBangRieng) mới có 2 grid Lệch IFS / Ghép lot
                    // để đảo qua lại. Khách thường (HVN) chỉ có grid Ghép lot: luôn hiện grid này.
                    if (_cfg.Delivery.LoadTuBangRieng
                        && string.Equals(e.Button.Tag as string,
                            "ACTION:GhepLotToggle",
                            StringComparison.Ordinal))
                    {
                        _phieuBottomStateControl?.ToggleLechGhepLot();
                        KiemTraGhepLotClicked.Invoke(this, EventArgs.Empty);
                    }
                    else
                    {
                        _phieuBottomStateControl?.ShowGhepLot();
                        KiemTraGhepLotClicked.Invoke(this, EventArgs.Empty);
                    }
                    break;

                case PhieuActionBarAction.InPhieu:
                    InPhieuClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.InGhepLot:
                    InGhepLotClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.InTachLot:
                    InTachLotClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.GhepLotThuCong:
                    GhepLotThuCongClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.SoVongDoiHU:
                    SoVongDoiHUClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.CapNhapKho:
                    if (!_isLoading)
                        CapNhapKhoClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.KiemTraMaNG:
                    KiemTraMaNGClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.XemHangThieuCaNgay:
                    if (!_isLoading)
                        XemHangThieuCaNgayClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.XoaDongQR:
                    if (Confirm("Xóa dòng đang chọn?"))
                        XoaDongQRClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.XoaToanBoQR:
                    if (Confirm("Toàn bộ dữ liệu đọc sẽ bị xóa. Bạn chắc chắn?"))
                        XoaToanBoQRClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.SuaSoLuongTem:
                    SuaSoLuongTemClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.LayLaiLot:
                    HandleLayLaiLotAction();
                    break;

                case PhieuActionBarAction.UploadGiaoDB:
                    UploadGiaoDBClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.GhiChuStop:
                    HandleStopAction("STOP");
                    break;

                case PhieuActionBarAction.XoaGhiChuStop:
                    HandleStopAction("");
                    break;

                case PhieuActionBarAction.HoanThanh:
                    if (_cfg.Delivery.CoHoanThanhYMVN)
                        HoanThanhYMVNClicked.Invoke(this, EventArgs.Empty);
                    else
                        HoanThanhClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.HoanThanhYMVN:
                    HoanThanhYMVNClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.UploadMilkrunSP:
                    UploadMilkrunSPClicked.Invoke(this, EventArgs.Empty);
                    break;

                case PhieuActionBarAction.ToggleLoaiPhieu:
                    if (_phieuHeaderControl != null)
                    {
                        _phieuHeaderControl.ToggleLoaiPhieu();
                        _phieuActionBarControl.UpdateLoaiPhieuCaption(_phieuHeaderControl.IsLoaiSP);
                    }
                    LoaiPhieuChanged.Invoke(this, EventArgs.Empty);
                    break;
            }
        }

        private void HandleLayLaiLotAction()
        {
            if (_phieuGridControl == null)
            {
                ShowInfo("Danh sách đơn hàng chưa sẵn sàng!");
                return;
            }

            int stt = _phieuGridControl.GetFocusedStt();
            if (stt < 0)
            {
                ShowInfo("Vui lòng chọn dòng cần lấy lại LOT trên danh sách đơn hàng!");
                return;
            }

            string lot = _phieuGridControl.GetFocusedLot();
            if (string.IsNullOrEmpty(lot))
            {
                ShowInfo("Dòng này chưa có LOT, không cần lấy lại!");
                return;
            }

            if (_phieuGridControl.IsFocusedRowConfirmed())
            {
                ShowInfo("Dòng này đã được Cập Nhập Kho, không thể lấy lại LOT!");
                return;
            }

            LayLaiLotNoClicked.Invoke(this, new LayLaiLotEventArgs(stt));
        }

        private void HandleStopAction(string value)
        {
            if (_phieuGridControl == null)
                return;

            int stt = _phieuGridControl.GetFocusedStt();
            if (stt < 0)
                return;

            CapNhapTTPHIEUClicked.Invoke(this, new TTPHIEUEventArgs(stt, value));
        }
        
    }
}
