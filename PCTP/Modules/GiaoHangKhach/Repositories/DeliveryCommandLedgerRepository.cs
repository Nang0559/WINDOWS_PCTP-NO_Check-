using System;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Common;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>
    /// SQL implementation of the delivery BusinessKey/QR ledger. Tables are created by
    /// SQL/PCTP_DeliveryCommandLedger.sql. Must run inside the handler's open transaction.
    /// </summary>
    public sealed class DeliveryCommandLedgerRepository : SqlRepositoryBase, IDeliveryCommandLedger
    {
        private readonly ISiteContext _site;

        protected override string AmbientSiteCode => _site.SiteCode;

        public DeliveryCommandLedgerRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null) : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public int? FindCommittedQuantity(string businessKey)
        {
            // UPDLOCK+HOLDLOCK takes a key-range lock even when the row is absent,
            // so two sessions with the same BusinessKey serialize here.
            object v = ExecuteScalar(
                "EXEC dbo.usp_FVN_DeliveryCommandLedger_Find @SiteCode=@site, @BusinessKey=@k",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                new SqlParameter("@k", SqlDbType.NVarChar, 200) { Value = businessKey });
            return v == null || v == DBNull.Value ? (int?)null : Convert.ToInt32(v);
        }

        public int Insert(DeliveryStockCommand c)
        {
            object id = ExecuteScalar(
                @"EXEC dbo.usp_FVN_DeliveryCommandLedger_Insert
                    @SiteCode=@site, @BusinessKey=@k, @CustomerCode=@c, @DeliveryReference=@r,
                    @PerformedBy=@p, @OccurredAt=@t, @TotalQuantity=@q, @PendingSttCsv=@s",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                new SqlParameter("@k", SqlDbType.NVarChar, 200) { Value = c.BusinessKey },
                new SqlParameter("@c", SqlDbType.NVarChar, 50) { Value = c.CustomerCode },
                new SqlParameter("@r", SqlDbType.NVarChar, 100) { Value = c.DeliveryReference },
                new SqlParameter("@p", SqlDbType.NVarChar, 100) { Value = c.PerformedBy },
                new SqlParameter("@t", SqlDbType.DateTime2) { Value = c.OccurredAt },
                new SqlParameter("@q", SqlDbType.Int) { Value = c.TotalQuantity },
                new SqlParameter("@s", SqlDbType.NVarChar, 1000) { Value = string.Join(",", c.PendingStt.Select(x => x.ToString())) });
            return Convert.ToInt32(id);
        }

        public bool TryClaimQr(int ledgerId, string partCode, string qrKey)
        {
            // Atomic claim: insert only when absent; 0 rows affected = already delivered (P8).
            object claimed = ExecuteScalar(
                @"EXEC dbo.usp_FVN_DeliveryCommandQr_Claim
                    @SiteCode=@site, @LedgerId=@l, @PartNo=@p, @QrKey=@q",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                new SqlParameter("@l", SqlDbType.Int) { Value = ledgerId },
                new SqlParameter("@p", SqlDbType.NVarChar, 100) { Value = partCode },
                new SqlParameter("@q", SqlDbType.NVarChar, 450) { Value = qrKey });
            return claimed != null && claimed != DBNull.Value && Convert.ToBoolean(claimed);
        }
    }
}
