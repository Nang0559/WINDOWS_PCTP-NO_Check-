using System;
using System.Data;
namespace PCTP.Modules.MesPlanning
{
    public interface IProductionFlowRepository
    {
        DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate, string departmentScopeXml);
        DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate, string departmentScopeXml, string departmentCode, string productionLineCode);
        DataTable GetFilterOptions(string siteCode, string departmentScopeXml);
        DataTable GetExtra(string siteCode, DateTime? fromDate, DateTime? toDate);
        long GetChangeVersion();
        DataTable GetComponentDemandLines(string siteCode, long productionPlanLineId);
    }
}
