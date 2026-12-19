using System;
using PCTP.Infrastructure.Security;
using System.Data;
using System.Linq;
namespace PCTP.Modules.MesPlanning
{
    public sealed class ComponentDemandService : IComponentDemandService
    {
        private readonly IComponentDemandRepository _repo;
        public ComponentDemandService(IComponentDemandRepository repo){_repo=repo??throw new ArgumentNullException(nameof(repo));}
        public DataTable GetPlanLines(string site){AuthorizationGuard.DemandScope("MES.COMPONENT_DEMAND","SITE",site,site);return _repo.GetPlanLines(site);}
        public long GenerateDemand(long id,string siteCode,string user)
        {
            user = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_DEMAND","CREATE","SITE",siteCode,siteCode);
            if(id<=0) throw new ArgumentException("ProductionPlanLineId không hợp lệ.");
            if(string.IsNullOrWhiteSpace(user)) throw new ArgumentException("Thiếu người thao tác.");
            return _repo.GenerateDemand(id,user.Trim());
        }
        public DataTable GetDemandLines(long id,string siteCode){AuthorizationGuard.DemandScope("MES.COMPONENT_DEMAND","SITE",siteCode,siteCode);return _repo.GetDemandLines(id);}
        public DataTable GetPartLots(string site,string part,string areaCode){AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);return _repo.GetPartLots(site,part,areaCode);}
        public DataTable GetWipSlots(string site){AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);return _repo.GetWipSlots(site);}
        public DataTable GetScannedLot(string site,string lotNo){AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);return _repo.GetScannedLot(site,lotNo);}
        public DataTable GetHandlingUnitForIssue(string site,string qrPayload)
        {
            AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(qrPayload)||qrPayload.Length>PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength ||
               !WarehouseVoucherRules.IsHandlingUnitQr(qrPayload))
                throw new ArgumentException("Site và QR thùng (" + WarehouseVoucherRules.QrFormatHint + ") là bắt buộc.");
            return _repo.GetHandlingUnitForIssue(site.Trim(),qrPayload.Trim());
        }
        public DataTable GetHandlingUnitMaterialBalance(string site,string qrPayload)
        {
            AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(qrPayload)||qrPayload.Length>PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength ||
               !WarehouseVoucherRules.IsHandlingUnitQr(qrPayload))
                throw new ArgumentException("Site và QR thùng (" + WarehouseVoucherRules.QrFormatHint + ") là bắt buộc.");
            return _repo.GetHandlingUnitMaterialBalance(site.Trim(),qrPayload.Trim());
        }
        public DataTable GetHandlingUnitIssueCandidates(string site,string partNo)
        {
            AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(partNo))
                throw new ArgumentException("Site và PartNo là bắt buộc.");
            return _repo.GetHandlingUnitIssueCandidates(site.Trim(),partNo.Trim());
        }
        public DataTable SplitHandlingUnit(string site,string sourceQr,decimal splitQty,string reason,string user,string idempotencyKey)
        {
            user=AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_ISSUE","CONFIRM","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(sourceQr)||sourceQr.Length>PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength||
               !WarehouseVoucherRules.IsHandlingUnitQr(sourceQr)||splitQty<=0||string.IsNullOrWhiteSpace(reason)||
               string.IsNullOrWhiteSpace(user)||string.IsNullOrWhiteSpace(idempotencyKey)||idempotencyKey.Length>180)
                throw new ArgumentException("Thông tin tách thùng chưa đầy đủ hoặc không hợp lệ.");
            return _repo.SplitHandlingUnit(site.Trim(),sourceQr.Trim(),splitQty,reason.Trim(),user.Trim(),idempotencyKey.Trim());
        }
        public DataTable MergeHandlingUnits(string site,System.Collections.Generic.IList<string> sourceQrs,string reason,string user,string idempotencyKey)
        {
            user=AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_ISSUE","CONFIRM","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||sourceQrs==null||sourceQrs.Count<2||sourceQrs.Any(x=>string.IsNullOrWhiteSpace(x)||x.Length>PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength||!WarehouseVoucherRules.IsHandlingUnitQr(x))||
               sourceQrs.Distinct(System.StringComparer.OrdinalIgnoreCase).Count()!=sourceQrs.Count||string.IsNullOrWhiteSpace(reason)||string.IsNullOrWhiteSpace(user)||string.IsNullOrWhiteSpace(idempotencyKey)||idempotencyKey.Length>180)
                throw new ArgumentException("Danh sách QR / lý do ghép thùng không hợp lệ.");
            return _repo.MergeHandlingUnits(site.Trim(),sourceQrs,reason.Trim(),user.Trim(),idempotencyKey.Trim());
        }
        // ---------------- migration 233: tách tem 2/3, ghép LOT thủ công ----------------
        public DataTable GetHandlingUnitLabels(string site,System.Collections.Generic.IList<string> qrPayloads)
        {
            AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||qrPayloads==null||qrPayloads.Count==0)
                throw new ArgumentException("Site và danh sách QR thùng là bắt buộc.");
            var list=qrPayloads.Select(x=>(x??string.Empty).Trim()).Where(x=>x.Length>0).ToList();
            if(list.Count==0||list.Any(x=>x.Length>PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength||x.IndexOf(';')>=0))
                throw new ArgumentException("QR thùng trống, quá " + PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength + " ký tự hoặc chứa ';'.");
            return _repo.GetHandlingUnitLabels(site.Trim(),string.Join(";",list));
        }
        public DataTable SplitHandlingUnitMulti(string site,string sourceQr,System.Collections.Generic.IList<decimal> parts,string reason,string user,string idempotencyKey)
        {
            user=AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_ISSUE","CONFIRM","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(sourceQr)||sourceQr.Length>PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength||
               !WarehouseVoucherRules.IsHandlingUnitQr(sourceQr)||string.IsNullOrWhiteSpace(reason)||
               string.IsNullOrWhiteSpace(user)||string.IsNullOrWhiteSpace(idempotencyKey)||idempotencyKey.Trim().Length>170)
                throw new ArgumentException("Thông tin tách tem chưa đầy đủ hoặc không hợp lệ.");
            if(parts==null||parts.Count<ComponentTemSplitCombineRules.MinSplitParts||parts.Count>ComponentTemSplitCombineRules.MaxSplitParts||parts.Any(x=>x<=0M))
                throw new ArgumentException("Tách tem phải chia thành "+ComponentTemSplitCombineRules.MinSplitParts+" đến "+
                    ComponentTemSplitCombineRules.MaxSplitParts+" phần, mỗi phần lớn hơn 0.");
            return _repo.SplitHandlingUnitMulti(site.Trim(),sourceQr.Trim(),ComponentTemSplitCombineRules.BuildSplitQuantityList(parts),
                reason.Trim(),user.Trim(),idempotencyKey.Trim());
        }
        public DataTable CreateLotCombine(string site,System.Collections.Generic.IList<System.Collections.Generic.KeyValuePair<string,decimal>> lines,string user,string idempotencyKey)
        {
            user=AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_ISSUE","CONFIRM","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||lines==null||string.IsNullOrWhiteSpace(user)||
               string.IsNullOrWhiteSpace(idempotencyKey)||idempotencyKey.Trim().Length>180)
                throw new ArgumentException("Thông tin tem ghép LOT chưa đầy đủ hoặc không hợp lệ.");
            if(lines.Count<ComponentTemSplitCombineRules.MinCombineLots||lines.Count>ComponentTemSplitCombineRules.MaxCombineLots)
                throw new ArgumentException("Tem ghép LOT phải có từ "+ComponentTemSplitCombineRules.MinCombineLots+" đến "+
                    ComponentTemSplitCombineRules.MaxCombineLots+" thùng.");
            if(lines.Any(l=>!WarehouseVoucherRules.IsHandlingUnitQr((l.Key??string.Empty).Trim())))
                throw new ArgumentException("Chỉ ghép được QR thùng ("+WarehouseVoucherRules.QrFormatHint+").");
            return _repo.CreateLotCombine(site.Trim(),ComponentTemSplitCombineRules.BuildCombineLineList(lines),user.Trim(),idempotencyKey.Trim());
        }
        public DataTable GetLotCombine(string site,string combineQr)
        {
            AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Site là bắt buộc.");
            return _repo.GetLotCombine(site.Trim(),ComponentTemSplitCombineRules.NormalizeCombineQr(combineQr));
        }
        public DataTable VoidLotCombine(string site,string combineQr,string reason,string user)
        {
            user=AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_ISSUE","CONFIRM","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(reason)||string.IsNullOrWhiteSpace(user))
                throw new ArgumentException("Site, lý do hủy và người thao tác là bắt buộc.");
            return _repo.VoidLotCombine(site.Trim(),ComponentTemSplitCombineRules.NormalizeCombineQr(combineQr),reason.Trim(),user.Trim());
        }
        public void MarkLotCombineIssued(string site,string combineQr,string issueNo,string user)
        {
            user=AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_ISSUE","CONFIRM","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(issueNo)||string.IsNullOrWhiteSpace(user))
                throw new ArgumentException("Site, số phiếu xuất và người thao tác là bắt buộc.");
            _repo.MarkLotCombineIssued(site.Trim(),ComponentTemSplitCombineRules.NormalizeCombineQr(combineQr),issueNo.Trim(),user.Trim());
        }
        public DataTable PrintHandoverSlip(string site,string issueNo)
        {
            AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(issueNo))
                throw new ArgumentException("Site và số phiếu bàn giao là bắt buộc.");
            return _repo.PrintHandoverSlip(site.Trim(),issueNo.Trim());
        }
        public DataTable PostIssueHandlingUnit(string site,string no,long line,string qrPayload,int from,int to,decimal qty,string user,string idempotencyKey,string combineQr=null)
        {
            user = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope("MES.COMPONENT_ISSUE","CONFIRM","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(no)||line<=0||
               string.IsNullOrWhiteSpace(qrPayload)||qrPayload.Length>PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength||from<=0||to<=0||from==to||
               qty<=0||string.IsNullOrWhiteSpace(user))
                throw new ArgumentException("Thông tin xuất thùng linh kiện chưa đầy đủ hoặc không hợp lệ.");
            if(!WarehouseVoucherRules.IsHandlingUnitQr(qrPayload))
                throw new ArgumentException("Chỉ chấp nhận QR thùng (" + WarehouseVoucherRules.QrFormatHint + ").");
            if(string.IsNullOrWhiteSpace(idempotencyKey)||idempotencyKey.Length>180)
                throw new ArgumentException("IdempotencyKey không hợp lệ.");
            // Tem ghép FVNG: SQL (migration 235) chỉ nhả phần thùng đang giữ cho đúng tem ghép được nêu ở đây.
            string combine = string.IsNullOrWhiteSpace(combineQr) ? null : ComponentTemSplitCombineRules.NormalizeCombineQr(combineQr);
            return _repo.PostIssueHandlingUnit(site.Trim(),no.Trim(),line,qrPayload.Trim(),from,to,qty,user.Trim(),idempotencyKey.Trim(),combine);
        }

        [Obsolete("Use PostIssueHandlingUnit; component issue must be recorded by carton QR.")]
        public DataTable PostIssue(string site,string no,long line,long lot,int from,int to,decimal qty,string user)
        {
            throw new InvalidOperationException("Đã khóa xuất linh kiện theo LOT rời. Kho phải quét QR thùng FVN v3.");
        }
        [Obsolete("Use PostIssueHandlingUnit; component issue must be recorded by carton QR.")]
        public DataTable PostIssue(string site,string no,long line,long lot,int from,int to,decimal qty,string user,string idempotencyKey)
        {
            throw new InvalidOperationException("Đã khóa xuất linh kiện theo LOT rời. Kho phải quét QR thùng FVN v3.");
        }
    }
}