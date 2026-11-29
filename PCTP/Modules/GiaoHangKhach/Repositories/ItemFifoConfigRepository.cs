using PCTP.Modules.GiaoHangKhach.Intefaces;
using PCTP.Shared.Common;
using System;

using System.Data;
using System.Data.SqlClient;


namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    public sealed class ItemFifoConfigRepository
     : SqlRepositoryBase, IItemFifoConfigRepository
    {
        private readonly ISiteContext _site;

        protected override string AmbientSiteCode => _site.SiteCode;

        public ItemFifoConfigRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public DataTable GetAll()
            => LoadData(@"
            SELECT c.PartNo AS ItemCode, ISNULL(b.Name,'') AS TenHang, c.EnforceFifo,
                   c.UpdatedAt, c.UpdatedBy
            FROM FVN_ItemFifoConfig c
            LEFT JOIN dbo.vFVN_PCTP_ItemCatalog b ON b.Code = c.PartNo
            WHERE c.SiteCode = @site
            ORDER BY c.PartNo");

        public bool GetEnforceFifo(string itemCode)
        {
            object raw = ExecuteScalar(
                "SELECT EnforceFifo FROM FVN_ItemFifoConfig WHERE SiteCode = @site AND PartNo = @ma",
                new SqlParameter("@ma", itemCode));
            return raw != null && raw != DBNull.Value && Convert.ToBoolean(raw);
        }

        // ★ SỬA — thêm nguoiThucHien để ghi UpdatedBy + audit lịch sử.
        // Toàn bộ Upsert + ghi lịch sử gói trong 1 transaction để đảm bảo
        // atomic (không xảy ra trường hợp cập nhật thành công nhưng mất
        // dấu lịch sử nếu có lỗi giữa 2 câu lệnh).
        public void Upsert(string itemCode, bool enforceFifo, string nguoiThucHien)
        {
            if (string.IsNullOrWhiteSpace(itemCode)) return;

            bool ownTransaction = !HasTransaction;
            if (ownTransaction) Uow.Begin();
            try
            {
                object rawCu = ExecuteScalar(
                    "SELECT EnforceFifo FROM FVN_ItemFifoConfig WHERE SiteCode = @site AND PartNo = @ma",
                    new SqlParameter("@ma", itemCode.Trim()));
                bool? enforceFifoCu = rawCu == null || rawCu == DBNull.Value
                    ? (bool?)null
                    : Convert.ToBoolean(rawCu);

                // Không có gì thay đổi thật sự — không ghi lịch sử, không update
                if (enforceFifoCu.HasValue && enforceFifoCu.Value == enforceFifo)
                {
                    if (ownTransaction) Uow.Commit();
                    return;
                }

                ExecuteNonQuery(@"
                MERGE FVN_ItemFifoConfig AS t
                USING (SELECT @site AS SiteCode, @ma AS PartNo) AS s ON t.SiteCode = s.SiteCode AND t.PartNo = s.PartNo
                WHEN MATCHED THEN
                    UPDATE SET EnforceFifo = @ef, UpdatedAt = GETDATE(), UpdatedBy = @nguoi
                WHEN NOT MATCHED THEN
                    INSERT (SiteCode, PartNo, EnforceFifo, UpdatedAt, UpdatedBy)
                    VALUES (@site, @ma, @ef, GETDATE(), @nguoi);",
                    new SqlParameter("@ma", itemCode.Trim()),
                    new SqlParameter("@ef", enforceFifo),
                    new SqlParameter("@nguoi", (object)nguoiThucHien ?? DBNull.Value));

                ExecuteNonQuery(@"
                INSERT INTO FVN_ItemFifoConfig_History
                    (SiteCode, PartNo, EnforceFifoCu, EnforceFifoMoi, ThoiGian, NguoiThucHien)
                VALUES (@site, @ma, @efCu, @ef, GETDATE(), @nguoi);",
                    new SqlParameter("@ma", itemCode.Trim()),
                    new SqlParameter("@efCu", (object)enforceFifoCu ?? DBNull.Value),
                    new SqlParameter("@ef", enforceFifo),
                    new SqlParameter("@nguoi", (object)nguoiThucHien ?? DBNull.Value));

                if (ownTransaction) Uow.Commit();
            }
            catch
            {
                if (ownTransaction) Uow.Rollback();
                throw;
            }
        }

        public void Delete(string itemCode, string nguoiThucHien)
        {
            if (string.IsNullOrWhiteSpace(itemCode)) return;

            bool ownTransaction = !HasTransaction;
            if (ownTransaction) Uow.Begin();
            try
            {
                object rawCu = ExecuteScalar(
                    "SELECT EnforceFifo FROM FVN_ItemFifoConfig WHERE SiteCode = @site AND PartNo = @ma",
                    new SqlParameter("@ma", itemCode.Trim()));

                if (rawCu == null || rawCu == DBNull.Value)
                {
                    // Không tồn tại — không có gì để xóa/ghi lịch sử
                    if (ownTransaction) Uow.Commit();
                    return;
                }

                bool enforceFifoCu = Convert.ToBoolean(rawCu);

                ExecuteNonQuery(
                    "DELETE FROM FVN_ItemFifoConfig WHERE SiteCode = @site AND PartNo = @ma",
                    new SqlParameter("@ma", itemCode.Trim()));

                // Ghi lịch sử việc xóa: EnforceFifoMoi = false coi như "tắt hẳn cấu hình"
                ExecuteNonQuery(@"
                INSERT INTO FVN_ItemFifoConfig_History
                    (SiteCode, PartNo, EnforceFifoCu, EnforceFifoMoi, ThoiGian, NguoiThucHien)
                VALUES (@site, @ma, @efCu, 0, GETDATE(), @nguoi);",
                    new SqlParameter("@ma", itemCode.Trim()),
                    new SqlParameter("@efCu", enforceFifoCu),
                    new SqlParameter("@nguoi", (object)nguoiThucHien ?? DBNull.Value));

                if (ownTransaction) Uow.Commit();
            }
            catch
            {
                if (ownTransaction) Uow.Rollback();
                throw;
            }
        }

        // ★ MỚI — tra cứu lịch sử cho 1 mã hàng, dùng cho UI xem "ai đã đổi gì, khi nào"
        public DataTable GetHistory(string itemCode)
            => LoadData(
                "SELECT PartNo AS ItemCode, EnforceFifoCu, EnforceFifoMoi, ThoiGian, NguoiThucHien " +
                "FROM FVN_ItemFifoConfig_History WHERE SiteCode = @site AND PartNo = @ma ORDER BY ThoiGian DESC",
                new SqlParameter("@ma", itemCode));
        public DataTable GetDanhSachMaHangKhaDung()
       => 
            LoadData(
                "SELECT Code, Name FROM dbo.vFVN_PCTP_ItemCatalog WHERE LEN(Code) > 0 ORDER BY Code");
        
    }
}
