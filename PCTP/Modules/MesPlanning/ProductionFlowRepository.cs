using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
namespace PCTP.Modules.MesPlanning
{
    public sealed class ProductionFlowRepository : IProductionFlowRepository
    {
        private readonly string _connectionString;
        public ProductionFlowRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetComponentDemandLines(string siteCode, long productionPlanLineId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var source = new SqlCommand("DECLARE @Source varchar(8)='IFS'; IF COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NOT NULL EXEC sys.sp_executesql N'SELECT @Out=ProductPartSource FROM MES.FVN_ProductionPlanLine WHERE SiteCode=@Site AND ProductionPlanLineId=@Id;',N'@Site nvarchar(30),@Id bigint,@Out varchar(8) OUTPUT',@Site=@Site,@Id=@Id,@Out=@Source OUTPUT; SELECT @Source;", cn))
            {
                source.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = siteCode;
                source.Parameters.Add("@Id", SqlDbType.BigInt).Value = productionPlanLineId;
                cn.Open();
                object partSource = source.ExecuteScalar();
                if (partSource == null || partSource == DBNull.Value)
                    throw new InvalidOperationException("Không tìm thấy dòng kế hoạch sản xuất.");
                if (string.Equals(Convert.ToString(partSource), "MANUAL", StringComparison.OrdinalIgnoreCase))
                    return new DataTable("ComponentDemand");
            }
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentDemand_ListV2", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 30;
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public long GetChangeVersion()
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(
                "SELECT ChangeVersion FROM MES.FVN_ProductionFlowChangeVersion WHERE ChangeVersionId=1;", cn))
            {
                cmd.CommandTimeout = 5;
                cn.Open();
                object value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("Chưa cài migration 049 cho change-version MES.");
                return Convert.ToInt64(value);
            }
        }

        public DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate, string departmentScopeXml)
        {
            return GetDashboard(siteCode, fromDate, toDate, departmentScopeXml, null, null);
        }

        public DataTable GetDashboard(string siteCode, DateTime? fromDate, DateTime? toDate, string departmentScopeXml, string departmentCode, string productionLineCode)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionFlow_Dashboard", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@FromDate", SqlDbType.Date).Value = (object)fromDate?.Date ?? DBNull.Value;
                cmd.Parameters.Add("@ToDate", SqlDbType.Date).Value = (object)toDate?.Date ?? DBNull.Value;
                cmd.Parameters.Add("@DepartmentScopeXml", SqlDbType.Xml).Value = departmentScopeXml;
                departmentCode = NormalizeFilter(departmentCode);
                productionLineCode = NormalizeFilter(productionLineCode);
                // Keep the original four-parameter call shape for ALL. Older DBs can still show the unfiltered dashboard;
                // the optional narrowing parameters are sent only when the user selects a concrete department or line.
                if (departmentCode != null || productionLineCode != null)
                {
                    cmd.Parameters.Add("@DepartmentCode", SqlDbType.NVarChar, 4).Value = (object)departmentCode ?? DBNull.Value;
                    cmd.Parameters.Add("@ProductionLineCode", SqlDbType.NVarChar, 30).Value = (object)productionLineCode ?? DBNull.Value;
                }
                var table = new DataTable("ProductionFlow");
                try
                {
                    using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                }
                catch (SqlException ex)
                {
                    if (ex.Number == 8144 && (departmentCode != null || productionLineCode != null))
                        throw new InvalidOperationException("Database chưa có migration 406 cho bộ lọc Bộ phận / Line sản xuất. Chạy migration 406 trên DB test trước khi dùng filter cụ thể.", ex);
                    throw;
                }
                return table;
            }
        }

        public DataTable GetFilterOptions(string siteCode, string departmentScopeXml)
        {
            const string sql = @"
DECLARE @Scope TABLE (DepartmentCode nvarchar(4) NOT NULL PRIMARY KEY);
INSERT @Scope(DepartmentCode)
SELECT DISTINCT N.value('.', 'nvarchar(4)')
FROM @DepartmentScopeXml.nodes('/Scopes/Department') AS X(N);

SELECT DISTINCT
    map.DepartmentCode,
    map.PlanProductionLineCode AS ProductionLineCode
FROM MES.FVN_ProductionLotCodeMap AS map
INNER JOIN dbo.FVN_ProductionDepartment AS department
    ON department.SiteCode = map.SiteCode
   AND department.DepartmentCode = map.DepartmentCode
   AND department.LineCode = map.LotLineCode
   AND department.IsActive = 1
INNER JOIN dbo.FVN_ProductionLine AS line
    ON line.SiteCode = map.SiteCode
   AND line.LineCode = map.LotLineCode
   AND line.IsActive = 1
INNER JOIN IFS.FVN_ProductionLine AS ifsLine
    ON ifsLine.SiteCode = map.SiteCode
   AND ifsLine.ProductionLineCode = map.PlanProductionLineCode
   AND ifsLine.IsActive = 1
WHERE map.SiteCode = @SiteCode
  AND map.IsActive = 1
  AND (EXISTS (SELECT 1 FROM @Scope WHERE DepartmentCode = N'*')
       OR EXISTS (SELECT 1 FROM @Scope WHERE DepartmentCode = map.DepartmentCode))
ORDER BY map.DepartmentCode, map.PlanProductionLineCode;";
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.CommandTimeout = 30;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@DepartmentScopeXml", SqlDbType.Xml).Value = departmentScopeXml;
                var table = new DataTable("ProductionFlowFilterOptions");
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        private static string NormalizeFilter(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? null : value.Trim();
        }

        /// <summary>NG quantity + planned end date per plan line (MES.usp_FVN_ProductionFlow_Extra, migration 082).</summary>
        public DataTable GetExtra(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionFlow_Extra", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@FromDate", SqlDbType.Date).Value = (object)fromDate?.Date ?? DBNull.Value;
                cmd.Parameters.Add("@ToDate", SqlDbType.Date).Value = (object)toDate?.Date ?? DBNull.Value;
                var table = new DataTable("ProductionFlowExtra");
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }
    }
}
