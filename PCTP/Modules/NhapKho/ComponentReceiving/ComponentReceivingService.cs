using System;
using PCTP.Shared.Labels;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.NhapKho.ComponentReceiving
{
    public sealed class ComponentReceivingService : IComponentReceivingService
    {
        private readonly IComponentReceivingRepository _repository;

        public ComponentReceivingService(IComponentReceivingRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public ComponentReceiptResult Receive(ComponentReceiptRequest request)
        {
            if (request != null)
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.COMPONENT_RECEIPT", "CONFIRM", "SITE", request.SiteCode, request.SiteCode);
            if (request == null) throw new ArgumentNullException(nameof(request));
            request.ReceivedBy = AuthorizationGuard.ActorCode;
            request.SiteCode = (request.SiteCode ?? string.Empty).Trim().ToUpperInvariant();
            request.ReceiptNo = (request.ReceiptNo ?? string.Empty).Trim();
            request.QrPayload = (request.QrPayload ?? string.Empty).Trim();
            request.ReceivedBy = (request.ReceivedBy ?? string.Empty).Trim();
            request.IdempotencyKey = (request.IdempotencyKey ?? string.Empty).Trim();

            if (request.SiteCode.Length == 0) throw new ArgumentException("Chưa nhập Site.");
            if (request.ReceiptNo.Length == 0) throw new ArgumentException("Chưa nhập số phiếu nhận.");
            string qrLot, qrError; int qrTem;
            if (!ComponentLabelQr.TryParse(request.QrPayload, true, out qrLot, out qrTem, out qrError))
                throw new ArgumentException(qrError);
            if (request.Quantity <= 0) throw new ArgumentException("Số lượng nhận phải lớn hơn 0.");
            if (request.TargetSlotId <= 0) throw new ArgumentException("Slot đích không hợp lệ.");
            if (request.ReceivedBy.Length == 0) throw new ArgumentException("Chưa nhập người nhận.");
            if (request.IdempotencyKey.Length == 0) throw new ArgumentException("Thiếu khóa chống ghi nhận trùng.");

            if (string.IsNullOrWhiteSpace(request.LabelTemplateCode))
                request.LabelTemplateCode = "COMPONENT_CARTON";
            if (string.IsNullOrWhiteSpace(request.LabelTemplateVersion))
                request.LabelTemplateVersion = LabelLayoutStore.GetVersion(request.LabelTemplateCode);

            ComponentReceiptResult result = _repository.Post(request);
            if (result == null || result.ReceivedHandlingUnitId <= 0 || string.IsNullOrWhiteSpace(result.ReceivedHandlingUnitQr) || !string.Equals(result.ReceivedHandlingUnitLifecycleState, "IN_STOCK", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Phiếu nhận đã ghi sổ nhưng thiếu định danh HU/QR nhận thực tế.");
            return result;
        }
    }
}