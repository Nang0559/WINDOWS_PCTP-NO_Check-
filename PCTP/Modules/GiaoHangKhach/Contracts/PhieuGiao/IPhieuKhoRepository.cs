using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Common;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using PCTP.YMN;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao
{
    /// <summary>Cập nhật tồn kho khi CNK (Confirm Nhận Kho) — nghiệp vụ nặng nhất, giữ riêng.</summary>
    public interface IPhieuKhoRepository
    {
        //DataTable LoadHangThieu(bool isMayBanQR, string tenBan);
        int CapNhapKho(string gioGiaoFcc, string nhaMay, PhieuTableSet tables, out DataTable errors);
        int CapNhapKhoHTN(string nhaMay, PhieuTableSet tables, out DataTable errors);
        int CapNhapKhoSP(string gioGiaoFcc, string nhaMay, out DataTable errors);
        int CapNhapKhoSP(string gioGiaoFcc, string nhaMay, string tmpTable, string docQRTable, out DataTable errors);
        bool CapNhapKhoYMVN(int stt, string lotSl, string maHang, string ngayGiao,
            string gioGiao, string nhaMay, out DS_ERR_CNK error);
        /// <summary>
        /// Đánh dấu đã giao ĐÚNG dòng đơn xác định bởi PO + mã hàng + ngày + giờ:phút
        /// (cùng PO/mã hàng/ngày vẫn có thể có nhiều đợt giao khác giờ).
        /// Trả về số dòng bảng đơn được cập nhật (0 = đã giao trước đó hoặc không tìm thấy dòng).
        /// </summary>
        int DanhDauDaGiao(OrderLineKey key, CustomerConfig cfg);

        int CapNhapKho(string gioGiaoFcc, string nhaMay, string tmpTable, string docQRTable, out DataTable errors);
        int CapNhapKhoHTN(string nhaMay, string tmpTable, string docQRTable, out DataTable errors);

        /// <summary>
        /// Xác nhận giao hàng qua dbo.usp_FVN_Delivery_ConfirmStock (migration 119): trừ tồn theo (SiteCode, mã NHÀ MÁY),
        /// đọc dòng staging dbo.FVN_DeliveryTmpLine + QR đã quét, KHÔNG dùng bảng TMP cấu hình. Chỉ dùng cho luồng IFS MP/SP
        /// (deliveryKind NORMAL/SP). Lỗi nghiệp vụ/SQL trả về Fail(message) (SP đã rollback), không ném.
        /// </summary>
        DeliveryStockCommandResult ConfirmStockMes(string deliveryKind, string customerNo, string qrStream,
            string performedBy, bool allowFifoException = false);
    }

}
