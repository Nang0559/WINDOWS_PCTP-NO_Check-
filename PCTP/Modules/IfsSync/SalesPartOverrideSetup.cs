using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Quản lý IFS Sales Part (mã bán) và Sales Part Cross Reference (mã khách) trong PC-TP.
    /// Dữ liệu gốc là bản sao chỉ đọc IFS.FVN_SalesPart / IFS.FVN_SalesPartCrossReference (migration 097).
    /// PC-TP chỉ thêm lớp điều chỉnh riêng (migration 177): MES.FVN_SalesPartOverride và MES.FVN_SalesPartCrossRefOverride.
    /// ALLOW = dùng dù IFS không có / đã gỡ / không active, BLOCK = bỏ qua dòng IFS. KHÔNG bao giờ ghi ngược IFS,
    /// đồng bộ IFS không đụng tới lớp điều chỉnh. Một mã khách được phép có NHIỀU mã bán ở PC-TP (migration 179) dù IFS chỉ cho một.
    /// Kiểm tra mã khách khi giao hàng (MES.fn_FVN_StockPartCandidates →
    /// MES.fn_FVN_DeliveryPartCheck) đọc kết quả sau điều chỉnh.
    /// </summary>
    public interface ISalesPartOverrideRepository
    {
        DataTable ListSalesParts(string siteCode);
        DataTable ListCrossReferences(string siteCode);
        DataTable ListSalesPartAudit(string siteCode, string catalogNo);
        DataTable ListCrossReferenceAudit(string siteCode, string customerNo, string catalogNo, string customerPartNo);
        void SetSalesPart(string siteCode, string catalogNo, string overrideAction, string inventoryPartNo, string reason, string actor);
        void RemoveSalesPart(string siteCode, string catalogNo, string actor);
        void SetCrossReference(string siteCode, string customerNo, string catalogNo, string customerPartNo, string overrideAction, string reason, string actor);
        void RemoveCrossReference(string siteCode, string customerNo, string catalogNo, string customerPartNo, string actor);
        LabelDiagnosis DiagnoseLabel(string siteCode, string customerNo, string labelPartNo, string factoryPartNo);
    }

    /// <summary>Kết quả kiểm tra một mã khách trên tem: các dòng Cross Reference giống mã đó và kết luận của MES.fn_FVN_DeliveryPartCheck.</summary>
    public sealed class LabelDiagnosis
    {
        public string NormalizedLabelPart { get; set; }
        public string CheckStatus { get; set; }
        public string MatchedStockPartNo { get; set; }
        public string MatchedQtyConversion { get; set; }
        public int CandidateCount { get; set; }
        /// <summary>Dòng Cross Reference (IFS + MES, mọi khách) có mã khách trùng hoặc cùng tiền tố/hậu tố với mã trên tem.</summary>
        public DataTable SimilarCrossReferences { get; set; }
        /// <summary>Mã nhà máy mà mã trên tem dẫn tới cho đúng khách này (MES.fn_FVN_StockPartCandidates).</summary>
        public DataTable Candidates { get; set; }
    }

    public sealed class SalesPartOverrideRepository : ISalesPartOverrideRepository
    {
        private readonly string _connectionString;

        public SalesPartOverrideRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable ListSalesParts(string siteCode)
        {
            return Fill(@"
SELECT e.CatalogNo, e.InventoryPartNo, e.IfsInventoryPartNo, e.Description, e.SourceCode, e.IsEffective, e.IfsPresent,
       e.IfsActivePart, e.IfsSalesPartStatus, e.IfsSyncedAtUtc,
       e.OverrideAction, e.OverrideReason, e.OverrideBy, e.OverrideAtUtc
FROM MES.vw_FVN_SalesPartEffective AS e
WHERE e.SiteCode = @Site
ORDER BY e.CatalogNo;", Params(siteCode));
        }

        public DataTable ListCrossReferences(string siteCode)
        {
            return Fill(@"
SELECT e.CustomerNo, e.CustomerPartNo, e.CustomerPartKey, e.CatalogNo, e.InventoryPartNo, e.SourceCode, e.IsEffective,
       e.IfsPresent, e.IfsPairPresent, e.CatalogCountForKey, e.IfsSyncedAtUtc,
       e.OverrideAction, e.OverrideReason, e.OverrideBy, e.OverrideAtUtc
FROM MES.vw_FVN_SalesPartCrossReferenceAdmin AS e   -- migration 179: effective view + số mã bán đang dùng cho cùng mã khách
WHERE e.SiteCode = @Site
ORDER BY e.CustomerNo, e.CustomerPartKey, e.CatalogNo, e.CustomerPartNo;", Params(siteCode));
        }

        public DataTable ListSalesPartAudit(string siteCode, string catalogNo)
        {
            return Fill(@"
SELECT TOP (200) ChangedAtUtc, ChangedBy, ChangeType, OverrideAction, InventoryPartNo, Reason
FROM MES.FVN_SalesPartOverrideAudit
WHERE SiteCode = @Site AND CatalogNo = @Catalog
ORDER BY AuditId DESC;", Params(siteCode, catalog: catalogNo));
        }

        public DataTable ListCrossReferenceAudit(string siteCode, string customerNo, string catalogNo, string customerPartNo)
        {
            return Fill(@"
SELECT TOP (200) ChangedAtUtc, ChangedBy, ChangeType, OverrideAction, Reason
FROM MES.FVN_SalesPartCrossRefOverrideAudit
WHERE SiteCode = @Site AND CustomerNo = @Customer AND CatalogNo = @Catalog AND CustomerPartNo = @CustomerPart
ORDER BY AuditId DESC;", Params(siteCode, customerNo, catalogNo, customerPartNo));
        }

        public void SetSalesPart(string siteCode, string catalogNo, string overrideAction, string inventoryPartNo, string reason, string actor)
        {
            Exec("MES.usp_FVN_SalesPartOverride_Set", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@CatalogNo", SqlDbType.NVarChar, 100).Value = catalogNo;
                cmd.Parameters.Add("@OverrideAction", SqlDbType.VarChar, 5).Value = overrideAction;
                cmd.Parameters.Add("@InventoryPartNo", SqlDbType.NVarChar, 100).Value = (object)inventoryPartNo ?? DBNull.Value;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = reason;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public void RemoveSalesPart(string siteCode, string catalogNo, string actor)
        {
            Exec("MES.usp_FVN_SalesPartOverride_Remove", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@CatalogNo", SqlDbType.NVarChar, 100).Value = catalogNo;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public void SetCrossReference(string siteCode, string customerNo, string catalogNo, string customerPartNo, string overrideAction, string reason, string actor)
        {
            Exec("MES.usp_FVN_SalesPartCrossRefOverride_Set", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo;
                cmd.Parameters.Add("@CatalogNo", SqlDbType.NVarChar, 100).Value = catalogNo;
                cmd.Parameters.Add("@CustomerPartNo", SqlDbType.NVarChar, 100).Value = customerPartNo;
                cmd.Parameters.Add("@OverrideAction", SqlDbType.VarChar, 5).Value = overrideAction;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = reason;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public void RemoveCrossReference(string siteCode, string customerNo, string catalogNo, string customerPartNo, string actor)
        {
            Exec("MES.usp_FVN_SalesPartCrossRefOverride_Remove", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo;
                cmd.Parameters.Add("@CatalogNo", SqlDbType.NVarChar, 100).Value = catalogNo;
                cmd.Parameters.Add("@CustomerPartNo", SqlDbType.NVarChar, 100).Value = customerPartNo;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public LabelDiagnosis DiagnoseLabel(string siteCode, string customerNo, string labelPartNo, string factoryPartNo)
        {
            string key = SalesPartOverrideService.NormalizeCustomerPart(labelPartNo);
            var result = new LabelDiagnosis { NormalizedLabelPart = key };

            // Cùng mã (bỏ '-' và khoảng trắng) hoặc mã này là tiền tố / hậu tố của mã kia: bắt trường hợp lệch hậu tố như ...-HTVG.
            result.SimilarCrossReferences = Fill(@"
SELECT e.CustomerNo, e.CustomerPartNo, e.CustomerPartKey, e.CatalogNo, e.InventoryPartNo, e.SourceCode, e.IsEffective
FROM MES.vw_FVN_SalesPartCrossReferenceEffective AS e
WHERE e.SiteCode = @Site
  AND LEN(e.CustomerPartKey) >= 6 AND LEN(@Key) >= 6
  AND (e.CustomerPartKey = @Key OR e.CustomerPartKey LIKE @Key + N'%' OR @Key LIKE e.CustomerPartKey + N'%')
ORDER BY CASE WHEN e.CustomerPartKey = @Key THEN 0 ELSE 1 END, e.CustomerNo, e.CustomerPartNo;",
                Params(siteCode, key: key));

            result.Candidates = Fill(@"
SELECT k.StockPartNo, k.CatalogNo, k.CatalogCount, k.SourceKind, k.QtyConversion
FROM MES.fn_FVN_StockPartCandidates(@Site, @Customer, @LabelPart) AS k
ORDER BY k.StockPartNo;", Params(siteCode, customerNo, labelPart: labelPartNo));

            if (!string.IsNullOrWhiteSpace(factoryPartNo))
            {
                DataTable check = Fill(@"
SELECT CheckStatus, CandidateCount, MatchedStockPartNo, MatchedQtyConversion
FROM MES.fn_FVN_DeliveryPartCheck(@Site, @Customer, @LabelPart, @Factory);",
                    Params(siteCode, customerNo, labelPart: labelPartNo, factory: factoryPartNo));
                if (check.Rows.Count > 0)
                {
                    DataRow r = check.Rows[0];
                    result.CheckStatus = Convert.ToString(r["CheckStatus"]);
                    result.CandidateCount = r.IsNull("CandidateCount") ? 0 : Convert.ToInt32(r["CandidateCount"]);
                    result.MatchedStockPartNo = r.IsNull("MatchedStockPartNo") ? null : Convert.ToString(r["MatchedStockPartNo"]);
                    result.MatchedQtyConversion = r.IsNull("MatchedQtyConversion") ? null : Convert.ToString(r["MatchedQtyConversion"]);
                }
            }
            return result;
        }

        private sealed class QueryParams
        {
            public string Site, Customer, Catalog, CustomerPart, Key, LabelPart, Factory;
        }

        private static QueryParams Params(string site, string customer = null, string catalog = null, string customerPart = null,
            string key = null, string labelPart = null, string factory = null)
        {
            return new QueryParams { Site = site, Customer = customer, Catalog = catalog, CustomerPart = customerPart, Key = key, LabelPart = labelPart, Factory = factory };
        }

        private DataTable Fill(string sql, QueryParams p)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = p.Site;
                if (sql.Contains("@Customer")) cmd.Parameters.Add("@Customer", SqlDbType.NVarChar, 30).Value = (object)p.Customer ?? DBNull.Value;
                if (sql.Contains("@Catalog")) cmd.Parameters.Add("@Catalog", SqlDbType.NVarChar, 100).Value = (object)p.Catalog ?? DBNull.Value;
                if (sql.Contains("@CustomerPart")) cmd.Parameters.Add("@CustomerPart", SqlDbType.NVarChar, 100).Value = (object)p.CustomerPart ?? DBNull.Value;
                if (sql.Contains("@Key")) cmd.Parameters.Add("@Key", SqlDbType.NVarChar, 100).Value = (object)p.Key ?? DBNull.Value;
                if (sql.Contains("@LabelPart")) cmd.Parameters.Add("@LabelPart", SqlDbType.NVarChar, 100).Value = (object)p.LabelPart ?? DBNull.Value;
                if (sql.Contains("@Factory")) cmd.Parameters.Add("@Factory", SqlDbType.NVarChar, 100).Value = (object)p.Factory ?? DBNull.Value;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }

        private void Exec(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                bind(cmd);
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }
    }

    public sealed class SalesPartOverrideService
    {
        public const string Function = "MES.SALES_PART_OVERRIDE";
        public const string ActionAllow = "ALLOW";
        public const string ActionBlock = "BLOCK";

        private readonly ISalesPartOverrideRepository _repository;

        public SalesPartOverrideService(ISalesPartOverrideRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException("repository");
        }

        /// <summary>Chuẩn hóa mã khách giống MES.fn_FVN_StockPartCandidates: bỏ khoảng trắng và '-', không phân biệt hoa thường.</summary>
        public static string NormalizeCustomerPart(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return string.Empty;
            return value.Replace(" ", string.Empty).Replace("\t", string.Empty).Replace("\r", string.Empty)
                .Replace("\n", string.Empty).Replace("\u00A0", string.Empty).Replace("-", string.Empty).ToUpperInvariant();
        }

        public DataTable ListSalesParts(string siteCode)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.ListSalesParts(site);
        }

        public DataTable ListCrossReferences(string siteCode)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.ListCrossReferences(site);
        }

        public DataTable ListSalesPartAudit(string siteCode, string catalogNo)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.ListSalesPartAudit(site, Required(catalogNo, "mã bán"));
        }

        public DataTable ListCrossReferenceAudit(string siteCode, string customerNo, string catalogNo, string customerPartNo)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.ListCrossReferenceAudit(site, Required(customerNo, "khách hàng"), Required(catalogNo, "mã bán"), Required(customerPartNo, "mã khách"));
        }

        /// <summary>Thêm / đổi điều chỉnh Sales Part. ALLOW bắt buộc có mã nhà máy (Inventory Part). Chỉ ghi MES.FVN_SalesPartOverride; IFS không đổi.</summary>
        public void SetSalesPart(string siteCode, string catalogNo, string overrideAction, string inventoryPartNo, string reason)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);
            string action = NormalizeAction(overrideAction);
            string inventory = (inventoryPartNo ?? string.Empty).Trim();
            if (action == ActionAllow && inventory.Length == 0) throw new ArgumentException("ALLOW cần mã nhà máy (Inventory Part) của mã bán.");
            _repository.SetSalesPart(site, Required(catalogNo, "mã bán"), action, action == ActionAllow ? inventory : null, Reason(reason), AuthorizationGuard.ActorCode);
        }

        public void RemoveSalesPart(string siteCode, string catalogNo)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);
            _repository.RemoveSalesPart(site, Required(catalogNo, "mã bán"), AuthorizationGuard.ActorCode);
        }

        /// <summary>Thêm / đổi điều chỉnh Cross Reference (mã khách → mã bán của một khách). Chỉ ghi MES.FVN_SalesPartCrossRefOverride; IFS không đổi.</summary>
        public void SetCrossReference(string siteCode, string customerNo, string catalogNo, string customerPartNo, string overrideAction, string reason)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);
            _repository.SetCrossReference(site, Required(customerNo, "khách hàng"), Required(catalogNo, "mã bán"), Required(customerPartNo, "mã khách"),
                NormalizeAction(overrideAction), Reason(reason), AuthorizationGuard.ActorCode);
        }

        public void RemoveCrossReference(string siteCode, string customerNo, string catalogNo, string customerPartNo)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);
            _repository.RemoveCrossReference(site, Required(customerNo, "khách hàng"), Required(catalogNo, "mã bán"), Required(customerPartNo, "mã khách"), AuthorizationGuard.ActorCode);
        }

        /// <summary>Vì sao một mã khách trên tem bị từ chối / được chấp nhận. Chỉ đọc, cần quyền xem theo Site.</summary>
        public LabelDiagnosis DiagnoseLabel(string siteCode, string customerNo, string labelPartNo, string factoryPartNo)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "VIEW", "SITE", site, site);
            return _repository.DiagnoseLabel(site, Required(customerNo, "khách hàng"), Required(labelPartNo, "mã khách trên tem"), (factoryPartNo ?? string.Empty).Trim());
        }

        private static string NormalizeAction(string overrideAction)
        {
            string action = (overrideAction ?? string.Empty).Trim().ToUpperInvariant();
            if (action != ActionAllow && action != ActionBlock) throw new ArgumentException("Hành động phải là ALLOW hoặc BLOCK.");
            return action;
        }

        private static string Reason(string reason)
        {
            string why = (reason ?? string.Empty).Trim();
            if (why.Length == 0) throw new ArgumentException("Phải nhập lý do điều chỉnh.");
            if (why.Length > 400) throw new ArgumentException("Lý do tối đa 400 ký tự.");
            return why;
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
