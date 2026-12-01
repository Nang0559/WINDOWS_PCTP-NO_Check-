using PCTP.Domain.Entities;
using PCTP.Domain.Events;
using PCTP.Domain.Interfaces;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;
using PCTP.Shared.Models;
using PCTP.Infrastructure.Security;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using System;
using System.Collections.Generic;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public class PhieuKhoService : IPhieuKhoService
    {
        private readonly IPhieuRepository _phieuRepo;
        private readonly IEventBus _bus;
        private readonly CustomerConfig _cfg;
        private readonly IStockMovementService _stockMovement;
        private readonly IDeliveryStockCommandHandler _deliveryCommandHandler;
        private readonly FvnDeliveryStockCommandFactory _deliveryCommandFactory;

        public PhieuKhoService(IPhieuRepository phieuRepo, IEventBus bus, CustomerConfig cfg, IStockMovementService stockMovement = null, IDeliveryStockCommandHandler deliveryCommandHandler = null, FvnDeliveryStockCommandFactory deliveryCommandFactory = null)
        {
            _phieuRepo = phieuRepo ?? throw new ArgumentNullException(nameof(phieuRepo));
            _bus = bus ?? throw new ArgumentNullException(nameof(bus));
            _cfg = cfg ?? throw new ArgumentNullException(nameof(cfg));
            _stockMovement = stockMovement;
            _deliveryCommandHandler = deliveryCommandHandler;
            _deliveryCommandFactory = deliveryCommandFactory;
        }

        /// <summary>Confirm a pre-built canonical MES delivery command; legacy CapNhapKho remains unchanged.</summary>
        public DeliveryStockCommandResult ConfirmMesDeliveryStock(DeliveryStockCommand command)
        {
            if (_deliveryCommandHandler == null)
                throw new InvalidOperationException("Canonical MES delivery command handler is not configured.");
            if (command == null) throw new ArgumentNullException(nameof(command));
            return _deliveryCommandHandler.Execute(command);
        }

        public DeliveryStockCommandResult ConfirmMesDeliveryStock(string customerNo, string deliveryKind, string qrStream, string performedBy)
        {
            // Production default is the MES SQL command (migration 119). Do not silently fall back to legacy stock procedures.
            string engine = (System.Configuration.ConfigurationManager.AppSettings["PctpDeliveryConfirmEngine"] ?? "SP").Trim();
            if (string.IsNullOrWhiteSpace(engine)) engine = "SP";
            if (!string.Equals(engine, "SP", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Legacy/C# delivery stock engine is disabled. Set PctpDeliveryConfirmEngine=SP and apply migrations 118/119.");
            if (string.Equals(engine, "SP", StringComparison.OrdinalIgnoreCase))
            {
                if (_stockMovement == null)
                    throw new InvalidOperationException("Thiếu IStockMovementService để xác định SiteCode và kiểm tra phạm vi giao hàng.");
                var session = AuthorizationGuard.DemandActionAndScope("SHIPPING.DISPATCH", "CONFIRM",
                    "SITE", _stockMovement.SiteCode, _stockMovement.SiteCode);
                if (!string.Equals(performedBy, session.ActorCode, StringComparison.OrdinalIgnoreCase))
                    throw new UnauthorizedAccessException("Người thực hiện trong lệnh giao hàng không khớp tài khoản đang đăng nhập.");
                return _phieuRepo.ConfirmStockMes(deliveryKind, customerNo, qrStream, performedBy);
            }
            if (_deliveryCommandFactory == null || _deliveryCommandHandler == null)
                throw new InvalidOperationException("Canonical MES delivery command factory/handler is not configured.");
            DeliveryStockCommand command = _deliveryCommandFactory.Build(customerNo, deliveryKind, qrStream, performedBy);
            return _deliveryCommandHandler.Execute(command);
        }

        public void CapNhapKho(string gioGiaoFcc, string nhaMay, string gioMa, bool isSP, bool isGiaoDb = false)
        {
            if (_stockMovement == null)
                throw new InvalidOperationException("Thiếu IStockMovementService để xác định SiteCode và kiểm tra phạm vi giao hàng.");
            AuthorizationGuard.DemandActionAndScope("SHIPPING.DISPATCH", "CONFIRM",
                "SITE", _stockMovement.SiteCode, _stockMovement.SiteCode);
            // Giao DB có bộ bảng riêng (TMPPHIEUGIAOHANGDB + DOCQRCODE_DB) và đi nhánh
            // MP (không phải SP). Không có config Giao DB -> giữ nguyên bảng MP/SP.
            bool useGiaoDbTables = isGiaoDb && _cfg.Delivery.CoConfigGiaoDB;
            if (useGiaoDbTables) isSP = false;

            // Explicit MES cutover switch. When enabled, the legacy CapNhapKho/CapNhapKhoHTN/
            // CapNhapKhoSP stored-procedure path is not reached; migration 119 owns the atomic
            // stock/LOT/QR/ledger confirmation. Its preflight is authoritative and fail-closed.
            string mesEngine = (System.Configuration.ConfigurationManager.AppSettings["PctpDeliveryConfirmEngine"] ?? "SP").Trim();
            if (string.IsNullOrWhiteSpace(mesEngine)) mesEngine = "SP";
            if (!string.Equals(mesEngine, "SP", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Legacy delivery stock engine is disabled. Apply migrations 118/119 and use PctpDeliveryConfirmEngine=SP.");

            {
                string deliveryKind = useGiaoDbTables ? "DB" : (isSP ? "SP" : "NORMAL");
                string qrStream = useGiaoDbTables ? "DB" : "MAIN";
                var session = AuthorizationGuard.DemandActionAndScope(
                    "SHIPPING.DISPATCH", "CONFIRM", "SITE", _stockMovement.SiteCode, _stockMovement.SiteCode);
                var result = _phieuRepo.ConfirmStockMes(deliveryKind, _cfg.CustomerNo, qrStream, session.ActorCode);
                if (result == null || !result.Success)
                    throw new InvalidOperationException(result == null
                        ? "MES delivery confirmation returned no result."
                        : (result.Message ?? "MES delivery confirmation was rejected."));
                _bus.Publish(new KhoUpdatedEvent(result.CommittedQuantity, new DataTable()));
                return;
            }

            string tmpTable = _cfg.Delivery.GetTmpTable(isSP, useGiaoDbTables);
            string docQrTable = _cfg.Delivery.GetDocQRTable(isSP, useGiaoDbTables);

            // PHASE 1: FIFO is a hard business gate. Nothing that can update stock
            // is allowed to execute before this phase has completed successfully.
            List<FifoViolation> fifoViolations =
                _phieuRepo.EvaluateFifoViolations(tmpTable, docQrTable)
                ?? new List<FifoViolation>();

            if (fifoViolations.Count > 0)
            {
                // Publish() is asynchronous. FIFO confirmation is a blocking gate,
                // therefore the confirmation event MUST be synchronous here.
                var confirmation = new FifoReleaseConfirmationRequestedEvent(fifoViolations);
                _bus.PublishSynchronous(confirmation);

                // Fail closed: Cancel, missing UI handler, or incomplete confirmation
                // means NO stock validation and NO stock update.
                if (!confirmation.IsCompleted || !confirmation.WaitForDecision())
                    return;

                // Release only the exact STT values returned by FIFO evaluation.
                // This clears the invalid QR rows from the current CNK candidate set.
                _phieuRepo.ReleaseFifoViolations(tmpTable, docQrTable, fifoViolations);

                // PHASE 2: rebuild the candidate set after release.
                // This is intentionally re-evaluated immediately before stock update.
                // If any FIFO violation remains, fail closed and DO NOT call the stock SP.
                List<FifoViolation> remainingViolations =
                    _phieuRepo.EvaluateFifoViolations(tmpTable, docQrTable)
                    ?? new List<FifoViolation>();

                if (remainingViolations.Count > 0)
                    return;
            }

            // PHASE 3: only now is stock update allowed.
            // Usp_Qrcode_Update_Stock2405 (inside CapNhapKho/CapNhapKhoHTN)
            // is therefore downstream of the FIFO gate.
            int soLot;
            DataTable errors;

            if (isSP)
            {
                // SP chỉ cập nhật kho cho các dòng ĐÃ có LOT (đã thống kê QR). Dòng chưa
                // có LOT bị proc bỏ qua, không tự gán LOT FIFO và không ghi đè LOT đã có.
                // Phần còn lại dùng chung pipeline QR/ledger/TMP và SlotLot movement service.
                soLot = _phieuRepo.CapNhapKhoSP(gioGiaoFcc, nhaMay, tmpTable, docQrTable, out errors);
            }
            else if (_cfg.Delivery.LoadTuBangRieng && !_cfg.Delivery.CoGear)
            {
                soLot = _phieuRepo.CapNhapKhoHTN(nhaMay, tmpTable, docQrTable, out errors);
            }
            else
            {
                soLot = _phieuRepo.CapNhapKho(gioGiaoFcc, nhaMay, tmpTable, docQrTable, out errors);
            }

            // Giao DB: đơn nguồn là FVN_Purchase_Order_DB_CT (STATUS='NG' = chưa giao). Dòng vừa giao phải được
            // ghi 'OK' + LOT về đó, nếu không lần Upload/nạp lại sau sẽ dựng lại nó thành NG, LOT trống.
            if (useGiaoDbTables)
            {
                try { _phieuRepo.DongBoDaGiaoVaoDonGiaoDB(tmpTable); }
                catch (Exception ex)
                {
                    throw new InvalidOperationException(
                        "Đã cập nhật kho nhưng chưa ghi được trạng thái đã giao vào đơn Giao DB: " + ex.Message, ex);
                }
            }

            _bus.Publish(new KhoUpdatedEvent(soLot, errors));
        }
    }
}
