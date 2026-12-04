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
        DataTable PrintHandoverSlip(string site,string issueNo);
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user);
        /// <summary>Như trên nhưng khóa idempotency do người gọi giữ ổn định cho từng tem: gửi lại sau lỗi mạng/timeout không xuất đôi.</summary>
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user,string idempotencyKey);
    }
}