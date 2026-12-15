using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.DataLifecycle
{
    /// <summary>Truy cập SQL cho vòng đời dữ liệu 20 năm (migration 281, 284, 285). Chỉ gọi procedure/view đã có; không DDL.</summary>
    public sealed class DataLifecycleRepository
    {
        private readonly string _cs;

        public DataLifecycleRepository(string connectionString = null)
        {
            _cs = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        private static object Db(string s) { return string.IsNullOrWhiteSpace(s) ? (object)DBNull.Value : s.Trim(); }

        private static DataTable Fill(SqlCommand cmd)
        {
            var dt = new DataTable();
            using (var da = new SqlDataAdapter(cmd)) da.Fill(dt);
            return dt;
        }

        public DataTable SearchHistory(string site, string part, string lot, string qr, DateTime? fromUtc, DateTime? toUtc, int maxRows)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_History_Search", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = Db(site);
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 60).Value = Db(part);
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = Db(lot);
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 1000).Value = Db(qr);
                cmd.Parameters.Add("@FromUtc", SqlDbType.DateTime2).Value = fromUtc.HasValue ? (object)fromUtc.Value : DBNull.Value;
                cmd.Parameters.Add("@ToUtc", SqlDbType.DateTime2).Value = toUtc.HasValue ? (object)toUtc.Value : DBNull.Value;
                cmd.Parameters.Add("@MaxRows", SqlDbType.Int).Value = maxRows;
                return Fill(cmd);
            }
        }

        /// <summary>Truy vết genealogy nhiều tầng: DOWN = linh kiện → thành phẩm đã dùng; UP = thành phẩm → linh kiện đã tiêu thụ.</summary>
        public DataTable TraceLot(string site, string lot, string part, string direction, int maxDepth, int maxRows)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_History_LotTrace", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = Db(site);
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = Db(lot);
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 60).Value = Db(part);
                cmd.Parameters.Add("@Direction", SqlDbType.VarChar, 4).Value = direction;
                cmd.Parameters.Add("@MaxDepth", SqlDbType.Int).Value = maxDepth;
                cmd.Parameters.Add("@MaxRows", SqlDbType.Int).Value = maxRows;
                return Fill(cmd);
            }
        }

        public DataTable GrowthTrend()
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(@"
SELECT SchemaName,TableName,Captures,SpanDays,LastRows,LastReservedMB,ReservedMBPerDay,LinearProjectionReservedMBIn20Years,LastCapturedAtUtc
FROM MES.vw_FVN_DataGrowthTrend ORDER BY LastReservedMB DESC", cn))
                return Fill(cmd);
        }

        public void CaptureGrowth(string note)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_DataGrowth_Capture", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 300 })
            {
                cmd.Parameters.Add("@Note", SqlDbType.NVarChar, 200).Value = Db(note);
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        public DataTable Policies()
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(@"
SELECT DataClass,SchemaName,TableName,HotDays,WarmDays,MinRetentionYears,ArchiveMode,PurgeAllowed,IsEnabled,PolicyVersion,UpdatedBy,UpdatedAtUtc,Note
FROM MES.FVN_DataRetentionPolicy ORDER BY DataClass", cn))
                return Fill(cmd);
        }

        public void SetZones(string dataClass, int hotDays, int warmDays, string actor)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_DataRetentionPolicy_SetZones", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@DataClass", SqlDbType.VarChar, 40).Value = dataClass;
                cmd.Parameters.Add("@HotDays", SqlDbType.Int).Value = hotDays;
                cmd.Parameters.Add("@WarmDays", SqlDbType.Int).Value = warmDays;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        public DataTable Holds(bool activeOnly)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(@"
SELECT HoldId,SiteCode,ScopeType,ScopeValue,FromUtc,ToUtc,Reason,HoldStatus,ReviewDate,PlacedBy,PlacedAtUtc,ReleasedBy,ReleasedAtUtc,ReleaseReason
FROM MES.FVN_DataHold WHERE (@Active=0 OR HoldStatus='ACTIVE') ORDER BY HoldId DESC", cn))
            {
                cmd.Parameters.Add("@Active", SqlDbType.Bit).Value = activeOnly;
                return Fill(cmd);
            }
        }

        public void PlaceHold(string site, string scopeType, string scopeValue, string reason, string actor)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_DataHold_Place", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = Db(site);
                cmd.Parameters.Add("@ScopeType", SqlDbType.VarChar, 12).Value = scopeType;
                cmd.Parameters.Add("@ScopeValue", SqlDbType.NVarChar, 120).Value = scopeValue;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = reason;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        public void ReleaseHold(long holdId, string reason, string actor)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_DataHold_Release", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@HoldId", SqlDbType.BigInt).Value = holdId;
                cmd.Parameters.Add("@ReleaseReason", SqlDbType.NVarChar, 400).Value = reason;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }
    }
}
