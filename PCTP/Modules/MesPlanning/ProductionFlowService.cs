using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Security;
using System.Xml;
using PCTP.Infrastructure.Security;
using PCTP.Security;
namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Read-only Control Tower boundary. It deliberately exposes no transition or posting methods.
    /// SQL receives only the effective department allow-list for this signed-in session.
    /// </summary>
    public sealed class ProductionFlowService : IProductionFlowService
    {
        private readonly IProductionFlowRepository _repository;
        public ProductionFlowService(IProductionFlowRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public long GetChangeVersion(string siteCode)
        {
            siteCode = (siteCode ?? string.Empty).Trim();
            if (siteCode.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            var session = AuthorizationGuard.Demand("MES.PRODUCTION_FLOW", "VIEW");
            BuildDepartmentScope(session, siteCode);
            return _repository.GetChangeVersion();
        }

        public DataTable GetComponentDemandLines(string siteCode, long productionPlanLineId)
        {
            siteCode = (siteCode ?? string.Empty).Trim();
            if (siteCode.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            if (productionPlanLineId <= 0) throw new ArgumentException("ProductionPlanLineId không hợp lệ.");
            var session = AuthorizationGuard.Demand("MES.PRODUCTION_FLOW", "VIEW");
            // Cùng phạm vi phòng ban với dashboard; ID dòng kế hoạch chỉ lấy từ các dòng dashboard đã được lọc theo phạm vi này.
            BuildDepartmentScope(session, siteCode);
            return _repository.GetComponentDemandLines(productionPlanLineId);
        }

        public DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            siteCode = (siteCode ?? string.Empty).Trim();
            if (siteCode.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            if (fromDate.HasValue && toDate.HasValue && fromDate.Value.Date > toDate.Value.Date)
                throw new ArgumentException("Từ ngày không được lớn hơn đến ngày.");

            var session = AuthorizationGuard.Demand("MES.PRODUCTION_FLOW", "VIEW");
            string scopeXml = BuildDepartmentScope(session, siteCode);
            var table = _repository.GetDashboard(siteCode, fromDate, toDate, scopeXml);
            ApplyTaskPolicy(table, session);
            MergeExtra(table, siteCode, fromDate, toDate);
            return table;
        }

        /// <summary>
        /// Adds NgQty / PlannedEndDate by joining on ProductionPlanLineId. Only rows already returned by the
        /// department-scoped dashboard get the extra columns, so the extra procedure cannot widen visibility.
        /// </summary>
        private void MergeExtra(DataTable table, string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            if (table == null) return;
            if (!table.Columns.Contains("NgQty")) table.Columns.Add("NgQty", typeof(decimal));
            if (!table.Columns.Contains("PlannedEndDate")) table.Columns.Add("PlannedEndDate", typeof(DateTime));
            if (table.Rows.Count == 0 || !table.Columns.Contains("ProductionPlanLineId")) return;
            DataTable extra = _repository.GetExtra(siteCode, fromDate, toDate);
            if (extra == null) return;
            var byLine = new Dictionary<long, DataRow>();
            foreach (DataRow e in extra.Rows)
                if (e["ProductionPlanLineId"] != DBNull.Value)
                    byLine[Convert.ToInt64(e["ProductionPlanLineId"])] = e;
            foreach (DataRow row in table.Rows)
            {
                if (row["ProductionPlanLineId"] == DBNull.Value) continue;
                DataRow e;
                if (!byLine.TryGetValue(Convert.ToInt64(row["ProductionPlanLineId"]), out e)) continue;
                row["NgQty"] = e["NgQty"] == DBNull.Value ? 0m : Convert.ToDecimal(e["NgQty"]);
                if (e["PlannedEndDate"] != DBNull.Value) row["PlannedEndDate"] = Convert.ToDateTime(e["PlannedEndDate"]);
            }
        }

        private static void ApplyTaskPolicy(DataTable table, UserSession session)
        {
            if (table == null) return;
            if (!table.Columns.Contains("TaskCode")) table.Columns.Add("TaskCode", typeof(ProductionFlowTaskCode));
            if (!table.Columns.Contains("AccessMode")) table.Columns.Add("AccessMode", typeof(ProductionFlowAccessMode));
            if (!table.Columns.Contains("TaskLabel")) table.Columns.Add("TaskLabel", typeof(string));
            if (!table.Columns.Contains("IsActionable")) table.Columns.Add("IsActionable", typeof(bool));
            foreach (DataRow row in table.Rows)
            {
                var decision = ProductionFlowTaskPolicy.Evaluate(row,
                    (function, action) => session.HasPermission(function, action),
                    (function, type, value, site) => session.HasDataScope(function, type, value, site));
                row["TaskCode"] = decision.TaskCode;
                row["AccessMode"] = decision.AccessMode;
                row["TaskLabel"] = decision.TaskLabel;
                row["IsActionable"] = decision.IsActionable;
            }
        }

        private static string BuildDepartmentScope(UserSession session, string siteCode)
        {
            // Cùng MỘT quy tắc phạm vi với mọi chức năng khác (UserSession.ResolveScopeValues): quyền SITE bao trùm mọi phòng ban
            // của Site, trừ khi tài khoản có danh sách DEPARTMENT riêng tại Site đó thì danh sách ấy thu hẹp phạm vi.
            var resolved = session.ResolveScopeValues("MES.PRODUCTION_FLOW", "DEPARTMENT", siteCode);
            bool siteWide = resolved.Unrestricted;
            var departments = new HashSet<string>(resolved.Values, StringComparer.OrdinalIgnoreCase);

            if (!siteWide && departments.Count == 0)
                throw new UnauthorizedAccessException("Bạn chưa được cấp phạm vi phòng ban để theo dõi dòng chảy MES.");

            var document = new XmlDocument();
            var root = document.CreateElement("Scopes");
            document.AppendChild(root);
            if (siteWide)
            {
                var all = document.CreateElement("Department");
                all.InnerText = "*";
                root.AppendChild(all);
            }
            else
            {
                foreach (var code in departments.OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
                {
                    var node = document.CreateElement("Department");
                    node.InnerText = code;
                    root.AppendChild(node);
                }
            }
            return document.OuterXml;
        }
    }
}