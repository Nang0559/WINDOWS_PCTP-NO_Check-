using PCTP.Shared.Common;
using System;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>Quy tắc FIFO theo Site / Area / Location / Mã hàng (migration 237). Ghi qua stored procedure để lịch sử luôn đi cùng.</summary>
    public sealed class FifoPolicyRepository : SqlRepositoryBase
    {
        private readonly ISiteContext _site;

        protected override string AmbientSiteCode => _site.SiteCode;
        public string SiteCode => _site.SiteCode;

        public FifoPolicyRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public DataTable GetRules() => LoadData("EXEC dbo.usp_FVN_FifoPolicy_List @SiteCode = @site");

        public DataTable GetHistory() => LoadData("EXEC dbo.usp_FVN_FifoPolicy_History @SiteCode = @site");

        public DataTable GetLocations() => LoadData(
            "SELECT LocationNo, AreaCode FROM MES.vw_FVN_LocationArea WHERE SiteCode = @site AND AreaCount = 1 ORDER BY AreaCode, LocationNo");

        public DataTable GetParts() => LoadData(
            "SELECT Code, Name FROM dbo.vFVN_PCTP_ItemCatalog WHERE LEN(Code) > 0 ORDER BY Code");

        /// <summary>Kết quả thực tế cho một mã lấy từ một Location (cùng hàm mà lệnh xuất dùng).</summary>
        public DataTable Check(string locationNo, string partNo) => LoadData(
            "EXEC dbo.usp_FVN_FifoPolicy_Check @SiteCode = @site, @LocationNo = @loc, @PartNo = @part",
            Text("@loc", locationNo), Text("@part", partNo));

        public void Save(string areaCode, string locationNo, string partNo, bool enforce, string user)
        {
            ExecuteNonQuery(
                "EXEC dbo.usp_FVN_FifoPolicy_Save @SiteCode = @site, @AreaCode = @area, @LocationNo = @loc, @PartNo = @part, " +
                "@EnforceFifo = @ef, @UpdatedBy = @user",
                Text("@area", areaCode), Text("@loc", locationNo), Text("@part", partNo),
                new SqlParameter("@ef", enforce), Text("@user", Short(user)));
        }

        public void Delete(string areaCode, string locationNo, string partNo, string user)
        {
            ExecuteNonQuery(
                "EXEC dbo.usp_FVN_FifoPolicy_Delete @SiteCode = @site, @AreaCode = @area, @LocationNo = @loc, @PartNo = @part, @UpdatedBy = @user",
                Text("@area", areaCode), Text("@loc", locationNo), Text("@part", partNo), Text("@user", Short(user)));
        }

        private static string Short(string user) => user != null && user.Length > 50 ? user.Substring(0, 50) : user;

        private static SqlParameter Text(string name, string value) =>
            new SqlParameter(name, string.IsNullOrWhiteSpace(value) ? (object)DBNull.Value : value.Trim());
    }
}
