using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Quản lý "Production Line by Part" (mã hàng được sản xuất trên chuyền) trong PC-TP.
    /// Dữ liệu gốc là bản sao chỉ đọc IFS.FVN_ProductionLinePart (đồng bộ PRODUCTION_LINE_PART, migration 173).
    /// PC-TP chỉ thêm lớp điều chỉnh riêng MES.FVN_ProductionLinePartOverride (migration 175): ALLOW = cho phép dù IFS không có,
    /// BLOCK = chặn dù IFS có. KHÔNG bao giờ ghi ngược IFS, đồng bộ không đụng tới lớp điều chỉnh.
    /// Upload kế hoạch sản xuất dùng MES.vw_FVN_ProductionLinePartEffective (IFS sau điều chỉnh).
    /// </summary>
    public interface IProductionLinePartRepository
    {
        DataTable ListLines(string siteCode);
        DataTable ListParts(string siteCode);
        DataTable ListAudit(string siteCode, string productionLineCode, string partNo);
        void SetOverride(string siteCode, string productionLineCode, string partNo, string overrideAction, string reason, string actor);
        void RemoveOverride(string siteCode, string productionLineCode, string partNo, string actor);
    }

    public sealed class ProductionLinePartRepository : IProductionLinePartRepository
    {
        private readonly string _connectionString;

        public ProductionLinePartRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable ListLines(string siteCode)
        {
            return Fill(@"
SELECT l.ProductionLineCode, l.Description, l.PartCount, l.HasActiveLotMap, l.LineIsActive
FROM MES.vw_FVN_ProductionLinePartStatus AS l
WHERE l.SiteCode = @Site
ORDER BY l.ProductionLineCode;", siteCode, null, null);
        }

        public DataTable ListParts(string siteCode)
        {
            return Fill(@"
SELECT e.ProductionLineCode, e.PartNo, e.SourceCode, e.IsEffective, e.IfsPresent, e.IfsSyncedAtUtc,
       e.OverrideAction, e.OverrideReason, e.OverrideBy, e.OverrideAtUtc
FROM MES.vw_FVN_ProductionLinePartEffective AS e
WHERE e.SiteCode = @Site
ORDER BY e.ProductionLineCode, e.PartNo;", siteCode, null, null);
        }

        public DataTable ListAudit(string siteCode, string productionLineCode, string partNo)
        {
            return Fill(@"
SELECT TOP (200) ChangedAtUtc, ChangedBy, ChangeType, OverrideAction, Reason
FROM MES.FVN_ProductionLinePartOverrideAudit
WHERE SiteCode = @Site AND ProductionLineCode = @Line AND PartNo = @Part
ORDER BY AuditId DESC;", siteCode, productionLineCode, partNo);
        }

        public void SetOverride(string siteCode, string productionLineCode, string partNo, string overrideAction, string reason, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionLinePartOverride_Set", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ProductionLineCode", SqlDbType.NVarChar, 30).Value = productionLineCode;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo;
                cmd.Parameters.Add("@OverrideAction", SqlDbType.VarChar, 5).Value = overrideAction;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = reason;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        public void RemoveOverride(string siteCode, string productionLineCode, string partNo, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionLinePartOverride_Remove", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ProductionLineCode", SqlDbType.NVarChar, 30).Value = productionLineCode;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        private DataTable Fill(string sql, string site, string line, string part)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = site;
                if (line != null) cmd.Parameters.Add("@Line", SqlDbType.NVarChar, 30).Value = line;
                if (part != null) cmd.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = part;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }
    }

    public sealed class ProductionLinePartService
    {
        public const string Function = "MES.PRODUCTION_LINE_PART";
        public const string ActionAllow = "ALLOW";
        public const string ActionBlock = "BLOCK";

        private readonly IProductionLinePartRepository _repository;

        public ProductionLinePartService(IProductionLinePartRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException("repository");
        }

        public DataTable ListLines(string siteCode)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.ListLines(site);
        }

        public DataTable ListParts(string siteCode)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.ListParts(site);
        }

        public DataTable ListAudit(string siteCode, string productionLineCode, string partNo)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.ListAudit(site, Required(productionLineCode, "chuyền"), Required(partNo, "mã hàng"));
        }

        /// <summary>Thêm / đổi điều chỉnh MES. Chỉ ghi MES.FVN_ProductionLinePartOverride; IFS không bị thay đổi. Cần VIEW + CREATE theo Site.</summary>
        public void SetOverride(string siteCode, string productionLineCode, string partNo, string overrideAction, string reason)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);
            string action = (overrideAction ?? string.Empty).Trim().ToUpperInvariant();
            if (action != ActionAllow && action != ActionBlock) throw new ArgumentException("Hành động phải là ALLOW hoặc BLOCK.");
            string why = (reason ?? string.Empty).Trim();
            if (why.Length == 0) throw new ArgumentException("Phải nhập lý do điều chỉnh.");
            if (why.Length > 400) throw new ArgumentException("Lý do tối đa 400 ký tự.");
            _repository.SetOverride(site, Required(productionLineCode, "chuyền"), Required(partNo, "mã hàng"), action, why, AuthorizationGuard.ActorCode);
        }

        /// <summary>Bỏ điều chỉnh MES: cặp chuyền / mã hàng quay về đúng theo IFS.</summary>
        public void RemoveOverride(string siteCode, string productionLineCode, string partNo)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);
            _repository.RemoveOverride(site, Required(productionLineCode, "chuyền"), Required(partNo, "mã hàng"), AuthorizationGuard.ActorCode);
        }

        private static string NormalizeSite(string siteCode)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) throw new ArgumentException("Thiếu SiteCode.");
            return site;
        }

        private static string Required(string value, string what)
        {
            string v = (value ?? string.Empty).Trim();
            if (v.Length == 0) throw new ArgumentException("Thiếu " + what + ".");
            return v;
        }
    }
}
