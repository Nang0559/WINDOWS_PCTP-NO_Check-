using System;
using System.Data;
namespace PCTP.Modules.MesPlanning
{
    public interface IProductionFlowService
    {
        DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate);
        DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate, string departmentCode, string productionLineCode);
        DataTable GetFilterOptions(string siteCode);
        long GetChangeVersion(string siteCode);
        /// <summary>Chi tiết linh kiện theo BOM của một dòng kế hoạch: cần bao nhiêu, đã cấp, còn thiếu.</summary>
        DataTable GetComponentDemandLines(string siteCode, long productionPlanLineId);
        /// <summary>Phạm vi bộ phận hiệu lực của tài khoản hiện tại tại Site (chỉ đọc, không ném lỗi khi chưa được cấp).</summary>
        ProductionFlowScopeSummary GetScopeSummary(string siteCode);
    }

    /// <summary>Tóm tắt phạm vi dữ liệu của người dùng trên chức năng MES.PRODUCTION_FLOW tại một Site.</summary>
    public sealed class ProductionFlowScopeSummary
    {
        public ProductionFlowScopeSummary(bool siteWide, System.Collections.Generic.IEnumerable<string> departments)
        {
            SiteWide = siteWide;
            Departments = new System.Collections.Generic.List<string>(departments ?? new string[0]).AsReadOnly();
        }
        /// <summary>true: quyền bao trùm mọi bộ phận của Site.</summary>
        public bool SiteWide { get; private set; }
        public System.Collections.Generic.IReadOnlyList<string> Departments { get; private set; }
        /// <summary>true: có ít nhất một bộ phận hoặc quyền toàn Site.</summary>
        public bool HasScope { get { return SiteWide || Departments.Count > 0; } }
    }
}
