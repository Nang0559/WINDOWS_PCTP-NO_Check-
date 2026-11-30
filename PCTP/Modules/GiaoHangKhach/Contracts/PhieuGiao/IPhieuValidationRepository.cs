using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System.Collections.Generic;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao
{
    public interface IPhieuValidationRepository
    {
        int CountDocQRCode(string docQRTable);
        bool CheckCoMaNG(string tenBan);
        Dictionary<string, int> GetQcDongGoiBatch(List<string> maHangList);
        bool KiemTraMaTrongPhieu(string maHang, string tenBan);
        bool KiemTraMaTrongPhieu(string factoryPartNo, string tenBan, string customerNo);
        DataTable GetDanhSachTrungMaSl(string maHang, int sl, PhieuTableSet tables);
        int CountTrungMaSl(string maHang, int sl, PhieuTableSet tables);
        DataTable GetDonHangChuaLot(PhieuTableSet tables);
        DataTable GetDanhSachTrungMaSl(string maHang, int sl, string tenBan, string docQRTable);
        int CountTrungMaSl(string maHang, int sl, string tenBan, string docQRTable);
        DataTable GetDonHangChuaLot(string tenBan, string docQRTable);
        List<FifoViolation> CheckFifoViolations(string tenBangTmp);
        /// <param name="customerNo">Khách của đơn (IFS CUSTOMER_NO) để tra mã nhà máy; tồn tính theo mã nhà máy, không theo mã khách.</param>
        DataTable TinhHangThieuTuDonHang(DataTable donHang, string customerNo);
        DataTable SoSanhLechIFS(DataTable donHangBangRieng, DataTable ifsData);
    }
}
