using System;
using PCTP.Infrastructure.Security;
using System.Data;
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
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(qrPayload)||qrPayload.Length>120)
                throw new ArgumentException("Site hoặc QR thùng không hợp lệ.");
            return _repo.GetHandlingUnitForIssue(site.Trim(),qrPayload.Trim());
        }
        public DataTable PrintHandoverSlip(string site,string issueNo)
        {
            AuthorizationGuard.DemandScope("MES.COMPONENT_ISSUE","SITE",site,site);
            if(string.IsNullOrWhiteSpace(site)||string.IsNullOrWhiteSpace(issueNo))
                throw new ArgumentException("Site và số phiếu bàn giao là bắt buộc.");
            return _repo.PrintHandoverSlip(site.Trim(),issueNo.Trim());
        }
        [Obsolete("Use PostIssueHandlingUnit; component issue must be recorded by carton QR.")]
        public DataTable PostIssue(string site,string no,long line,long lot,int from,int to,decimal qty,string user)
        {
            throw new InvalidOperationException("Đã khóa xuất linh kiện theo LOT rời. Kho phải quét QR thùng FVN-HU.");
        }
        [Obsolete("Use PostIssueHandlingUnit; component issue must be recorded by carton QR.")]
        public DataTable PostIssue(string site,string no,long line,long lot,int from,int to,decimal qty,string user,string idempotencyKey)
        {
            throw new InvalidOperationException("Đã khóa xuất linh kiện theo LOT rời. Kho phải quét QR thùng FVN-HU.");
        }
    }
}