using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.KhoCore.Repositories
{
    /// <summary>Persistence boundary for MES stocktake documents. All quantity mutations are SQL procedures.</summary>
    public sealed class MesStocktakeRepository
    {
        private readonly string _connectionString;

        public MesStocktakeRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable List(string siteCode, string areaCode, int? warehouseId)
        {
            return Fill(@"
SELECT * FROM MES.vw_FVN_StocktakeSummary
WHERE SiteCode=@site AND AreaCode=@area AND (@warehouse IS NULL OR WarehouseId=@warehouse)
ORDER BY CreatedAtUtc DESC,StocktakeId DESC;",
                p =>
                {
                    p.Add("@site", SqlDbType.NVarChar, 30).Value = siteCode;
                    p.Add("@area", SqlDbType.VarChar, 8).Value = areaCode;
                    p.Add("@warehouse", SqlDbType.Int).Value = (object)warehouseId ?? DBNull.Value;
                });
        }

        public DataTable ListWarehouses(string siteCode, string areaCode)
        {
            return Fill(@"
SELECT WarehouseId,Name AS WarehouseName
FROM dbo.FVN_Warehouse
WHERE SiteCode=@site AND AreaCode=@area AND IsActive=1
 AND Name NOT IN(N'KHO_AO_PART',N'KHO_AO_WIP',N'KHO_AO_NHAP_LOAT')
ORDER BY Name;",
                p => { p.Add("@site", SqlDbType.NVarChar, 30).Value = siteCode; p.Add("@area", SqlDbType.VarChar, 8).Value = areaCode; });
        }

        public DataTable ListLines(long stocktakeId)
        {
            return Fill(@"
SELECT l.StocktakeLineId,l.LocationNo,l.PostingSlotId,l.PartNo,l.LotNo,l.StockState,
 p.UnitMeas AS UomCode,l.ExpectedQty,l.ReservedQty,l.CountedQty,l.VarianceQty,l.CountedBy,l.CountedAtUtc,l.InventoryTransactionId
FROM MES.FVN_StocktakeLine l
JOIN IFS.FVN_InventoryPart p ON p.SiteCode=l.SiteCode AND p.PartNo=l.PartNo
WHERE l.StocktakeId=@id
ORDER BY l.LocationNo,l.PartNo,l.LotNo,l.StockState;",
                p => p.Add("@id", SqlDbType.BigInt).Value = stocktakeId);
        }

        public long Create(string siteCode, string areaCode, int? warehouseId, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Stocktake_Create", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 120;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@AreaCode", SqlDbType.VarChar, 8).Value = areaCode;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = (object)warehouseId ?? DBNull.Value;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                var output = cmd.Parameters.Add("@StocktakeId", SqlDbType.BigInt);
                output.Direction = ParameterDirection.Output;
                cn.Open();
                cmd.ExecuteNonQuery();
                return Convert.ToInt64(output.Value);
            }
        }

        public void SetCount(long stocktakeId, long lineId, decimal countedQty, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_SetCount", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@StocktakeLineId", SqlDbType.BigInt).Value = lineId;
                var qty = p.Add("@CountedQty", SqlDbType.Decimal); qty.Precision = 19; qty.Scale = 6; qty.Value = countedQty;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = (object)reason ?? DBNull.Value;
            });
        }

        public void Submit(long stocktakeId, string actor)
        {
            Execute("MES.usp_FVN_Stocktake_Submit", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public void ApproveAndPost(long stocktakeId, string actor)
        {
            Execute("MES.usp_FVN_Stocktake_ApproveAndPost", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public void Reject(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Reject", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
            });
        }

        public void Reopen(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Reopen", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
            });
        }

        public void Cancel(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Cancel", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
            });
        }

        private DataTable Fill(string sql, Action<SqlParameterCollection> bind)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 90 })
            {
                bind(cmd.Parameters);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
            }
            return table;
        }

        private void Execute(string procedure, Action<SqlParameterCollection> bind)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                bind(cmd.Parameters);
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }
    }
}