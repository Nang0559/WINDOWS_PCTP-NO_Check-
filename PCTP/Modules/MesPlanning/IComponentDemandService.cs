using System.Data;
namespace PCTP.Modules.MesPlanning
{
    public interface IComponentDemandService
    {
        DataTable GetPlanLines(string site);
        long GenerateDemand(long planLineId,string siteCode,string user);
        DataTable GetDemandLines(long planLineId,string siteCode);
        DataTable GetPartLots(string site,string partNo,string areaCode);
        DataTable GetWipSlots(string site);
        /// <summary>Dữ liệu của thùng/LOT vừa quét (QR FVN1|LotNo): mã linh kiện, SL trên tem, tồn theo khu vực/slot.</summary>
        DataTable GetScannedLot(string site,string lotNo);
        /// <summary>Resolve exact FVN-HU carton QR and its PART stock slots.</summary>
        DataTable GetHandlingUnitForIssue(string site,string qrPayload);
        DataTable GetHandlingUnitMaterialBalance(string site,string qrPayload);
        DataTable GetHandlingUnitIssueCandidates(string site,string partNo);
        DataTable SplitHandlingUnit(string site,string sourceQr,decimal splitQty,string reason,string user,string idempotencyKey);
        DataTable MergeHandlingUnits(string site,System.Collections.Generic.IList<string> sourceQrs,string reason,string user,string idempotencyKey);
        DataTable PrintHandoverSlip(string site,string issueNo);
        DataTable PostIssueHandlingUnit(string site,string issueNo,long demandLineId,string qrPayload,int fromSlot,int toSlot,decimal qty,string user,string idempotencyKey);
        [System.Obsolete("Use PostIssueHandlingUnit; component issue must be recorded by carton QR.")]
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user);
        /// <summary>Legacy LOT-only overload; retained only for binary compatibility and rejected by service.</summary>
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user,string idempotencyKey);
    }
}