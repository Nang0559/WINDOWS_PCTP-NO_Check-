using System.Data;
using System.Collections.Generic;
namespace PCTP.Modules.MesPlanning
{
    public interface IComponentDemandRepository
    {
        DataTable GetPlanLines(string siteCode);
        bool IsManualPlanLine(string siteCode, long planLineId);
        long GenerateDemand(long planLineId,string user);
        DataTable GetDemandLines(long planLineId);
        DataTable GetPartLots(string site,string partNo,string areaCode);
        DataTable GetWipSlots(string site);
        DataTable GetScannedLot(string site,string lotNo);
        DataTable GetHandlingUnitForIssue(string site,string qrPayload);
        DataTable GetHandlingUnitMaterialBalance(string site,string qrPayload);
        DataTable GetHandlingUnitIssueCandidates(string site,string partNo);
        DataTable SplitHandlingUnit(string site,string sourceQr,decimal splitQty,string reason,string user,string idempotencyKey);
        DataTable MergeHandlingUnits(string site,IList<string> sourceQrs,string reason,string user,string idempotencyKey);
        DataTable PrintHandoverSlip(string site,string issueNo);
        DataTable GetHandlingUnitLabels(string site,string qrList);
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user,string key);
        DataTable PostIssueHandlingUnit(string site,string issueNo,long demandLineId,string qrPayload,int fromSlot,int toSlot,decimal qty,string user,string key,string combineQr=null);
    }
}
