using PCTP.Domain.Entities;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao
{
    
    /// <summary>Vòng đời bảng TMP đang bắn QR — load/lưu/xoá/trạng thái.</summary>
    public interface IPhieuTmpRepository
    {
        DataTable LoadTuTmpTable(string tmpTable);
        /// <summary>
        /// Ghi cột Note (Ghi Chú) người dùng gõ trên lưới xuống bảng TMP theo STT, chỉ với dòng chưa chốt
        /// (STATUS &lt;&gt; 'OK'). Bắt buộc gọi TRƯỚC Usp_Qrcode_Update_Stock2405 vì proc chép Note từ TMP sang
        /// LUUPHIEUGIAOHANG. Trả về số dòng TMP đã cập nhật; bảng TMP không có cột Note thì trả 0.
        /// </summary>
        int LuuGhiChuVaoTmp(string tmpTable, DataTable donHang);
        /// <summary>Ghi Note của đúng 1 dòng TMP (STATUS &lt;&gt; 'OK'); dùng khi người dùng vừa sửa ô Ghi Chú.</summary>
        int LuuGhiChuVaoTmp(string tmpTable, int stt, string note);
        DataTable GetDonHangHienTai(string tenBan);
        /// <summary>Dòng đơn của phiên đang bắn (STATUS &lt;&gt; 'OK') kèm GEAR/SOLUONG — nguồn đối chiếu Gear/số lượng YMVN.</summary>
        DataTable LoadTmpOrderForGear(string tmpTable);
        DataTable LoadPhieuDocQR(string ngayGiao, string nhaMay, string gioFcc, int addNm, PhieuTableSet tables);

        void PushIfsSnapshot(string ifsTable, DataTable donHang);
        DataTable LuuVaLoad(PhieuTableSet tables, string tenSP, DataTable donHang,
            string ngayGiao, string nhaMay, string gioFcc, int addNm);
        void XoaTmpPhieu(string tenBan);
        void XoaDocQRCode(string docQRTable);
        TrangThaiBan GetTrangThaiDangBan(PhieuTableSet tables);
        TrangThaiBan GetTrangThaiDangBanSP(PhieuTableSet tables);
        TrangThaiBan GetTrangThaiDangBanYMVN(PhieuTableSet tables);
        void EnsureTablesExist();

        /// <summary>
        /// Tạo bảng snapshot riêng của máy VIEW (vd. TMPPHIEUGIAOHANGView_&lt;MachineName&gt;) nếu chưa có, bằng cách
        /// sao schema từ bảng TMP chuẩn (<paramref name="templateTable"/>). Không đụng dữ liệu nếu bảng đã tồn tại.
        /// </summary>
        /// <summary>
        /// Read-only validation for a pre-provisioned VIEW snapshot. Runtime delivery
        /// loading must not create host-specific tables or require CREATE TABLE rights.
        /// </summary>
        void ValidateViewTable(string viewTable, string templateTable);

        void EnsureViewTable(string viewTable, string templateTable);

        /// <summary>
        /// Insert 1 dòng trực tiếp vào bảng TMP theo đúng schema chuẩn (STT, CUA, TRUYEN,
        /// MAHANG, TENHANG, LOT, DV, SOLUONG, NGAYGIAO, GEAR, GIOGIAO, STATUS, PO_NO, TTPHIEU).
        /// Dùng cho các nguồn đơn hàng ghi từng dòng một (VD: <c>TableOrderRepo</c> khi đồng
        /// bộ đơn YMVN/HTN) thay vì đi qua <see cref="LuuVaLoad(PhieuTableSet, string, DataTable, string, string, string, int)"/>
        /// (vốn dành cho nguồn nạp nguyên khối kèm gọi SP xử lý QR) — tránh mỗi nơi tự viết lại
        /// SQL INSERT trên bảng TMP.
        /// </summary>
        /// <summary>
        /// Thay toàn bộ snapshot đơn YMVN trong TMP bằng đúng tập dòng đã lọc.
        /// DELETE và INSERT nằm trong cùng transaction; DataTable rỗng có nghĩa là
        /// xóa sạch snapshot khi người dùng bỏ chọn toàn bộ giờ.
        /// </summary>
        void ReplaceTmpRows(string tmpTable, DataTable orders);

        void InsertTmpRow(
            string tmpTable,
            string stt, string cua, string truyen, string maHang, string tenHang,
            string lot, string dv, int slXuat, string ngayGiao, string gear,
            string gioXuat, string poNo = "", string cusPoNo = "", string poItem = "");

        // ── Overload cũ giữ tương thích ngược (wrapper) ──────────────────
        DataTable LoadPhieuDocQR(string ngayGiao, string nhaMay, string gioFcc, int addNm,
            string tmpTable, string ifsTable, string docQRTable);
        DataTable LuuVaLoad(string tenSPBang, string tenSP, DataTable donHang,
            string ngayGiao, string nhaMay, string gioFcc, int addNm,
            string tenBan, string docQRTable, string ifsView = "");
        TrangThaiBan GetTrangThaiDangBan(string tmpTable, string docQRTable);
        TrangThaiBan GetTrangThaiDangBanYMVN(string tmpTable, string docQRTable);

       
    }
}
