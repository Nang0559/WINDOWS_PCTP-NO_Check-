using PCTP.Domain.Entities;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Shared.Enums;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Facade nghiệp vụ cho phiếu giao hàng — API tương thích với UI/Presenter.
    /// Implementation: <see cref="PhieuService"/>.
    /// </summary>
    public interface IPhieuService
    {
        void SetTrangThaiBan(bool isBanQR, bool isLoaiSP);
        void SuppressNextDeliverySessionCreation();
        /// <summary>Read-only session View; returns only rows for the supplied DeliverySessionId.</summary>
        DataTable LoadDeliverySessionView(DeliverySessionContext session);
        /// <summary>Read-only scan, FIFO allocation and shipment timeline for the selected session.</summary>
        DataTable LoadDeliverySessionTimeline(DeliverySessionContext session);
        DeliverySessionContext LatestLoadedDeliverySession { get; }
        DataTable ListDeliverySessions(DateTime? sessionDate, string deliveryMode);
        DataSet ScanDeliverySession(DeliverySessionContext session, long lineId, string qrPayload, decimal quantity, string actor, string stationCode = null);
        /// <summary>Scan cặp tem FCC + tem khách, đối chiếu theo Delivery.Labels (tem định nghĩa động). quantity = null → lấy Qty trên tem.</summary>
        /// <summary>Phân loại một lần quét (FCC / khách) theo Delivery.Labels của khách đang chạy; dùng cho ô quét duy nhất.</summary>
        DeliveryScanClassification ClassifyDeliveryScan(string raw);
        DataSet ScanDeliverySessionPair(DeliverySessionContext session, long lineId, string fccPayload, string customerPayload, decimal? quantity, string actor, string stationCode = null);
        /// <summary>Scan cặp tem không cần chọn dòng: dòng đơn được suy ra từ mã FCC + mã khách + số lượng còn lại (màn hình đọc QR cũ).</summary>
        DataSet ScanDeliverySessionPairAuto(DeliverySessionContext session, string fccPayload, string customerPayload, decimal? quantity, string actor, string stationCode = null);
        /// <summary>Các cặp tem đã scan của session theo schema lưới đọc QR cũ.</summary>
        DataTable LoadDeliverySessionScanGrid(DeliverySessionContext session);
        /// <summary>Kiểm tra ghép LOT theo session: các dòng đơn đang được phân bổ từ nhiều LOT. Cùng schema MH/GG/LG với màn cũ.</summary>
        DataTable LoadDeliverySessionGhepLot(DeliverySessionContext session);
        DataSet PreflightDeliverySession(DeliverySessionContext session);
        DataSet ConfirmDeliverySession(DeliverySessionContext session, string actor);
        /// <summary>Cancels an OPEN/PREPARING session and releases its reservations (migration 161).</summary>
        DataSet CancelDeliverySession(DeliverySessionContext session, string actor, string reason = null);
        void LoadPhieu(string ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm, bool isMayBanQR, bool isBanQR, List<string> checkedGios = null, bool isLoaiSP = false, long loadRequestId = 0);
        void SyncIfsPhieuChoDocQR(string ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm);
        bool KiemTraMaTrongPhieu(string maHang);
        bool CheckCoLotChuaCNK(DataTable donHang);
        bool CheckCanCapNhapKho(DataTable donHang);
        bool CheckCoMaNG();
        DataTable TinhLechIFS(DataTable donHangBangRieng, string ngayXuatIFS);
        TrangThaiBan GetTrangThaiDangBan();
        TrangThaiBan GetTrangThaiDangBanSP();
        bool XoaDocQRCode(bool isSP = false);
        DataTable GetDonHangHienTai(string tenbang);
        /// <summary>Dòng đơn YMVN của phiên bắn hiện tại đọc từ bảng TMP (MAHANG/GEAR/SOLUONG) để kiểm tra Gear/số lượng.</summary>
        DataTable GetDonHangYmvnTuTmp();
        DataTable GetDonHangChuaLot(bool isSP = false);
        DataTable LoadGhepLot();
        void LayLaiLotNo(int stt, bool isSP = false);
        DataTable GetDanhSachMaHangGiaoDB();
        int TaoPhieuVaChiTietGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet);
        DataTable GetHeaderGiaoDB(DateTime ngayLap, int nhaMay);
        DataTable GetChiTietGiaoDB(DateTime ngayLap, int nhaMay);
        int LuuPhieuGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet);
        int XoaPhieuGiaoDB(DateTime ngayLap, int nhaMay);
        void LuuGiaoDB(DataTable donHang, GioXuat gioXuat, int addNm);
        DataTable LoadTmpPhieuGiaoDB(DateTime ngayGiao, int addNm);
        void XuLySauUploadGiaoDB();
        string CanhBaoLuoiRongGiaoDB(DateTime ngayGiao, int addNm);
        int LuuPhieuSP(string nhaMay, string ngayGiao, string gioGiaoFcc, string loaiPhieu);
        void CapNhapTTPHIEU(string nhaMay, string ngayGiao, string gioGiaoFcc, int stt, string ghiChu);
        /// <summary>Lưu Ghi Chú trên lưới xuống bảng TMP đang dùng; gọi ngay trước CapNhapKho.</summary>
        void LuuGhiChuTuLuoi(DataTable donHang);
        /// <summary>Lưu ngay Ghi Chú của 1 dòng vừa sửa trên lưới xuống bảng TMP.</summary>
        void LuuGhiChuMotDong(int stt, string note);
        void CapNhapKho(string gioGiaoFcc, string nhaMay, string gioMa = "");
        DeliveryStockCommandResult ConfirmMesDeliveryStock(DeliveryStockCommand command);
        DeliveryStockCommandResult ConfirmMesDeliveryStock(string customerNo, string deliveryKind, string qrStream, string performedBy);
        /// <summary>Claims canonical QR rows and merges LOT payload for each current delivery STT in one transaction.</summary>
        void TakeMesDeliveryLots(DataTable deliveryLines, bool isSP, string qrStream = "MAIN");
        bool HasMesDeliveryReady(bool isSP);
        void CapNhapKhoYMVN(string ngayGiao, string gioXuat, string nhaMay, DataTable donHang);
        void HoanThanhYMVN(bool isLoaiSP = false);
        List<string> GetDanhSachGioYMVN(string ngayXuatMDY);
        List<string> GetGioDaGiao(string nhaMay, string ngayGiao);
        void UploadMilkrunSP(DataTable donHang, string ngayGiao);
        void SyncPhieuTuBangRiengChoDocQR(DataTable donHang, string ngayGiao, List<string> checkedGios = null);
        DataTable GetDanhSachLotTuKho(string maHang);
        void NhapLotThuCong(int stt, string lotNo, string tenbang);
    }
}