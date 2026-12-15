using PCTP.Modules.NhapKho.Interfaces;
using System;
using System.Data;


namespace PCTP.Modules.NhapKho.Services
{
    public sealed class WarehouseDashboardService : IWarehouseDashboardService
    {
        private readonly INhapKhoDashboardRepository _repo;

        public WarehouseDashboardService(INhapKhoDashboardRepository repo)
        {
            _repo = repo ?? throw new ArgumentNullException(nameof(repo));
        }

        // ============================================================
        // DASHBOARD TỔNG QUAN
        // ============================================================

        public int GetTongTonStockTp()
        {
            return _repo.GetTongTonStockTp();
        }

        public int GetTongTonRackThat()
        {
            return _repo.GetTongTonRackThat();
        }

        public int GetTongTonKhoTam()
        {
            return _repo.GetTongTonKhoTam();
        }

        public int GetTongTonRackThat(string areaCode)
        {
            return _repo.GetTongTonRackThat(areaCode);
        }

        public int GetTongTonKhoTam(string areaCode)
        {
            return _repo.GetTongTonKhoTam(areaCode);
        }

        // ============================================================
        // TIẾN TRÌNH NHẬP KHO
        // ============================================================

        public int DemPhieuChoNhap()
        {
            return _repo.DemPhieuChoNhap();
        }

        public DataTable GetGridChoNhap()
        {
            return _repo.GetGridChoNhap();
        }

        public int DemDaNhapHomNay()
        {
            return _repo.DemDaNhapHomNay();
        }

        public DataTable GetGridDaNhapHomNay()
        {
            return _repo.GetGridDaNhapHomNay();
        }

        // ============================================================
        // ĐỐI CHIẾU
        // ============================================================

        public int DemLechDoiChieu()
        {
            return _repo.DemLechDoiChieu();
        }

        public DataTable GetGridLechDoiChieu()
        {
            return _repo.GetGridLechDoiChieu();
        }

        public int DemDaNhapHomNayTheoPhamViKho() => _repo.DemDaNhapHomNayTheoPhamViKho();
        public DataTable GetGridDaNhapHomNayTheoPhamViKho() => _repo.GetGridDaNhapHomNayTheoPhamViKho();
        public int DemLechDoiChieuTheoPhamViKho() => _repo.DemLechDoiChieuTheoPhamViKho();
        public DataTable GetGridLechDoiChieuTheoPhamViKho() => _repo.GetGridLechDoiChieuTheoPhamViKho();
    }
}
