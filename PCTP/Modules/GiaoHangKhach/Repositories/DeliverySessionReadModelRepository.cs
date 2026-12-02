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
    public sealed class DeliverySessionReadModelRepository : PCTP.Modules.GiaoHangKhach.Services.IDeliverySessionReadModelSource
    {
        private readonly PhieuSqlExecutor _db;

        public DeliverySessionReadModelRepository(PhieuSqlExecutor db)
        {
            _db = db ?? throw new ArgumentNullException(nameof(db));
        }

        public Guid CreateSession(string siteCode, string customerNo, string deliveryMode,
            string orderSource, DateTime sessionDate, string deliveryHour, string actor)
        {
            DataTable result = _db.ExecuteStoredProcedure("MES.usp_FVN_DeliverySession_Create",
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = siteCode },
                new SqlParameter("@CustomerNo", SqlDbType.NVarChar, 30) { Value = customerNo },
                new SqlParameter("@DeliveryMode", SqlDbType.VarChar, 20) { Value = deliveryMode },
                new SqlParameter("@OrderSource", SqlDbType.VarChar, 20) { Value = orderSource },
                new SqlParameter("@SessionDate", SqlDbType.Date) { Value = sessionDate.Date },
                new SqlParameter("@DeliveryHour", SqlDbType.NVarChar, 100) { Value = (object)deliveryHour ?? DBNull.Value },
                new SqlParameter("@CreatedBy", SqlDbType.NVarChar, 128) { Value = actor },
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Direction = ParameterDirection.Output });
            if (result.Rows.Count == 0 || result.Rows[0]["DeliverySessionId"] == DBNull.Value)
                throw new InvalidOperationException("SQL không trả DeliverySessionId vừa tạo.");
            return (Guid)result.Rows[0]["DeliverySessionId"];
        }

        public static DataTable CreateLinePayload()
        {
            var table = new DataTable();
            table.Columns.Add("SourceLineKey", typeof(string));
            table.Columns.Add("CustomerPartNo", typeof(string));
            table.Columns.Add("CatalogNo", typeof(string));
            table.Columns.Add("FactoryPartNo", typeof(string));
            table.Columns.Add("Description", typeof(string));
            table.Columns.Add("Uom", typeof(string));
            table.Columns.Add("RequiredQty", typeof(decimal));
            table.Columns.Add("DueAt", typeof(DateTime));
            table.Columns.Add("SourcePayload", typeof(string));
            return table;
        }

        public DeliverySessionContext CreateSessionContext(string siteCode, string customerNo,
            string deliveryMode, string orderSource, DateTime sessionDate, string deliveryHour, string actor)
        {
            Guid id = CreateSession(siteCode, customerNo, deliveryMode, orderSource,
                sessionDate, deliveryHour, actor);
            return new DeliverySessionContext(id, siteCode, customerNo, deliveryMode, sessionDate);
        }

        public void ReplaceLines(DeliverySessionContext session, DataTable lines, string actor)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            ReplaceLines(session.DeliverySessionId, lines, actor);
        }

        public DataTable LoadReadModel(DeliverySessionContext session)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            return LoadReadModel(session.DeliverySessionId);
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


        /// <summary>
        /// Registers one QR against a durable session line and reserves canonical FIFO
        /// LOT/location stock. Returns a DataSet because SQL returns scan summary and
        /// allocation rows as separate result sets.
        /// </summary>
        public DataSet ScanAndAllocate(DeliverySessionContext session, long sessionLineId,
            string qrPayload, decimal quantity, string actor, string scannerStationCode = null)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));
            if (sessionLineId <= 0) throw new ArgumentOutOfRangeException(nameof(sessionLineId));
            if (string.IsNullOrWhiteSpace(qrPayload)) throw new ArgumentException("QR payload không được rỗng.", nameof(qrPayload));
            if (qrPayload.Length > 1000) throw new ArgumentException("QR payload vượt 1000 ký tự.", nameof(qrPayload));
            if (quantity <= 0) throw new ArgumentOutOfRangeException(nameof(quantity));
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Actor không được rỗng.", nameof(actor));
            if (actor.Length > 128) throw new ArgumentException("Actor vượt 128 ký tự.", nameof(actor));
            if (scannerStationCode != null && scannerStationCode.Length > 100)
                throw new ArgumentException("ScannerStationCode vượt 100 ký tự.", nameof(scannerStationCode));

            var scanId = new SqlParameter("@DeliveryScanId", SqlDbType.BigInt)
            {
                Direction = ParameterDirection.Output
            };
            return _db.ExecuteStoredProcedureDataSet("MES.usp_FVN_Delivery_ScanAndAllocate",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                new SqlParameter("@DeliverySessionLineId", SqlDbType.BigInt) { Value = sessionLineId },
                new SqlParameter("@QrPayload", SqlDbType.NVarChar, 1000) { Value = qrPayload },
                new SqlParameter("@ScanQty", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = quantity },
                new SqlParameter("@ScannedBy", SqlDbType.NVarChar, 128) { Value = actor },
                new SqlParameter("@ScannerStationCode", SqlDbType.NVarChar, 100) { Value = (object)scannerStationCode ?? DBNull.Value },
                scanId);
        }


        /// <summary>
        /// Returns the session preflight summary and issue list as a DataSet.
        /// The procedure is read-only; it does not post or release reservations.
        /// </summary>
        public DataSet Preflight(DeliverySessionContext session)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));
            var canConfirm = new SqlParameter("@CanConfirm", SqlDbType.Bit)
            {
                Direction = ParameterDirection.Output
            };
            return _db.ExecuteStoredProcedureDataSet("MES.usp_FVN_Delivery_Preflight",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                canConfirm,
                new SqlParameter("@EmitDetails", SqlDbType.Bit) { Value = true });
        }

        /// <summary>
        /// Confirms a prepared delivery session. SQL releases reservation and posts
        /// ISSUE transactions atomically; result sets contain confirmation and posted allocations.
        /// </summary>
        public DataSet Confirm(DeliverySessionContext session, string confirmer)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));
            if (string.IsNullOrWhiteSpace(confirmer))
                throw new ArgumentException("Người xác nhận không được rỗng.", nameof(confirmer));
            return _db.ExecuteStoredProcedureDataSet("MES.usp_FVN_Delivery_Confirm",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                new SqlParameter("@ConfirmedBy", SqlDbType.NVarChar, 128) { Value = confirmer });
        }


        /// <summary>
        /// Creates a session and replaces its order lines in one SQL transaction.
        /// This prevents an orphan OPEN session when line validation fails.
        /// </summary>
        public DeliverySessionContext CreateSessionWithLines(string siteCode, string customerNo,
            string deliveryMode, string orderSource, DateTime sessionDate, string deliveryHour,
            string actor, DataTable lines)
        {
            if (lines == null) throw new ArgumentNullException(nameof(lines));
            if (string.IsNullOrWhiteSpace(siteCode) || siteCode.Length > 30)
                throw new ArgumentException("SiteCode không hợp lệ.", nameof(siteCode));
            if (string.IsNullOrWhiteSpace(customerNo) || customerNo.Length > 30)
                throw new ArgumentException("CustomerNo không hợp lệ.", nameof(customerNo));
            if (string.IsNullOrWhiteSpace(actor) || actor.Length > 128)
                throw new ArgumentException("Actor không hợp lệ.", nameof(actor));

            Guid sessionId;
            using (var conn = new SqlConnection(_db.Sql.B7R2_FCCdb))
            {
                conn.Open();
                using (var tran = conn.BeginTransaction(IsolationLevel.Serializable))
                {
                    try
                    {
                        DataTable created = _db.ExecuteStoredProcedure(conn, tran,
                            "MES.usp_FVN_DeliverySession_Create",
                            new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = siteCode.Trim() },
                            new SqlParameter("@CustomerNo", SqlDbType.NVarChar, 30) { Value = customerNo.Trim() },
                            new SqlParameter("@DeliveryMode", SqlDbType.VarChar, 20) { Value = deliveryMode },
                            new SqlParameter("@OrderSource", SqlDbType.VarChar, 20) { Value = orderSource },
                            new SqlParameter("@SessionDate", SqlDbType.Date) { Value = sessionDate.Date },
                            new SqlParameter("@CreatedBy", SqlDbType.NVarChar, 128) { Value = actor.Trim() },
                            new SqlParameter("@DeliveryHour", SqlDbType.NVarChar, 100) { Value = (object)deliveryHour ?? DBNull.Value },
                            new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Direction = ParameterDirection.Output });

                        if (created.Rows.Count == 0 || created.Rows[0]["DeliverySessionId"] == DBNull.Value)
                            throw new InvalidOperationException("SQL không trả DeliverySessionId vừa tạo.");
                        sessionId = (Guid)created.Rows[0]["DeliverySessionId"];

                        var tvp = new SqlParameter("@Lines", SqlDbType.Structured)
                        {
                            TypeName = "MES.FVN_DeliverySessionLineInput",
                            Value = lines
                        };
                        _db.ExecuteStoredProcedureNonQuery(conn, tran,
                            "MES.usp_FVN_DeliverySession_ReplaceLines",
                            new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = sessionId },
                            tvp,
                            new SqlParameter("@Actor", SqlDbType.NVarChar, 128) { Value = actor.Trim() });

                        tran.Commit();
                    }
                    catch
                    {
                        if (tran.Connection != null) tran.Rollback();
                        throw;
                    }
                }
            }

            return new DeliverySessionContext(sessionId, siteCode, customerNo,
                deliveryMode, sessionDate);
        }

        public DataTable RequireCustomerProfile(string siteCode, string customerNo, string deliveryMode, string orderSource)
        {
            if (string.IsNullOrWhiteSpace(siteCode) || string.IsNullOrWhiteSpace(customerNo)
                || string.IsNullOrWhiteSpace(deliveryMode) || string.IsNullOrWhiteSpace(orderSource))
                throw new ArgumentException("Site/Customer/MP-SP/OrderSource bắt buộc.");
            return _db.ExecuteStoredProcedure("MES.usp_FVN_DeliveryCustomerProfile_GetRequired",
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = siteCode.Trim() },
                new SqlParameter("@CustomerNo", SqlDbType.NVarChar, 30) { Value = customerNo.Trim() },
                new SqlParameter("@DeliveryMode", SqlDbType.VarChar, 10) { Value = deliveryMode.Trim().ToUpperInvariant() },
                new SqlParameter("@OrderSource", SqlDbType.VarChar, 20) { Value = orderSource.Trim().ToUpperInvariant() });
        }

        public DataTable ListSessions(string siteCode, string customerNo, DateTime? sessionDate, string deliveryMode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode bắt buộc.", nameof(siteCode));
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo bắt buộc.", nameof(customerNo));
            return _db.ExecuteStoredProcedure("MES.usp_FVN_DeliverySession_List",
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = siteCode.Trim() },
                new SqlParameter("@CustomerNo", SqlDbType.NVarChar, 30) { Value = customerNo.Trim() },
                new SqlParameter("@SessionDate", SqlDbType.Date) { Value = (object)sessionDate?.Date ?? DBNull.Value },
                new SqlParameter("@DeliveryMode", SqlDbType.VarChar, 20) { Value = string.IsNullOrWhiteSpace(deliveryMode) ? (object)DBNull.Value : deliveryMode.Trim().ToUpperInvariant() });
        }

        public DataTable LoadReadModel(Guid deliverySessionId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            return _db.ExecuteStoredProcedure("MES.usp_FVN_DeliverySession_ReadModel",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = deliverySessionId });
        }
    }
}
