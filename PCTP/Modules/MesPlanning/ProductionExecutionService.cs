using System;
using PCTP.Infrastructure.Security;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.MesPlanning
{
    public sealed class ProductionExecutionService : IProductionExecutionService
    {
        private readonly IProductionExecutionRepository _repository;

        private static void DemandProductionScope(string actionCode, string siteCode, string departmentCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode))
                throw new UnauthorizedAccessException("Không xác định được SiteCode của đối tượng MES.");
            AuthorizationGuard.DemandActionAndScope("MES.PRODUCTION_EXECUTION", actionCode, "SITE", siteCode, siteCode);
            if (!string.Equals(actionCode, "VIEW", StringComparison.OrdinalIgnoreCase))
            {
                if (string.IsNullOrWhiteSpace(departmentCode))
                    throw new UnauthorizedAccessException("Không xác định được bộ phận sở hữu đối tượng sản xuất.");
                AuthorizationGuard.DemandActionAndScope("MES.PRODUCTION_EXECUTION", actionCode,
                    "DEPARTMENT", departmentCode, siteCode);
            }
        }

        public ProductionExecutionService(IProductionExecutionRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public DataTable GetRoutingSteps(long productionLotId)
        {
            DemandProductionScope("VIEW", _repository.GetLotSiteCode(productionLotId), null);
            if (productionLotId <= 0) throw new ArgumentException("ProductionLotId không hợp lệ.");
            return _repository.GetRoutingSteps(productionLotId);
        }

        public DataTable GetOrderMaterials(long orderId)
        {
            DemandProductionScope("VIEW", _repository.GetOrderSiteCode(orderId), null);
            if (orderId <= 0) throw new ArgumentException("ProductionOrderId không hợp lệ.");
            return _repository.GetOrderMaterials(orderId);
        }

        public DataTable CreateOrder(long planLineId, string orderNo, string actor)
        {
            actor = AuthorizationGuard.ActorCode;
            DemandProductionScope("CREATE", _repository.GetPlanLineSiteCode(planLineId), _repository.GetPlanLineDepartmentCode(planLineId));
            if (planLineId <= 0 || string.IsNullOrWhiteSpace(orderNo) || string.IsNullOrWhiteSpace(actor))
                throw new ArgumentException("PlanLine, OrderNo và người tạo là bắt buộc.");
            if (!string.Equals(_repository.GetPlanLineStatus(planLineId), "FIRM", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Chỉ được tạo lệnh sản xuất từ dòng kế hoạch đã chuyển FIRM.");
            decimal? outstanding = _repository.GetPlanLineOutstandingComponentQty(planLineId);
            if (!outstanding.HasValue)
                throw new InvalidOperationException("Kế hoạch chưa có nhu cầu linh kiện được sinh từ BOM.");

            // FIRM creates Demand only. Request creation is deliberately gated by production review.

            return _repository.CreateOrder(planLineId, orderNo.Trim(), actor.Trim());
        }

        public DataTable OpenComponentDemandReviewForOrder(long orderId, string note)
        {
            if (orderId <= 0) throw new ArgumentException("ProductionOrderId không hợp lệ.");
            string site = _repository.GetOrderSiteCode(orderId);
            string department = _repository.GetOrderDepartmentCode(orderId);
            DemandProductionScope("CREATE", site, department);
            long planLineId = _repository.GetOrderPlanLineId(orderId);
            if (planLineId <= 0)
                throw new InvalidOperationException("Lệnh sản xuất chưa liên kết với dòng kế hoạch FIRM.");
            var requests = MesComponentRequestComposition.Create();
            return requests.OpenReview(site, planLineId, null,
                string.IsNullOrWhiteSpace(note) ? "Điều hành sản xuất rà soát nhu cầu linh kiện." : note.Trim());
        }

        public DataTable CreateLot(long orderId, DateTime producedAtUtc, decimal goodQty,
            decimal ngQty, bool finished, string lotPurposeCode, string actor)
        {
            actor = AuthorizationGuard.ActorCode;
            DemandProductionScope("CREATE", _repository.GetOrderSiteCode(orderId), _repository.GetOrderDepartmentCode(orderId));
            if (orderId <= 0 || goodQty <= 0 || ngQty < 0 || string.IsNullOrWhiteSpace(actor))
                throw new ArgumentException("Thông tin tạo LOT sản xuất không hợp lệ.");
            if (lotPurposeCode != "1" && lotPurposeCode != "2" && lotPurposeCode != "3")
                throw new ArgumentException("LotPurposeCode phải là 1, 2 hoặc 3.", nameof(lotPurposeCode));
            return _repository.CreateLot(orderId, producedAtUtc, goodQty, ngQty, finished, lotPurposeCode, actor.Trim());
        }

        public DataTable CompleteOperation(long productionLotId, string operationNo, decimal inputQty,
            decimal goodQty, decimal ngQty, int? inputSlotId, int? outputSlotId, string actor)
        {
            actor = AuthorizationGuard.ActorCode;
            DemandProductionScope("CONFIRM", _repository.GetLotSiteCode(productionLotId), _repository.GetLotDepartmentCode(productionLotId));
            if (productionLotId <= 0 || string.IsNullOrWhiteSpace(operationNo) ||
                inputQty <= 0 || goodQty < 0 || ngQty < 0 || goodQty + ngQty > inputQty ||
                string.IsNullOrWhiteSpace(actor))
                throw new ArgumentException("Thông tin hoàn thành công đoạn không hợp lệ.");
            return _repository.CompleteOperation(productionLotId, operationNo.Trim(), inputQty,
                goodQty, ngQty, inputSlotId, outputSlotId, actor.Trim(), Guid.NewGuid().ToString("N"));
        }

        public DataTable GetLatestFinalOutputExecution(long productionLotId)
        {
            if (productionLotId <= 0) throw new ArgumentException("ProductionLotId không hợp lệ.");
            DemandProductionScope("VIEW", _repository.GetLotSiteCode(productionLotId), null);
            return _repository.GetLatestFinalOutputExecution(productionLotId);
        }

        public DataTable ListFinalOutputExecutions(long productionLotId)
        {
            if (productionLotId <= 0) throw new ArgumentException("ProductionLotId không hợp lệ.");
            DemandProductionScope("VIEW", _repository.GetLotSiteCode(productionLotId), null);
            return _repository.ListFinalOutputExecutions(productionLotId);
        }

        public DataTable GetOutputCustomerCandidates(long productionLotId)
        {
            if (productionLotId <= 0) throw new ArgumentException("ProductionLotId không hợp lệ.");
            DemandProductionScope("VIEW", _repository.GetLotSiteCode(productionLotId), null);
            return _repository.GetOutputCustomerCandidates(productionLotId);
        }

        public DataTable GetOutputDestinationCandidates(long productionLotId, string customerNo, string catalogNo)
        {
            if (productionLotId <= 0) throw new ArgumentException("ProductionLotId không hợp lệ.");
            DemandProductionScope("VIEW", _repository.GetLotSiteCode(productionLotId), null);
            return _repository.GetOutputDestinationCandidates(productionLotId,
                string.IsNullOrWhiteSpace(customerNo) ? null : customerNo.Trim(),
                string.IsNullOrWhiteSpace(catalogNo) ? null : catalogNo.Trim());
        }

        public DataTable SaveOutputDistribution(long operationExecutionId, string linesJson, string actor, string idempotencyKey)
        {
            actor = AuthorizationGuard.ActorCode;
            if (operationExecutionId <= 0) throw new ArgumentException("OperationExecutionId không hợp lệ.");
            if (string.IsNullOrWhiteSpace(linesJson)) throw new ArgumentException("Danh sách phân chia OK là bắt buộc.");
            if (string.IsNullOrWhiteSpace(idempotencyKey) || idempotencyKey.Length > 180)
                throw new ArgumentException("IdempotencyKey phân chia không hợp lệ.");
            long lotId = _repository.GetExecutionLotId(operationExecutionId);
            DemandProductionScope("CONFIRM", _repository.GetLotSiteCode(lotId), _repository.GetLotDepartmentCode(lotId));
            return _repository.SaveOutputDistribution(operationExecutionId, linesJson, actor.Trim(), idempotencyKey.Trim());
        }

        public DataTable ConsumeMaterialByQr(long orderMaterialId, long productionLotId, string qrRawValue,
            int fromSlotId, decimal quantity, string actor)
        {
            return ConsumeMaterialByQr(orderMaterialId, productionLotId, qrRawValue, fromSlotId,
                quantity, actor, Guid.NewGuid().ToString("N"));
        }

        public DataTable ConsumeMaterialByQr(long orderMaterialId, long productionLotId, string qrRawValue,
            int fromSlotId, decimal quantity, string actor, string idempotencyKey)
        {
            actor = AuthorizationGuard.ActorCode;
            DemandProductionScope("CONFIRM", _repository.GetLotSiteCode(productionLotId), _repository.GetLotDepartmentCode(productionLotId));
            string qr = (qrRawValue ?? string.Empty).Trim();
            if (orderMaterialId <= 0 || productionLotId <= 0 || fromSlotId <= 0 || quantity <= 0 ||
                string.IsNullOrWhiteSpace(actor))
                throw new ArgumentException("Thông tin tiêu hao thùng linh kiện không hợp lệ.");
            if (!WarehouseVoucherRules.IsHandlingUnitQr(qr))
                throw new ArgumentException("Sản xuất phải quét QR thùng (" + WarehouseVoucherRules.QrFormatHint + ") để ghi nhận tiêu hao theo từng thùng.");
            if (string.IsNullOrWhiteSpace(idempotencyKey) || idempotencyKey.Length > 180)
                throw new ArgumentException("IdempotencyKey tiêu hao không hợp lệ.");
            return _repository.ConsumeMaterialByQr(orderMaterialId, productionLotId, qr,
                fromSlotId, quantity, actor.Trim(), idempotencyKey.Trim());
        }

        public DataTable ConsumeMaterial(long orderMaterialId, long productionLotId, long materialLotId,
            int fromSlotId, decimal quantity, string actor)
        {
            throw new InvalidOperationException("Đã khóa tiêu hao theo LOT rời. Sản xuất phải quét QR thùng FVN-HU để ghi nhận chính xác tồn từng thùng.");
        }
        public DataTable PrepareLabels(long productionLotId, string operationNo, int targetQty, string actor)
        {
            actor = AuthorizationGuard.ActorCode;
            DemandProductionScope("CREATE", _repository.GetLotSiteCode(productionLotId), _repository.GetLotDepartmentCode(productionLotId));
            if (productionLotId <= 0 || string.IsNullOrWhiteSpace(operationNo) ||
                targetQty <= 0 || string.IsNullOrWhiteSpace(actor))
                throw new ArgumentException("LOT, công đoạn, số lượng tem và người thao tác là bắt buộc.");
            return _repository.PrepareLabels(productionLotId, operationNo.Trim(), targetQty, actor.Trim());
        }

        public DataTable PrintLabels(long productionLotId, string operationNo, string actor, bool isReprint)
        {
            actor = AuthorizationGuard.ActorCode;
            DemandProductionScope("PRINT", _repository.GetLotSiteCode(productionLotId), _repository.GetLotDepartmentCode(productionLotId));
            if (productionLotId <= 0 || string.IsNullOrWhiteSpace(operationNo) || string.IsNullOrWhiteSpace(actor))
                throw new ArgumentException("LOT, công đoạn và người in là bắt buộc.");
            return _repository.PrintLabels(productionLotId, operationNo.Trim(), actor.Trim(), isReprint);
        }

        public DataTable ApplyLabel(string labelCode, string operationNo, string actor)
        {
            actor = AuthorizationGuard.ActorCode;
            AuthorizationGuard.Demand("MES.PRODUCTION_EXECUTION", "CONFIRM");
            if (string.IsNullOrWhiteSpace(labelCode) || string.IsNullOrWhiteSpace(operationNo) ||
                string.IsNullOrWhiteSpace(actor))
                throw new ArgumentException("Mã tem, công đoạn và người thao tác là bắt buộc.");
            var token = labelCode.Trim();
            if (PCTP.Shared.QrKindRegistry.Classify(token) == PCTP.Shared.QrKind.PalletOrProcess)
            {
                string labelCodeFromQr, lotFromQr, operationFromQr;
                if (!PCTP.Shared.QrKindRegistry.TryParseProcessLabel(token, out labelCodeFromQr, out lotFromQr, out operationFromQr))
                    throw new ArgumentException("QR tem MES không đúng định dạng " + PCTP.Shared.QrKindRegistry.FormatHint(PCTP.Shared.QrKind.PalletOrProcess) + ".");
                token = labelCodeFromQr;
                if (!string.Equals(operationFromQr, operationNo.Trim(), StringComparison.OrdinalIgnoreCase))
                    throw new ArgumentException("QR tem thuộc công đoạn khác với công đoạn đang thao tác.");
            }
            DemandProductionScope("CONFIRM", _repository.GetLabelSiteCode(token), _repository.GetLabelDepartmentCode(token));
            return _repository.ApplyLabel(token, operationNo.Trim(), actor.Trim());
        }

        public DataTable VoidLabel(string labelCode, string actor, string reason)
        {
            actor = AuthorizationGuard.ActorCode;
            AuthorizationGuard.Demand("MES.PRODUCTION_EXECUTION", "CANCEL");
            if (string.IsNullOrWhiteSpace(labelCode) || string.IsNullOrWhiteSpace(actor) ||
                string.IsNullOrWhiteSpace(reason))
                throw new ArgumentException("Mã tem, người thao tác và lý do hủy là bắt buộc.");
            var token = labelCode.Trim();
            if (PCTP.Shared.QrKindRegistry.Classify(token) == PCTP.Shared.QrKind.PalletOrProcess)
            {
                string labelCodeFromQr, lotFromQr, operationFromQr;
                if (!PCTP.Shared.QrKindRegistry.TryParseProcessLabel(token, out labelCodeFromQr, out lotFromQr, out operationFromQr))
                    throw new ArgumentException("QR tem MES không đúng định dạng " + PCTP.Shared.QrKindRegistry.FormatHint(PCTP.Shared.QrKind.PalletOrProcess) + ".");
                token = labelCodeFromQr;
            }
            DemandProductionScope("CANCEL", _repository.GetLabelSiteCode(token), _repository.GetLabelDepartmentCode(token));
            return _repository.VoidLabel(token, actor.Trim(), reason.Trim());
        }

    }
}
