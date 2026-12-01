using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.IfsSync
{
    /// <summary>MES-owned additional factory variants for one IFS Sales Part. IFS sync never writes this mapping.</summary>
    public sealed class SalesPartInventoryVariantRepository
    {
        private readonly string _connectionString;

        public SalesPartInventoryVariantRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetVariants(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT v.SiteCode, v.CatalogNo, v.FactoryPartNo, v.MappingSource, v.IsAvailable, v.IsActive, v.Reason,
       v.CreatedBy, v.ModifiedBy, v.UpdatedAtUtc,
       cc.CustomerPairs,
       ISNULL(cc.CustomerCount, 0) AS CustomerCount,
       m.LegacyItemId5 AS ItemId5,
       CASE WHEN v.IsAvailable = 1 AND v.IsActive = 1
            THEN CASE WHEN m.LegacyItemId5 IS NULL THEN 'MISSING_ITEM_ID' ELSE 'OK' END
       END AS ItemIdStatus
FROM MES.vw_FVN_SalesPartInventoryVariantAdmin AS v
LEFT JOIN MES.FVN_ProductionLotItemCodeMap AS m ON m.SiteCode = v.SiteCode AND m.PartNo = v.FactoryPartNo
LEFT JOIN MES.vw_FVN_SalesPartCustomerCodes AS cc ON cc.SiteCode = v.SiteCode AND cc.CatalogNo = v.CatalogNo
WHERE v.SiteCode = @SiteCode
ORDER BY v.CatalogNo, v.MappingSource, v.FactoryPartNo;", site);
        }

        /// <summary>Ba tầng mã cạnh nhau (Sales Part / mã khách / Inventory Part / Item ID LOT), mỗi khách một dòng. Cần migration 125.</summary>
        public DataTable GetPartCodeThreeLayer(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT SiteCode, CatalogNo, CustomerNo, CustomerPartNo, FactoryPartNo, MappingSource, IsAvailable, IsActive, ItemId5, ItemIdStatus
FROM MES.vw_FVN_PartCodeThreeLayer
WHERE SiteCode = @SiteCode
ORDER BY CatalogNo, FactoryPartNo, CustomerNo, CustomerPartNo;", site);
        }

        public DataTable GetSalesParts(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT sp.CatalogNo, sp.InventoryPartNo AS DefaultFactoryPartNo, cc.CustomerPairs
FROM IFS.FVN_SalesPart AS sp
LEFT JOIN MES.vw_FVN_SalesPartCustomerCodes AS cc ON cc.SiteCode = sp.SiteCode AND cc.CatalogNo = sp.CatalogNo
WHERE sp.SiteCode = @SiteCode AND sp.IsPresentInIfs = 1
  AND NULLIF(LTRIM(RTRIM(sp.InventoryPartNo)), N'') IS NOT NULL
ORDER BY sp.CatalogNo;", site);
        }

        public DataTable GetInventoryParts(string siteCode)
        {
            string site = RequireSite(siteCode);
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", site, site);
            return Query(@"
SELECT PartNo
FROM IFS.FVN_InventoryPart
WHERE SiteCode = @SiteCode
ORDER BY PartNo;", site);
        }

        public void SaveVariant(string siteCode, string catalogNo, string factoryPartNo, bool isActive, string reason)
        {
            string site = RequireSite(siteCode);
            var grant = AuthorizationGuard.DemandActionAndScope(
                IfsMapCenterRepository.HubFunctionCode, "EDIT", "SITE", site, site);
            if (string.IsNullOrWhiteSpace(catalogNo)) throw new ArgumentException("CatalogNo là bắt buộc.", "catalogNo");
            if (string.IsNullOrWhiteSpace(factoryPartNo)) throw new ArgumentException("Inventory PartNo là bắt buộc.", "factoryPartNo");
            if (isActive && string.IsNullOrWhiteSpace(reason))
                throw new InvalidOperationException("Cần ghi lý do khai báo biến thể trước khi kích hoạt.");

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_SalesPartInventoryVariant_Save", cn)
            {
                CommandType = CommandType.StoredProcedure,
                CommandTimeout = 60
            })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CatalogNo", SqlDbType.NVarChar, 100).Value = catalogNo.Trim();
                cmd.Parameters.Add("@InventoryPartNo", SqlDbType.NVarChar, 100).Value = factoryPartNo.Trim();
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = isActive;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value =
                    string.IsNullOrWhiteSpace(reason) ? (object)DBNull.Value : reason.Trim();
                cmd.Parameters.Add("@UserName", SqlDbType.NVarChar, 100).Value = grant.ActorCode;
                cn.Open();
                try { cmd.ExecuteNonQuery(); }
                catch (SqlException ex) when (ex.Number >= 50000 && ex.Number <= 59999)
                {
                    throw new InvalidOperationException(ex.Message, ex);
                }
            }
        }

        private DataTable Query(string sql, string site)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                new SqlDataAdapter(cmd).Fill(table);
            }
            return table;
        }

        private static string RequireSite(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            return siteCode.Trim().ToUpperInvariant();
        }
    }
}
