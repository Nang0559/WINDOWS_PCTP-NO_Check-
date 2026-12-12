using System;
using System.Configuration;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using PCTP.Shared.Models;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.GiaoHangKhach.Configuration
{
    /// <summary>
    /// SQL-backed resolver for a complete Site/Customer/Mode/Source delivery profile.
    /// Unlike CustomerTableConfig's legacy static registry, this class resolves the
    /// profile that SQL has approved for the active Site and requested workflow.
    /// </summary>
    public sealed class CustomerDeliveryProfileResolver
    {
        private readonly string _connectionString;

        public CustomerDeliveryProfileResolver(string connectionString = null)
        {
            _connectionString = connectionString ??
                ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        /// <summary>
        /// Prevent old direct-SQL label screens from silently parsing a customer label
        /// with their fixed delimiter/LOT character assumptions once a runtime label
        /// profile is active. The MES session presenter is the supported path.
        /// </summary>
        public static void DemandLegacyLabelScannerDisabled(string siteCode, string customerNo, string legacyFormName)
        {
            if (string.IsNullOrWhiteSpace(siteCode) || string.IsNullOrWhiteSpace(customerNo))
                throw new InvalidOperationException("Thiếu Site/Customer để kiểm tra cấu hình tem trước khi mở màn hình legacy.");
            CustomerConfig config;
            try
            {
                config = new CustomerDeliveryProfileResolver().ResolveIdentity(siteCode, customerNo);
            }
            catch (KeyNotFoundException)
            {
                return; // Customer has no runtime profile; retain the explicitly legacy compatibility route.
            }
            if (config.Delivery != null && config.Delivery.Labels != null && config.Delivery.Labels.HasFormats)
                throw new InvalidOperationException("Màn hình " + legacyFormName
                    + " dùng parser QR legacy và đã bị khóa cho khách có Delivery.Labels. Hãy mở quy trình Giao hàng MES Session để parse theo Customer Delivery Profile.");
        }

        public CustomerConfig ResolveIdentity(string siteCode, string customerNo)
        {
            string site = Require(siteCode, nameof(siteCode));
            string customer = Require(customerNo, nameof(customerNo));
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT TOP(1) c.CustomerNo,c.ShortName,p.DeliveryConfigJson
FROM MES.FVN_CustomerMap c
OUTER APPLY
(
    SELECT TOP(1) DeliveryConfigJson
    FROM MES.FVN_DeliveryCustomerProfile dp
    WHERE dp.SiteCode=c.SiteCode AND dp.CustomerNo=c.CustomerNo AND dp.IsActive=1
    ORDER BY CASE WHEN dp.DeliveryConfigJson<>N'{}' THEN 0 ELSE 1 END,
             CASE dp.DeliveryMode WHEN 'MP' THEN 0 ELSE 1 END,
             CASE dp.OrderSource WHEN 'IFS' THEN 0 ELSE 1 END
) p
WHERE c.SiteCode=@SiteCode AND c.CustomerNo=@CustomerNo AND c.IsActive=1;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                cn.Open();
                using (var reader = cmd.ExecuteReader(CommandBehavior.SingleRow))
                {
                    if (!reader.Read()) throw new KeyNotFoundException("Khách hàng chưa được map hoạt động tại Site " + site + ".");
                    return BuildIdentity(reader);
                }
            }
        }

        public System.Collections.Generic.IList<CustomerConfig> GetAllCustomerConfigs(string siteCode)
        {
            string site = Require(siteCode, nameof(siteCode));
            var result = new System.Collections.Generic.List<CustomerConfig>();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT c.CustomerNo,c.ShortName,p.DeliveryConfigJson
FROM MES.FVN_CustomerMap c
OUTER APPLY
(
    SELECT TOP(1) DeliveryConfigJson
    FROM MES.FVN_DeliveryCustomerProfile dp
    WHERE dp.SiteCode=c.SiteCode AND dp.CustomerNo=c.CustomerNo AND dp.IsActive=1
    ORDER BY CASE WHEN dp.DeliveryConfigJson<>N'{}' THEN 0 ELSE 1 END,
             CASE dp.DeliveryMode WHEN 'MP' THEN 0 ELSE 1 END,
             CASE dp.OrderSource WHEN 'IFS' THEN 0 ELSE 1 END
) p
WHERE c.SiteCode=@SiteCode AND c.IsActive=1
ORDER BY c.CustomerNo;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                    while (reader.Read()) result.Add(BuildIdentity(reader));
            }
            return result;
        }

        public System.Collections.Generic.IList<string> GetCustomerConfigKeys(string siteCode)
        {
            string site = Require(siteCode, nameof(siteCode));
            var result = new System.Collections.Generic.List<string>();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT DISTINCT ConfigKey FROM MES.FVN_CustomerMap
WHERE SiteCode=@SiteCode AND IsActive=1 AND NULLIF(LTRIM(RTRIM(ConfigKey)),N'') IS NOT NULL
ORDER BY ConfigKey;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                    while (reader.Read()) result.Add(Convert.ToString(reader[0]));
            }
            return result;
        }

        public bool IsMapped(string siteCode, string customerNo)
        {
            string site = Require(siteCode, nameof(siteCode));
            string customer = Require(customerNo, nameof(customerNo));
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT CASE WHEN EXISTS
(SELECT 1 FROM MES.FVN_CustomerMap WHERE SiteCode=@SiteCode AND CustomerNo=@CustomerNo AND IsActive=1)
THEN 1 ELSE 0 END;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                cn.Open();
                return Convert.ToInt32(cmd.ExecuteScalar()) == 1;
            }
        }

        public bool HasActiveDeliveryProfile(string siteCode, string customerNo)
        {
            string site = Require(siteCode, nameof(siteCode));
            string customer = Require(customerNo, nameof(customerNo));
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"SELECT CASE WHEN EXISTS
(SELECT 1 FROM MES.FVN_CustomerMap c INNER JOIN MES.FVN_DeliveryCustomerProfile p
 ON p.SiteCode=c.SiteCode AND p.CustomerNo=c.CustomerNo AND p.IsActive=1
 WHERE c.SiteCode=@SiteCode AND c.CustomerNo=@CustomerNo AND c.IsActive=1)
THEN 1 ELSE 0 END;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                cn.Open();
                return Convert.ToInt32(cmd.ExecuteScalar()) == 1;
            }
        }

        private static CustomerConfig BuildIdentity(IDataRecord row)
        {
            string customerNo = Convert.ToString(row["CustomerNo"]);
            string shortName = Convert.ToString(row["ShortName"]);
            var config = new CustomerConfig
            {
                CustomerNo = customerNo,
                DisplayName = string.IsNullOrWhiteSpace(shortName) ? customerNo : shortName,
                CustomerName = string.IsNullOrWhiteSpace(shortName) ? customerNo : shortName,
                NhaMayMatchPatterns = new string[0]
            };
            string json = row["DeliveryConfigJson"] == DBNull.Value ? null : Convert.ToString(row["DeliveryConfigJson"]);
            if (string.IsNullOrWhiteSpace(json) || json.Trim() == "{}") return config;
            json = NormalizeConfigJson(json, customerNo);
            CustomerDeliveryRuntimeConfig runtime;
            try { runtime = JsonConvert.DeserializeObject<CustomerDeliveryRuntimeConfig>(json); }
            catch (JsonException ex) { throw new InvalidOperationException("DeliveryConfigJson không đúng cấu trúc runtime của khách " + customerNo + ".", ex); }
            if (runtime == null) return config;
            if (!string.IsNullOrWhiteSpace(runtime.CustomerName)) config.CustomerName = runtime.CustomerName.Trim();
            config.NhaMayMatchPatterns = runtime.NhaMayMatchPatterns ?? new string[0];
            if (runtime.Delivery != null)
            {
                Validate(runtime.Delivery);
                config.Delivery = runtime.Delivery;
            }
            return config;
        }

        public DataTable GetActiveCustomers(string siteCode)
        {
            string site = Require(siteCode, nameof(siteCode));
            AuthorizationGuard.DemandScope("SHIPPING.DISPATCH", "SITE", site, site);
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT c.CustomerNo,
       COALESCE(NULLIF(c.ShortName,N''),c.CustomerNo) AS CustomerName,
       MAX(CASE WHEN p.DeliveryConfigJson IS NOT NULL AND p.DeliveryConfigJson<>N'{}' THEN 1 ELSE 0 END) AS HasRuntimeConfig
FROM MES.FVN_CustomerMap c
INNER JOIN MES.FVN_DeliveryCustomerProfile p
  ON p.SiteCode=c.SiteCode AND p.CustomerNo=c.CustomerNo AND p.IsActive=1
WHERE c.SiteCode=@SiteCode AND c.IsActive=1
GROUP BY c.CustomerNo,c.ShortName
ORDER BY CustomerName,c.CustomerNo;", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                new SqlDataAdapter(cmd).Fill(table);
            }
            return table;
        }

        public CustomerDeliveryProfile Resolve(string siteCode, string customerNo,
            string deliveryMode, string orderSource)
        {
            return ResolveCore(siteCode, customerNo, deliveryMode, orderSource, false);
        }

        public CustomerDeliveryProfile ResolveAny(string siteCode, string customerNo)
        {
            return ResolveCore(siteCode, customerNo, null, null, true);
        }

        private CustomerDeliveryProfile ResolveCore(string siteCode, string customerNo,
            string deliveryMode, string orderSource, bool anyProfile)
        {
            string site = Require(siteCode, nameof(siteCode));
            string customer = Require(customerNo, nameof(customerNo));
            string mode = anyProfile ? null : Require(deliveryMode, nameof(deliveryMode)).ToUpperInvariant();
            string source = anyProfile ? null : Require(orderSource, nameof(orderSource)).ToUpperInvariant();

            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(anyProfile
                ? "MES.usp_FVN_DeliveryCustomerConfig_ResolveAny"
                : "MES.usp_FVN_DeliveryCustomerConfig_Resolve", cn)
            {
                CommandType = CommandType.StoredProcedure,
                CommandTimeout = 60
            })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                if (!anyProfile)
                {
                    cmd.Parameters.Add("@DeliveryMode", SqlDbType.VarChar, 10).Value = mode;
                    cmd.Parameters.Add("@OrderSource", SqlDbType.VarChar, 20).Value = source;
                }
                cn.Open();

                CustomerDeliveryProfile resolved;
                string json;
                using (var reader = cmd.ExecuteReader(CommandBehavior.SingleRow))
                {
                    if (!reader.Read())
                        throw new InvalidOperationException("SQL không trả về Delivery Profile.");
                    json = Convert.ToString(reader["DeliveryConfigJson"]);
                    if (string.IsNullOrWhiteSpace(json) || json.Trim() == "{}")
                        throw new InvalidOperationException(
                            "Delivery Profile đã khai báo nhưng chưa có DeliveryConfigJson. Hãy cấu hình JSON trong màn hình Customer Delivery Profile.");

                    // Adapter naming: tên bảng vật lý để trống trong profile được adapter suy ra theo quy ước.
                    // JSON đã chuẩn hóa cũng là JSON đưa vào preflight/provisioning, nên SQL luôn thấy đủ tên.
                    json = NormalizeConfigJson(json, Convert.ToString(reader["CustomerNo"]));

                    CustomerDeliveryRuntimeConfig runtime;
                    try { runtime = JsonConvert.DeserializeObject<CustomerDeliveryRuntimeConfig>(json); }
                    catch (JsonException ex)
                    {
                        throw new InvalidOperationException("DeliveryConfigJson không đúng cấu trúc runtime.", ex);
                    }
                    if (runtime == null || runtime.Delivery == null)
                        throw new InvalidOperationException("JSON phải có object Delivery chứa cấu hình xử lý đơn.");
                    Validate(runtime.Delivery);

                    string resolvedMode = Convert.ToString(reader["DeliveryMode"]);
                    string resolvedSource = Convert.ToString(reader["OrderSource"]);
                    resolved = new CustomerDeliveryProfile
                    {
                        SiteCode = Convert.ToString(reader["SiteCode"]),
                        CustomerNo = Convert.ToString(reader["CustomerNo"]),
                        CustomerName = Convert.ToString(reader["ShortName"]),
                        DeliveryMode = resolvedMode,
                        OrderSource = resolvedSource,
                        PartMappingPolicy = Convert.ToString(reader["PartMappingPolicy"]),
                        LabelProfile = Convert.ToString(reader["LabelProfile"]),
                        RequirePoRelease = Convert.ToBoolean(reader["RequirePoRelease"]),
                        RequireShipment = Convert.ToBoolean(reader["RequireShipment"]),
                        RequirePick = Convert.ToBoolean(reader["RequirePick"]),
                        AllowGearGrouping = Convert.ToBoolean(reader["AllowGearGrouping"]),
                        Customer = new CustomerConfig
                        {
                            CustomerNo = Convert.ToString(reader["CustomerNo"]),
                            DisplayName = string.IsNullOrWhiteSpace(Convert.ToString(reader["ShortName"]))
                                ? Convert.ToString(reader["CustomerNo"]) : Convert.ToString(reader["ShortName"]),
                            CustomerName = string.IsNullOrWhiteSpace(runtime.CustomerName)
                                ? Convert.ToString(reader["ShortName"]) : runtime.CustomerName.Trim(),
                            NhaMayMatchPatterns = runtime.NhaMayMatchPatterns ?? new string[0],
                            Delivery = runtime.Delivery
                        }
                    };
                }

                // Preflight kiểm tra mọi object khai báo trong profile. Nếu THIẾU bảng (lần đầu dùng
                // khách/mode/nguồn này) thì tự dựng bảng theo đúng cấu hình profile rồi kiểm tra lại.
                // Bảng đã tồn tại nhưng sai schema thì KHÔNG tự ALTER — lỗi được ném ra nguyên văn.
                try
                {
                    RunProfileObjects(cn, site, customer, resolved, json, false);
                }
                catch (SqlException ex) when (IsMissingProfileObject(ex))
                {
                    RunProfileObjects(cn, site, customer, resolved, json, true);
                    RunProfileObjects(cn, site, customer, resolved, json, false);
                }

                return resolved;
            }
        }

        // 51550 thiếu bảng TMP/IFS/QR, 51551 thiếu OrderTable, 51553 thiếu OrderTableGiaoDacBiet.
        private static bool IsMissingProfileObject(SqlException ex)
        {
            return ex.Number == 51550 || ex.Number == 51551 || ex.Number == 51553;
        }

        private static void RunProfileObjects(SqlConnection cn, string site, string customer,
            CustomerDeliveryProfile resolved, string json, bool provision)
        {
            using (var cmd = new SqlCommand("MES.usp_FVN_DeliveryProfile_ProvisionConfiguredObjects", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = provision ? 120 : 60;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                cmd.Parameters.Add("@DeliveryMode", SqlDbType.VarChar, 10).Value = resolved.DeliveryMode;
                cmd.Parameters.Add("@OrderSource", SqlDbType.VarChar, 20).Value = resolved.OrderSource;
                cmd.Parameters.Add("@DeliveryConfigJson", SqlDbType.NVarChar, -1).Value = json;
                string actor = null;
                try { actor = PCTP.Security.UserSession.Current == null ? null : PCTP.Security.UserSession.Current.ActorCode; }
                catch { }
                if (string.IsNullOrWhiteSpace(actor)) actor = Environment.UserName;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 128).Value =
                    provision ? actor : "PROFILE_PREFLIGHT";
                cmd.Parameters.Add("@Provision", SqlDbType.Bit).Value = provision;
                cmd.ExecuteNonQuery();
            }
        }

        /// <summary>
        /// Fills blank core physical table names (TmpTable/IfsTable/DocQRTable/ViewTablePrefix) in the
        /// Delivery object using DeliveryPhysicalObjectNaming. Explicit names are never changed.
        /// Returns the input unchanged when nothing is missing, when the JSON has no Delivery object,
        /// or when a managed key has a non-string value (the normal validators report that).
        /// </summary>
        public static string NormalizeConfigJson(string json, string customerNo)
        {
            if (string.IsNullOrWhiteSpace(json) || json.Trim() == "{}") return json;
            JObject root;
            try { root = JObject.Parse(json); }
            catch (JsonException) { return json; }
            JObject delivery = root["Delivery"] as JObject;
            if (delivery == null) return json;

            var values = new Dictionary<string, string>(StringComparer.Ordinal);
            foreach (string key in DeliveryPhysicalObjectNaming.ManagedKeys)
            {
                JProperty property = delivery.Property(key, StringComparison.OrdinalIgnoreCase);
                if (property == null || property.Value.Type == JTokenType.Null) continue;
                if (property.Value.Type != JTokenType.String) return json;
                values[key] = (string)property.Value;
            }

            IList<string> filled = DeliveryPhysicalObjectNaming.FillMissing(values, customerNo);
            if (filled.Count == 0) return json;
            foreach (string key in filled)
            {
                JProperty property = delivery.Property(key, StringComparison.OrdinalIgnoreCase);
                if (property != null) property.Value = values[key];
                else delivery.Add(key, values[key]);
            }
            return root.ToString(Formatting.None);
        }

        private static void Validate(GiaoHangKhachCustomerOptions options)
        {
            RequireIdentifier(options.TmpTable, "Delivery.TmpTable");
            RequireIdentifier(options.IfsTable, "Delivery.IfsTable");
            RequireIdentifier(options.DocQRTable, "Delivery.DocQRTable");
            ValidateOptionalIdentifier(options.ViewTablePrefix, "Delivery.ViewTablePrefix");
            ValidateOptionalIdentifier(options.TmpTableSP, "Delivery.TmpTableSP");
            ValidateOptionalIdentifier(options.IfsTableSP, "Delivery.IfsTableSP");
            ValidateOptionalIdentifier(options.DocQRTableSP, "Delivery.DocQRTableSP");
            ValidateOptionalIdentifier(options.TmpTableGiaoDB, "Delivery.TmpTableGiaoDB");
            ValidateOptionalIdentifier(options.IfsTableGiaoDB, "Delivery.IfsTableGiaoDB");
            ValidateOptionalIdentifier(options.DocQRTableGiaoDB, "Delivery.DocQRTableGiaoDB");
            ValidateOptionalIdentifier(options.OrderTable, "Delivery.OrderTable");
            ValidateOptionalIdentifier(options.OrderTableGiaoDacBiet, "Delivery.OrderTableGiaoDacBiet");
            ValidateOptionalIdentifier(options.GearHistoryColumn, "Delivery.GearHistoryColumn");
            if (options.CoGear && string.IsNullOrWhiteSpace(options.GearHistoryColumn))
                throw new InvalidOperationException("CoGear yêu cầu Delivery.GearHistoryColumn để đọc lịch sử Gear.");
            if (!string.IsNullOrWhiteSpace(options.NhaMayCase) || !string.IsNullOrWhiteSpace(options.DockFilterExpr))
                throw new InvalidOperationException(
                    "Delivery.NhaMayCase/DockFilterExpr không được chứa SQL tùy ý. Hãy dùng strategy dữ liệu an toàn.");
            string plantStrategy = (options.NhaMayStrategy ?? "EMPTY").Trim().ToUpperInvariant();
            if (plantStrategy == "FIXED" && string.IsNullOrWhiteSpace(options.TenNhaMay))
                throw new InvalidOperationException("NhaMayStrategy=FIXED yêu cầu TenNhaMay.");
            if (plantStrategy == "SHIP_ADDR_NO" &&
                (options.NhaMayShipAddrNo < 0 || string.IsNullOrWhiteSpace(options.NhaMayShipAddrNoValue) ||
                 string.IsNullOrWhiteSpace(options.NhaMayShipAddrOtherValue)))
                throw new InvalidOperationException("NhaMayStrategy=SHIP_ADDR_NO yêu cầu số ShipAddr và hai tên nhà máy.");
            if (plantStrategy != "EMPTY" && plantStrategy != "FIXED" && plantStrategy != "SHIP_ADDR_NO")
                throw new InvalidOperationException("NhaMayStrategy không hợp lệ: " + plantStrategy);
            if (options.Labels != null)
            {
                var labelErrors = options.Labels.Validate();
                if (labelErrors.Count > 0)
                    throw new InvalidOperationException("Delivery.Labels không hợp lệ: " + string.Join("; ", labelErrors));
            }
        }

        private static void ValidateOptionalIdentifier(string value, string field)
        {
            if (!string.IsNullOrWhiteSpace(value)) RequireIdentifier(value, field);
        }

        private static void RequireIdentifier(string value, string field)
        {
            if (string.IsNullOrWhiteSpace(value) || value.Length > 128)
                throw new InvalidOperationException(field + " thiếu hoặc quá dài.");
            for (int i = 0; i < value.Length; i++)
            {
                char ch = value[i];
                if (!(ch >= 'A' && ch <= 'Z') && !(ch >= 'a' && ch <= 'z') &&
                    !(ch >= '0' && ch <= '9') && ch != '_')
                    throw new InvalidOperationException(field + " chỉ được chứa A-Z, a-z, 0-9 và '_'.");
            }
        }

        private static string Require(string value, string name)
        {
            if (string.IsNullOrWhiteSpace(value))
                throw new ArgumentException("Giá trị bắt buộc.", name);
            return value.Trim();
        }
    }

    public sealed class CustomerDeliveryRuntimeConfig
    {
        public string CustomerName { get; set; }
        public string[] NhaMayMatchPatterns { get; set; }
        public GiaoHangKhachCustomerOptions Delivery { get; set; }
    }

    public sealed class CustomerDeliveryProfile
    {
        public string SiteCode { get; set; }
        public string CustomerNo { get; set; }
        public string CustomerName { get; set; }
        public string DeliveryMode { get; set; }
        public string OrderSource { get; set; }
        public string PartMappingPolicy { get; set; }
        public string LabelProfile { get; set; }
        public bool RequirePoRelease { get; set; }
        public bool RequireShipment { get; set; }
        public bool RequirePick { get; set; }
        public bool AllowGearGrouping { get; set; }
        public CustomerConfig Customer { get; set; }
    }
}
