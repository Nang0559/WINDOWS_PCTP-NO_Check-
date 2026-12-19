using PCTP.Domain.Entities;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Domain.Events;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Windows.Forms;

namespace PCTP.Presentation.Views
{
    /// <summary>
    /// UI contract for the normal delivery-ticket (phiếu) workflow.
    /// Kept separate from QR, GiaoDB and YMVN concerns.
    /// </summary>
    public interface IPhieuView : IViewFeedback
    {
        void SetupNhaMayUI(CustomerConfig cfg);
        void BindDonHang(DataTable dt);
        void SetDeliverySessionViewReadOnly(bool readOnly);
        void ConfigureDeliverySessionViewActionBar();
        void ConfigureDeliverySessionExecutionActionBar();
        void BindHangThieu(DataTable dt);
        void BindGhepLot(DataTable dt);
        void SetGridCaption(string caption);
        /// <summary>Thông tin phiên MES hiển thị ở tiêu đề form (null/rỗng = không có phiên).</summary>
        void SetDeliverySessionInfo(string info);
        void RefreshLotRow(int stt, string lot);
        void ShowHangThieuCaNgay(DataTable dt);
        void BindLechIFS(DataTable dt);
        void SwitchToPhieuView();
        void SwitchToPhieuDBView();
        void SetupPhieuButtons(bool showCapNhapKho, bool showKiemTraMaNG, bool showGhepLot, bool showDocQRCode, bool showLayLaiLot, bool showStop = false, bool showHangThieuCaNgay = true, bool showOpenSession = true);
        void SetDate(DateTime date);
        void SetTab(int addNM);
        bool SelectGioXuatByConcreteHour(string gioGiao);
        void LockRadioExcept(string gioFCC);
        void UnlockAllRadio();
        void LockDatePicker();
        void UnlockDatePicker();
        void BindGioXuatVP(IReadOnlyList<GioXuat> danhSach);
        void BindGioXuatHN(IReadOnlyList<GioXuat> danhSach);
        void SuspendGioXuatChanged();
        void ResumeGioXuatChanged();
        DateTime SelectedDate { get; }
        int SelectedTabAddNM { get; }
        GioXuat CurrentGioXuat { get; }
        bool IsLoaiSP { get; }
        DataTable GetDonHangTable();
        DataTable GetAddressTable();
        string GetFocusedDonHangMaHang();
        IEnumerable<GhepLotItem> GetSelectedGhepLotRows();
        bool CoLotDeLuuKho();
        bool CoHangChuaOK();
        int ShowChonSttTrungMa(DataTable danhSachTrung);
        int ShowChonSttTrungMa(ListView danhSachTrung);
        DeliverySessionSelection PromptDeliverySession(DataTable sessions);
        DialogResult ShowDeliverySessionExecution(IPhieuService service, DeliverySessionContext session);
        void ShowKiemTraMaNG(string maHang);
        void ShowTachLot();
        void ShowLoiCapNhapKho(DataTable loiData);
        int ShowChonHinhThucIn();
        ChonLotResult ShowChonLotTuKho(int stt, string maHang, int soLuong, DataTable danhSachLot);
        void ShowReport(DataTable reportData);
        void ShowReportWithGioHeader(DataTable data, string gioHeader);
        event EventHandler FormLoaded;
        event EventHandler DateChanged;
        event EventHandler GioXuatChanged;
        event EventHandler TabChanged;
        event EventHandler<ChonLotThuCongEventArgs> ChonLotThuCongClicked;
        event EventHandler XemHangThieuCaNgayClicked;
        event EventHandler CapNhapKhoClicked;
        event EventHandler InPhieuClicked;
        event EventHandler InGhepLotClicked;
        event EventHandler InTachLotClicked;
        event EventHandler GhepLotThuCongClicked;
        event EventHandler SoVongDoiHUClicked;
        event EventHandler DocQRCodeClicked;
        event EventHandler DeliverySessionViewRequested;
        event EventHandler KiemTraGhepLotClicked;
        event EventHandler KiemTraMaNGClicked;
        event EventHandler HoanThanhClicked;
        event EventHandler LoaiPhieuChanged;
        event EventHandler<LayLaiLotEventArgs> LayLaiLotNoClicked;
        event EventHandler<TTPHIEUEventArgs> CapNhapTTPHIEUClicked;
        /// <summary>Người dùng vừa sửa ô Ghi Chú trên lưới (Stt + GhiChu — dùng chung kiểu tham số với TTPHIEUEventArgs).</summary>
        event EventHandler<TTPHIEUEventArgs> NoteEdited;   
    }
}
