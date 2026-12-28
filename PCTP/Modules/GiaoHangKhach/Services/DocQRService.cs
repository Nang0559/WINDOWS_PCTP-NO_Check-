using PCTP.Domain.Entities;
using PCTP.Domain.Events;
using PCTP.Domain.Interfaces;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using System;
using System.Data;
using System.Data.SqlClient;
using System.Threading;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public class DocQRService : IDocQRService
    {
        private readonly IOrderCategoryResolver _categoryResolver;
        private readonly DocQRSessionState _session;
        private readonly DocQRScanEngine _engine;
        private readonly FifoSessionService _fifoService;
        private readonly FifoSessionState _fifoState;
        private readonly IEventBus _bus;
        private bool _fifoInitialized;
        private readonly string _lockConnectionString;
        // Cho phép gọi lồng trên cùng luồng (handler của event bus chạy đồng bộ khi đang giữ khóa).
        private readonly ThreadLocal<bool> _holdsScanLock = new ThreadLocal<bool>();
        private const string ScanBusyMessage = "Trạm khác đang quét. Hãy thử lại.";

        public bool IsBanSP => _session.IsBanSP;
        public bool IsBanOType => _session.IsBanOType;
        public bool IsGiaoDB => _session.IsGiaoDB;

        public DocQRService(IDocQRRepository repo, IEventBus bus, CustomerConfig cfg, IOrderCategoryResolver categoryResolver, FifoSessionService fifoService, string connectionString)
        {
            if (repo == null) throw new ArgumentNullException(nameof(repo));
            if (bus == null) throw new ArgumentNullException(nameof(bus));
            if (cfg == null) throw new ArgumentNullException(nameof(cfg));
            _categoryResolver = categoryResolver ?? throw new ArgumentNullException(nameof(categoryResolver));
            _fifoService = fifoService ?? throw new ArgumentNullException(nameof(fifoService));
            _bus = bus;
            if (string.IsNullOrWhiteSpace(connectionString)) throw new ArgumentNullException(nameof(connectionString));
            // Pooling=false: đóng kết nối là nhả applock ngay.
            _lockConnectionString = new SqlConnectionStringBuilder(connectionString) { Pooling = false }.ConnectionString;
            _session = new DocQRSessionState(cfg);
            // YMVN (CoGear): mỗi Gear có hàng đợi FIFO riêng.
            _fifoState = new FifoSessionState { PerGear = cfg.Delivery.CoGear };
            _engine = new DocQRScanEngine(repo, bus, cfg, _session);
            _engine.FifoGate = CheckFifo;
            _bus.Subscribe<KhoUpdatedEvent>(OnKhoUpdated);
        }

        public void SetCheDoBanSP(bool isSP) => _session.SetCategory(isSP, _session.IsBanOType);

        public void SetCheDoBan(string gioMoTa)
        {
            bool isSp = _categoryResolver.Resolve(new OrderLoadContext { GioFccMoTa = gioMoTa }) == OrderCategory.SP;
            bool isOType = GioMoTaCategoryResolver.IsLoaiOType(gioMoTa);
            // Giao DB chọn theo nhãn "(GIAO DB)"; SetCheDoBan("") (kết thúc phiên) sẽ xoá cờ này.
            bool isGiaoDb = GioMoTaCategoryResolver.IsLoaiGiaoDB(gioMoTa);
            _session.SetCategory(isSp, isOType, isGiaoDb);
        }

        public int CountChuaDG() => _engine.CountChuaDG();
        public bool CoDocQRNao() => _engine.CoDocQRNao();

        public DataTable LoadAll()
        {
            EnsureFifoInitialized();
            return _engine.LoadAll();
        }

        public void InitializeFifo(DataTable orderRows)
        {
            _fifoService.Initialize(_fifoState, orderRows);
            _fifoInitialized = true;
        }

        public void ResetFifo()
        {
            _fifoState.Reset();
            _fifoInitialized = false;
        }

        public void XoaDong(int stt)
        {
            WithScanLock(() =>
            {
                _engine.XoaDong(stt);
                _fifoState.Release(stt);
            });
        }

        public void XoaToanBo()
        {
            WithScanLock(() =>
            {
                _engine.XoaToanBo();
                ResetFifo();
            });
        }

        public void CapNhapSlHvn(int stt, int slMoi)
        {
            WithScanLock(() => CapNhapSlHvnLocked(stt, slMoi));
        }

        private void CapNhapSlHvnLocked(int stt, int slMoi)
        {
            DataTable current = _engine.LoadAll();
            DataRow row = null;
            foreach (DataRow item in current.Rows)
            {
                if (!item.Table.Columns.Contains("STT")) continue;
                if (int.TryParse(item["STT"]?.ToString(), out int currentStt) && currentStt == stt) { row = item; break; }
            }

            if (row == null) { _engine.CapNhapSlHvn(stt, slMoi); return; }

            string maHang = GetFirstValue(row, "MAHANGFCC", "MAHANGHVN");
            string lot = GetFirstValue(row, "LOTFCC", "LOTHVN");
            int oldQty = GetInt(row, "SLTEMFCC", GetInt(row, "SLTEMHVN", 0));

            _fifoState.Release(stt);
            string message;
            if (!_fifoState.TryConsume(stt, maHang, lot, slMoi, out message))
            {
                _fifoState.TryConsume(stt, maHang, lot, oldQty, out message);
                throw new InvalidOperationException(message);
            }

            try { _engine.CapNhapSlHvn(stt, slMoi); }
            catch
            {
                _fifoState.Release(stt);
                _fifoState.TryConsume(stt, maHang, lot, oldQty, out message);
                throw;
            }
        }

        public ScanResult ProcessScan(string rawQr, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            return Locked(() => _engine.ProcessScan(rawQr, kiemTraMaTrongPhieu, kiemTraSlDaBan));
        }

        public ScanResult ProcessScanYMVN(string rawQr, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            return Locked(() => _engine.ProcessScanYMVN(rawQr, kiemTraMaTrongPhieu, kiemTraSlDaBan));
        }

        public ScanResult ProcessScanYMVN(string rawQr, ParsedLabel parsedLabel, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            return Locked(() => _engine.ProcessScanYMVN(rawQr, parsedLabel, kiemTraMaTrongPhieu, kiemTraSlDaBan));
        }

        public ScanResult ConfirmSlKhacBiet(DocQRCode pending)
        {
            return Locked(() => _engine.ConfirmSlKhacBiet(pending));
        }

        /// <summary>Tuần tự hóa cả chuỗi kiểm tra -> cấp STT -> ghi giữa các trạm dùng chung bảng DOCQR.</summary>
        private ScanResult Locked(Func<ScanResult> scan)
        {
            return RunUnderScanLock(scan, () => ScanResult.Fail(ScanBusyMessage));
        }

        private void WithScanLock(Action action)
        {
            RunUnderScanLock<bool>(
                () => { action(); return true; },
                () => { throw new InvalidOperationException(ScanBusyMessage); });
        }

        private T RunUnderScanLock<T>(Func<T> body, Func<T> busy)
        {
            if (_holdsScanLock.Value) return body();

            using (var cn = new SqlConnection(_lockConnectionString))
            using (var cmd = new SqlCommand("sys.sp_getapplock", cn) { CommandType = CommandType.StoredProcedure })
            {
                cn.Open();
                cmd.Parameters.Add("@Resource", SqlDbType.NVarChar, 255).Value = "FVN_DOCQR_SCAN:" + _session.DocQrTable.ToUpperInvariant();
                cmd.Parameters.Add("@LockMode", SqlDbType.VarChar, 32).Value = "Exclusive";
                cmd.Parameters.Add("@LockOwner", SqlDbType.VarChar, 32).Value = "Session";
                cmd.Parameters.Add("@LockTimeout", SqlDbType.Int).Value = 5000;
                var rc = cmd.Parameters.Add("@rc", SqlDbType.Int);
                rc.Direction = ParameterDirection.ReturnValue;
                cmd.ExecuteNonQuery();
                if ((int)rc.Value < 0) return busy();

                _holdsScanLock.Value = true;
                try
                {
                    // H-04: cache FIFO trong RAM chỉ đúng tại thời điểm nạp; trạm khác có thể đã ghi thêm.
                    // Nạp lại SAU KHI giữ applock, trước khi kiểm tra và ghi.
                    ReloadFifo();
                    return body();
                }
                finally
                {
                    _holdsScanLock.Value = false;
                }
            }
        }

        private void ReloadFifo()
        {
            _fifoInitialized = false;   // nạp lỗi thì lần sau phải nạp lại, không dùng cache dở dang
            _fifoState.Reset();
            EnsureFifoInitialized();
        }

        private void EnsureFifoInitialized()
        {
            if (_fifoInitialized) return;
            _fifoService.InitializeFromTables(_fifoState, _session.TmpTable, _session.DocQrTable);
            _fifoInitialized = true;
        }

        /// <summary>
        /// M-03: kiểm FIFO trên tem FCC TRƯỚC khi ghi DB (không còn ghi rồi xóa).
        /// Trả null = được phép ghi. Bước ghép tem khách không đi qua đây (tem FCC đã được kiểm).
        /// </summary>
        private ScanResult CheckFifo(DocQRCode item)
        {
            int quantity = item.SlTemFCC > 0 ? item.SlTemFCC : item.SlTemHVN;

            string message;
            if (_fifoState.TryConsume(item.STT, item.MaHangFCC, item.LotFCC, quantity, out message)) return null;

            _bus.Publish(new QRScannedEvent(item, "FIFO_REJECTED"));
            return ScanResult.FifoFail(item, message);
        }

        private static string GetFirstValue(DataRow row, string first, string second)
        {
            if (row.Table.Columns.Contains(first) && row[first] != DBNull.Value && !string.IsNullOrWhiteSpace(row[first].ToString())) return row[first].ToString().Trim();
            if (row.Table.Columns.Contains(second) && row[second] != DBNull.Value) return row[second].ToString().Trim();
            return string.Empty;
        }

        private static int GetInt(DataRow row, string column, int fallback)
        {
            if (!row.Table.Columns.Contains(column) || row[column] == DBNull.Value) return fallback;
            return int.TryParse(row[column].ToString(), out int value) ? value : fallback;
        }

        private void OnKhoUpdated(KhoUpdatedEvent e) => ResetFifo();
        public bool KiemTraSlDaBan(string maHang, int slBan) => _engine.KiemTraSlDaBan(maHang, slBan);
        public string GetGearName(int gearCode) => _engine.GetGearName(gearCode);
    }
}
