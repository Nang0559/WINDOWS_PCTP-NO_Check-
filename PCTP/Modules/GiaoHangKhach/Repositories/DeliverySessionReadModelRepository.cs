using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Models;
using System;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>
    /// Repository for the durable MES delivery session read model.
    /// This is the canonical API for new delivery code; legacy TMP/DOCQR
    /// repositories remain isolated until their callers are migrated.
    /// </summary>
    public sealed class DeliverySessionReadModelRepository
    {
        private readonly PhieuSqlExecutor _db;

        public DeliverySessionReadModelRepository(PhieuSqlExecutor db)
        {
            _db = db ?? throw new ArgumentNullException(nameof(db));
        }

        public Guid CreateSession(string siteCode, string customerNo, string deliveryKind,
            string orderSource, DateTime sessionDate, string deliveryHour, string actor)
        {
            var id = new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier)
            {
                Direction = ParameterDirection.Output
            };
            _db.ExecuteStoredProcedureNonQuery("MES.usp_FVN_DeliverySession_Create",
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = siteCode },
                new SqlParameter("@CustomerNo", SqlDbType.NVarChar, 30) { Value = customerNo },
                new SqlParameter("@DeliveryKind", SqlDbType.VarChar, 20) { Value = deliveryKind },
                new SqlParameter("@OrderSource", SqlDbType.VarChar, 20) { Value = orderSource },
                new SqlParameter("@SessionDate", SqlDbType.Date) { Value = sessionDate.Date },
                new SqlParameter("@DeliveryHour", SqlDbType.NVarChar, 100) { Value = (object)deliveryHour ?? DBNull.Value },
                new SqlParameter("@CreatedBy", SqlDbType.NVarChar, 128) { Value = actor },
                id);
            return id.Value == DBNull.Value ? Guid.Empty : (Guid)id.Value;
        }

        public void ReplaceLines(Guid deliverySessionId, DataTable lines, string actor)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            if (lines == null) throw new ArgumentNullException(nameof(lines));
            var tvp = new SqlParameter("@Lines", SqlDbType.Structured)
            {
                TypeName = "MES.FVN_DeliverySessionLineInput",
                Value = lines
            };
            _db.ExecuteStoredProcedureNonQuery("MES.usp_FVN_DeliverySession_ReplaceLines",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = deliverySessionId },
                tvp,
                new SqlParameter("@Actor", SqlDbType.NVarChar, 128) { Value = actor });
        }

        public DataTable LoadReadModel(Guid deliverySessionId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            return _db.ExecuteStoredProcedure("MES.usp_FVN_DeliverySession_ReadModel",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = deliverySessionId });
        }
    }
}
