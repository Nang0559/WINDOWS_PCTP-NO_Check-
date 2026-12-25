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
        // Tập ID dòng kế hoạch mà dashboard đã trả về cho (người dùng, site) này: dùng để chặn đọc BOM của ID ngoài phạm vi.
        private readonly object _visibleLock = new object();
        private readonly Dictionary<string, HashSet<long>> _visibleLines = new Dictionary<string, HashSet<long>>(StringComparer.OrdinalIgnoreCase);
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
            // Cùng phạm vi phòng ban với dashboard; ID dòng kế hoạch phải nằm trong tập dòng dashboard đã lọc theo phạm vi này.
            string scopeXml = BuildDepartmentScope(session, siteCode);
            EnsureLineInScope(session, siteCode, productionPlanLineId, scopeXml);
            return _repository.GetComponentDemandLines(siteCode, productionPlanLineId);
        }

        public ProductionFlowScopeSummary GetScopeSummary(string siteCode)
        {
            siteCode = (siteCode ?? string.Empty).Trim();
            if (siteCode.Length == 0) return new ProductionFlowScopeSummary(false, null);
            var session = AuthorizationGuard.Demand("MES.PRODUCTION_FLOW", "VIEW");
            var resolved = session.ResolveScopeValues("MES.PRODUCTION_FLOW", "DEPARTMENT", siteCode);
            return new ProductionFlowScopeSummary(resolved.Unrestricted,
                resolved.Values.OrderBy(x => x, StringComparer.OrdinalIgnoreCase));
        }

        private static string VisibleKey(UserSession session, string siteCode)
        {
            return (session.UserName ?? string.Empty) + "|" + siteCode;
        }

        private void RememberVisibleLines(UserSession session, string siteCode, DataTable table)
        {
            var ids = new HashSet<long>();
            if (table != null && table.Columns.Contains("ProductionPlanLineId"))
                foreach (DataRow row in table.Rows)
                    if (row["ProductionPlanLineId"] != DBNull.Value) ids.Add(Convert.ToInt64(row["ProductionPlanLineId"]));
            lock (_visibleLock)
            {
                HashSet<long> existing;
                string key = VisibleKey(session, siteCode);
                // Gộp: người dùng có thể đổi khoảng ngày, dòng đã thấy trước đó vẫn thuộc phạm vi của họ.
                if (_visibleLines.TryGetValue(key, out existing)) ids.UnionWith(existing);
                _visibleLines[key] = ids;
            }
        }

        private void EnsureLineInScope(UserSession session, string siteCode, long lineId, string scopeXml)
        {
            string key = VisibleKey(session, siteCode);
            lock (_visibleLock)
            {
                HashSet<long> known;
                if (_visibleLines.TryGetValue(key, out known) && known.Contains(lineId)) return;
            }
            // Chưa từng thấy ID này: tải dashboard theo đúng phạm vi (không giới hạn ngày) để xác nhận, rồi mới cho đọc BOM.
            RememberVisibleLines(session, siteCode, _repository.GetDashboard(siteCode, null, null, scopeXml));
            lock (_visibleLock)
            {
                HashSet<long> known;
                if (_visibleLines.TryGetValue(key, out known) && known.Contains(lineId)) return;
            }
            throw new UnauthorizedAccessException("Dòng kế hoạch không thuộc phạm vi phòng ban của bạn.");
        }

        public DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            return GetDashboard(siteCode, fromDate, toDate, null, null);
        }

        public DataTable GetFilterOptions(string siteCode)
        {
            siteCode = (siteCode ?? string.Empty).Trim();
            if (siteCode.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            var session = AuthorizationGuard.Demand("MES.PRODUCTION_FLOW", "VIEW");
            string scopeXml = BuildDepartmentScope(session, siteCode);
            return _repository.GetDashboard(siteCode, null, null, scopeXml, null, null);
        }

        public DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate, string departmentCode, string productionLineCode)
        {
            siteCode = (siteCode ?? string.Empty).Trim();
            if (siteCode.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.");
            if (fromDate.HasValue && toDate.HasValue && fromDate.Value.Date > toDate.Value.Date)
                throw new ArgumentException("Từ ngày không được lớn hơn đến ngày.");
            departmentCode = NormalizeFilter(departmentCode);
            productionLineCode = NormalizeFilter(productionLineCode);
            if (departmentCode != null && departmentCode.Length > 4) throw new ArgumentException("Mã bộ phận vượt quá 4 ký tự.");
            if (productionLineCode != null && productionLineCode.Length > 30) throw new ArgumentException("Mã line sản xuất vượt quá 30 ký tự.");

            var session = AuthorizationGuard.Demand("MES.PRODUCTION_FLOW", "VIEW");
            string scopeXml = BuildDepartmentScope(session, siteCode);
            var table = _repository.GetDashboard(siteCode, fromDate, toDate, scopeXml, departmentCode, productionLineCode);
            RememberVisibleLines(session, siteCode, table);
            ApplyTaskPolicy(table, session);
            MergeExtra(table, siteCode, fromDate, toDate);
            return table;
        }

        private static string NormalizeFilter(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? null : value.Trim();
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
