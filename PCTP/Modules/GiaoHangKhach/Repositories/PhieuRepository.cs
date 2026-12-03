using PCTP.Domain.Entities;
using PCTP.Domain.Interfaces;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoCore.Repositories;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Modules.XuatKho.Interfaces;
using PCTP.Shared.Common;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using PCTP.YMN;
using PCTP.Modules.GiaoHangKhach.Services;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    public sealed class PhieuRepository : IPhieuRepository
    {
        private readonly IPhieuValidationRepository _validation;
        private readonly PhieuCurrentQrFifoValidationRepository _currentQrFifo;
        private readonly IPhieuTmpRepository _tmp;
        private readonly IPhieuLotRepository _lot;
        private readonly IPhieuKhoRepository _kho;
        private readonly IPhieuLuuTruRepository _luuTru;
        private readonly IPhieuGiaoDBRepository _giaoDB;
        private readonly PhieuSqlExecutor _db;
        // YMVN (CoGear): FIFO tách theo Gear (ký tự thứ 13 của LOT), mỗi Gear một hàng đợi riêng.
        private readonly bool _fifoPerGear;
        private readonly ISiteContext _site;
        private readonly string _customerNo;

        public PhieuRepository(
            PhieuSqlExecutor db,
            IUnitOfWork uow,
            CustomerConfig cfg,
            IBulkStockSlotRepository bulkStockSlotRepo,
            IStockHistoryRepository historyRepo,
            IHangChoGiaoRepository hangChoGiaoRepo = null,
            IIFSRepository ifsRepo = null,
            IStockMovementService stockMovement = null,
            ISiteContext site = null)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            _db = db ?? throw new ArgumentNullException(nameof(db));
            _fifoPerGear = cfg != null && cfg.Delivery != null && cfg.Delivery.CoGear;
            _customerNo = cfg == null ? string.Empty : (cfg.CustomerNo ?? string.Empty).Trim();
            _validation = new PhieuValidationRepository(db, uow, _site, _customerNo);
            _currentQrFifo = new PhieuCurrentQrFifoValidationRepository(db, uow, _site, _customerNo, _fifoPerGear);
            _tmp = new PhieuTmpRepository(db, uow);
            _lot = new PhieuLotRepository(db, uow, _site, _customerNo);
            _giaoDB = new PhieuGiaoDBRepository(db, uow);
            _luuTru = new PhieuLuuTruRepository(db, uow);
            _kho = new PhieuKhoRepository(db, uow, bulkStockSlotRepo, historyRepo, _validation, cfg, hangChoGiaoRepo, stockMovement);
        }

        public int CountDocQRCode(string docQRTable) => _validation.CountDocQRCode(docQRTable);
        public bool CheckCoMaNG(string tenBan) => _validation.CheckCoMaNG(tenBan);
        public bool KiemTraMaTrongPhieu(string maHang, string tenBan) => _validation.KiemTraMaTrongPhieu(maHang, tenBan);
        public bool KiemTraMaTrongPhieu(string factoryPartNo, string tenBan, string customerNo) => _validation.KiemTraMaTrongPhieu(factoryPartNo, tenBan, customerNo);
        public DataTable GetDanhSachTrungMaSl(string maHang, int sl, PhieuTableSet tables) => _validation.GetDanhSachTrungMaSl(maHang, sl, tables);
        public DataTable GetDanhSachTrungMaSl(string maHang, int sl, string tenBan, string docQRTable) => _validation.GetDanhSachTrungMaSl(maHang, sl, tenBan, docQRTable);
        public int CountTrungMaSl(string maHang, int sl, PhieuTableSet tables) => _validation.CountTrungMaSl(maHang, sl, tables);
        public int CountTrungMaSl(string maHang, int sl, string tenBan, string docQRTable) => _validation.CountTrungMaSl(maHang, sl, tenBan, docQRTable);
        public DataTable GetDonHangChuaLot(PhieuTableSet tables) => _validation.GetDonHangChuaLot(tables);
        public DataTable GetDonHangChuaLot(string tenBan, string docQRTable) => _validation.GetDonHangChuaLot(tenBan, docQRTable);
        public List<FifoViolation> CheckFifoViolations(string tenBangTmp) => _validation.CheckFifoViolations(tenBangTmp);

        public List<FifoViolation> EvaluateFifoViolations(string tmpTable, string docQRTable)
        {
            _db.ValidateTableName(tmpTable);
            _db.ValidateTableName(docQRTable);

            // CNK FIFO is scoped to current QR rows and resolved by the actual factory PartNo of each LOT.
            return _currentQrFifo.Check(tmpTable, docQRTable);
        }
        public void ReplaceTmpRows(string tmpTable, DataTable orders)
    => _tmp.ReplaceTmpRows(tmpTable, orders);
        public void ReleaseFifoViolations(string tmpTable, string docQRTable, IReadOnlyList<FifoViolation> violations)
        {
            _db.ValidateTableName(tmpTable);
            _db.ValidateTableName(docQRTable);
            if (violations == null || violations.Count == 0) return;

            var affected = new HashSet<int>();
            foreach (FifoViolation violation in violations)
            {
                if (violation == null || violation.Stt <= 0) continue;
                if (!affected.Add(violation.Stt)) continue;
                _lot.LayLaiLotNo(violation.Stt, tmpTable, docQRTable);
            }
        }

        public DataTable SoSanhLechIFS(DataTable donHang, DataTable ifsTable) => _validation.SoSanhLechIFS(donHang, ifsTable);

        public DataTable GetDanhSachMaHang() => _giaoDB.GetDanhSachMaHang();
        public DataTable LoadTmpPhieuGiaoDB(string tenBan, DateTime ngayGiao, int addNm) => _giaoDB.LoadTmpPhieuGiaoDB(tenBan, ngayGiao, addNm);
        public DataTable BuildDonHangTuUpload() => _giaoDB.BuildDonHangTuUpload();
        public int DongBoDaGiaoVaoDonGiaoDB(string tmpTable) => _giaoDB.DongBoDaGiaoVaoDonGiaoDB(tmpTable);
        public DataTable ThongKeDonChoXuLy() => _giaoDB.ThongKeDonChoXuLy();
        public DataTable GetHeaderGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDB.GetHeaderGiaoDB(ngayLap, nhaMay);
        public DataTable GetChiTietGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDB.GetChiTietGiaoDB(ngayLap, nhaMay);
        public int LuuPhieuGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet) => _giaoDB.LuuPhieuGiaoDB(ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);
        public int XoaPhieuGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDB.XoaPhieuGiaoDB(ngayLap, nhaMay);
        public void LuuGiaoDB(DataTable donHang, string gioFccMoTa, int addNm, string tmpTable, string ifsTable, string nhaMayOverride = "", string docQrTable = "DOCQRCODE_DB") => _giaoDB.LuuGiaoDB(donHang, gioFccMoTa, addNm, tmpTable, ifsTable, nhaMayOverride, docQrTable);
        public int TaoPhieuVaChiTietGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet) => _giaoDB.TaoPhieuVaChiTietGiaoDB(ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);

        public DataTable LoadPhieuDocQR(string ngayGiao, string nhaMay, string gioFcc, int addNm, PhieuTableSet tables) => _tmp.LoadPhieuDocQR(ngayGiao, nhaMay, gioFcc, addNm, tables);
        public DataTable LoadPhieuDocQR(string ngayGiao, string nhaMay, string gioFcc, int addNm, string tmpTable, string ifsTable, string docQRTable) => _tmp.LoadPhieuDocQR(ngayGiao, nhaMay, gioFcc, addNm, tmpTable, ifsTable, docQRTable);
        public DataTable LuuVaLoad(PhieuTableSet tables, string tenSP, DataTable donHang, string ngayGiao, string nhaMay, string gioFcc, int addNm) => _tmp.LuuVaLoad(tables, tenSP, donHang, ngayGiao, nhaMay, gioFcc, addNm);
        public DataTable LuuVaLoad(string tenSPBang, string tenSP, DataTable donHang, string ngayGiao, string nhaMay, string gioFcc, int addNm, string tenBan, string docQRTable, string ifsView = "") => _tmp.LuuVaLoad(tenSPBang, tenSP, donHang, ngayGiao, nhaMay, gioFcc, addNm, tenBan, docQRTable, ifsView);
        public void PushIfsSnapshot(string ifsTable, DataTable donHang) => _tmp.PushIfsSnapshot(ifsTable, donHang);
        public DataTable LoadTuTmpTable(string tmpTable) => _tmp.LoadTuTmpTable(tmpTable);
        public int LuuGhiChuVaoTmp(string tmpTable, DataTable donHang) => _tmp.LuuGhiChuVaoTmp(tmpTable, donHang);
        public int LuuGhiChuVaoTmp(string tmpTable, int stt, string note) => _tmp.LuuGhiChuVaoTmp(tmpTable, stt, note);
        public DataTable GetDonHangHienTai(string tenBan) => _tmp.GetDonHangHienTai(tenBan);
        public DataTable LoadTmpOrderForGear(string tmpTable) => _tmp.LoadTmpOrderForGear(tmpTable);
        public void XoaTmpPhieu(string tenBan) => _tmp.XoaTmpPhieu(tenBan);
        public void XoaDocQRCode(string docQRTable) => _tmp.XoaDocQRCode(docQRTable);
        public TrangThaiBan GetTrangThaiDangBan(PhieuTableSet tables) => _tmp.GetTrangThaiDangBan(tables);
        public TrangThaiBan GetTrangThaiDangBanSP(PhieuTableSet tables) => _tmp.GetTrangThaiDangBanSP(tables);
        public TrangThaiBan GetTrangThaiDangBan(string tmpTable, string docQRTable) => _tmp.GetTrangThaiDangBan(tmpTable, docQRTable);
        public TrangThaiBan GetTrangThaiDangBanYMVN(PhieuTableSet tables) => _tmp.GetTrangThaiDangBanYMVN(tables);
        public TrangThaiBan GetTrangThaiDangBanYMVN(string tmpTable, string docQRTable) => _tmp.GetTrangThaiDangBanYMVN(tmpTable, docQRTable);
        public void EnsureTablesExist() => _tmp.EnsureTablesExist();
        public void ValidateViewTable(string viewTable, string templateTable) => _tmp.ValidateViewTable(viewTable, templateTable);
        public void EnsureViewTable(string viewTable, string templateTable) => _tmp.EnsureViewTable(viewTable, templateTable);
        public void InsertTmpRow(string tmpTable, string stt, string cua, string truyen, string maHang, string tenHang, string lot, string dv, int slXuat, string ngayGiao, string gear, string gioXuat, string poNo = "", string cusPoNo = "", string poItem = "") => _tmp.InsertTmpRow(tmpTable, stt, cua, truyen, maHang, tenHang, lot, dv, slXuat, ngayGiao, gear, gioXuat, poNo, cusPoNo, poItem);
        //public void ReplaceTmpRows(string tmpTable, DataTable orders) => _tmp.ReplaceTmpRows(tmpTable, orders);

        public string GetLotNo(string maHang, int stt, int dem, int slGiao, PhieuTableSet tables) => _lot.GetLotNo(maHang, stt, dem, slGiao, tables);
        public string GetLotNo(string maHang, int stt, int dem, int slGiao, string docQRTable = "DOCQRCODE", string tmpTable = "TMPPHIEUGIAOHANG") => _lot.GetLotNo(maHang, stt, dem, slGiao, docQRTable, tmpTable);
        public void CapNhapLotTmpPhieu(int stt, string lot, string tenBan) => _lot.CapNhapLotTmpPhieu(stt, lot, tenBan);
        public void LayLaiLotNo(int stt, PhieuTableSet tables) => _lot.LayLaiLotNo(stt, tables);
        public void LayLaiLotNo(int stt, string tenBan, string docQRTable) => _lot.LayLaiLotNo(stt, tenBan, docQRTable);
        public DataTable LoadGhepLot(string tenBan = "TMPPHIEUGIAOHANG", string ifsTable = "IFSPHIEUGIAOHANG") => _lot.LoadGhepLot(tenBan, ifsTable);
        public DataTable LoadGhepLot(string tmpTable, string ifsTable, bool useGear, string configuredTmpTable = null, string viewTablePrefix = null) => _lot.LoadGhepLot(tmpTable, ifsTable, useGear, configuredTmpTable, viewTablePrefix);
        public DataTable LoadGhepLotYMVN(string tmpTable, string configuredTmpTable, string viewTablePrefix) => _lot.LoadGhepLotYMVN(tmpTable, configuredTmpTable, viewTablePrefix);
        public DataTable GetDanhSachLotTuKho(string maHang)
        {
            DataTable dt = _lot.GetDanhSachLotTuKho(maHang);
            // Báo cho hộp thoại chọn LOT biết FIFO tính theo Gear (không thêm cột để lưới không đổi).
            if (_fifoPerGear && dt != null)
                dt.ExtendedProperties["FIFO_PER_GEAR"] = true;
            return dt;
        }

        /// <summary>
        /// Lấy LOT theo Inventory PartNo đã được xác nhận từ tem/IFS.
        /// Không resolve lại mã này như CustomerPartNo.
        /// </summary>
        public DataTable GetDanhSachLotTuKhoByFactoryPart(string factoryPartNo)
        {
            DataTable dt = _lot.GetDanhSachLotTuKhoByFactoryPart(factoryPartNo);
            // Giữ metadata FIFO/Gear giống API lấy LOT theo mã khách.
            if (_fifoPerGear && dt != null)
                dt.ExtendedProperties["FIFO_PER_GEAR"] = true;
            return dt;
        }

        public int CapNhapKho(string gioGiaoFcc, string nhaMay, PhieuTableSet tables, out DataTable errors) => _kho.CapNhapKho(gioGiaoFcc, nhaMay, tables, out errors);
        public int CapNhapKho(string gioGiaoFcc, string nhaMay, string tmpTable, string docQRTable, out DataTable errors) => _kho.CapNhapKho(gioGiaoFcc, nhaMay, tmpTable, docQRTable, out errors);
        public int CapNhapKhoHTN(string nhaMay, PhieuTableSet tables, out DataTable errors) => _kho.CapNhapKhoHTN(nhaMay, tables, out errors);
        public int CapNhapKhoHTN(string nhaMay, string tmpTable, string docQRTable, out DataTable errors) => _kho.CapNhapKhoHTN(nhaMay, tmpTable, docQRTable, out errors);
        public int CapNhapKhoSP(string gioGiaoFcc, string nhaMay, out DataTable errors) => _kho.CapNhapKhoSP(gioGiaoFcc, nhaMay, out errors);
        public int CapNhapKhoSP(string gioGiaoFcc, string nhaMay, string tmpTable, string docQRTable, out DataTable errors) => _kho.CapNhapKhoSP(gioGiaoFcc, nhaMay, tmpTable, docQRTable, out errors);
        public bool CapNhapKhoYMVN(int stt, string lotSl, string maHang, string ngayGiao, string gioGiao, string nhaMay, out DS_ERR_CNK error) => _kho.CapNhapKhoYMVN(stt, lotSl, maHang, ngayGiao, gioGiao, nhaMay, out error);
        public int DanhDauDaGiao(OrderLineKey key, CustomerConfig cfg) => _kho.DanhDauDaGiao(key, cfg);
        public DeliveryStockCommandResult ConfirmStockMes(string deliveryKind, string customerNo, string qrStream, string performedBy, bool allowFifoException = false)
            => _kho.ConfirmStockMes(deliveryKind, customerNo, qrStream, performedBy, allowFifoException);

        public DataTable LoadLuuPhieu(string nhaMay, string ngayGiao, string gioGiaoFcc) => _luuTru.LoadLuuPhieu(nhaMay, ngayGiao, gioGiaoFcc);
        public int LuuPhieuSP(string nhaMay, string ngayGiao, string gioGiaoFcc, string loaiPhieu) => _luuTru.LuuPhieuSP(nhaMay, ngayGiao, gioGiaoFcc, loaiPhieu);
        public void CapNhapTTPHIEU(string nhaMay, string ngayGiao, string gioGiaoFcc, int stt, string ghiChu) => _luuTru.CapNhapTTPHIEU(nhaMay, ngayGiao, gioGiaoFcc, stt, ghiChu);
        public DataTable LoadLuuPhieuCaNgay(string nhaMay, string ngayGiao) => _luuTru.LoadLuuPhieuCaNgay(nhaMay, ngayGiao);
        public Dictionary<string, int> LoadTonKhoBatch(List<string> maHangList) => _luuTru.LoadTonKhoBatch(maHangList);
        public Dictionary<string, int> GetQcDongGoiBatch(List<string> maHangList) => _validation.GetQcDongGoiBatch(maHangList);
        public DataTable TakeLotYMVN(string tmpTable, string docQRTable, bool isLoaiSP) => _lot.TakeLotYMVN(tmpTable, docQRTable, isLoaiSP);
        public DataTable TinhHangThieuTuDonHang(DataTable donHang, string customerNo) => _validation.TinhHangThieuTuDonHang(donHang, customerNo);

        private List<FifoViolation> EvaluateCurrentQrFifoViolations(string tmpTable, string docQRTable)
        {
            const int keyLen = PCTP.Common.LotCodeHelper.LEN_LEGACY_KEY;
            const int fullKeyLen = PCTP.Common.LotCodeHelper.LEN_HEAD_FIXED;
            var result = new List<FifoViolation>();

            DataTable selectedRows = _db.LoadData($@"
SELECT
    tmp.STT,
    tmp.MAHANG AS MaHang,
    q.FactoryPartNo,
    q.FactoryPartCount,
    p.CheckStatus AS PartCheckStatus,
    tmp.LOT AS LotDaChon,
    ISNULL(tmp.SOLUONG, 0) AS SoLuong
FROM [{tmpTable}] tmp
OUTER APPLY
(
    SELECT COUNT(DISTINCT NULLIF(LTRIM(RTRIM(qr.MAHANGFCC)), '')) AS FactoryPartCount,
           MIN(NULLIF(LTRIM(RTRIM(qr.MAHANGFCC)), '')) AS FactoryPartNo
    FROM [{docQRTable}] qr
    WHERE ISNULL(qr.STTBAN, 0) = tmp.STT AND ISNULL(qr.KETQUA, '') <> 'DG'
) q
OUTER APPLY
(
    SELECT CASE WHEN NULLIF(@customer, '') IS NULL THEN 'NOT_FOUND' ELSE pc.CheckStatus END AS CheckStatus
    FROM MES.fn_FVN_DeliveryPartCheck(@site, @customer, tmp.MAHANG, q.FactoryPartNo) AS pc
) p
WHERE ISNULL(tmp.STATUS, '') NOT IN ('NG', 'OK')
  AND ISNULL(tmp.LOT, '') <> ''
  AND EXISTS
  (
      SELECT 1
      FROM [{docQRTable}] qr
      WHERE ISNULL(qr.STTBAN, 0) = tmp.STT
  )
ORDER BY tmp.MAHANG, tmp.STT;",
                new SqlParameter("@site", _site.SiteCode),
                new SqlParameter("@customer", _customerNo));

            var invalidFactoryRows = selectedRows.AsEnumerable()
                .Where(r => SafeInt(r["FactoryPartCount"]) != 1
                    || !string.Equals(r["PartCheckStatus"]?.ToString(), "MATCH", StringComparison.OrdinalIgnoreCase)
                    || string.IsNullOrWhiteSpace(r["FactoryPartNo"]?.ToString()))
                .ToList();
            foreach (DataRow row in invalidFactoryRows)
            {
                result.Add(new FifoViolation
                {
                    Stt = SafeInt(row["STT"]),
                    MaHang = (row["MaHang"]?.ToString() ?? string.Empty).Trim(),
                    LotDaChon = row["LotDaChon"]?.ToString()?.Trim() ?? string.Empty,
                    LotDungRaPhaiChon = "FCC PartNo chưa xác định duy nhất hoặc không thuộc mapping IFS/MES của mã khách",
                    SlotIdDungRaPhaiChon = 0,
                    SoLuong = SafeInt(row["SoLuong"])
                });
            }

            var fifoEnforcedParts = new HashSet<string>(
                _db.LoadData(@"SELECT PartNo FROM FVN_ItemFifoConfig WHERE SiteCode = @site AND ISNULL(EnforceFifo, 0) = 1",
                    new SqlParameter("@site", _site.SiteCode)).AsEnumerable()
                    .Select(r => (r["PartNo"]?.ToString() ?? string.Empty).Trim()),
                StringComparer.OrdinalIgnoreCase);

            foreach (var partGroup in selectedRows.AsEnumerable()
                .Where(r => SafeInt(r["FactoryPartCount"]) == 1
                    && string.Equals(r["PartCheckStatus"]?.ToString(), "MATCH", StringComparison.OrdinalIgnoreCase)
                    && fifoEnforcedParts.Contains((r["FactoryPartNo"]?.ToString() ?? string.Empty).Trim()))
                .GroupBy(r => (r["FactoryPartNo"]?.ToString() ?? string.Empty).Trim(), StringComparer.OrdinalIgnoreCase))
            {
                string stockPart = partGroup.Key; // Factory PartNo from the FCC scan, not customer MAHANG.
                string maHang = (partGroup.First()["MaHang"]?.ToString() ?? string.Empty).Trim();

                DataTable fifoRows = _db.LoadData($@"
SELECT
    CASE WHEN LEN(LOT) >= {fullKeyLen} THEN LEFT(LOT, {fullKeyLen}) ELSE LEFT(LOT, {keyLen}) END AS LOTKEY,
    MIN(LOT) AS LOTDISPLAY,
    SUM(ISNULL(SLCONLAI, 0)) AS SLCONLAI
FROM dbo.vFVN_STOCKTP
WHERE SiteCode = @site
  AND PART = @ma
  AND ISNULL(SLCONLAI, 0) > 0
  AND LEN(ISNULL(LOT, '')) >= {keyLen}
GROUP BY PART, CASE WHEN LEN(LOT) >= {fullKeyLen} THEN LEFT(LOT, {fullKeyLen}) ELSE LEFT(LOT, {keyLen}) END
ORDER BY
    LEFT(CASE WHEN LEN(LOT) >= {fullKeyLen} THEN LEFT(LOT, {fullKeyLen}) ELSE LEFT(LOT, {keyLen}) END, 6),
    CASE SUBSTRING(CASE WHEN LEN(LOT) >= {fullKeyLen} THEN LEFT(LOT, {fullKeyLen}) ELSE LEFT(LOT, {keyLen}) END, 12, 1)
        WHEN '0' THEN 0
        WHEN '1' THEN 1
        WHEN '2' THEN 2
        WHEN '3' THEN 3
        ELSE 9
    END,
    CASE WHEN LEN(LOT) >= {fullKeyLen} THEN LEFT(LOT, {fullKeyLen}) ELSE LEFT(LOT, {keyLen}) END;",
                    new SqlParameter("@ma", stockPart),
                    new SqlParameter("@site", _site.SiteCode));

                var fifo = fifoRows.AsEnumerable()
                    .Select(r => new FifoStockLine
                    {
                        Key = r["LOTKEY"]?.ToString()?.Trim() ?? string.Empty,
                        Display = r["LOTDISPLAY"]?.ToString()?.Trim() ?? string.Empty,
                        Stock = r["SLCONLAI"] == DBNull.Value ? 0 : Convert.ToInt32(r["SLCONLAI"])
                    })
                    .Where(x => !string.IsNullOrEmpty(x.Key) && x.Stock > 0)
                    .ToList();

                if (fifo.Count == 0)
                {
                    foreach (DataRow row in partGroup)
                    {
                        result.Add(new FifoViolation
                        {
                            Stt = SafeInt(row["STT"]),
                            MaHang = maHang,
                            LotDaChon = row["LotDaChon"]?.ToString()?.Trim() ?? string.Empty,
                            LotDungRaPhaiChon = string.Empty,
                            SlotIdDungRaPhaiChon = 0,
                            SoLuong = SafeInt(row["SoLuong"])
                        });
                    }
                    continue;
                }

                var selectionsByRow = partGroup
                    .Select(row => new RowSelection
                    {
                        Stt = SafeInt(row["STT"]),
                        LotText = row["LotDaChon"]?.ToString()?.Trim() ?? string.Empty,
                        SoLuong = SafeInt(row["SoLuong"]),
                        Selections = ParseLotSelections(row["LotDaChon"]?.ToString(), SafeInt(row["SoLuong"]))
                    })
                    .Where(x => x.Selections.Count > 0)
                    .OrderBy(x => x.Stt)
                    .ToList();

                Dictionary<string, int> allowedByLot;
                if (_fifoPerGear)
                {
                    // Mỗi Gear là một hàng đợi FIFO riêng: cấp phát theo từng Gear,
                    // chỉ tính số lượng các LOT được chọn thuộc Gear đó.
                    allowedByLot = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                    foreach (var gearQueue in fifo.GroupBy(x => GearOf(x.Key), StringComparer.OrdinalIgnoreCase))
                    {
                        string queueGear = gearQueue.Key;
                        int qtyOfGear = selectionsByRow.Sum(x => x.Selections
                            .Where(s => string.Equals(GearOf(s.LotKey), queueGear, StringComparison.OrdinalIgnoreCase))
                            .Sum(s => s.Quantity));
                        foreach (var kv in BuildAllowedAllocation(gearQueue.ToList(), qtyOfGear))
                            allowedByLot[kv.Key] = kv.Value;
                    }
                }
                else
                {
                    int totalSelectedQty = selectionsByRow.Sum(x => x.Selections.Sum(s => s.Quantity));
                    allowedByLot = BuildAllowedAllocation(fifo, totalSelectedQty);
                }

                foreach (RowSelection row in selectionsByRow)
                {
                    var trial = new Dictionary<string, int>(allowedByLot, StringComparer.OrdinalIgnoreCase);
                    string requiredLot = string.Empty;
                    bool rowValid = true;

                    foreach (LotSelection selection in row.Selections)
                    {
                        int remaining;
                        if (!trial.TryGetValue(selection.LotKey, out remaining) || remaining < selection.Quantity)
                        {
                            rowValid = false;
                            string selectionGear = GearOf(selection.LotKey);
                            requiredLot = FindRequiredLot(
                                _fifoPerGear
                                    ? fifo.Where(f => string.Equals(GearOf(f.Key), selectionGear, StringComparison.OrdinalIgnoreCase)).ToList()
                                    : fifo,
                                trial);
                            break;
                        }
                        trial[selection.LotKey] = remaining - selection.Quantity;
                    }

                    if (!rowValid)
                    {
                        result.Add(new FifoViolation
                        {
                            Stt = row.Stt,
                            MaHang = maHang,
                            LotDaChon = row.LotText,
                            LotDungRaPhaiChon = requiredLot,
                            SlotIdDungRaPhaiChon = 0,
                            SoLuong = row.SoLuong
                        });
                        continue;
                    }

                    allowedByLot = trial;
                }
            }

            return result
                .GroupBy(x => new { x.Stt, x.MaHang, x.LotDaChon })
                .Select(g => g.First())
                .ToList();
        }

        private static string GearOf(string lotKey)
        {
            return PCTP.Common.LotCodeHelper.GetGearFromKey(lotKey);
        }

        private static Dictionary<string, int> BuildAllowedAllocation(List<FifoStockLine> fifo, int requiredQty)
        {
            var result = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            int remaining = Math.Max(requiredQty, 0);
            foreach (FifoStockLine row in fifo)
            {
                if (remaining <= 0) break;
                int allowed = Math.Min(remaining, row.Stock);
                if (allowed <= 0) continue;
                result[row.Key] = allowed;
                remaining -= allowed;
            }
            return result;
        }

        private static string FindRequiredLot(List<FifoStockLine> fifo, Dictionary<string, int> remainingAllowed)
        {
            foreach (FifoStockLine row in fifo)
            {
                int remaining;
                if (remainingAllowed.TryGetValue(row.Key, out remaining) && remaining > 0)
                    return row.Display;
            }
            return fifo.Count == 0 ? string.Empty : fifo[0].Display;
        }

        private static List<LotSelection> ParseLotSelections(string value, int defaultQuantity)
        {
            var result = new List<LotSelection>();
            if (string.IsNullOrWhiteSpace(value)) return result;

            foreach (string token in value.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string part = token.Trim();
                if (string.IsNullOrWhiteSpace(part)) continue;

                int separator = part.LastIndexOf('-');
                if (separator <= 0 || separator >= part.Length - 1)
                {
                    if (defaultQuantity <= 0) continue;
                    result.Add(new LotSelection
                    {
                        LotKey = PCTP.Common.LotNoLayoutAmbient.GetGenealogyKey(part),
                        Lot = part,
                        Quantity = defaultQuantity
                    });
                    continue;
                }

                string lotPart = part.Substring(0, separator).Trim();
                string qtyPart = part.Substring(separator + 1).Trim();
                int quantity;
                if (!int.TryParse(qtyPart, out quantity) || quantity <= 0)
                {
                    if (defaultQuantity <= 0) continue;
                    result.Add(new LotSelection
                    {
                        LotKey = PCTP.Common.LotNoLayoutAmbient.GetGenealogyKey(part),
                        Lot = part,
                        Quantity = defaultQuantity
                    });
                    continue;
                }

                result.Add(new LotSelection
                {
                    LotKey = PCTP.Common.LotNoLayoutAmbient.GetGenealogyKey(lotPart),
                    Lot = lotPart,
                    Quantity = quantity
                });
            }
            return result;
        }

        private static int SafeInt(object value)
        {
            if (value == null || value == DBNull.Value) return 0;
            int.TryParse(value.ToString(), out int result);
            return result;
        }

        private sealed class LotSelection
        {
            public string LotKey { get; set; }
            public string Lot { get; set; }
            public int Quantity { get; set; }
        }

        private sealed class RowSelection
        {
            public int Stt { get; set; }
            public string LotText { get; set; }
            public int SoLuong { get; set; }
            public List<LotSelection> Selections { get; set; }
        }

        private sealed class FifoStockLine
        {
            public string Key { get; set; }
            public string Display { get; set; }
            public int Stock { get; set; }
        }
    }
}