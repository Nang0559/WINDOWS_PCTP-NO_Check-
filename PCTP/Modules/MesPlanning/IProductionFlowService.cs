using System;
using System.Data;
namespace PCTP.Modules.MesPlanning
{
    public interface IProductionFlowService
    {
        DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate);
        long GetChangeVersion(string siteCode);
        /// <summary>Chi tiết linh kiện theo BOM của một dòng kế hoạch: cần bao nhiêu, đã cấp, còn thiếu.</summary>
        DataTable GetComponentDemandLines(string siteCode, long productionPlanLineId);
    }
}