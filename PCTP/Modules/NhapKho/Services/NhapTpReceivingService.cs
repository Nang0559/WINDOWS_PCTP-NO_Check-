using PCTP.Common;
using PCTP.Infrastructure.Repositories;
using PCTP.Models;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoVatLy.Application.Interfaces;
using PCTP.Modules.KhoVatLy.Kho.Models;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Modules.NhapKho.Interfaces;
using PCTP.Modules.NhapKho.Repository;
using PCTP.Shared.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;

namespace PCTP.Modules.NhapKho.Services
{
    /// <summary>
    /// Nhập thành phẩm vào Slot.
    /// NhapKho sở hữu phiếu nhập / case / production tracking;
    /// mọi mutation STOCKTP + Slot/SlotLot đi qua IStockMovementService.
    /// </summary>
    public sealed class NhapTpReceivingService : INhapTpReceivingService
    {
        private readonly IUnitOfWork _uow;
        private readonly IStockTpRepository _stockTpRepo;
        private readonly IPhieuTrackingRepository _phieuRepo;
        private readonly IStockTpImportGuardRepository _importGuard;
        private readonly IStockTpProductionRepository _productionRepo;
        private readonly ISlotService _slotService;
        private readonly IStockHistoryRepository _historyRepo;
        private readonly IStockTpStatusRepository _stockTpStatus;
        private readonly IStockMovementService _stockMovement;

        // UI vẫn có thể gọi MoLaiLot() sau khi người dùng xác nhận,
        // nhưng việc mở LOT thực tế phải chờ đến NhapTpVaoSlot() để nằm
        // trong cùng transaction với STOCKTP + Slot + phiếu + case + history.
        private readonly HashSet<string> _reopenApprovedLots =
            new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        public NhapTpReceivingService(
            IUnitOfWork uow,
            IStockTpRepository stockTpRepo,
            IPhieuTrackingRepository phieuRepo,
            IStockTpImportGuardRepository importGuard,
            IStockTpProductionRepository productionRepo,
            ISlotService slotService,
            IStockHistoryRepository historyRepo,
            IStockTpStatusRepository stockTpStatus,
            IStockMovementService stockMovement = null)
        {
            _uow = uow ?? throw new ArgumentNullException(nameof(uow));
            _stockTpRepo = stockTpRepo ?? throw new ArgumentNullException(nameof(stockTpRepo));
            _phieuRepo = phieuRepo ?? throw new ArgumentNullException(nameof(phieuRepo));
            _importGuard = importGuard ?? throw new ArgumentNullException(nameof(importGuard));
            _productionRepo = productionRepo ?? throw new ArgumentNullException(nameof(productionRepo));
            _slotService = slotService ?? throw new ArgumentNullException(nameof(slotService));
            _historyRepo = historyRepo ?? throw new ArgumentNullException(nameof(historyRepo));
            _stockTpStatus = stockTpStatus ?? throw new ArgumentNullException(nameof(stockTpStatus));
            _stockMovement = stockMovement;
        }

        public ScanResult KiemTraTruocKhiNhap(QRCodeInfo qr)
        {
            if (qr == null)
                return ScanResult.Fail("Không đọc được dữ liệu QR.");
            if (!qr.IsTongPhieu)
                return ScanResult.Fail("Vui lòng bắn tem TỔNG để nhập kho (không nhận tem thùng).");
            if (qr.Quantity <= 0)
                return ScanResult.Fail("Số lượng trên tem không hợp lệ.");
            if (DaNhapTruocDo(qr))
                return ScanResult.Trung("Tem này đã được nhập kho trước đó!");
            return ScanResult.OK();
        }

        /// <summary>
        /// Một tem tổng được coi là đã nhập khi QR còn trong SlotLot (tồn hiện tại)
        /// HOẶC đã có dòng IMPORT trong StockHistory (hàng đã xuất hết nên SlotLot không còn dòng).
        /// Thay thế kiểm tra Case cũ trên NHAP_TP_HIS.
        /// </summary>
        private bool DaNhapTruocDo(QRCodeInfo qr)
        {
            // Nguồn chính: MES ledger (khoá MaPhieu:SoPhieuTong). Hai kiểm tra cũ giữ lại bằng OR để phòng thủ
            // cho tem đã nhập trước khi có khoá tham chiếu trên sổ cái.
            return _importGuard.ExistsReceiptInLedger(BuildReceiveReferenceId(qr))
                || _phieuRepo.ExistsQrData(qr.RawQr)
                || _importGuard.ExistsImportedInHistory(qr.ItemCode, qr.RawQr);
        }

