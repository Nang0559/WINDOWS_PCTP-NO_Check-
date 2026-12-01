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

        /// <summary>Execute a pre-built canonical MES delivery command.</summary>
        public DeliveryStockCommandResult ConfirmMesDeliveryStock(DeliveryStockCommand command)
        {
            if (_deliveryCommandHandler == null)
                throw new InvalidOperationException("Canonical MES delivery command handler is not configured.");
            if (command == null) throw new ArgumentNullException(nameof(command));
            return _deliveryCommandHandler.Execute(command);
        }

        public DeliveryStockCommandResult ConfirmMesDeliveryStock(string customerNo, string deliveryKind, string qrStream, string performedBy)
        {
            if (_stockMovement == null)
                throw new InvalidOperationException("Thiếu IStockMovementService để xác định SiteCode và kiểm tra phạm vi giao hàng.");
            var session = AuthorizationGuard.DemandActionAndScope(
                "SHIPPING.DISPATCH", "CONFIRM", "SITE", _stockMovement.SiteCode, _stockMovement.SiteCode);
            if (!string.Equals(performedBy, session.ActorCode, StringComparison.OrdinalIgnoreCase))
                throw new UnauthorizedAccessException("Người thực hiện trong lệnh giao hàng không khớp tài khoản đang đăng nhập.");
            return _phieuRepo.ConfirmStockMes(deliveryKind, customerNo, qrStream, session.ActorCode);
        }

        public void CapNhapKho(string gioGiaoFcc, string nhaMay, string gioMa, bool isSP, bool isGiaoDb = false)
        {
            if (_stockMovement == null)
                throw new InvalidOperationException("Thiếu IStockMovementService để xác định SiteCode và kiểm tra phạm vi giao hàng.");

            bool useGiaoDbTables = isGiaoDb && _cfg.Delivery.CoConfigGiaoDB;
            if (useGiaoDbTables) isSP = false;

            string deliveryKind = useGiaoDbTables ? "DB" : (isSP ? "SP" : "NORMAL");
            string qrStream = useGiaoDbTables ? "DB" : "MAIN";
            var session = AuthorizationGuard.DemandActionAndScope(
                "SHIPPING.DISPATCH", "CONFIRM", "SITE", _stockMovement.SiteCode, _stockMovement.SiteCode);

            // The production delivery path is MES-only. Legacy Usp_Qrcode_Update_Stock*,
            // CapNhapKhoHTN and old STOCKTP deduction procedures are not fallback engines.
            string engine = (System.Configuration.ConfigurationManager.AppSettings["PctpDeliveryConfirmEngine"] ?? "SP").Trim();
            if (string.IsNullOrWhiteSpace(engine)) engine = "SP";
            if (!string.Equals(engine, "SP", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Legacy delivery stock engine is disabled. Apply migrations 118/119 and set PctpDeliveryConfirmEngine=SP.");

            DeliveryStockCommandResult result = _phieuRepo.ConfirmStockMes(
                deliveryKind, _cfg.CustomerNo, qrStream, session.ActorCode);
            if (result == null || !result.Success)
                throw new InvalidOperationException(result == null
                    ? "MES delivery confirmation returned no result."
                    : (result.Message ?? "MES delivery confirmation was rejected."));

            _bus.Publish(new KhoUpdatedEvent(result.CommittedQuantity, new DataTable()));
        }

    }
}
