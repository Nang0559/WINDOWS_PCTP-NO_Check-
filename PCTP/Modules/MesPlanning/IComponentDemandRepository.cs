using System.Data;
namespace PCTP.Modules.MesPlanning
{
    public interface IComponentDemandRepository
    {
        DataTable GetPlanLines(string siteCode);
        long GenerateDemand(long planLineId,string user);
        DataTable GetDemandLines(long planLineId);
        DataTable GetPartLots(string site,string partNo,string areaCode);
        DataTable GetWipSlots(string site);
        DataTable GetScannedLot(string site,string lotNo);
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user,string key);
    }
}