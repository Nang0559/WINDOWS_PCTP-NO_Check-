using System;
using System.Data;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.CustomerOrderPart
{
    /// <summary>Lớp RBAC mỏng trên repository; mọi thao tác ghi kiểm tra cả action và phạm vi SITE.</summary>
    public sealed class CustomerOrderPartService
    {
        public const string RuleFn = "MES.CORQ_RULE";
        public const string QueueFn = "MES.CORQ_QUEUE";
        public const string IssueFn = "MES.CORQ_ISSUE";
        public const string OutboxFn = "MES.CORQ_IFS_OUTBOX";
        public const string ReceiveFn = "MES.CORQ_RECEIVE";
        public const string ReturnFn = "MES.CORQ_RETURN";

        private readonly CustomerOrderPartRepository _repo;
        public CustomerOrderPartService() : this(new CustomerOrderPartRepository()) { }
        public CustomerOrderPartService(CustomerOrderPartRepository repo) { _repo = repo; }

        private static void View(string fn, string site) { AuthorizationGuard.DemandScope(fn, "SITE", site, site); }
        private static void Act(string fn, string action, string site) { AuthorizationGuard.DemandActionAndScope(fn, action, "SITE", site, site); }

        /// <summary>Kiểm tra quyền xem + phạm vi SITE mà không chạm CSDL (dùng khi mở form).</summary>
        public void DemandView(string functionCode, string site) { View(functionCode, site); }

        public DataTable ListFgSlots(string site) { View(RuleFn, site); return _repo.ListFgSlots(site); }
        public DataTable ListRules(string site, string customer, string part) { View(RuleFn, site); return _repo.ListRules(site, customer, part); }
        public DataTable SaveRule(string site, string customer, string part, int slotId, bool active)
        {
            Act(RuleFn, "EDIT", site);
            return _repo.SaveRule(site, customer, part, slotId, active, AuthorizationGuard.ActorCode);
        }

        /// <summary>Đánh dấu mã sản xuất của khách là giao thẳng từ tồn FG (không xuất 20-PART) hoặc bỏ đánh dấu.</summary>
        public DataTable SaveSourcePolicy(string site, string customer, string part, bool active)
        {
            Act(RuleFn, "EDIT", site);
            return _repo.SaveSourcePolicy(site, customer, part, active, AuthorizationGuard.ActorCode);
        }

        public DataTable ListQueue(string site, string status, string customer, string part) { View(QueueFn, site); return _repo.ListQueue(site, status, customer, part, CustomerOrderPartSettings.IfsOutboxEnabled); }
        public DataTable ListReconciliation(string site) { View(QueueFn, site); return _repo.ListReconciliation(site); }
        public DataTable Cancel(string site, long requestId, string reason)
        {
            Act(QueueFn, "EDIT", site);
            return _repo.Cancel(requestId, AuthorizationGuard.ActorCode, reason);
        }

        public DataTable GetScannedLot(string site, string lotNo) { View(IssueFn, site); return _repo.GetScannedLot(site, lotNo); }
        public DataTable ResolveScannedHandlingUnit(string site, string qrPayload)
        { View(IssueFn, site); return _repo.ResolveScannedHandlingUnit(site, qrPayload); }
        public DataTable ResolveHandlingUnitLotNos(string site, string qrPayload)
        { View(ReceiveFn, site); return _repo.ResolveHandlingUnitLotNos(site, qrPayload); }
        public void IssueBatch(string site, long requestId, string linesJson)
        {
            Act(IssueFn, "CONFIRM", site);
            _repo.IssueBatch(requestId, linesJson, AuthorizationGuard.ActorCode);
        }
        public DataTable Issue(string site, long requestId, long lotId, int fromSlotId, decimal qty, string key)
        {
            Act(IssueFn, "CONFIRM", site);
            return _repo.Issue(requestId, lotId, fromSlotId, qty, key, AuthorizationGuard.ActorCode);
        }

        public DataTable ListReceiveWorklist(string site) { View(ReceiveFn, site); return _repo.ListReceiveWorklist(site); }
        public DataTable Receive(string site, long issueLineId, decimal qty, string key, string note)
        {
            Act(ReceiveFn, "CONFIRM", site);
            return _repo.Receive(issueLineId, qty, key, AuthorizationGuard.ActorCode, note);
        }
        public DataTable Return(string site, long issueLineId, decimal qty, string reason, string key, string note)
        {
            Act(ReturnFn, "CONFIRM", site);
            return _repo.Return(issueLineId, qty, reason, key, AuthorizationGuard.ActorCode, note);
        }

        public DataTable ListOutbox(string site, string status) { View(OutboxFn, site); return _repo.ListOutbox(site, status); }
        public DataTable RequeueOutbox(string site, long outboxId)
        {
            if (!CustomerOrderPartSettings.IfsOutboxEnabled)
                throw new InvalidOperationException("Đồng bộ IFS đang tắt (IFS_OUTBOX_ENABLED=false).");
            Act(OutboxFn, "EDIT", site);
            return _repo.RequeueOutbox(outboxId, AuthorizationGuard.ActorCode);
        }
    }
}
