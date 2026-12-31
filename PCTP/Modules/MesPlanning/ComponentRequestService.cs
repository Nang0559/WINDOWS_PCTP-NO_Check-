using System;
using System.Data;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning
{
    public interface IComponentRequestService
    {
        /// <summary>Tạo phiếu yêu cầu cho phần linh kiện còn thiếu của một dòng kế hoạch. Trả về RequestNo / số dòng / tổng số lượng.</summary>
        DataTable Create(string siteCode, long productionPlanLineId, DateTime? neededAtLocal, string note);
        DataTable List(string siteCode, string status);
        DataTable GetLines(string siteCode, long componentRequestId);
        DataTable GetOpenRequestedByPlanLine(string siteCode, long productionPlanLineId);
        DataTable OpenReview(string siteCode, long productionPlanLineId, DateTime? neededAtLocal, string note);
        void SetReviewLine(string siteCode, long reviewLineId, decimal approvedQty, string reason);
        DataTable SubmitReview(string siteCode, long reviewId, DateTime? neededAtLocal, string note);
        void Cancel(string siteCode, long componentRequestId, string reason);
        /// <summary>Phân loại lại nhu cầu linh kiện đã sinh của một dòng kế hoạch (BUY -> MAKE theo Accounting Group). apply=false: xem trước.</summary>
        DataTable ReclassifyDemand(string siteCode, long productionPlanLineId, bool apply);
        DataTable GetNoTrackLines(string siteCode, long productionPlanLineId);
        DataTable ApplyNoTrack(string siteCode, long productionPlanLineId);
    }

    public sealed class ComponentRequestService : IComponentRequestService
    {
        private const string Function = "MES.COMPONENT_DEMAND";
        private readonly IComponentRequestRepository _repository;

        public ComponentRequestService(IComponentRequestRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        [Obsolete("Direct request creation is disabled. Use OpenReview / SubmitReview.")]
        public DataTable Create(string siteCode, long productionPlanLineId, DateTime? neededAtLocal, string note)
        {
            throw new InvalidOperationException("Không được tạo ComponentRequest trực tiếp. Điều hành sản xuất phải rà soát, điều chỉnh và xác nhận trước khi gửi kho.");
        }

        public DataTable List(string siteCode, string status)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandScope(Function, "SITE", siteCode, siteCode);
            return _repository.List(siteCode, status);
        }

        public DataTable GetLines(string siteCode, long componentRequestId)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandScope(Function, "SITE", siteCode, siteCode);
            if (componentRequestId <= 0) throw new ArgumentException("ComponentRequestId không hợp lệ.");
            return _repository.GetLines(siteCode, componentRequestId);
        }

        public DataTable GetOpenRequestedByPlanLine(string siteCode, long productionPlanLineId)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandScope(Function, "SITE", siteCode, siteCode);
            return _repository.GetOpenRequestedByPlanLine(siteCode, productionPlanLineId);
        }

        public DataTable OpenReview(string siteCode, long productionPlanLineId, DateTime? neededAtLocal, string note)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", siteCode, siteCode);
            if (productionPlanLineId <= 0) throw new ArgumentException("ProductionPlanLineId không hợp lệ.");
            if (_repository.IsManualPlanLine(siteCode,productionPlanLineId)) throw new InvalidOperationException("Không thể mở request linh kiện cho kế hoạch MANUAL: demand snapshot chưa có tồn/LOT/HU và chưa hỗ trợ xuất WIP.");
            string actor = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Thiếu người thao tác.");
            DateTime? neededUtc = neededAtLocal.HasValue ? (DateTime?)neededAtLocal.Value.ToUniversalTime() : null;
            return _repository.OpenReview(siteCode, productionPlanLineId, actor.Trim(), neededUtc, note);
        }

        public void SetReviewLine(string siteCode, long reviewLineId, decimal approvedQty, string reason)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", siteCode, siteCode);
            if (reviewLineId <= 0 || approvedQty < 0) throw new ArgumentException("Dòng rà soát hoặc số lượng duyệt không hợp lệ.");
            string actor = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Thiếu người thao tác.");
            _repository.SetReviewLine(siteCode, reviewLineId, approvedQty, reason, actor.Trim());
        }

        public DataTable SubmitReview(string siteCode, long reviewId, DateTime? neededAtLocal, string note)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", siteCode, siteCode);
            if (reviewId <= 0) throw new ArgumentException("ReviewId không hợp lệ.");
            string actor = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Thiếu người thao tác.");
            DateTime? neededUtc = neededAtLocal.HasValue ? (DateTime?)neededAtLocal.Value.ToUniversalTime() : null;
            return _repository.SubmitReview(siteCode, reviewId, actor.Trim(), neededUtc, note);
        }

        public void Cancel(string siteCode, long componentRequestId, string reason)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", siteCode, siteCode);
            if (componentRequestId <= 0) throw new ArgumentException("ComponentRequestId không hợp lệ.");
            if (string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("Nhập lý do hủy yêu cầu.");
            _repository.Cancel(siteCode, componentRequestId, AuthorizationGuard.ActorCode, reason.Trim());
        }

        public DataTable ReclassifyDemand(string siteCode, long productionPlanLineId, bool apply)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", siteCode, siteCode);
            if (productionPlanLineId <= 0) throw new ArgumentException("ProductionPlanLineId không hợp lệ.");
            if (_repository.IsManualPlanLine(siteCode,productionPlanLineId)) throw new InvalidOperationException("Không thể phân loại lại demand MANUAL qua luồng IFS; dùng demand snapshot BOM MANUAL chỉ đọc.");
            string actor = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Thiếu người thao tác.");
            return _repository.ReclassifyDemand(productionPlanLineId, actor.Trim(), apply);
        }

        public DataTable GetNoTrackLines(string siteCode, long productionPlanLineId)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandScope(Function, "SITE", siteCode, siteCode);
            return _repository.SyncNoTrack(siteCode, productionPlanLineId, AuthorizationGuard.ActorCode ?? "VIEW", false);
        }

        public DataTable ApplyNoTrack(string siteCode, long productionPlanLineId)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", siteCode, siteCode);
            string actor = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Thiếu người thao tác.");
            return _repository.SyncNoTrack(siteCode, productionPlanLineId, actor.Trim(), true);
        }

        private static string Site(string siteCode)
        {
            siteCode = (siteCode ?? string.Empty).Trim();
            if (siteCode.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            return siteCode;
        }
    }

    public static class MesComponentRequestComposition
    {
        public static IComponentRequestService Create()
        {
            return new ComponentRequestService(new ComponentRequestRepository());
        }
    }
}
