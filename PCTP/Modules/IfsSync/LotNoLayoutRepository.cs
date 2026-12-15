using System;
using System.Configuration;
using System.Collections.Generic;
using System.Linq;
using System.Data;
using System.Data.SqlClient;
using System.Xml.Linq;
using PCTP.Infrastructure.Security;
using PCTP.Common;

namespace PCTP.Modules.IfsSync
{
    /// <summary>Site-scoped access to the internal LOT structure (separate from business LOT-code rules).</summary>
    public sealed class LotNoLayoutRepository
    {
        public const string FunctionCode = "MES.IFS_MAP_CENTER";
        private readonly string _connectionString;

        public LotNoLayoutRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataSet GetLayouts(string site)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotNoLayout_List", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                var data = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(data);
                return data;
            }
        }

        public long SaveDraft(string site, string lotType, long? layoutId, string mode,
            DateTime effectiveFrom, int maxLength, IEnumerable<LotNoLayoutSegment> segments, string actor)
        {
            Demand(site, "EDIT");
            var payload = new XElement("Segments",
                (segments ?? Enumerable.Empty<LotNoLayoutSegment>()).Select(x =>
                    new XElement("Segment",
                        new XAttribute("SequenceNo", x.SequenceNo),
                        new XAttribute("SegmentCode", x.SegmentCode ?? string.Empty),
                        new XAttribute("SegmentLength", x.Length),
                        new XAttribute("ValueSource", x.ValueSource ?? string.Empty),
                        new XAttribute("SourceParameter", x.SourceParameter ?? string.Empty),
                        new XAttribute("FormatCode", x.FormatCode ?? string.Empty),
                        new XAttribute("IsRequired", x.IsRequired ? "1" : "0"))));
            string segmentsXml = payload.ToString(SaveOptions.DisableFormatting);
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotNoLayout_SaveDraft", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@LotType", SqlDbType.VarChar, 12).Value = lotType;
                cmd.Parameters.Add("@LayoutId", SqlDbType.BigInt).Value = layoutId.HasValue ? (object)layoutId.Value : DBNull.Value;
                cmd.Parameters.Add("@LayoutMode", SqlDbType.VarChar, 12).Value = mode;
                cmd.Parameters.Add("@EffectiveFrom", SqlDbType.Date).Value = effectiveFrom.Date;
                cmd.Parameters.Add("@MaxLotLength", SqlDbType.SmallInt).Value = maxLength;
                cmd.Parameters.Add("@SegmentsXml", SqlDbType.Xml).Value = segmentsXml;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                object value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("SQL không trả LayoutId sau khi lưu bản nháp.");
                return Convert.ToInt64(value);
            }
        }

        public DataSet Preview(string site, long layoutId, string sampleLotNo)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotNoLayout_Preview", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@LayoutId", SqlDbType.BigInt).Value = layoutId;
                cmd.Parameters.Add("@SampleLotNo", SqlDbType.NVarChar, 120).Value = sampleLotNo ?? string.Empty;
                var data = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(data);
                return data;
            }
        }

        public DataTable GetImpact(string site, string lotType)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotNoLayout_Impact", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@LotType", SqlDbType.VarChar, 12).Value = lotType;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public void Publish(string site, long layoutId, string actor)
        {
            Demand(site, "EDIT");
            ExecuteSiteCommand("MES.usp_FVN_LotNoLayout_Publish", site, layoutId, actor);
            PCTP.Common.LotNoLayoutAmbient.Refresh();
        }

        public void Retire(string site, long layoutId, string actor)
        {
            Demand(site, "EDIT");
            ExecuteSiteCommand("MES.usp_FVN_LotNoLayout_Retire", site, layoutId, actor);
            PCTP.Common.LotNoLayoutAmbient.Refresh();
        }

        public void SavePlantCode(string site, string plantCode, bool active, string actor)
        {
            Demand(site, "EDIT");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_SitePlantCode_Save", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@PlantCode", SqlDbType.Char, 2).Value = (plantCode ?? string.Empty).Trim().ToUpperInvariant();
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = active;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        private void ExecuteSiteCommand(string procedure, string site, long layoutId, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@LayoutId", SqlDbType.BigInt).Value = layoutId;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        private static void Demand(string site, string action)
        {
            AuthorizationGuard.Demand(FunctionCode, action);
            string normalized = NormalizeSite(site);
            AuthorizationGuard.DemandScope(FunctionCode, "SITE", normalized, normalized);
        }

        private static string NormalizeSite(string site)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("SiteCode là bắt buộc.", "site");
            return site.Trim().ToUpperInvariant();
        }
    }
}