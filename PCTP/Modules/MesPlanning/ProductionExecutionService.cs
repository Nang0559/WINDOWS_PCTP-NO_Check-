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

            // Production may create/start its order while the warehouse is still picking.
            // Refresh the net requirement through the request procedure itself; the cached
            // demand row may be stale after WIP consumption.
            var requests = MesComponentRequestComposition.Create();
            string siteCode = _repository.GetPlanLineSiteCode(planLineId);
            DataTable openRequests = requests.GetOpenRequestedByPlanLine(siteCode, planLineId);
            if (openRequests == null || openRequests.Rows.Count == 0)
            {
                try
                {
                    requests.Create(
                        siteCode,
                        planLineId,
                        null,
                        "Tự động phát sinh khi sản xuất tạo lệnh từ kế hoạch FIRM.");
                }
                catch (SqlException ex)
                {
                    // 54113 means the refreshed WIP balance already covers the demand.
                    // It is not a reason to block creation of the production order.
                    if (ex.Number != 54113) throw;
                }
            }

            return _repository.CreateOrder(planLineId, orderNo.Trim(), actor.Trim());
        }

        public DataTable CreateComponentRequestForOrder(long orderId, string note)
        {
            if (orderId <= 0) throw new ArgumentException("ProductionOrderId không hợp lệ.");
            string site = _repository.GetOrderSiteCode(orderId);
            string department = _repository.GetOrderDepartmentCode(orderId);
            DemandProductionScope("CREATE", site, department);
            long planLineId = _repository.GetOrderPlanLineId(orderId);
            if (planLineId <= 0)
                throw new InvalidOperationException("Lệnh sản xuất chưa liên kết với dòng kế hoạch FIRM.");
            var requests = MesComponentRequestComposition.Create();
            // SQL recalculates net shortage against current WIP and subtracts all open requests.
            // It creates a new top-up request only when the current shortage exceeds what is already open.
            return requests.Create(site, planLineId, null,
                string.IsNullOrWhiteSpace(note) ? "Sản xuất yêu cầu cấp/cấp bù linh kiện." : note.Trim());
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
            if (!qr.StartsWith("FVN-HU:", StringComparison.OrdinalIgnoreCase) || qr.Length > 120)
                throw new ArgumentException("Sản xuất phải quét QR định danh thùng FVN-HU để ghi nhận tiêu hao theo từng thùng.");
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
            if (token.StartsWith("FVN2|", StringComparison.OrdinalIgnoreCase))
            {
                var parts = token.Split('|');
                if (parts.Length != 4 || !parts[1].StartsWith("L", StringComparison.OrdinalIgnoreCase))
                    throw new ArgumentException("QR tem MES không đúng định dạng FVN2|LabelCode|LOT|OperationNo.");
                token = parts[1];
                if (!string.Equals(parts[3], operationNo.Trim(), StringComparison.OrdinalIgnoreCase))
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
            if (token.StartsWith("FVN2|", StringComparison.OrdinalIgnoreCase))
            {
                var parts = token.Split('|');
                if (parts.Length != 4 || !parts[1].StartsWith("L", StringComparison.OrdinalIgnoreCase))
                    throw new ArgumentException("QR tem MES không đúng định dạng FVN2|LabelCode|LOT|OperationNo.");
                token = parts[1];
            }
            DemandProductionScope("CANCEL", _repository.GetLabelSiteCode(token), _repository.GetLabelDepartmentCode(token));
            return _repository.VoidLabel(token, actor.Trim(), reason.Trim());
        }

    }
}
