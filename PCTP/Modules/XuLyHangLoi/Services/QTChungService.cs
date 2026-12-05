using PCTP.Modules.KhoVatLy.Kho.Models;
using PCTP.Infrastructure.Security;
using PCTP.Modules.XuLyHangLoi.Enums;
using PCTP.Modules.XuLyHangLoi.Models;
using PCTP.Modules.XuLyHangLoi.Repository;
using PCTP.Shared.Common;
using PCTP.Shared.Enums;
using PCTP.Shared.Helpers;
using PCTP.Shared.UiMd;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.XuLyHangLoi.Services
{
    public sealed class QTChungService : IQTChungService
    {
        private const string ProcessCodeQTChung = "QT_CHUNG";
        private const string ProcessCodePhieuTraHang = "PHIEU_TRA_HANG";
        private readonly IPhieuXuLyBatThuongRepository _repo;
        private readonly IPhieuTraHangRepository _phieuTraHangRepo;
        private readonly IUnitOfWork _uow;
        private readonly IReworkStockService _reworkStockService;
        private readonly IGiaoBuNGService _giaoBuNGService;
        private readonly ITraHangQTChungRepository _traHangQTChungRepository;
        private readonly IWorkflowTransitionService _workflow;
        private readonly IAffectedLotTraceService _affectedLotTraceService;

        public string SiteCode => _reworkStockService.SiteCode;

        public QTChungService(
            IPhieuXuLyBatThuongRepository repo,
            IPhieuTraHangRepository phieuTraHangRepo,
            IReworkStockService reworkStockService,
            IGiaoBuNGService giaoBuNGService,
            IUnitOfWork uow,
            ITraHangQTChungRepository traHangQTChungRepository,
            IWorkflowTransitionService workflow,
            IAffectedLotTraceService affectedLotTraceService = null)
        {
            _repo = repo ?? throw new ArgumentNullException(nameof(repo));
            _reworkStockService = reworkStockService ?? throw new ArgumentNullException(nameof(reworkStockService));
            _giaoBuNGService = giaoBuNGService ?? throw new ArgumentNullException(nameof(giaoBuNGService));
            _traHangQTChungRepository = traHangQTChungRepository ?? throw new ArgumentNullException(nameof(traHangQTChungRepository));
            _phieuTraHangRepo = phieuTraHangRepo ?? throw new ArgumentNullException(nameof(phieuTraHangRepo));
            _uow = uow ?? throw new ArgumentNullException(nameof(uow));
            _workflow = workflow ?? throw new ArgumentNullException(nameof(workflow));
            _affectedLotTraceService = affectedLotTraceService;
        }

        private PhieuXuLyBatThuong GetRequired(int phieuXuLyId)
        {
            if (phieuXuLyId <= 0)
                throw new ArgumentException("phieuXuLyId không hợp lệ.", nameof(phieuXuLyId));

            var phieu = _repo.GetById(phieuXuLyId);
            if (phieu == null)
                throw new InvalidOperationException($"Không tìm thấy PhieuXuLyBatThuong Id={phieuXuLyId}.");

            return phieu;
        }

        private static void ValidateNguoiThucHien(string nguoiThucHien)
        {
            if (string.IsNullOrWhiteSpace(nguoiThucHien))
                throw new ArgumentException("NguoiThucHien không được rỗng.", nameof(nguoiThucHien));
        }

        private void ValidateTransition(PhieuXuLyBatThuong phieu, QTChungStatus to)
        {
            if (!_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)to))
                throw new InvalidOperationException($"Workflow không cho phép chuyển QT Chung {phieu.Status} → {to} cho PhieuXuLyBatThuong Id={phieu.Id}.");
        }

        private void SafeRollback()
        {
            try { _uow.Rollback(); } catch { }
        }

        public int TaoPhieuXuLyBatThuong(int phieuTraHangCTId, string model, string phanLoaiXuLy, string boPhanPhatHanh, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CREATE", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            if (phieuTraHangCTId <= 0) throw new ArgumentException("phieuTraHangCTId không hợp lệ.", nameof(phieuTraHangCTId));
            ValidateNguoiThucHien(nguoiThucHien);

            var ct = _phieuTraHangRepo.GetItemById(phieuTraHangCTId);
            if (ct == null)
                throw new InvalidOperationException($"Không tìm thấy dòng phiếu trả PhieuTraHangCT Id={phieuTraHangCTId}.");

            var header = _phieuTraHangRepo.GetById(ct.PhieuTraHangId);
            if (header == null)
                throw new InvalidOperationException($"Không tìm thấy phiếu trả hàng Id={ct.PhieuTraHangId}.");

            var itemIdsChuaXuLy = new HashSet<int>(
                _phieuTraHangRepo.GetItemIdsChuaCoPhieuXuLy(header.Id) ?? new List<int>());
            if (!itemIdsChuaXuLy.Contains(ct.Id))
                throw new InvalidOperationException($"Dòng phiếu trả Id={ct.Id} đã có phiếu xử lý bất thường hoặc không còn ở trạng thái chờ xử lý.");

            try
            {
                _uow.Begin();
                int stt = (_repo.GetAllByPhieuTraHangId(header.Id) ?? new List<PhieuXuLyBatThuong>()).Count + 1;
                var id = TaoPhieuXuLyCore(header, new List<PhieuTraHangCT> { ct }, stt, model, phanLoaiXuLy, boPhanPhatHanh, nguoiThucHien);
                NangTrangThaiHeader(header.Id, PhieuTraHangStatus.DaTaoPhieuBatThuong, nguoiThucHien);
                _uow.Commit();
                return id;
            }
            catch { SafeRollback(); throw; }
        }

        public List<int> TaoPhieuXuLyTuPhieuTra(int phieuTraHangId, string model, string phanLoaiXuLy, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CREATE", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            if (phieuTraHangId <= 0) throw new ArgumentException("phieuTraHangId không hợp lệ.", nameof(phieuTraHangId));
            ValidateNguoiThucHien(nguoiThucHien);

            var header = _phieuTraHangRepo.GetById(phieuTraHangId);
            if (header == null)
                throw new InvalidOperationException($"Không tìm thấy phiếu trả hàng Id={phieuTraHangId}.");

            var chuaXuLy = new HashSet<int>(_phieuTraHangRepo.GetItemIdsChuaCoPhieuXuLy(phieuTraHangId));
            var items = (_phieuTraHangRepo.GetItems(phieuTraHangId) ?? new List<PhieuTraHangCT>())
                .Where(x => chuaXuLy.Contains(x.Id))
                .ToList();

            if (items.Count == 0)
                throw new InvalidOperationException("Phiếu này không còn dòng nào chưa tạo phiếu xử lý bất thường.");

            var ids = new List<int>();

            try
            {
                _uow.Begin();

                int stt = (_repo.GetAllByPhieuTraHangId(header.Id) ?? new List<PhieuXuLyBatThuong>()).Count;

                // Mỗi phiếu trả chỉ tạo MỘT phiếu xử lý bất thường (header); các Slot/LOT là dòng detail.
                // Header chỉ có một MaSanPham nên phiếu trả có nhiều mã hàng khác nhau sẽ tách
                // theo mã hàng (trường hợp thường gặp: một mã hàng → đúng một phiếu).
                foreach (var nhom in items.GroupBy(x => (x.MaHang ?? string.Empty).Trim().ToUpperInvariant()))
                    ids.Add(TaoPhieuXuLyCore(header, nhom.OrderBy(x => x.Id).ToList(), ++stt, model, phanLoaiXuLy, null, nguoiThucHien));

                NangTrangThaiHeader(header.Id, PhieuTraHangStatus.DaTaoPhieuBatThuong, nguoiThucHien);
                _uow.Commit();
                return ids;
            }
            catch { SafeRollback(); throw; }
        }

        // Không tự mở transaction: gọi trong _uow.Begin()/Commit() của hàm public.
        // Tạo MỘT phiếu (header) cho nhóm dòng phiếu trả cùng mã hàng; mỗi dòng → một dòng detail.
        private int TaoPhieuXuLyCore(PhieuTraHang header, List<PhieuTraHangCT> cts, int stt, string model, string phanLoaiXuLy, string boPhanPhatHanh, string nguoiThucHien)
        {
            if (cts == null || cts.Count == 0)
                throw new InvalidOperationException("Phiếu xử lý bất thường phải có ít nhất một dòng phiếu trả.");

            foreach (var ct in cts)
            {
                if (string.IsNullOrWhiteSpace(ct.MaHang))
                    throw new InvalidOperationException($"Dòng phiếu trả Id={ct.Id} thiếu Mã hàng.");
                if (ct.SoLuong <= 0)
                    throw new InvalidOperationException($"Dòng phiếu trả Id={ct.Id} ({ct.MaHang}) có số lượng không hợp lệ.");

                if (header.Nguon == NguonXuLyBatThuong.TraNoiBo)
                {
                    if (!ct.SlotIdNguon.HasValue || ct.SlotIdNguon.Value <= 0)
                        throw new InvalidOperationException($"Dòng {ct.MaHang} của phiếu nội bộ chưa có Slot nguồn.");
                    if (string.IsNullOrWhiteSpace(ct.LotNo))
                        throw new InvalidOperationException($"Dòng {ct.MaHang} của phiếu nội bộ chưa có LOT.");
                }
            }

            string maHang = cts[0].MaHang.Trim();

            // Model không bắt buộc nhập: mặc định theo mã hàng.
            string modelValue = string.IsNullOrWhiteSpace(model) ? maHang : model.Trim();

            string phanLoai = string.IsNullOrWhiteSpace(phanLoaiXuLy) ? "Hàng lỗi" : phanLoaiXuLy.Trim();

            // Bộ phận phát hành: lấy từ phiếu trả (BP phát hiện lỗi → Phòng ban) khi không truyền.
            string boPhan = !string.IsNullOrWhiteSpace(boPhanPhatHanh) ? boPhanPhatHanh.Trim()
                : !string.IsNullOrWhiteSpace(header.BoPhanPhatHienLoi) ? header.BoPhanPhatHienLoi.Trim()
                : !string.IsNullOrWhiteSpace(header.PhongBan) ? header.PhongBan.Trim()
                : "Chưa xác định";

            string noiDung = header.LyDo;
            foreach (var lyDo in cts.Select(x => (x.LyDoNg ?? string.Empty).Trim())
                                    .Where(x => x.Length > 0)
                                    .Distinct(StringComparer.OrdinalIgnoreCase))
                noiDung = string.IsNullOrWhiteSpace(noiDung) ? lyDo : noiDung + " | " + lyDo;
            if (noiDung != null && noiDung.Length > 500)
                noiDung = noiDung.Substring(0, 500);

            bool traNoiBo = header.Nguon == NguonXuLyBatThuong.TraNoiBo;

            var items = cts.Select(ct => new PhieuXuLyBatThuongCT
            {
                PhieuTraHangCTId = ct.Id,
                SlotIdNguon = traNoiBo ? ct.SlotIdNguon : null,
                SlotLotIdNguon = traNoiBo ? ct.SlotLotIdNguon : null,
                LotNguon = string.IsNullOrWhiteSpace(ct.LotNo) ? null : ct.LotNo.Trim(),
                MaSanPham = ct.MaHang.Trim(),
                SoLuongLoi = ct.SoLuong,
                LyDoNg = ct.LyDoNg
            }).ToList();

            // Header chỉ giữ Slot/LOT khi cả phiếu chỉ có đúng một Slot/LOT;
            // nhiều Slot/LOT thì các cột này để trống và đọc từ detail.
            var lots = items.Where(x => x.LotNguon != null)
                            .Select(x => x.LotNguon)
                            .Distinct(StringComparer.OrdinalIgnoreCase)
                            .ToList();
            var slots = items.Where(x => x.SlotIdNguon.HasValue)
                             .Select(x => x.SlotIdNguon.Value)
                             .Distinct()
                             .ToList();
            string lotHeader = lots.Count == 1 ? lots[0] : null;
            int? slotHeader = slots.Count == 1 ? (int?)slots[0] : null;

            var p = new PhieuXuLyBatThuong
            {
                // Ngắn gọn để không vượt độ dài cột: {SoPhieu phiếu trả}-{số thứ tự}
                SoPhieu = $"{header.SoPhieu}-{stt}",
                Nguon = header.Nguon,
                PhieuTraHangId = header.Id,
                SoPhieuTraHangGoc = header.SoPhieu,
                // Phiếu khách trả: header phiếu trả chính là chứng từ khách trả.
                PhieuKhachTraId = header.Nguon == NguonXuLyBatThuong.KhachTra ? (int?)header.Id : null,
                SlotIdNguon = traNoiBo ? slotHeader : null,
                LotNguon = traNoiBo ? lotHeader : null,
                Model = modelValue,
                MaSanPham = maHang,
                SoLo = lotHeader,
                SoLoLoi = lotHeader,
                // Tổng số lượng các dòng detail: bước 5-8 làm việc trên con số tổng này.
                SoLuongLoi = items.Sum(x => x.SoLuongLoi),
                NoiDungBatThuong = noiDung,
                PhanLoaiXuLy = phanLoai,
                BoPhanPhatHanh = boPhan,
                Status = QTChungStatus.Moi,
                CreatedBy = nguoiThucHien.Trim()
            };

            var id = _repo.InsertWithItems(p, items);
            _repo.UpdateStatus(id, QTChungStatus.DaTaoPhieuBatThuong, nguoiThucHien);
            return id;
        }

        // Roll-up trạng thái header: chỉ tiến lên và chỉ khi workflow (DB) cho phép.
        private void NangTrangThaiHeader(int phieuTraHangId, PhieuTraHangStatus target, string nguoiThucHien)
        {
            var header = _phieuTraHangRepo.GetById(phieuTraHangId);
            if (header == null) return;
            if ((int)header.Status >= (int)target) return;
            if (!_workflow.CanTransition(ProcessCodePhieuTraHang, (int)header.Status, (int)target)) return;
            _phieuTraHangRepo.UpdateStatus(header.Id, target, nguoiThucHien);
        }

        /// <summary>
        /// Phase 2 boundary: truy vết LOT, lưu snapshot và trả về TotalAffectedQuantity.
        /// QC không được tự dùng SoLuongLoi làm source-of-truth sau khi Phase 2 đã chạy.
        /// </summary>
        public AffectedLotTraceResult TruyVetLOT(int phieuXuLyId, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "VIEW", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            if (_affectedLotTraceService == null)
                throw new InvalidOperationException("QT Chung chưa được cấu hình IAffectedLotTraceService.");

            return _affectedLotTraceService.TruyVetLOT(phieuXuLyId, nguoiThucHien);
        }

        public ScanResult QCDinhHuong(int phieuXuLyId, HuongXuLyBatThuong huong, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            var phieu = GetRequired(phieuXuLyId);

            if (phieu.Status != QTChungStatus.DaTaoPhieuBatThuong)
                return ScanResult.Fail($"QT Chung hiện tại là {phieu.Status}. Chỉ được định hướng khi đang DaTaoPhieuBatThuong.");

            switch (huong)
            {
                case HuongXuLyBatThuong.TuChoiGiaoBu:
                case HuongXuLyBatThuong.ChiGiaoBu:
                case HuongXuLyBatThuong.CanRework:
                    break;
                default:
                    return ScanResult.Fail($"Hướng xử lý {huong} không hợp lệ.");
            }

            if (!_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)QTChungStatus.DaDinhHuong))
                return ScanResult.Fail($"Không thể chuyển {phieu.Status} → {QTChungStatus.DaDinhHuong}.");

            // Phase 2: trước khi QC định hướng, bắt buộc snapshot toàn bộ LOT bị ảnh hưởng.
            // Nếu thiếu Production/WIP hoặc Customer Return thì trace fail-closed.
            AffectedLotTraceResult trace;
            try
            {
                trace = TruyVetLOT(phieuXuLyId, nguoiThucHien);
            }
            catch (Exception ex)
            {
                return ScanResult.Fail("Không thể hoàn tất truy vết LOT trước khi QC định hướng: " + ex.Message);
            }

            if (trace == null || !trace.IsComplete || trace.TotalAffectedQuantity <= 0)
                return ScanResult.Fail("Không có snapshot LOT hợp lệ để QC định hướng.");

            try
            {
                _uow.Begin();
                _repo.UpdateDinhHuong(phieuXuLyId, huong, nguoiThucHien);
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.DaDinhHuong, nguoiThucHien);
                // Header bắt đầu "đang xử lý QT Chung" → cho phép đóng phiếu khi xử lý xong.
                if (phieu.PhieuTraHangId.HasValue)
                    NangTrangThaiHeader(phieu.PhieuTraHangId.Value, PhieuTraHangStatus.DangXuLyQTChung, nguoiThucHien);
                _uow.Commit();

                return ScanResult.OK($"Đã định hướng {huong}. TotalAffectedQuantity={trace.TotalAffectedQuantity:n0}.");
            }
            catch
            {
                SafeRollback();
                throw;
            }
        }

        public List<LotInfo> GetLotsCanRework(int phieuXuLyId)
        {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "VIEW", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            var phieu = GetRequired(phieuXuLyId);
            if (phieu.HuongXuLy != HuongXuLyBatThuong.CanRework)
                throw new InvalidOperationException("Chỉ phiếu có hướng CanRework mới được tra cứu Lot rework.");

            return _reworkStockService.GetLotsCanReworkByPhieuXuLy(phieuXuLyId)
                ?? new List<LotInfo>();
        }

        public ScanResult XuatKhoRework(int phieuXuLyId, int slotId, string lotNo, int soLuong, string nguoiXuat)
        {
            nguoiXuat = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            return XuatKhoRework(phieuXuLyId, slotId, lotNo, soLuong, nguoiXuat, Guid.NewGuid());
        }

        public ScanResult XuatKhoRework(int phieuXuLyId, int slotId, string lotNo, int soLuong, string nguoiXuat, Guid operationId)
        {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            nguoiXuat = AuthorizationGuard.ActorCode;
            ValidateNguoiThucHien(nguoiXuat);
            if (slotId <= 0) return ScanResult.Fail("SlotId không hợp lệ.");
            if (string.IsNullOrWhiteSpace(lotNo)) return ScanResult.Fail("LotNo không được rỗng.");
            if (soLuong <= 0) return ScanResult.Fail("SoLuong phải lớn hơn 0.");
            if (operationId == Guid.Empty) return ScanResult.Fail("OperationId không hợp lệ.");

            var phieu = GetRequired(phieuXuLyId);
            if (phieu.HuongXuLy != HuongXuLyBatThuong.CanRework)
                return ScanResult.Fail("Chỉ phiếu có hướng CanRework mới được xuất kho rework.");
            if (phieu.Status != QTChungStatus.DaDinhHuong &&
                phieu.Status != QTChungStatus.DaXuatKhoRework)
                return ScanResult.Fail($"Chỉ được xuất rework khi phiếu ở trạng thái DaDinhHuong hoặc DaXuatKhoRework. Hiện tại: {phieu.Status}.");
            if (phieu.Status == QTChungStatus.DaDinhHuong &&
                !_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)QTChungStatus.DaXuatKhoRework))
                return ScanResult.Fail($"Workflow không cho phép chuyển {phieu.Status} → {QTChungStatus.DaXuatKhoRework}.");

            try
            {
                _uow.Begin();
                using (var command = _uow.Connection.CreateCommand())
                {
                    command.Transaction = _uow.Transaction;
                    command.CommandText = @"
DECLARE @result int;
EXEC @result = sys.sp_getapplock
    @Resource = @Resource,
    @LockMode = 'Exclusive',
    @LockOwner = 'Transaction',
    @LockTimeout = 15000;
IF @result < 0 THROW 51000, 'Không lấy được khóa xuất Rework theo phiếu.', 1;";
                    var resource = command.CreateParameter();
                    resource.ParameterName = "@Resource";
                    resource.Value = "QT_REWORK_TICKET:" + phieuXuLyId;
                    command.Parameters.Add(resource);
                    command.ExecuteNonQuery();
                }

                var previous = _traHangQTChungRepository.GetXuatByOperationId(operationId);
                if (previous != null)
                {
                    if (previous.PhieuXuLyBatThuongId != phieuXuLyId ||
                        !string.Equals(LotNoHelper.GetStockTpKey(previous.LotXuat), LotNoHelper.GetStockTpKey(lotNo), StringComparison.OrdinalIgnoreCase) ||
                        previous.SoLuongXuat != soLuong)
                    {
                        SafeRollback();
                        return ScanResult.Fail("OperationId đã được sử dụng cho một yêu cầu xuất Rework khác.");
                    }
                    SafeRollback();
                    return ScanResult.OK("Lệnh xuất Rework đã được xử lý trước đó (OperationId=" + operationId.ToString("D") + ").");
                }

                var result = _reworkStockService.XuatKhoRework(phieuXuLyId, slotId, lotNo, soLuong, nguoiXuat, operationId);
                if (!result.IsOK) { SafeRollback(); return result; }

                // Chỉ chuyển trạng thái ở lần xuất đầu tiên; cho phép nhiều lần xuất
                // trong cùng trạng thái DaXuatKhoRework cho đến khi đủ kế hoạch.
                if (phieu.Status == QTChungStatus.DaDinhHuong &&
                    !_repo.UpdateStatusIfCurrentIs(phieuXuLyId, QTChungStatus.DaDinhHuong, QTChungStatus.DaXuatKhoRework, nguoiXuat))
                {
                    SafeRollback();
                    return ScanResult.Fail("Trạng thái phiếu đã thay đổi trong lúc xuất rework. Vui lòng tải lại.");
                }

                _uow.Commit();
                return result;
            }
            catch (Exception ex) { SafeRollback(); return ScanResult.Fail("Lỗi xuất kho rework: " + ex.Message); }
        }

        public ScanResult GiaoHangRework(int phieuXuLyId, List<LotInfo> lots, string ngayGiao, string nguoiNhan, string boPhanNhan)
        {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiNhan);
            if (lots == null || lots.Count == 0) return ScanResult.Fail("Danh sách Lot giao rework không được rỗng.");
            if (string.IsNullOrWhiteSpace(ngayGiao)) return ScanResult.Fail("NgayGiao không được rỗng.");
            if (string.IsNullOrWhiteSpace(boPhanNhan)) return ScanResult.Fail("BoPhanNhan không được rỗng.");

            DateTime ngayGiaoParsed;
            if (!DateTime.TryParse(ngayGiao.Trim(), out ngayGiaoParsed))
                return ScanResult.Fail("NgayGiao không đúng định dạng ngày.");

            try
            {
                // Serialize before reading the export/delivery ledger. Both totals must be
                // read from the committed state protected by this same transaction lock.
                _uow.Begin();
                using (var command = _uow.Connection.CreateCommand())
                {
                    command.Transaction = _uow.Transaction;
                    command.CommandText = @"
DECLARE @result int;
EXEC @result = sys.sp_getapplock
    @Resource = @Resource,
    @LockMode = 'Exclusive',
    @LockOwner = 'Transaction',
    @LockTimeout = 15000;
IF @result < 0 THROW 51000, 'Không lấy được khóa giao Rework theo phiếu.', 1;";
                    var resource = command.CreateParameter();
                    resource.ParameterName = "@Resource";
                    resource.Value = "QT_REWORK_TICKET:" + phieuXuLyId;
                    command.Parameters.Add(resource);
                    command.ExecuteNonQuery();
                }

                // Reload the ticket after acquiring the lock; never authorize from a stale
                // status or stale exported/delivered totals read before the transaction.
                var phieu = GetRequired(phieuXuLyId);
                if (phieu.HuongXuLy != HuongXuLyBatThuong.CanRework)
                {
                    SafeRollback();
                    return ScanResult.Fail("Chỉ phiếu CanRework mới được giao sản xuất.");
                }
                var xuat = (_traHangQTChungRepository.GetXuat(phieuXuLyId) ?? new List<TraHangQTChungXuat>())
                    .Where(x => x != null && string.Equals(x.LoaiXuat, "Rework", StringComparison.OrdinalIgnoreCase))
                    .ToList();
                var giaoHienTai = _traHangQTChungRepository.GetGiao(phieuXuLyId) ?? new List<TraHangQTChungGiao>();
                if (xuat.Count == 0)
                {
                    SafeRollback();
                    return ScanResult.Fail("Chưa có lần xuất kho rework nào cho phiếu này.");
                }

                var daXuatTheoLot = xuat
                    .Where(x => !string.IsNullOrWhiteSpace(x.LotXuat))
                    .GroupBy(x => x.LotXuat.Trim(), StringComparer.OrdinalIgnoreCase)
                    .ToDictionary(g => g.Key, g => g.Sum(x => Math.Max(0, x.SoLuongXuat)), StringComparer.OrdinalIgnoreCase);
                var daGiaoTheoLot = giaoHienTai
                    .Where(x => !string.IsNullOrWhiteSpace(x.LotGiao))
                    .GroupBy(x => x.LotGiao.Trim(), StringComparer.OrdinalIgnoreCase)
                    .ToDictionary(g => g.Key, g => g.Sum(x => Math.Max(0, x.SoLuongGiao)), StringComparer.OrdinalIgnoreCase);

                var lotGiaoHopLe = new List<LotInfo>();
                foreach (var lot in lots)
                {
                    if (lot == null || string.IsNullOrWhiteSpace(lot.LotNo) || lot.Quantity <= 0)
                    {
                        SafeRollback();
                        return ScanResult.Fail("Mỗi dòng giao rework phải có LOT và số lượng lớn hơn 0.");
                    }
                    if (!string.IsNullOrWhiteSpace(lot.ItemCode) &&
                        !string.Equals(lot.ItemCode.Trim(), (phieu.MaSanPham ?? string.Empty).Trim(), StringComparison.OrdinalIgnoreCase))
                    {
                        SafeRollback();
                        return ScanResult.Fail($"Mã hàng của LOT [{lot.LotNo}] không khớp phiếu xử lý.");
                    }

                    string key = lot.LotNo.Trim();
                    int tongDaXuat;
                    if (!daXuatTheoLot.TryGetValue(key, out tongDaXuat))
                    {
                        SafeRollback();
                        return ScanResult.Fail($"LOT [{key}] chưa được xuất kho cho phiếu rework này.");
                    }
                    int tongDaGiao;
                    daGiaoTheoLot.TryGetValue(key, out tongDaGiao);
                    int soLuongYeuCauTruocDo = lotGiaoHopLe
                        .Where(x => string.Equals(x.LotNo.Trim(), key, StringComparison.OrdinalIgnoreCase))
                        .Sum(x => x.Quantity);
                    if (tongDaGiao + soLuongYeuCauTruocDo + lot.Quantity > tongDaXuat)
                    {
                        SafeRollback();
                        return ScanResult.Fail($"Giao LOT [{key}] vượt số lượng đã xuất. Đã xuất={tongDaXuat:n0}, đã giao={tongDaGiao:n0}, yêu cầu thêm={soLuongYeuCauTruocDo + lot.Quantity:n0}.");
                    }
                    lotGiaoHopLe.Add(lot);
                }

                if (lotGiaoHopLe.Count == 0)
                {
                    SafeRollback();
                    return ScanResult.Fail("Không có LOT hợp lệ để giao sản xuất.");
                }

                int tongXuatRework = xuat.Sum(x => Math.Max(0, x.SoLuongXuat));
                int tongDaGiaoTruoc = giaoHienTai.Sum(x => Math.Max(0, x.SoLuongGiao));
                int tongYeuCauGiao = lotGiaoHopLe.Sum(x => x.Quantity);

                // Quantity/status rule evaluated after the ticket lock, from freshly read state:
                // delivered + requested <= exported <= approved; fully delivered => no more delivery.
                var plan = _reworkStockService.GetReworkPlan(phieuXuLyId);
                var decision = ReworkQuantityPolicy.EvaluateDelivery(
                    phieu.Status, true, plan.SoLuongReworkDuocPhep, tongXuatRework, tongDaGiaoTruoc, tongYeuCauGiao);
                if (!decision.Allowed)
                {
                    SafeRollback();
                    return ScanResult.Fail(decision.Message);
                }
                if (decision.CompletesDelivery &&
                    !_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)QTChungStatus.DaGiaoSanXuat))
                {
                    SafeRollback();
                    return ScanResult.Fail($"Không thể chuyển {phieu.Status} → {QTChungStatus.DaGiaoSanXuat}.");
                }

                foreach (var lot in lotGiaoHopLe)
                {
                    _traHangQTChungRepository.InsertGiao(new TraHangQTChungGiao
                    {
                        PhieuXuLyBatThuongId = phieuXuLyId,
                        LotGiao = lot.LotNo.Trim(),
                        MaHang = string.IsNullOrWhiteSpace(lot.ItemCode) ? phieu.MaSanPham : lot.ItemCode.Trim(),
                        SoLuongGiao = lot.Quantity,
                        ThoiGian = DateTime.Now,
                        NgayGiao = ngayGiao.Trim(),
                        NguoiNhan = nguoiNhan.Trim(),
                        BoPhanNhan = boPhanNhan.Trim(),
                        Note = "Giao rework"
                    });
                }

                // Partial delivery keeps the status (same-value update still takes the row lock and
                // verifies the status did not change); only full delivery moves to DaGiaoSanXuat.
                var statusSauGiao = decision.CompletesDelivery ? QTChungStatus.DaGiaoSanXuat : phieu.Status;
                if (!_repo.UpdateStatusIfCurrentIs(phieuXuLyId, phieu.Status, statusSauGiao, nguoiNhan))
                {
                    SafeRollback();
                    return ScanResult.Fail("Trạng thái phiếu đã thay đổi trong lúc ghi nhận giao rework. Vui lòng tải lại.");
                }

                _uow.Commit();
                var conLai = plan.SoLuongReworkDuocPhep - (tongDaGiaoTruoc + tongYeuCauGiao);
                return ScanResult.OK($"Đã ghi nhận giao rework {lotGiaoHopLe.Sum(x => x.Quantity):n0} sản phẩm cho bộ phận {boPhanNhan.Trim()}." +
                    (decision.CompletesDelivery ? " Đã giao đủ." : $" Còn lại {conLai:n0}."));
            }
            catch (Exception ex)
            {
                SafeRollback();
                return ScanResult.Fail("Lỗi ghi nhận giao rework: " + ex.Message);
            }
        }

        public void GhiNhanDangRework(int phieuXuLyId, string ghiChu, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "EDIT", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            var phieu = GetRequired(phieuXuLyId);
            if (phieu.HuongXuLy != HuongXuLyBatThuong.CanRework)
                throw new InvalidOperationException("Chỉ phiếu CanRework mới được ghi nhận rework.");
            if (phieu.Status != QTChungStatus.DaGiaoSanXuat)
                throw new InvalidOperationException($"Không thể ghi nhận đang rework khi QT Chung đang {phieu.Status}.");
            if (string.IsNullOrWhiteSpace(ghiChu))
                throw new ArgumentException("Ghi chú rework không được rỗng.", nameof(ghiChu));

            _traHangQTChungRepository.UpdateLatestGiaoNote(phieuXuLyId, ghiChu.Trim(), nguoiThucHien.Trim());
        }

        private static string TicketLockResource(int phieuXuLyId)
        {
            return "QT_REWORK_TICKET:" + phieuXuLyId;
        }

        /// <summary>Same transaction-owned resource as Rework export and delivery.</summary>
        private void AcquireReworkTicketLock(int phieuXuLyId)
        {
            using (var command = _uow.Connection.CreateCommand())
            {
                command.Transaction = _uow.Transaction;
                command.CommandText = @"
DECLARE @result int;
EXEC @result = sys.sp_getapplock
    @Resource = @Resource,
    @LockMode = 'Exclusive',
    @LockOwner = 'Transaction',
    @LockTimeout = 15000;
IF @result < 0 THROW 51000, 'Không lấy được khóa QC cuối Rework theo phiếu.', 1;";
                var resource = command.CreateParameter();
                resource.ParameterName = "@Resource";
                resource.Value = TicketLockResource(phieuXuLyId);
                command.Parameters.Add(resource);
                command.ExecuteNonQuery();
            }
        }

        public ScanResult QCXacNhanCuoi(int phieuXuLyId, int soLuongOK, int soLuongNG, string nguoiQC, int? slotIdOK = null, int? slotIdNG = null, string lotNo = null)
        {
            nguoiQC = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "APPROVE", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiQC);
            if (soLuongOK < 0) return ScanResult.Fail("SoLuongOK không hợp lệ.");
            if (soLuongNG < 0) return ScanResult.Fail("SoLuongNG không hợp lệ.");
            if (soLuongOK == 0 && soLuongNG == 0) return ScanResult.Fail("Kết quả QC phải có OK hoặc NG.");
            if (soLuongOK > 0 && (!slotIdOK.HasValue || slotIdOK <= 0)) return ScanResult.Fail("Phải chỉ định SlotIdOK khi có hàng OK.");
            if (soLuongNG > 0 && (!slotIdNG.HasValue || slotIdNG <= 0)) return ScanResult.Fail("Phải chỉ định SlotIdNG khi có hàng NG.");
            if ((soLuongOK > 0 || soLuongNG > 0) && string.IsNullOrWhiteSpace(lotNo)) return ScanResult.Fail("LotNo không được rỗng.");

            var phieu = GetRequired(phieuXuLyId);
            if (phieu.HuongXuLy != HuongXuLyBatThuong.CanRework) return ScanResult.Fail("QC xác nhận cuối chỉ áp dụng cho nhánh CanRework.");
            if (!_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)QTChungStatus.DaQCXacNhanCuoi)) return ScanResult.Fail($"Không thể chuyển {phieu.Status} → DaQCXacNhanCuoi.");

            try
            {
                _uow.Begin();
                AcquireReworkTicketLock(phieuXuLyId);

                // Re-read everything after the shared ticket lock: a concurrent final QC, export or
                // delivery must not be authorized from the stale pre-lock snapshot.
                phieu = GetRequired(phieuXuLyId);
                if (phieu.Status != QTChungStatus.DaGiaoSanXuat)
                {
                    SafeRollback();
                    return ScanResult.Fail($"QC cuối chỉ thực hiện khi phiếu đã giao đủ (DaGiaoSanXuat). Trạng thái hiện tại: {phieu.Status}.");
                }
                var plan = _reworkStockService.GetReworkPlan(phieuXuLyId);
                if (!plan.DaGiaoDu)
                {
                    SafeRollback();
                    return ScanResult.Fail($"Chưa giao đủ hàng Rework: được duyệt={plan.SoLuongReworkDuocPhep:n0}, đã giao={plan.SoLuongDaGiaoSanXuat:n0}.");
                }
                if (soLuongOK + soLuongNG != plan.SoLuongReworkDuocPhep)
                {
                    SafeRollback();
                    return ScanResult.Fail($"QC cuối phải phân loại đủ {plan.SoLuongReworkDuocPhep:n0}. Hiện OK+NG={soLuongOK + soLuongNG:n0}.");
                }

                // Guard LOT nhập lại: QC cuối chỉ ghi nhận về MỘT LOT. Nếu phiếu đã xuất rework từ
                // nhiều LOT thì OK/NG sẽ bị gộp sai vào một LOT (lệch STOCKTP theo LOT), nên từ chối
                // trước khi ghi bất kỳ dòng QC / tồn kho nào. LOT nhập lại phải là LOT đã xuất.
                var exportedLots = (_traHangQTChungRepository.GetXuat(phieuXuLyId) ?? new List<TraHangQTChungXuat>())
                    .Where(x => x != null && x.SoLuongXuat > 0 &&
                                string.Equals(x.LoaiXuat, "Rework", StringComparison.OrdinalIgnoreCase))
                    .Select(x => LotNoHelper.GetStockTpKey(x.LotXuat))
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .ToList();
                if (exportedLots.Count > 1)
                {
                    SafeRollback();
                    return ScanResult.Fail($"Phiếu đã xuất rework từ {exportedLots.Count} LOT ({string.Join(", ", exportedLots)}). " +
                        "QC cuối hiện chỉ nhập lại được một LOT; không thể gộp OK/NG nhiều LOT.");
                }
                if (exportedLots.Count == 1 &&
                    !string.Equals(exportedLots[0], LotNoHelper.GetStockTpKey(lotNo), StringComparison.OrdinalIgnoreCase))
                {
                    SafeRollback();
                    return ScanResult.Fail($"Lot nhập lại [{lotNo}] không khớp LOT đã xuất rework [{exportedLots[0]}].");
                }

                int qcId = _traHangQTChungRepository.InsertQC(new TraHangQTChungQC
                {
                    PhieuXuLyBatThuongId = phieuXuLyId,
                    SoLuongDaRework = soLuongOK + soLuongNG,
                    SoLuongOK = soLuongOK,
                    SoLuongNG = soLuongNG,
                    DaKiemTraTem = false,
                    NguoiQC = nguoiQC,
                    // Model.ThoiGian mặc định DateTime.MinValue (năm 0001) → SQL datetime overflow.
                    ThoiGian = DateTime.Now
                });
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.DaQCXacNhanCuoi, nguoiQC);

                if (soLuongOK > 0)
                {
                    var okResult = _reworkStockService.NhapLaiHangOK(phieuXuLyId, lotNo, soLuongOK, slotIdOK.Value, nguoiQC);
                    if (!okResult.IsOK) { SafeRollback(); return ScanResult.Fail("Lỗi nhập lại hàng OK: " + okResult.Message); }
                }

                if (soLuongNG == 0)
                {
                    _repo.UpdateStatus(phieuXuLyId, QTChungStatus.HoanTat, nguoiQC);
                    TryHoanTatHeader(phieu.PhieuTraHangId, nguoiQC);
                    _uow.Commit();
                    return ScanResult.OK($"QC xác nhận (QcId={qcId}): OK={soLuongOK}, NG=0. QT chung hoàn tất.");
                }

                var ngResult = _reworkStockService.NhapLaiHangNG(phieuXuLyId, lotNo, soLuongNG, slotIdOK, slotIdNG, nguoiQC);
                if (!ngResult.IsOK) { SafeRollback(); return ScanResult.Fail("Lỗi nhập lại hàng NG: " + ngResult.Message); }
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.DaNhapLaiKho, nguoiQC);
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.HoanTat, nguoiQC);
                TryHoanTatHeader(phieu.PhieuTraHangId, nguoiQC);
                _uow.Commit();
                return ScanResult.OK($"QC xác nhận (QcId={qcId}): OK={soLuongOK}, NG={soLuongNG}. Đã nhập lại NG. QT chung hoàn tất.");
            }
            catch (Exception ex) { SafeRollback(); return ScanResult.Fail("Lỗi QC xác nhận cuối: " + ex.Message); }
        }

        public void GhiNhanKiemTraTem(int qcId, bool daKiemTra)
        {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "EDIT", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            if (qcId <= 0) throw new ArgumentException("qcId không hợp lệ.", nameof(qcId));
            _traHangQTChungRepository.UpdateDaKiemTraTem(qcId, daKiemTra);
        }

        public ScanResult XacNhanChoGiaoBu(int phieuXuLyId, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            var phieu = GetRequired(phieuXuLyId);
            if (phieu.HuongXuLy != HuongXuLyBatThuong.ChiGiaoBu) return ScanResult.Fail("Chỉ phiếu hướng ChiGiaoBu mới được xác nhận giao bù.");
            ValidateTransition(phieu, QTChungStatus.DaGiaoBu);
            try
            {
                _uow.Begin();
                var result = _giaoBuNGService.XacNhanHoanTatGiaoBu(phieu.PhieuTraHangId ?? 0, nguoiThucHien);
                if (!result.IsOK) { SafeRollback(); return result; }
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.DaGiaoBu, nguoiThucHien);
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.HoanTat, nguoiThucHien);
                if (phieu.PhieuTraHangId.HasValue && !_phieuTraHangRepo.ConChoXuLy(phieu.PhieuTraHangId.Value))
                {
                    var header = _phieuTraHangRepo.GetById(phieu.PhieuTraHangId.Value);
                    if (header?.Status == PhieuTraHangStatus.DangXuLyQTChung) _phieuTraHangRepo.UpdateStatus(header.Id, PhieuTraHangStatus.HoanTat, nguoiThucHien);
                }
                _uow.Commit();
                return result;
            }
            catch (Exception ex) { SafeRollback(); return ScanResult.Fail("Lỗi xác nhận giao bù: " + ex.Message); }
        }

        private IComponentReplacementGateway _componentReplacement;
        /// <summary>Cầu nối đọc trạng thái yêu cầu giao bù linh kiện; mặc định đọc MES, có thể gán fake khi test.</summary>
        public IComponentReplacementGateway ComponentReplacement
        {
            get { return _componentReplacement ?? (_componentReplacement = new ComponentReplacementGateway()); }
            set { _componentReplacement = value; }
        }

        public ScanResult DanhDauChoGiaoBuLinhKien(int phieuXuLyId, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            var phieu = GetRequired(phieuXuLyId);
            if (phieu.Nguon != NguonXuLyBatThuong.LinhKienNG)
                return ScanResult.Fail("Chỉ phiếu nguồn LinhKienNG mới dùng luồng giao bù linh kiện.");
            if (phieu.HuongXuLy != HuongXuLyBatThuong.ChiGiaoBu)
                return ScanResult.Fail("Phiếu linh kiện phải có hướng ChiGiaoBu mới được chờ giao bù.");
            if (phieu.Status == QTChungStatus.ChoGiaoBu)
                return ScanResult.OK("Phiếu đã ở trạng thái chờ giao bù.");
            if (!_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)QTChungStatus.ChoGiaoBu))
                return ScanResult.Fail($"Workflow không cho phép chuyển QT Chung {phieu.Status} → {QTChungStatus.ChoGiaoBu}.");

            ComponentReplacementInfo info;
            try { info = ComponentReplacement.Get(_reworkStockService.SiteCode, phieu.SoPhieu); }
            catch (Exception ex) { return ScanResult.Fail("Không đọc được yêu cầu giao bù linh kiện: " + ex.Message); }
            if (info == null || !info.HasRequest)
                return ScanResult.Fail("Chưa có yêu cầu giao bù linh kiện cho phiếu này. Hãy tạo yêu cầu giao bù (MES) trước.");
            if (string.Equals(info.RequestStatus, "CANCELLED", StringComparison.Ordinal))
                return ScanResult.Fail("Yêu cầu giao bù đã bị hủy.");

            try
            {
                _uow.Begin();
                UpdateStatusWithConcurrencyCheck(phieuXuLyId, phieu.Status, QTChungStatus.ChoGiaoBu, nguoiThucHien);
                _uow.Commit();
                return ScanResult.OK($"Đã chuyển sang chờ giao bù (yêu cầu {info.RequestNo}).");
            }
            catch (Exception ex)
            {
                SafeRollback();
                return ScanResult.Fail("Không thể chuyển sang chờ giao bù: " + ex.Message);
            }
        }

        public ScanResult XacNhanGiaoBuLinhKien(int phieuXuLyId, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            var phieu = GetRequired(phieuXuLyId);
            if (phieu.Nguon != NguonXuLyBatThuong.LinhKienNG)
                return ScanResult.Fail("Chỉ phiếu nguồn LinhKienNG mới dùng luồng giao bù linh kiện.");
            if (phieu.HuongXuLy != HuongXuLyBatThuong.ChiGiaoBu)
                return ScanResult.Fail("Phiếu linh kiện phải có hướng ChiGiaoBu mới được xác nhận giao bù.");
            if (phieu.Status != QTChungStatus.ChoGiaoBu)
                return ScanResult.Fail($"Chỉ xác nhận giao bù khi phiếu đang ChoGiaoBu. Hiện tại: {phieu.Status}.");
            ValidateTransition(phieu, QTChungStatus.DaGiaoBu);

            // Nguồn sự thật là MES: đọc TRƯỚC khi mở UnitOfWork (khác connection), không tin cờ từ UI.
            ComponentReplacementInfo info;
            try { info = ComponentReplacement.Get(_reworkStockService.SiteCode, phieu.SoPhieu); }
            catch (Exception ex) { return ScanResult.Fail("Không đọc được yêu cầu giao bù linh kiện: " + ex.Message); }
            if (info == null || !info.HasRequest)
                return ScanResult.Fail("Không tìm thấy yêu cầu giao bù linh kiện liên kết với phiếu này.");
            if (!info.IsFullyIssued)
                return ScanResult.Fail($"Yêu cầu giao bù {info.RequestNo} chưa được kho cấp đủ (trạng thái {info.RequestStatus}).");
            string notReady = ComponentNgCompletionPolicy.CheckCanComplete(info, true);
            if (notReady != null) return ScanResult.Fail(notReady);

            try
            {
                _uow.Begin();
                UpdateStatusWithConcurrencyCheck(phieuXuLyId, QTChungStatus.ChoGiaoBu, QTChungStatus.DaGiaoBu, nguoiThucHien);
                UpdateStatusWithConcurrencyCheck(phieuXuLyId, QTChungStatus.DaGiaoBu, QTChungStatus.HoanTat, nguoiThucHien);
                if (phieu.PhieuTraHangId.HasValue && !_phieuTraHangRepo.ConChoXuLy(phieu.PhieuTraHangId.Value))
                {
                    var header = _phieuTraHangRepo.GetById(phieu.PhieuTraHangId.Value);
                    if (header?.Status == PhieuTraHangStatus.DangXuLyQTChung) _phieuTraHangRepo.UpdateStatus(header.Id, PhieuTraHangStatus.HoanTat, nguoiThucHien);
                }
                _uow.Commit();
                return ScanResult.OK($"Đã giao bù đủ theo yêu cầu {info.RequestNo}; phiếu hoàn tất.");
            }
            catch (Exception ex)
            {
                SafeRollback();
                return ScanResult.Fail("Lỗi xác nhận giao bù linh kiện: " + ex.Message);
            }
        }

        public ScanResult DanhDauChoGiaoBu(int phieuXuLyId, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            return DanhDauChoGiaoBu(phieuXuLyId, nguoiThucHien, null);
        }

        /// <summary>
        /// Chuyển QT Chung sang ChoGiaoBu và cho phép caller ghi nhận trạng thái
        /// phiếu giao gốc trong cùng UnitOfWork. Callback chỉ được dùng cho các
        /// repository cùng chia sẻ UnitOfWork/connection đã cấu hình.
        /// </summary>
        public ScanResult DanhDauChoGiaoBu(int phieuXuLyId, string nguoiThucHien, Action beforeStatusUpdate)
        {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            nguoiThucHien = AuthorizationGuard.ActorCode;
            ValidateNguoiThucHien(nguoiThucHien);
            var phieu = GetRequired(phieuXuLyId);
            if (phieu.HuongXuLy != HuongXuLyBatThuong.ChiGiaoBu)
                return ScanResult.Fail("Chỉ phiếu hướng ChiGiaoBu mới được đánh dấu chờ giao bù.");
            bool alreadyWaitingForCompensation = phieu.Status == QTChungStatus.ChoGiaoBu;
            if (!alreadyWaitingForCompensation &&
                !_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)QTChungStatus.ChoGiaoBu))
                return ScanResult.Fail($"Workflow không cho phép chuyển QT Chung {phieu.Status} → {QTChungStatus.ChoGiaoBu}.");

            try
            {
                _uow.Begin();
                // Always execute the related delivery-note write, including the
                // idempotent/concurrent path where the status already reached target.
                beforeStatusUpdate?.Invoke();
                if (!alreadyWaitingForCompensation)
                    UpdateStatusWithConcurrencyCheck(phieuXuLyId, phieu.Status, QTChungStatus.ChoGiaoBu, nguoiThucHien);
                _uow.Commit();
                return ScanResult.OK(alreadyWaitingForCompensation
                    ? "Phiếu đã chờ giao bù; đã đồng bộ lại phiếu giao gốc."
                    : "Đã chuyển sang chờ giao bù và đồng bộ phiếu giao gốc.");
            }
            catch (Exception ex)
            {
                SafeRollback();
                return ScanResult.Fail("Không thể đồng bộ trạng thái chờ giao bù: " + ex.Message);
            }
        }

        public ScanResult NhapLaiHangNG(int phieuXuLyId, string lotNo, int soLuongNG, int? slotIdOK, int? slotIdNG, string nguoiNhap)
        {
            nguoiNhap = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiNhap);
            if (string.IsNullOrWhiteSpace(lotNo)) return ScanResult.Fail("LotNo không được rỗng.");
            if (soLuongNG <= 0) return ScanResult.Fail("SoLuongNG phải lớn hơn 0.");
            var phieu = GetRequired(phieuXuLyId);
            if (phieu.Status != QTChungStatus.DaQCXacNhanCuoi) return ScanResult.Fail($"Chỉ được nhập lại hàng NG khi QT Chung đang DaQCXacNhanCuoi. Hiện tại: {phieu.Status}.");
            ValidateTransition(phieu, QTChungStatus.DaNhapLaiKho);
            try
            {
                _uow.Begin();
                var result = _reworkStockService.NhapLaiHangNG(phieuXuLyId, lotNo, soLuongNG, slotIdOK, slotIdNG, nguoiNhap);
                if (!result.IsOK) { SafeRollback(); return result; }
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.DaNhapLaiKho, nguoiNhap);
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.HoanTat, nguoiNhap);
                if (phieu.PhieuTraHangId.HasValue && !_phieuTraHangRepo.ConChoXuLy(phieu.PhieuTraHangId.Value))
                {
                    var header = _phieuTraHangRepo.GetById(phieu.PhieuTraHangId.Value);
                    if (header?.Status == PhieuTraHangStatus.DangXuLyQTChung) _phieuTraHangRepo.UpdateStatus(header.Id, PhieuTraHangStatus.HoanTat, nguoiNhap);
                }
                _uow.Commit();
                return result;
            }
            catch (Exception ex) { SafeRollback(); return ScanResult.Fail("Lỗi nhập lại hàng NG: " + ex.Message); }
        }

        public ScanResult HoanTat(int phieuXuLyId, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "APPROVE", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            var phieu = GetRequired(phieuXuLyId);
            if (!_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)QTChungStatus.HoanTat)) return ScanResult.Fail($"Không thể chuyển QT Chung {phieu.Status} → {QTChungStatus.HoanTat}.");

            // Linh kiện NG: MES là nguồn sự thật. Không cho hoàn tất khi còn dòng NG đang cách ly tại PART hoặc yêu cầu giao bù chưa cấp đủ.
            if (phieu.Nguon == NguonXuLyBatThuong.LinhKienNG)
            {
                ComponentReplacementInfo ngInfo;
                try { ngInfo = ComponentReplacement.Get(_reworkStockService.SiteCode, phieu.SoPhieu); }
                catch (Exception ex) { return ScanResult.Fail("Không đọc được hồ sơ NG linh kiện: " + ex.Message); }
                string ngNotReady = ComponentNgCompletionPolicy.CheckCanComplete(ngInfo, phieu.HuongXuLy == HuongXuLyBatThuong.ChiGiaoBu);
                if (ngNotReady != null) return ScanResult.Fail("Không thể hoàn tất: " + ngNotReady);
            }

            // Đường tắt DaDinhHuong → HoanTat chỉ hợp lệ khi Initial QC không phân bổ Rework. Chặn ở service (không chỉ ở UI)
            // để không thể hoàn tất phiếu còn nghĩa vụ xuất/giao/QC Rework và nhập lại OK/NG.
            if (phieu.Status == QTChungStatus.DaDinhHuong && phieu.HuongXuLy == HuongXuLyBatThuong.CanRework)
            {
                ReworkPhase4Plan plan;
                try { plan = _reworkStockService.GetReworkPlan(phieuXuLyId); }
                catch (Exception ex) { return ScanResult.Fail("Không thể hoàn tất: " + ex.Message); }
                if (plan.SoLuongReworkDuocPhep > 0)
                    return ScanResult.Fail($"Không thể hoàn tất: Initial QC đã phân bổ Rework {plan.SoLuongReworkDuocPhep:n0} (đã xuất {plan.SoLuongDaXuatRework:n0}, đã giao {plan.SoLuongDaGiaoSanXuat:n0}). Phải xuất/giao Rework (Bước 6), QC Rework và nhập lại OK/NG (Bước 7) trước.");
            }

            try
            {
                _uow.Begin();
                _repo.UpdateStatus(phieuXuLyId, QTChungStatus.HoanTat, nguoiThucHien);
                if (phieu.PhieuTraHangId.HasValue && !_phieuTraHangRepo.ConChoXuLy(phieu.PhieuTraHangId.Value))
                {
                    var header = _phieuTraHangRepo.GetById(phieu.PhieuTraHangId.Value);
                    if (header != null && header.Status == PhieuTraHangStatus.DangXuLyQTChung) _phieuTraHangRepo.UpdateStatus(header.Id, PhieuTraHangStatus.HoanTat, nguoiThucHien);
                }
                _uow.Commit();
                return ScanResult.OK("QT Chung đã hoàn tất.");
            }
            catch { SafeRollback(); throw; }
        }

        public ScanResult GiaoLaiBoPhanPhatHien(int phieuXuLyId, string boPhanNhan, int soLuongGiaoLai, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CONFIRM", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            if (string.IsNullOrWhiteSpace(boPhanNhan)) return ScanResult.Fail("BoPhanNhan không được rỗng.");
            if (soLuongGiaoLai <= 0) return ScanResult.Fail("SoLuongGiaoLai phải lớn hơn 0.");
            var phieu = GetRequired(phieuXuLyId);
            throw new InvalidOperationException($"GiaoLaiBoPhanPhatHien không thuộc state machine QT Chung của PhieuXuLyBatThuong Id={phieu.Id}. Thao tác này phải được thực hiện ở TraNoiBoService.");
        }

        public ScanResult HuyQTChung(int phieuXuLyId, string lyDoHuy, string nguoiThucHien)
        {
            nguoiThucHien = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "CANCEL", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            ValidateNguoiThucHien(nguoiThucHien);
            if (string.IsNullOrWhiteSpace(lyDoHuy)) return ScanResult.Fail("LyDoHuy không được rỗng.");
            var phieu = GetRequired(phieuXuLyId);
            ValidateTransition(phieu, QTChungStatus.Huy);
            try
            {
                _uow.Begin();
                bool okDetail = _repo.UpdateLyDoHuy(phieuXuLyId, phieu.Status, lyDoHuy, nguoiThucHien);
                if (!okDetail)
                {
                    _uow.Rollback();
                    return ScanResult.Fail($"Trạng thái của phiếu xử lý {phieuXuLyId} đã bị thay đổi bởi người khác — Vui lòng tải lại.");
                }
                if (phieu.PhieuTraHangId.HasValue && !_phieuTraHangRepo.ConChoXuLy(phieu.PhieuTraHangId.Value))
                {
                    var header = _phieuTraHangRepo.GetById(phieu.PhieuTraHangId.Value);
                    if (header != null && header.Status == PhieuTraHangStatus.DangXuLyQTChung)
                    {
                        bool okHeader = _phieuTraHangRepo.UpdateStatusIfCurrentIs(header.Id, PhieuTraHangStatus.DangXuLyQTChung, PhieuTraHangStatus.HoanTat, nguoiThucHien);
                        if (!okHeader)
                        {
                            _uow.Rollback();
                            return ScanResult.Fail($"Trạng thái của phiếu Header {header.Id} đã bị thay đổi bởi người khác trong lúc cập nhật — Vui lòng tải lại.");
                        }
                    }
                }
                _uow.Commit();
                return ScanResult.OK($"Đã hủy QT Chung. Lý do: {lyDoHuy}");
            }
            catch (Exception ex) { SafeRollback(); return ScanResult.Fail("Lỗi khi thực hiện hủy QT Chung: " + ex.Message); }
        }

        public PhieuXuLyBatThuong GetById(int phieuXuLyId) {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "VIEW", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            return GetRequired(phieuXuLyId);
        }

        private void UpdateStatusWithConcurrencyCheck(int phieuXuLyId, QTChungStatus expectedFrom, QTChungStatus newStatus, string nguoiThucHien)
        {
            bool success = _repo.UpdateStatusIfCurrentIs(phieuXuLyId, expectedFrom, newStatus, nguoiThucHien);
            if (!success) throw new InvalidOperationException($"Trạng thái phiếu {phieuXuLyId} đã bị thay đổi bởi người khác (Kỳ vọng: {expectedFrom}) — Vui lòng tải lại.");
        }

        public IReadOnlyList<QTChungStatus> GetAllowedNext(int phieuXuLyId)
        {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "VIEW", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            var phieu = GetRequired(phieuXuLyId);
            var result = new List<QTChungStatus>();
            foreach (QTChungStatus candidate in Enum.GetValues(typeof(QTChungStatus)))
            {
                if (candidate == phieu.Status) continue;
                if (!_workflow.CanTransition(ProcessCodeQTChung, (int)phieu.Status, (int)candidate)) continue;
                if (!QTChungBranchMap.IsReachableForHuong(candidate, phieu.HuongXuLy)) continue;
                result.Add(candidate);
            }
            return result;
        }

        public List<QTChungTimelineItem> GetTimeline(int phieuXuLyId)
        {
            AuthorizationGuard.DemandActionAndScope("QUALITY.RETURN", "VIEW", "SITE", _reworkStockService.SiteCode, _reworkStockService.SiteCode);
            GetRequired(phieuXuLyId);
            return _traHangQTChungRepository.GetTimeline(phieuXuLyId) ?? new List<QTChungTimelineItem>();
        }

        private void TryHoanTatHeader(int? phieuTraHangId, string nguoiThucHien)
        {
            if (!phieuTraHangId.HasValue) return;
            if (_phieuTraHangRepo.ConChoXuLy(phieuTraHangId.Value)) return;
            var header = _phieuTraHangRepo.GetById(phieuTraHangId.Value);
            if (header?.Status == PhieuTraHangStatus.DangXuLyQTChung)
                _phieuTraHangRepo.UpdateStatus(header.Id, PhieuTraHangStatus.HoanTat, nguoiThucHien);
        }

        internal static class QTChungBranchMap
        {
            private static readonly Dictionary<QTChungStatus, HuongXuLyBatThuong> _owner =
                new Dictionary<QTChungStatus, HuongXuLyBatThuong>
                {
                    { QTChungStatus.TuChoiGiaoBu, HuongXuLyBatThuong.TuChoiGiaoBu },
                    { QTChungStatus.ChoGiaoBu, HuongXuLyBatThuong.ChiGiaoBu },
                    { QTChungStatus.DaGiaoBu, HuongXuLyBatThuong.ChiGiaoBu },
                    { QTChungStatus.DaXuatKhoRework, HuongXuLyBatThuong.CanRework },
                    { QTChungStatus.DaGiaoSanXuat, HuongXuLyBatThuong.CanRework },
                    { QTChungStatus.DaQCXacNhanCuoi, HuongXuLyBatThuong.CanRework },
                    { QTChungStatus.DaNhapLaiKho, HuongXuLyBatThuong.CanRework }
                };

            public static bool IsReachableForHuong(QTChungStatus status, HuongXuLyBatThuong huong)
            {
                HuongXuLyBatThuong requiredHuong;
                if (!_owner.TryGetValue(status, out requiredHuong)) return true;
                return huong == requiredHuong;
            }
        }
    }
}
