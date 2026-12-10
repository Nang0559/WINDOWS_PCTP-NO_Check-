using PCTP.Infrastructure.Security;
using PCTP.Shared.Common;
using System;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>Quy tắc FIFO theo Site / Area / Location / Mã hàng (migration 237). Ghi qua stored procedure để lịch sử luôn đi cùng.</summary>
    public sealed class FifoPolicyRepository : SqlRepositoryBase
    {
        /// <summary>
        /// Chức năng RBAC: VIEW mở / xem, CREATE thêm quy tắc, EDIT đổi bắt buộc FIFO, DELETE xoá. Mọi thao tác kiểm phạm vi SITE.
        /// </summary>
        public const string FunctionCode = "SYSTEM.FIFO_CONFIG";

        private readonly ISiteContext _site;

        protected override string AmbientSiteCode => _site.SiteCode;
        public string SiteCode => _site.SiteCode;

        public FifoPolicyRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public DataTable GetRules()
        {
            Demand("VIEW");
            return LoadData("EXEC dbo.usp_FVN_FifoPolicy_List @SiteCode = @site");
        }

        public DataTable GetHistory()
        {
            Demand("VIEW");
            return LoadData("EXEC dbo.usp_FVN_FifoPolicy_History @SiteCode = @site");
        }

        public DataTable GetLocations()
        {
            Demand("VIEW");
            return LoadData(
            "SELECT LocationNo, AreaCode FROM MES.vw_FVN_LocationArea WHERE SiteCode = @site AND AreaCount = 1 ORDER BY AreaCode, LocationNo");
        }

        /// <summary>Toàn bộ danh mục mã của Site kèm tồn (mọi mã đều InScope). Giữ cho code cũ.</summary>
        public DataTable GetParts() => GetParts(null, null);

        /// <summary>
        /// Danh mục mã theo phạm vi: Site (cả hai null), Area (areaCode, theo Accounting Group) hoặc Location (locationNo, theo tồn).
        /// Cột: Code, Name, StockQty, InScope. Mã ngoài phạm vi vẫn có mặt với InScope = 0.
        /// </summary>
        public DataTable GetParts(string areaCode, string locationNo)
        {
            Demand("VIEW");
            bool byArea = !string.IsNullOrWhiteSpace(areaCode);
            bool byLocation = !string.IsNullOrWhiteSpace(locationNo);
            string sql = FifoPartScopeQuery.BuildSql(byArea, byLocation);
            if (byArea) return LoadData(sql, Text("@area", areaCode));
            if (byLocation) return LoadData(sql, Text("@loc", locationNo));
            return LoadData(sql);
        }

        /// <summary>Kết quả thực tế cho một mã lấy từ một Location (cùng hàm mà lệnh xuất dùng).</summary>
        public DataTable Check(string locationNo, string partNo)
        {
            Demand("VIEW");
            return LoadData(
                "EXEC dbo.usp_FVN_FifoPolicy_Check @SiteCode = @site, @LocationNo = @loc, @PartNo = @part",
                Text("@loc", locationNo), Text("@part", partNo));
        }

        public void Save(string areaCode, string locationNo, string partNo, bool enforce, bool isNew)
        {
            Demand(isNew ? "CREATE" : "EDIT");
            string user = AuthorizationGuard.ActorCode;
            ExecuteNonQuery(
                "EXEC dbo.usp_FVN_FifoPolicy_Save @SiteCode = @site, @AreaCode = @area, @LocationNo = @loc, @PartNo = @part, " +
                "@EnforceFifo = @ef, @UpdatedBy = @user",
                Text("@area", areaCode), Text("@loc", locationNo), Text("@part", partNo),
                new SqlParameter("@ef", enforce), Text("@user", Short(user)));
        }

        public void Delete(string areaCode, string locationNo, string partNo)
        {
            Demand("DELETE");
            string user = AuthorizationGuard.ActorCode;
            ExecuteNonQuery(
                "EXEC dbo.usp_FVN_FifoPolicy_Delete @SiteCode = @site, @AreaCode = @area, @LocationNo = @loc, @PartNo = @part, @UpdatedBy = @user",
                Text("@area", areaCode), Text("@loc", locationNo), Text("@part", partNo), Text("@user", Short(user)));
        }

        private void Demand(string action) =>
            AuthorizationGuard.DemandActionAndScope(FunctionCode, action, "SITE", SiteCode, SiteCode);

        private static string Short(string user) => user != null && user.Length > 50 ? user.Substring(0, 50) : user;

        private static SqlParameter Text(string name, string value) =>
            new SqlParameter(name, string.IsNullOrWhiteSpace(value) ? (object)DBNull.Value : value.Trim());
    }
}
