using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.Modules.BaoCao.Infrastructure.Repositories
{
    /// <summary>Một LOT của dòng phiếu giao đã được resolve sang MES (dbo.FVN_LUUPHIEUGIAOHANG_Lot, migration 095).</summary>
    public sealed class DeliveryLotKeyRow
    {
        public int LotSeq;
        public string LotNo;
        public decimal? Quantity;
        public string PartNo;
        public long? MaterialLotId;
        /// <summary>RESOLVED / AMBIGUOUS / NOT_FOUND / NO_PART / BAD_TOKEN. MaterialLotId chỉ có khi RESOLVED.</summary>
        public string ResolveStatus;
    }

    public interface IDeliveryLotKeyQuery
    {
        /// <summary>
        /// LOT đã resolve của đúng một dòng phiếu giao. Trả null khi bảng chưa tồn tại / lỗi đọc (khác với danh sách rỗng:
        /// dòng chưa có chi tiết). Người gọi phải quay về khóa theo chuỗi LOT khi nhận null hoặc rỗng.
        /// </summary>
        Task<IReadOnlyList<DeliveryLotKeyRow>> GetAsync(string siteCode, long deliveryRowId, CancellationToken cancellationToken);
    }

    /// <summary>Read-only. Khóa tra cứu chính xác theo MaterialLotId thay cho LIKE trên chuỗi LOT (mơ hồ giữa Site / mã hàng / chuẩn 13-20 ký tự).</summary>
    public sealed class DeliveryLotKeyRepository : SqlRepositoryBase, IDeliveryLotKeyQuery
    {
        public DeliveryLotKeyRepository() : this(new SQLPROVIDER()) { }

        public DeliveryLotKeyRepository(SQLPROVIDER sql)
            : base(
                new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
        }

        public Task<IReadOnlyList<DeliveryLotKeyRow>> GetAsync(string siteCode, long deliveryRowId, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (string.IsNullOrWhiteSpace(siteCode) || deliveryRowId <= 0)
                return Task.FromResult<IReadOnlyList<DeliveryLotKeyRow>>(null);
            try
            {
                const string sql = @"
IF OBJECT_ID(N'dbo.FVN_LUUPHIEUGIAOHANG_Lot', N'U') IS NULL
    SELECT CAST(NULL AS int) AS LotSeq WHERE 1 = 0;
ELSE
    SELECT d.LotSeq, d.LotNo, d.Quantity, d.PartNo, d.MaterialLotId, d.ResolveStatus
    FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot d
    WHERE d.SiteCode = @Site AND d.DeliveryRowId = @Row
    ORDER BY d.LotSeq;";
                DataTable t = LoadData(sql,
                    new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = siteCode.Trim() },
                    new SqlParameter("@Row", SqlDbType.BigInt) { Value = deliveryRowId });
                if (!t.Columns.Contains("LotNo"))
                    return Task.FromResult<IReadOnlyList<DeliveryLotKeyRow>>(null); // bảng 095 chưa có
                var list = new List<DeliveryLotKeyRow>();
                foreach (DataRow r in t.Rows)
                {
                    list.Add(new DeliveryLotKeyRow
                    {
                        LotSeq = Convert.ToInt32(r["LotSeq"]),
                        LotNo = Convert.ToString(r["LotNo"]).Trim(),
                        Quantity = r["Quantity"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(r["Quantity"]),
                        PartNo = r["PartNo"] == DBNull.Value ? null : Convert.ToString(r["PartNo"]).Trim(),
                        MaterialLotId = r["MaterialLotId"] == DBNull.Value ? (long?)null : Convert.ToInt64(r["MaterialLotId"]),
                        ResolveStatus = Convert.ToString(r["ResolveStatus"]).Trim()
                    });
                }
                return Task.FromResult<IReadOnlyList<DeliveryLotKeyRow>>(list);
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception) { return Task.FromResult<IReadOnlyList<DeliveryLotKeyRow>>(null); }
        }
    }
}
