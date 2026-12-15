using PCTP.Shared.Models;
using System.Collections.Generic;


namespace PCTP.Modules.NhapKho.Repository
{
    public interface IStockTpProductionRepository
    {
        // ── Phiếu sản xuất ──────────────────────────────────────

        PhieuNhapInfo GetPhieuByFind(string find);

        bool IsFinishedGoodsSlot(string siteCode, int slotId);

        /// <summary>
        /// Nhập kho thành phẩm tự theo IFS default location (PICKING, khu vực FG) của part: Slot đích phải map tới đúng
        /// Location đó (40/50/60/70). Trả null khi hợp lệ hoặc part chưa có default FG READY (khi đó vẫn chọn Slot FG thủ công);
        /// trả thông báo lỗi nghiệp vụ khi Slot khác Location default.
        /// </summary>
        string CheckSlotMatchesDefaultFgLocation(string siteCode, string partNo, int slotId);

        List<PhieuNhapInfo> GetPhieuTong();

        List<PhieuNhapInfo> GetPhieuDangSanXuat(
            int soNgayGanDay = 30);

        /// <summary>Phiếu CHỜ NHẬP: chưa kết thúc LOT và SL đã nhập < SL sản xuất (cùng điều kiện với dashboard).</summary>
        List<PhieuNhapInfo> GetPhieuChoNhap();

        // ── Tìm phiếu từ QR ─────────────────────────────────────

        PhieuNhapInfo TimPhieuTheoLotQR(
            string rawLotNoSL,
            string maHang);
    }
}
