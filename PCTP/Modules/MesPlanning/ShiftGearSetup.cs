using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Ca sản xuất của một Site (MES.FVN_ProductionShift). Giờ bắt đầu / kết thúc có thể trống (ca nạp từ Bravo B20Shift chưa có giờ).</summary>
    public sealed class ProductionShiftRow
    {
        public string SiteCode { get; set; }
        public string ShiftCode { get; set; }
        public string ShiftName { get; set; }
        public TimeSpan? StartTime { get; set; }
        public TimeSpan? EndTime { get; set; }
        public bool CrossesMidnight { get; set; }
        public bool IsActive { get; set; }
        public ProductionShiftRow() { IsActive = true; }
    }

    /// <summary>Gear dùng chung (dbo.FVN_Gear, thay Bravo B20Gear).</summary>
    public sealed class GearRow
    {
        public int GearCode { get; set; }
        public string GearName { get; set; }
        public bool IsActive { get; set; }
        public GearRow() { IsActive = true; }
    }

    /// <summary>Một dòng Bravo không nạp được và lý do.</summary>
    public sealed class BravoImportSkip
    {
        public string Code { get; set; }
        public string Name { get; set; }
        public string Reason { get; set; }
    }

    /// <summary>Kết quả (hoặc kết quả chạy thử) của MES.usp_FVN_Gear_ImportBravo / MES.usp_FVN_ProductionShift_ImportBravo.</summary>
    public sealed class BravoImportResult
    {
        public BravoImportResult() { Skipped = new List<BravoImportSkip>(); }
        public bool DryRun { get; set; }
        public int TotalRows { get; set; }
        public int InsertRows { get; set; }
        public int UpdateRows { get; set; }
        public int UnchangedRows { get; set; }
        public int SkippedRows { get; set; }
        /// <summary>Số ca đang dùng của Site chưa khai báo giờ bắt đầu / kết thúc (chỉ có ý nghĩa với ca).</summary>
        public int TimesMissing { get; set; }
        public List<BravoImportSkip> Skipped { get; private set; }
    }

    public interface IShiftGearSetupRepository
    {
        DataTable ListShifts(string siteCode);
        DataTable ListGears();
        void SaveShift(ProductionShiftRow row, string actor);
        void SaveGear(GearRow row, string actor);
        BravoImportResult ImportShifts(string siteCode, string actor, string bravoDatabase, bool dryRun);
        BravoImportResult ImportGears(string actor, string bravoDatabase, bool dryRun);
    }

    public sealed class ShiftGearSetupRepository : IShiftGearSetupRepository
    {
        private readonly string _connectionString;

        public ShiftGearSetupRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable ListShifts(string siteCode)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(
                "SELECT SiteCode, ShiftCode, ShiftName, StartTime, EndTime, CrossesMidnight, IsActive " +
                "FROM MES.FVN_ProductionShift WHERE SiteCode = @Site ORDER BY ShiftCode", cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = siteCode;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }

        public DataTable ListGears()
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(
                "SELECT GearCode, GearName, IsActive, CreatedBy, COALESCE(ModifiedAtUtc, CreatedAtUtc) AS LastUpdateUtc, ModifiedBy " +
                "FROM dbo.FVN_Gear ORDER BY GearCode", cn) { CommandTimeout = 60 })
            using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            return table;
        }

        public void SaveShift(ProductionShiftRow row, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionShift_Save", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = row.SiteCode;
                cmd.Parameters.Add("@ShiftCode", SqlDbType.NVarChar, 20).Value = row.ShiftCode;
                cmd.Parameters.Add("@ShiftName", SqlDbType.NVarChar, 100).Value = row.ShiftName;
                cmd.Parameters.Add("@StartTime", SqlDbType.Time).Value = row.StartTime.HasValue ? (object)row.StartTime.Value : DBNull.Value;
                cmd.Parameters.Add("@EndTime", SqlDbType.Time).Value = row.EndTime.HasValue ? (object)row.EndTime.Value : DBNull.Value;
                cmd.Parameters.Add("@CrossesMidnight", SqlDbType.Bit).Value = row.CrossesMidnight;
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = row.IsActive;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        public void SaveGear(GearRow row, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Gear_Save", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@GearCode", SqlDbType.Int).Value = row.GearCode;
                cmd.Parameters.Add("@GearName", SqlDbType.NVarChar, 20).Value = row.GearName;
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = row.IsActive;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        public BravoImportResult ImportShifts(string siteCode, string actor, string bravoDatabase, bool dryRun)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionShift_ImportBravo", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 180 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@BravoDatabase", SqlDbType.NVarChar, 128).Value = bravoDatabase;
                cmd.Parameters.Add("@DryRun", SqlDbType.Bit).Value = dryRun;
                return ReadImport(cn, cmd, dryRun);
            }
        }

        public BravoImportResult ImportGears(string actor, string bravoDatabase, bool dryRun)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Gear_ImportBravo", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 180 })
            {
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@BravoDatabase", SqlDbType.NVarChar, 128).Value = bravoDatabase;
                cmd.Parameters.Add("@DryRun", SqlDbType.Bit).Value = dryRun;
                return ReadImport(cn, cmd, dryRun);
            }
        }

        private static BravoImportResult ReadImport(SqlConnection cn, SqlCommand cmd, bool dryRun)
        {
            var result = new BravoImportResult { DryRun = dryRun };
            cn.Open();
            using (var rd = cmd.ExecuteReader())
            {
                if (rd.Read())
                {
                    result.TotalRows = Convert.ToInt32(rd["TotalRows"], CultureInfo.InvariantCulture);
                    result.InsertRows = Convert.ToInt32(rd["InsertRows"], CultureInfo.InvariantCulture);
                    result.UpdateRows = Convert.ToInt32(rd["UpdateRows"], CultureInfo.InvariantCulture);
                    result.UnchangedRows = Convert.ToInt32(rd["UnchangedRows"], CultureInfo.InvariantCulture);
                    result.SkippedRows = Convert.ToInt32(rd["SkippedRows"], CultureInfo.InvariantCulture);
                    result.TimesMissing = Convert.ToInt32(rd["TimesMissing"], CultureInfo.InvariantCulture);
                }
                if (rd.NextResult())
                    while (rd.Read())
                        result.Skipped.Add(new BravoImportSkip
                        {
                            Code = Convert.ToString(rd["Code"]),
                            Name = rd.IsDBNull(rd.GetOrdinal("Name")) ? null : Convert.ToString(rd["Name"]),
                            Reason = Convert.ToString(rd["Reason"])
                        });
            }
            return result;
        }
    }

    /// <summary>
    /// Khai báo Gear (dùng chung) và Ca sản xuất (theo Site), đồng bộ từ Bravo B20Gear / B20Shift.
    /// Ca: quyền MES.PRODUCTION_SHIFT_SETUP (VIEW/CREATE + phạm vi SITE). Gear: quyền MES.GEAR_SETUP (VIEW/CREATE, không theo Site).
    /// SQL kiểm lại toàn bộ (thủ tục usp_FVN_*_Save / *_ImportBravo, migration 178).
    /// </summary>
    public sealed class ShiftGearSetupService
    {
        public const string ShiftFunction = "MES.PRODUCTION_SHIFT_SETUP";
        public const string GearFunction = "MES.GEAR_SETUP";

        private readonly IShiftGearSetupRepository _repository;

        public ShiftGearSetupService(IShiftGearSetupRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public DataTable ListShifts(string siteCode)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(ShiftFunction, "VIEW", "SITE", site, site);
            return _repository.ListShifts(site);
        }

        public DataTable ListGears()
        {
            AuthorizationGuard.Demand(GearFunction, "VIEW");
            return _repository.ListGears();
        }

        public void SaveShift(ProductionShiftRow row)
        {
            if (row == null) throw new ArgumentNullException(nameof(row));
            row.SiteCode = NormalizeSite(row.SiteCode);
            row.ShiftCode = (row.ShiftCode ?? string.Empty).Trim();
            row.ShiftName = (row.ShiftName ?? string.Empty).Trim();
            if (row.ShiftCode.Length == 0 || row.ShiftCode.Length > 20) throw new ArgumentException("Mã ca phải từ 1 đến 20 ký tự.");
            if (row.ShiftName.Length == 0 || row.ShiftName.Length > 100) throw new ArgumentException("Tên ca phải từ 1 đến 100 ký tự.");
            if (row.StartTime.HasValue != row.EndTime.HasValue) throw new ArgumentException("Giờ bắt đầu và giờ kết thúc phải cùng có hoặc cùng để trống.");
            if (row.StartTime.HasValue && row.StartTime.Value == row.EndTime.Value) throw new ArgumentException("Giờ bắt đầu và giờ kết thúc không được trùng nhau.");
            row.CrossesMidnight = row.StartTime.HasValue && row.EndTime.Value < row.StartTime.Value;
            string actor = AuthorizationGuard.ActorCode;
            AuthorizationGuard.DemandActionAndScope(ShiftFunction, "CREATE", "SITE", row.SiteCode, row.SiteCode);
            _repository.SaveShift(row, actor);
        }

        public void SaveGear(GearRow row)
        {
            if (row == null) throw new ArgumentNullException(nameof(row));
            row.GearName = (row.GearName ?? string.Empty).Trim();
            if (row.GearCode < 0) throw new ArgumentException("Mã Gear phải là số nguyên không âm.");
            if (row.GearName.Length == 0 || row.GearName.Length > 20) throw new ArgumentException("Tên Gear phải từ 1 đến 20 ký tự.");
            string actor = AuthorizationGuard.ActorCode;
            AuthorizationGuard.Demand(GearFunction, "CREATE");
            _repository.SaveGear(row, actor);
        }

        /// <summary>Đồng bộ ca của một Site từ Bravo B20Shift. dryRun = true chỉ báo cáo.</summary>
        public BravoImportResult ImportShiftsFromBravo(string siteCode, bool dryRun)
        {
            string site = NormalizeSite(siteCode);
            AuthorizationGuard.DemandActionAndScope(ShiftFunction, "CREATE", "SITE", site, site);
            return _repository.ImportShifts(site, AuthorizationGuard.ActorCode, BravoDatabase(), dryRun);
        }

        /// <summary>Đồng bộ Gear (dùng chung mọi Site) từ Bravo B20Gear. dryRun = true chỉ báo cáo.</summary>
        public BravoImportResult ImportGearsFromBravo(bool dryRun)
        {
            AuthorizationGuard.Demand(GearFunction, "CREATE");
            return _repository.ImportGears(AuthorizationGuard.ActorCode, BravoDatabase(), dryRun);
        }

        private static string BravoDatabase()
        {
            string database = ConfigurationManager.AppSettings["BravoDatabase"];
            return string.IsNullOrWhiteSpace(database) ? "B7R2_FCC" : database.Trim();
        }

        private static string NormalizeSite(string siteCode)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) throw new ArgumentException("Thiếu SiteCode.");
            return site;
        }
    }
}
