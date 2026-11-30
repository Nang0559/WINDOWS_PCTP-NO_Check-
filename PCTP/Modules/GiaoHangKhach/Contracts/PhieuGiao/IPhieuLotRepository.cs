using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao
{
    /// <summary>LOT — lấy LOT tự động, cập nhật, lấy lại (undo) khi bắn QR.</summary>
    public interface IPhieuLotRepository
    {
        string GetLotNo(string maHang, int stt, int dem, int slGiao, PhieuTableSet tables);
        void CapNhapLotTmpPhieu(int stt, string lot, string tenBan);
        void LayLaiLotNo(int stt, PhieuTableSet tables);
        /// <summary>
        /// ✅ FIX: overload cũ (không tham số) hardcode TMPPHIEUGIAOHANG/IFSPHIEUGIAOHANG bên
        /// trong SP — không đọc đúng bảng của máy view (CustomerConfig.GetTmpViewTable).
        /// Dùng overload có tham số, truyền đúng tenBan/ifsTable của phiên hiện tại.
        /// </summary>
        DataTable LoadGhepLot(
          string tenBan = "TMPPHIEUGIAOHANG", string ifsTable = "IFSPHIEUGIAOHANG");
        /// <summary>
        /// YMVN (CoGear): đọc đúng bảng TMP/VIEW đang hiển thị của phiên.
        /// Tên TMP chuẩn và ViewTablePrefix được truyền từ CustomerTableConfig,
        /// không hard-code tên bảng khách hàng trong tầng repository/SQL.
        /// Trả cột MH, GG, LG, GearName.
        /// </summary>
        DataTable LoadGhepLot(string tmpTable, string ifsTable, bool useGear, string configuredTmpTable = null, string viewTablePrefix = null);
        DataTable LoadGhepLotYMVN(string tmpTable, string configuredTmpTable, string viewTablePrefix);
        DataTable GetDanhSachLotTuKho(string maHang);
        DataTable GetDanhSachLotTuKhoByFactoryPart(string factoryPartNo);

        string GetLotNo(string maHang, int stt, int dem, int slGiao,
            string docQRTable = "DOCQRCODE", string tmpTable = "TMPPHIEUGIAOHANG");
        void LayLaiLotNo(int stt, string tenBan, string docQRTable);

        // IPhieuLotRepository.cs — thêm
        DataTable TakeLotYMVN(string tmpTable, string docQRTable, bool isLoaiSP);
    }

}