        /// <summary>
        /// Khoá chống trùng của 1 tem tổng = MaPhieu + ":" + SoPhieuTong (vd "A010000000059140:2").
        /// Chỉ MaPhieu hoặc chỉ SoPhieuTong là chưa đủ: 1 phiếu nhập có nhiều tem tổng (1, 2, ...).
        /// Thiếu 1 trong 2 → dùng nguyên văn QR.
        /// </summary>
        internal static string BuildReceiveReferenceId(QRCodeInfo qr)
        {
            string maPhieu = (qr.MaPhieu ?? string.Empty).Trim();
            string soPhieu = (qr.SoPhieuTong ?? string.Empty).Trim();
            if (maPhieu.Length > 0 && soPhieu.Length > 0)
                return maPhieu + ":" + soPhieu;
            return (qr.RawQr ?? string.Empty).Trim();
        }

        public ScanResult NhapTpVaoSlot(QRCodeInfo qr, int slotId, PhieuNhapInfo matchedPhieu = null)
        {
            DateTime ngayNhapThucTe = DateTime.Now;

            ScanResult check = KiemTraTruocKhiNhap(qr);
            if (!check.IsOK)
                return check;
            if (_stockMovement == null)
                return ScanResult.Fail("Chưa cấu hình IStockMovementService cho NhapKho.");
            if (slotId <= 0)
                return ScanResult.Fail("Slot đích không hợp lệ.");

            int capacity = _slotService.GetCapacity(slotId);
            if (capacity <= 0)
                return ScanResult.Fail("Slot đích chưa cấu hình sức chứa.");

            PhieuNhapInfo phieuLive = matchedPhieu;
            if (matchedPhieu != null && !string.IsNullOrWhiteSpace(matchedPhieu.Find))
            {
                phieuLive = _productionRepo.GetPhieuByFind(matchedPhieu.Find);
                if (phieuLive == null)
                    return ScanResult.Fail("Không còn tìm thấy phiếu sản xuất [" + matchedPhieu.Find + "]. Vui lòng tải lại danh sách và quét lại tem.");
                if (!string.Equals(phieuLive.LotNo, matchedPhieu.LotNo, StringComparison.OrdinalIgnoreCase))
                    return ScanResult.Fail("LOT của phiếu đã thay đổi (" + matchedPhieu.LotNo + " → " + phieuLive.LotNo + "). Dữ liệu trên màn hình đã cũ, vui lòng tải lại danh sách và quét lại tem.");
                if (!string.Equals(phieuLive.MaSP, qr.ItemCode, StringComparison.OrdinalIgnoreCase))
                    return ScanResult.Fail("Mã hàng của phiếu không khớp với tem quét (Phiếu: " + phieuLive.MaSP + " / Tem: " + qr.ItemCode + ").");
            }

            if (phieuLive == null)
                return ScanResult.Fail("LOT không tồn tại trong danh sách sản xuất MES. Không còn nhận thành phẩm từ nguồn Bravo/QR rời.");
            if (string.IsNullOrWhiteSpace(phieuLive.SiteCode) ||
                !_productionRepo.IsFinishedGoodsSlot(phieuLive.SiteCode, slotId))
                return ScanResult.Fail("Slot đích chưa được cấu hình AreaCode=FG cho Site của LOT. Hãy chọn Slot thành phẩm đã khai báo trong MES.");

            // Kho FG chuẩn (40/50/60/70) theo IFS default location của part; chưa có default thì giữ lựa chọn Slot FG của người dùng.
            string defaultFgMismatch = _productionRepo.CheckSlotMatchesDefaultFgLocation(phieuLive.SiteCode, qr.ItemCode, slotId);
            if (defaultFgMismatch != null)
                return ScanResult.Fail(defaultFgMismatch);

            string lotNo = phieuLive.LotNo;
            if (string.IsNullOrWhiteSpace(lotNo))
                return ScanResult.Fail("Không xác định được LOT.");

            // CA SẢN XUẤT (STOCKTP.CASX) = segment SHIFT của LOT theo layout (V1: ký tự thứ 12); '0' = hành chính.
            // Trước đây truyền "RawLotNo + SoPhieuTong" (chuỗi ~28 chữ số) → int.TryParse tràn → CASX luôn = 0.
            // Dự phòng: ca của phiếu SX (vNhapTP) nếu LOT không đọc được.
            int caSx;
            if (!LotContext.FromAmbient().TryGetShift(lotNo, out caSx))
                caSx = phieuLive != null ? phieuLive.CaSX : 0;
            string caseNo = caSx.ToString(System.Globalization.CultureInfo.InvariantCulture);

            NhapKhoItem nhapItem = new NhapKhoItem
            {
                Lot = lotNo,
                Part = qr.ItemCode,
                Name = phieuLive != null ? phieuLive.TenSP : qr.ItemCode,
                NgaySX = phieuLive != null ? phieuLive.NgaySX : qr.ImportDate,
                SlSanXuat = phieuLive != null ? phieuLive.SlSanXuat : qr.Quantity,
                SlNhap = qr.Quantity
            };

            bool reopenApproved = _reopenApprovedLots.Contains(lotNo);

            try
            {
                _uow.Begin();

                // Idempotency phải được kiểm tra lại trong transaction; pre-check ở UI
                // chỉ là feedback sớm và không chống được race condition.
                // Khoá theo QR trước để 2 máy quét cùng tem bị xếp hàng (SlotLot.QrData không có
                // unique index), rồi mới kiểm tra trùng.
                _importGuard.AcquireImportLock(qr.RawQr);
                _importGuard.AcquireLotImportLock(lotNo);
                if (DaNhapTruocDo(qr))
                {
                    _uow.Rollback();
                    _reopenApprovedLots.Remove(lotNo);
                    return ScanResult.Trung("Tem này đã được nhập kho trước đó!");
                }

                // Nếu người dùng đã xác nhận MỞ LẠI LOT, mutation chỉ xảy ra tại đây.
                // Vì vậy mọi lỗi phía sau đều rollback cả việc mở LOT.
                if (reopenApproved && phieuLive != null && phieuLive.KetThucLot)
                {
                    if (_stockTpRepo.ExistsStockTp(lotNo))
                    {
                        _stockTpStatus.MoLaiLot(lotNo, phieuLive.Find);
                        phieuLive.KetThucLot = false;
                    }
                }

                // Nếu MES thay đổi SLSX làm LOT đang LOCK phải mở lại,
                // mutation này cũng nằm trong cùng transaction với Receive/History.
                if (phieuLive != null && matchedPhieu != null && !string.IsNullOrWhiteSpace(matchedPhieu.Find))
                {
                    bool vuaMoLai = _stockTpStatus.DongBoSLSXVaMoLaiNeuThayDoi(
                        phieuLive.LotNo, phieuLive.Find, phieuLive.SlSanXuat);
                    if (vuaMoLai)
                        phieuLive.KetThucLot = false;
                }

                int qtyHienTai = _slotService.GetQuantityWithLock(slotId);
                int qtySauNhap = qtyHienTai + qr.Quantity;
                if (qtySauNhap > capacity)
                {
                    _uow.Rollback();
                    return ScanResult.Fail("Vượt sức chứa Slot (" + qtySauNhap + "/" + capacity + "). Chọn Slot khác.");
                }

                int slDaNhapTruoc = _stockTpRepo.ExistsStockTp(lotNo)
                    ? _stockTpRepo.GetSlDaNhap(lotNo)
                    : 0;
                int tongSlSauKhiNhap = slDaNhapTruoc + qr.Quantity;
                int slSanXuatThuc = phieuLive != null ? phieuLive.SlSanXuat : nhapItem.SlSanXuat;
                int status = slSanXuatThuc > 0 && tongSlSauKhiNhap >= slSanXuatThuc ? 1 : 0;

                var movement = _stockMovement.Receive(new StockMovementRequest
                {
                    // MOVE từ 30-WIP sang Slot FG (không còn PROD_RECEIPT thẳng vào FG): ton WIP duoc tru that, khop IFS.
                    MovementType = StockMovementRequest.Types.ReceiveFromWip,
                    TargetSlotId = slotId,
                    LotNo = lotNo,
                    ItemCode = qr.ItemCode,
                    ItemName = nhapItem.Name,
                    Model = phieuLive != null ? phieuLive.Model : null,
                    ProductionCase = caseNo,
                    ProductionDate = nhapItem.NgaySX,
                    ProductionQuantity = nhapItem.SlSanXuat,
                    Quantity = qr.Quantity,
                    ReceivingStatus = status,
                    TemCode = qr.MaPhieu,
                    QrData = qr.RawQr,
                    ReceivingNgaySX = qr.NgaySX,
                    ReceivingSoPhieuTong = qr.SoPhieuTong,
                    ReceivingMaPhieu = PhieuNoHelper.NewMaPhieuNhap(lotNo),
                    ReceivingParentSoPhieu = null,
                    ReferenceType = "NHAP_TP",
                    // Trùng khi CÙNG số phiếu tổng (1/2/...) VÀ CÙNG mã phiếu nhập; một phiếu có nhiều tem tổng.
                    ReferenceId = BuildReceiveReferenceId(qr),
                    TemCodeIsGroupKey = true,
                    OccurredAt = ngayNhapThucTe,
                    Reason = "NHAP_TP_VAO_SLOT"
                });

                if (!movement.Success)
                {
                    _uow.Rollback();
                    if (movement.Duplicate)
                        return ScanResult.Trung("Tem này đã được nhập kho trước đó (Phiếu " + qr.MaPhieu + ", số " + qr.SoPhieuTong + ").");
                    return ScanResult.Fail(movement.Message);
                }

                _historyRepo.SaveHistory(
                    "IMPORT", qr.ItemCode,
                    new LotInfo
                    {
                        LotNo = lotNo,
                        Quantity = qr.Quantity,
                        TemCode = qr.MaPhieu,
                        RawQr = qr.RawQr,
                        QRInfo = qr
                    },
                    fromSlotId: null,
                    toSlotId: slotId,
                    performedBy: null);

                _uow.Commit();
                _reopenApprovedLots.Remove(lotNo);
            }
            catch (Exception ex)
            {
                try { _uow.Rollback(); } catch { }
                return ScanResult.Fail("Lỗi nhập kho: " + ex.Message);
            }

            return ScanResult.OKNhapKho(
                qr,
                nhapItem,
                "Đã nhập LOT " + lotNo + " (SL: " + qr.Quantity + ") vào Slot " + slotId + ".");
        }

