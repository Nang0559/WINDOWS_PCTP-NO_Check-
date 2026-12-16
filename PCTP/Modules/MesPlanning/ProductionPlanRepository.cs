using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
namespace PCTP.Modules.MesPlanning
{
    public sealed class ProductionPlanRepository : IProductionPlanRepository
    {
        private readonly string _connectionString;
        public ProductionPlanRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }
        public DataTable GetPlanLines(string siteCode)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionPlan_List", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value =
                    string.IsNullOrWhiteSpace(siteCode) ? (object)DBNull.Value : siteCode.Trim();
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public IList<string> GetActiveSites()
        {
            var sites = new List<string>();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("SELECT SiteCode FROM dbo.vFVN_Site WHERE SiteStatus = N'OK' ORDER BY SiteCode", cn))
            {
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                    while (rd.Read()) sites.Add(rd.GetString(0));
            }
            return sites;
        }

        public DataTable GetProductionLines(string siteCode)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
/* The upload key is (SiteCode, IFS ProductionLineCode). dbo.FVN_ProductionLine is the separate LOT-line master. */
SELECT m.PlanProductionLineCode AS LineCode, m.LotLineCode, m.DepartmentCode,
       COALESCE(NULLIF(LTRIM(RTRIM(ifsLine.Description)), N''), lotLine.LineName) AS LineName,
       ifsLine.Description AS IFSLineName
FROM MES.FVN_ProductionLotCodeMap AS m
JOIN IFS.FVN_Site AS ifsSite ON ifsSite.SiteCode=m.SiteCode AND ifsSite.IsPresentInIfs=1
JOIN dbo.FVN_PCTPSite AS pctpSite ON pctpSite.SiteCode=m.SiteCode AND pctpSite.IsActive=1
JOIN IFS.FVN_ProductionLine AS ifsLine ON ifsLine.SiteCode=m.SiteCode AND ifsLine.ProductionLineCode=m.PlanProductionLineCode AND ifsLine.IsActive=1
LEFT JOIN dbo.FVN_ProductionLine AS lotLine ON lotLine.SiteCode=m.SiteCode AND lotLine.LineCode=m.LotLineCode
WHERE m.SiteCode=@SiteCode AND m.IsActive=1
ORDER BY m.PlanProductionLineCode;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (siteCode ?? string.Empty).Trim();
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public IList<string> GetLineParts(string siteCode, string productionLineCode)
        {
            var parts = new List<string>();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
/* IFS Production Line by Part (migration 173) after the PC-TP MES overrides (migration 175). Key: (SiteCode, ProductionLineCode, PartNo). */
SELECT PartNo FROM MES.vw_FVN_ProductionLinePartEffective
WHERE SiteCode=@SiteCode AND ProductionLineCode=@ProductionLineCode AND IsEffective=1;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (siteCode ?? string.Empty).Trim();
                cmd.Parameters.Add("@ProductionLineCode", SqlDbType.NVarChar, 30).Value = (productionLineCode ?? string.Empty).Trim();
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                    while (rd.Read()) parts.Add(rd.GetString(0));
            }
            return parts;
        }

        public void ImportRows(IList<ProductionPlanImportRow> rows, string sourceFileName, string createdBy)
        {
            if (rows == null || rows.Count == 0) throw new ArgumentException("Không có dòng kế hoạch để upload.");
            using (var cn = new SqlConnection(_connectionString))
            {
                cn.Open();
                using (var tx = cn.BeginTransaction())
                {
                    try
                    {
                        foreach (var row in rows)
                        {
                            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionPlan_ImportRowV2", cn, tx))
                            {
                                cmd.CommandType = CommandType.StoredProcedure;
                                cmd.CommandTimeout = 60;
                                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = row.SiteCode;
                                cmd.Parameters.Add("@PlanNo", SqlDbType.NVarChar, 80).Value = row.PlanNo;
                                cmd.Parameters.Add("@PlanDate", SqlDbType.Date).Value = row.PlanDate.Date;
                                cmd.Parameters.Add("@LineNo", SqlDbType.Int).Value = row.LineNo;
                                cmd.Parameters.Add("@ShiftCode", SqlDbType.NVarChar, 20).Value = row.ShiftCode;
                                cmd.Parameters.Add("@ProductionLineCode", SqlDbType.NVarChar, 30).Value = row.ProductionLineCode;
                                cmd.Parameters.Add("@ProductPartNo", SqlDbType.NVarChar, 100).Value = row.ProductPartNo;
                                var qty = cmd.Parameters.Add("@PlannedQty", SqlDbType.Decimal); qty.Precision = 19; qty.Scale = 6; qty.Value = row.PlannedQty;
                                cmd.Parameters.Add("@UomCode", SqlDbType.NVarChar, 40).Value = row.UomCode;
                                cmd.Parameters.Add("@PlannedStartUtc", SqlDbType.DateTime2).Value = (object)row.PlannedStart ?? DBNull.Value;
                                cmd.Parameters.Add("@PlannedEndUtc", SqlDbType.DateTime2).Value = (object)row.PlannedEnd ?? DBNull.Value;
                                cmd.Parameters.Add("@SourceFileName", SqlDbType.NVarChar, 260).Value = (object)sourceFileName ?? DBNull.Value;
                                cmd.Parameters.Add("@CreatedBy", SqlDbType.NVarChar, 100).Value = createdBy;
                                cmd.Parameters.Add("@ProductPartSource", SqlDbType.VarChar, 8).Value = string.IsNullOrWhiteSpace(row.ProductPartSource) ? "IFS" : row.ProductPartSource.Trim().ToUpperInvariant();
                                cmd.ExecuteScalar();
                            }
                        }
                        tx.Commit();
                    }
                    catch { try { tx.Rollback(); } catch { } throw; }
                }
            }
        }
    }
}