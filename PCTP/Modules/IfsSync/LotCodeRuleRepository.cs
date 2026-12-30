using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.IfsSync
{
    /// <summary>Access to versioned MES LOT code rules and business LOT issuance.</summary>
    public sealed class LotCodeRuleRepository
    {
        private readonly string _connectionString;

        public LotCodeRuleRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        /// <summary>Function code of the LOT code rule screen (migration 159 copies grants from MES.IFS_MAP_CENTER).</summary>
        public const string FunctionCode = "MES.LOT_CODE_RULE";

        public DataTable GetRules(string site)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT * FROM MES.vw_FVN_LotCodeRuleAdmin
                WHERE SiteCode=@SiteCode ORDER BY RuleCode,VersionNo DESC;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                return table;
            }
        }

        public DataTable GetRegistrations(string site)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT * FROM MES.vw_FVN_LotCodeRegistrationAdmin
                WHERE SiteCode=@SiteCode ORDER BY RegisteredAtUtc DESC;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                return table;
            }
        }

        public Tuple<long, long> SaveDraft(string site, long? ruleId, long? versionId, string lotType,
            string partNo, string ruleCode, string ruleName, string template, string dateFormat,
            int sequenceWidth, string sequenceReset, DateTime effectiveFrom, string actor,
            string departmentCode = null, string lotLineCode = null)
        {
            Demand(site, "EDIT");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotCodeRule_SaveDraft", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@RuleId", SqlDbType.BigInt).Value = ruleId.HasValue ? (object)ruleId.Value : DBNull.Value;
                cmd.Parameters.Add("@RuleVersionId", SqlDbType.BigInt).Value = versionId.HasValue ? (object)versionId.Value : DBNull.Value;
                cmd.Parameters.Add("@LotType", SqlDbType.VarChar, 12).Value = lotType;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = string.IsNullOrWhiteSpace(partNo) ? (object)DBNull.Value : partNo.Trim();
                cmd.Parameters.Add("@RuleCode", SqlDbType.NVarChar, 50).Value = ruleCode.Trim();
                cmd.Parameters.Add("@RuleName", SqlDbType.NVarChar, 150).Value = ruleName.Trim();
                cmd.Parameters.Add("@FormatTemplate", SqlDbType.NVarChar, 300).Value = template.Trim();
                cmd.Parameters.Add("@DateFormat", SqlDbType.VarChar, 12).Value = dateFormat;
                cmd.Parameters.Add("@SequenceWidth", SqlDbType.TinyInt).Value = sequenceWidth;
                cmd.Parameters.Add("@SequenceReset", SqlDbType.VarChar, 24).Value = sequenceReset;
                cmd.Parameters.Add("@EffectiveFrom", SqlDbType.Date).Value = effectiveFrom.Date;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@DepartmentCode", SqlDbType.VarChar, 4).Value = string.IsNullOrWhiteSpace(departmentCode) ? (object)DBNull.Value : departmentCode.Trim();
                cmd.Parameters.Add("@LotLineCode", SqlDbType.VarChar, 3).Value = string.IsNullOrWhiteSpace(lotLineCode) ? (object)DBNull.Value : lotLineCode.Trim();
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    if (!reader.Read()) throw new InvalidOperationException("SQL không trả RuleId / RuleVersionId.");
                    return Tuple.Create(Convert.ToInt64(reader["RuleId"]), Convert.ToInt64(reader["RuleVersionId"]));
                }
            }
        }

        /// <summary>
        /// Department / line / machine combinations of the Site (active rows of MES.vw_FVN_ProductionLotDepartmentScope).
        /// Columns: DepartmentCode, LotLineCode, DepartmentCode4. Feeds the scope drop-downs and the automatic machine of a preview.
        /// </summary>
        public DataTable GetScopeLookups(string site)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT DepartmentCode, LotLineCode, RTRIM(DepartmentCode4) AS DepartmentCode4
                FROM MES.vw_FVN_ProductionLotDepartmentScope
                WHERE SiteCode=@SiteCode AND IsActive=1 ORDER BY DepartmentCode, LotLineCode;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                return table;
            }
        }

        /// <summary>IFS Inventory Parts of the Site for the Part scope drop-down (capped; the box stays editable for any other PartNo).</summary>
        public DataTable GetPartNos(string site)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT TOP (5000) PartNo FROM IFS.FVN_InventoryPart
                WHERE SiteCode=@SiteCode ORDER BY PartNo;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                return table;
            }
        }

        /// <summary>
        /// Which PUBLISHED rule a LOT of this Site + LotType + Part + Department + Line would get on the date.
        /// Same selection and ordering as MES.usp_FVN_LotCode_Register (most specific wins: Part 4 + Department 2 + Line 1, then newest version).
        /// Returns null when no published rule applies (the LOT then keeps only its internal 20-character LotNo).
        /// </summary>
        public DataRow ResolveApplicableRule(string site, string lotType, string partNo, string departmentCode, string lotLineCode, DateTime date)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT TOP (1) r.RuleCode, r.RuleName, r.PartNo, r.DepartmentCode, r.LotLineCode,
                    v.VersionNo, v.FormatTemplate, v.EffectiveFrom
                FROM MES.FVN_LotCodeRule r JOIN MES.FVN_LotCodeRuleVersion v ON v.RuleId=r.RuleId
                WHERE r.SiteCode=@SiteCode AND r.LotType=@LotType AND r.IsEnabled=1
                  AND (r.PartNo=@PartNo OR r.PartNo IS NULL)
                  AND (r.DepartmentCode IS NULL OR r.DepartmentCode=@DepartmentCode)
                  AND (r.LotLineCode IS NULL OR r.LotLineCode=@LotLineCode)
                  AND v.RuleStatus='PUBLISHED' AND v.EffectiveFrom<=@RequestDate
                ORDER BY (CASE WHEN r.PartNo=@PartNo THEN 4 ELSE 0 END
                        + CASE WHEN r.DepartmentCode IS NOT NULL THEN 2 ELSE 0 END
                        + CASE WHEN r.LotLineCode IS NOT NULL THEN 1 ELSE 0 END) DESC, v.EffectiveFrom DESC, v.VersionNo DESC;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@LotType", SqlDbType.VarChar, 12).Value = (lotType ?? string.Empty).Trim().ToUpperInvariant();
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = string.IsNullOrWhiteSpace(partNo) ? (object)DBNull.Value : partNo.Trim();
                cmd.Parameters.Add("@DepartmentCode", SqlDbType.VarChar, 4).Value = string.IsNullOrWhiteSpace(departmentCode) ? (object)DBNull.Value : departmentCode.Trim();
                cmd.Parameters.Add("@LotLineCode", SqlDbType.VarChar, 3).Value = string.IsNullOrWhiteSpace(lotLineCode) ? (object)DBNull.Value : lotLineCode.Trim();
                cmd.Parameters.Add("@RequestDate", SqlDbType.Date).Value = date.Date;
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                return table.Rows.Count == 0 ? null : table.Rows[0];
            }
        }

        public string Preview(long versionId, DateTime date, string shift, string machine, string purpose, long sequence, string partNo = null)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotCodeRule_Preview", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@RuleVersionId", SqlDbType.BigInt).Value = versionId;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = string.IsNullOrWhiteSpace(partNo) ? (object)DBNull.Value : partNo.Trim();
                cmd.Parameters.Add("@RequestDate", SqlDbType.Date).Value = date.Date;
                cmd.Parameters.Add("@ShiftCode", SqlDbType.NVarChar, 20).Value = string.IsNullOrWhiteSpace(shift) ? (object)DBNull.Value : shift.Trim();
                cmd.Parameters.Add("@MachineCode", SqlDbType.NVarChar, 40).Value = string.IsNullOrWhiteSpace(machine) ? (object)DBNull.Value : machine.Trim();
                cmd.Parameters.Add("@LotPurposeCode", SqlDbType.VarChar, 3).Value = string.IsNullOrWhiteSpace(purpose) ? "1" : purpose.Trim();
                cmd.Parameters.Add("@SequenceNo", SqlDbType.BigInt).Value = sequence;
                cn.Open();
                return Convert.ToString(cmd.ExecuteScalar());
            }
        }

        public void Validate(string site, long versionId, string actor)
        {
            Demand(site, "EDIT");
            ExecuteSiteProcedure("MES.usp_FVN_LotCodeRule_Validate", site, versionId, actor);
        }

        public void Publish(string site, long versionId, string actor)
        {
            Demand(site, "EDIT");
            ExecuteSiteProcedure("MES.usp_FVN_LotCodeRule_Publish", site, versionId, actor);
        }

        public void Retire(string site, long versionId, string actor)
        {
            Demand(site, "EDIT");
            ExecuteSiteProcedure("MES.usp_FVN_LotCodeRule_Retire", site, versionId, actor);
        }

        public long FindMaterialLotId(string site, string partNo, string internalLotNo)
        {
            Demand(site, "VIEW");
            if (string.IsNullOrWhiteSpace(partNo) || string.IsNullOrWhiteSpace(internalLotNo))
                throw new ArgumentException("PartNo và LotNo nội bộ là bắt buộc.");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT MaterialLotId FROM MES.FVN_MaterialLot
                WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND LotNo=@LotNo;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo.Trim();
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = internalLotNo.Trim();
                cn.Open();
                object value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("Không tìm thấy MaterialLot theo Site + PartNo + LotNo nội bộ.");
                return Convert.ToInt64(value);
            }
        }

        public DataTable ResolveBusinessCode(string site, string productionLotCode)
        {
            Demand(site, "VIEW");
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotCode_Resolve", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@ProductionLotCode", SqlDbType.NVarChar, 120).Value = productionLotCode == null
                    ? (object)DBNull.Value : productionLotCode.Trim();
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                return table;
            }
        }

        /// <summary>
        /// Rejects Part / Department / Line / Shift / Machine codes that are not in the Site master data
        /// (<c>MES.usp_FVN_LotCodeScope_Assert</c>, migration 160). Empty values are skipped (= "all" / not given).
        /// </summary>
        private void AssertScope(string site, string partNo, string department, string line, string shift, string machine)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotCodeScope_Assert", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = NullIfBlank(partNo);
                cmd.Parameters.Add("@DepartmentCode", SqlDbType.VarChar, 4).Value = NullIfBlank(department);
                cmd.Parameters.Add("@LotLineCode", SqlDbType.VarChar, 3).Value = NullIfBlank(line);
                cmd.Parameters.Add("@ShiftCode", SqlDbType.NVarChar, 20).Value = NullIfBlank(shift);
                cmd.Parameters.Add("@MachineCode", SqlDbType.NVarChar, 40).Value = NullIfBlank(machine);
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        private static object NullIfBlank(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? (object)DBNull.Value : value.Trim();
        }

        public DataTable RegisterExistingLot(string site, long materialLotId, DateTime date,
            string shift, string machine, string purpose, string actor)
        {
            Demand(site, "EDIT");
            // Shift / machine must come from the Site master data (migration 160), not from whatever was typed.
            AssertScope(site, null, null, null, shift, machine);
            var result = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_LotCode_Register", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId;
                cmd.Parameters.Add("@RequestDate", SqlDbType.Date).Value = date.Date;
                cmd.Parameters.Add("@ShiftCode", SqlDbType.NVarChar, 20).Value = string.IsNullOrWhiteSpace(shift) ? (object)DBNull.Value : shift.Trim();
                cmd.Parameters.Add("@MachineCode", SqlDbType.NVarChar, 40).Value = string.IsNullOrWhiteSpace(machine) ? (object)DBNull.Value : machine.Trim();
                cmd.Parameters.Add("@LotPurposeCode", SqlDbType.VarChar, 3).Value = string.IsNullOrWhiteSpace(purpose) ? "1" : purpose.Trim();
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@RequireRule", SqlDbType.Bit).Value = true;
                var output = cmd.Parameters.Add("@ProductionLotCode", SqlDbType.NVarChar, 120);
                output.Direction = ParameterDirection.Output;
                cn.Open();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
            }
            return result;
        }

        private void ExecuteSiteProcedure(string procedure, string site, long versionId, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NormalizeSite(site);
                cmd.Parameters.Add("@RuleVersionId", SqlDbType.BigInt).Value = versionId;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        private static void Demand(string site, string action)
        {
            AuthorizationGuard.Demand(FunctionCode, action);
            AuthorizationGuard.DemandScope(FunctionCode, "SITE", NormalizeSite(site), NormalizeSite(site));
        }

        private static string NormalizeSite(string site)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("SiteCode là bắt buộc.", "site");
            return site.Trim().ToUpperInvariant();
        }
    }
}