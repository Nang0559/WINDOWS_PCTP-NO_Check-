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
        DataTable GetHandlingUnitForIssue(string site,string qrPayload);
        DataTable GetHandlingUnitMaterialBalance(string site,string qrPayload);
        DataTable PrintHandoverSlip(string site,string issueNo);
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user,string key);
        DataTable PostIssueHandlingUnit(string site,string issueNo,long demandLineId,string qrPayload,int fromSlot,int toSlot,decimal qty,string user,string key);
    }
}