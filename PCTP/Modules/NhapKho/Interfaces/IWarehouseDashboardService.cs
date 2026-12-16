using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.NhapKho.Interfaces
{
    public interface IWarehouseDashboardService
    {
        // ============================================================
        // DASHBOARD TỔNG QUAN
        // ============================================================

        int GetTongTonStockTp();
        int GetTongTonRackThat();
        int GetTongTonKhoTam();

        /// <summary>Tồn trong Rack thật của một khu vực (PART / WIP / FG) tại Site hiện tại, không gồm A0.</summary>
        int GetTongTonRackThat(string areaCode);

        /// <summary>Tồn trong kho A0 (kho ảo) của một khu vực tại Site hiện tại.</summary>
        int GetTongTonKhoTam(string areaCode);

        // ============================================================
        // TIẾN TRÌNH NHẬP KHO
        // ============================================================

        int DemPhieuChoNhap();
        DataTable GetGridChoNhap();

        int DemDaNhapHomNay();
        DataTable GetGridDaNhapHomNay();

        // ============================================================
        // ĐỐI CHIẾU
        // ============================================================

        int DemLechDoiChieu();
        DataTable GetGridLechDoiChieu();

        // Các thống kê/grid này tự áp dụng WAREHOUSE.RECEIPT + LocationNo của phiên.
        int DemDaNhapHomNayTheoPhamViKho();
        DataTable GetGridDaNhapHomNayTheoPhamViKho();
        int DemLechDoiChieuTheoPhamViKho();
        DataTable GetGridLechDoiChieuTheoPhamViKho();
    }
}
