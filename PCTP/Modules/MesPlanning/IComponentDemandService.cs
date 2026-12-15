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
        // ---- migration 233: tách tem 2/3 phần, ghép LOT thủ công (tem FVNG|id), dữ liệu in tem thùng ----
        /// <summary>Dữ liệu in tem thùng theo danh sách QR (MES.usp_FVN_ComponentHU_LabelData), đúng thứ tự QR truyền vào.</summary>
        DataTable GetHandlingUnitLabels(string site,System.Collections.Generic.IList<string> qrPayloads);
        /// <summary>Tách một thùng nguyên vẹn tại PART thành N phần (phần 1 = thùng gốc giữ lại). Trả mỗi phần một dòng (Seq, QrPayload, Quantity...).</summary>
        DataTable SplitHandlingUnitMulti(string site,string sourceQr,System.Collections.Generic.IList<decimal> parts,string reason,string user,string idempotencyKey);
        /// <summary>Lập tem ghép LOT thủ công: danh sách (QR thùng, SL lấy) theo đúng thứ tự quét. Trả dữ liệu tem ghép (usp_..._Get).</summary>
        DataTable CreateLotCombine(string site,System.Collections.Generic.IList<System.Collections.Generic.KeyValuePair<string,decimal>> lines,string user,string idempotencyKey);
        DataTable GetLotCombine(string site,string combineQr);
        DataTable VoidLotCombine(string site,string combineQr,string reason,string user);
        void MarkLotCombineIssued(string site,string combineQr,string issueNo,string user);
        DataTable PostIssueHandlingUnit(string site,string issueNo,long demandLineId,string qrPayload,int fromSlot,int toSlot,decimal qty,string user,string idempotencyKey,string combineQr=null);
        [System.Obsolete("Use PostIssueHandlingUnit; component issue must be recorded by carton QR.")]
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user);
        /// <summary>Legacy LOT-only overload; retained only for binary compatibility and rejected by service.</summary>
        DataTable PostIssue(string site,string issueNo,long demandLineId,long lotId,int fromSlot,int toSlot,decimal qty,string user,string idempotencyKey);
    }
}