        public void MoLaiLot(string lot, string find = null)
        {
            if (string.IsNullOrWhiteSpace(lot))
                throw new ArgumentException("LOT không được rỗng.", nameof(lot));

            // Không UPDATE dbo.FVN_STOCKTP tại đây.
            // Đây chỉ là approval từ UI; mutation thật nằm trong NhapTpVaoSlot().
            _reopenApprovedLots.Add(lot.Trim());
        }

        public bool KiemTraKhopTonKho(string lotNo, out int slActive, out int slConLaiStockTp)
        {
            slActive = _phieuRepo.GetTongSlActiveTheoLot(lotNo);
            slConLaiStockTp = _stockTpRepo.GetSlConLai(lotNo);
            return slActive == slConLaiStockTp;
        }

        public List<PhieuNhapInfo> GetPhieuDangSanXuat(int soNgayGanDay = 30)
        {
            return _productionRepo.GetPhieuDangSanXuat(soNgayGanDay);
        }

        public List<PhieuNhapInfo> GetPhieuChoNhap()
        {
            return _productionRepo.GetPhieuChoNhap();
        }

        public PhieuNhapInfo GetPhieuByFind(string find)
        {
            if (string.IsNullOrWhiteSpace(find)) return null;
            return _productionRepo.GetPhieuByFind(find);
        }

        public PhieuNhapInfo TimPhieuTheoLotQR(string rawLotNoSL, string maHang)
        {
            return _productionRepo.TimPhieuTheoLotQR(rawLotNoSL, maHang);
        }
    }
}