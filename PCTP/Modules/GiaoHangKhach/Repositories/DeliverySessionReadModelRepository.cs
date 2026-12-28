using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Models;
using System;
using System.Data;
using System.Data.SqlClient;
using System.Diagnostics;
using System.Threading;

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

        /// <summary>
        /// Các lần scan đã nhận của session, đặt tên cột như lưới màn hình đọc QR cũ để dùng lại nguyên lưới/panel dưới.
        /// STT = thứ tự scan; GIO ("STT trên phiếu") = số thứ tự dòng đơn trong session.
        /// DB chỉ lưu tem FCC (định danh thùng), nên phía HVN hiển thị mã khách của dòng + LOT đã ghép.
        /// </summary>
        public DataTable LoadScanGrid(Guid deliverySessionId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            const string sql = @"
SELECT CONVERT(int,ROW_NUMBER() OVER (ORDER BY d.DeliveryScanId)) AS STT,
       d.QrPayload AS QRFCC,
       d.CustomerQrPayload AS QRKH,
       CONVERT(nvarchar(1000),ISNULL(NULLIF(d.LotNo,N''),ISNULL(STUFF((
           SELECT N','+ml.LotNo
           FROM MES.FVN_DeliveryAllocation a
           INNER JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=a.MaterialLotId
           WHERE a.DeliverySessionId=d.DeliverySessionId AND a.DeliveryScanId=d.DeliveryScanId
             AND a.AllocationStatus IN('ALLOCATED','POSTED')
           GROUP BY ml.LotNo
           ORDER BY ml.LotNo
           FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,1,N''),N''))) AS LOTFCC,
       ISNULL(d.FactoryPartNo,N'') AS MAHANGFCC,
       CONVERT(int,ROUND(d.ScanQty,0)) AS SLTEMFCC,
       CONVERT(nvarchar(1000),N'') AS LOTHVN,
       ISNULL(l.CustomerPartNo,N'') AS MAHANGHVN,
       CONVERT(int,ROUND(d.ScanQty,0)) AS SLTEMHVN,
       CONVERT(nvarchar(20),ISNULL(n.LineSeq,0)) AS GIO,
       N'' AS SUALOTHVN,
       d.ScanStatus AS STATUS
FROM MES.FVN_DeliveryScan d
LEFT JOIN MES.FVN_DeliverySessionLine l
  ON l.DeliverySessionId=d.DeliverySessionId AND l.DeliverySessionLineId=d.DeliverySessionLineId
LEFT JOIN
(
    SELECT DeliverySessionLineId,
           ROW_NUMBER() OVER (ORDER BY DeliverySessionLineId) AS LineSeq
    FROM MES.FVN_DeliverySessionLine
    WHERE DeliverySessionId=@DeliverySessionId
) n ON n.DeliverySessionLineId=d.DeliverySessionLineId
WHERE d.DeliverySessionId=@DeliverySessionId
  AND d.ScanStatus IN('RECEIVED','ACCEPTED','ALLOCATED','POSTED')
ORDER BY d.DeliveryScanId;";
            return _db.LoadData(sql,
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = deliverySessionId });
        }

        /// <summary>
        /// true khi IFS xác nhận mã khách trên tem giao được bằng đúng mã sản xuất này
        /// (Cross Reference → Sales Part → Inventory Part, MES.fn_FVN_DeliveryPartCheck). Mọi trạng thái khác MATCH đều là false.
        /// </summary>
        public bool IsCustomerPartOfFactoryPart(DeliverySessionContext session, string customerPartNo, string factoryPartNo)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (string.IsNullOrWhiteSpace(customerPartNo) || string.IsNullOrWhiteSpace(factoryPartNo)) return false;
            DataTable result = _db.LoadData(
                "SELECT CheckStatus FROM MES.fn_FVN_DeliveryPartCheck(@Site,@Customer,@CustomerPart,@FactoryPart)",
                new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = session.SiteCode },
                new SqlParameter("@Customer", SqlDbType.NVarChar, 30) { Value = session.CustomerNo },
                new SqlParameter("@CustomerPart", SqlDbType.NVarChar, 100) { Value = customerPartNo.Trim() },
                new SqlParameter("@FactoryPart", SqlDbType.NVarChar, 100) { Value = factoryPartNo.Trim() });
            return result != null && result.Rows.Count > 0
                && string.Equals(Convert.ToString(result.Rows[0]["CheckStatus"]), "MATCH", StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>
        /// Lưu tem khách đã đọc của một scan (migration 176) để lưới đọc QR hiện lại đúng nội dung tem.
        /// Chỉ phục vụ hiển thị/truy vết: phân bổ đã commit nên lỗi ở đây không được báo thành scan thất bại.
        /// </summary>
        public void TrySaveScanCustomerLabel(DeliverySessionContext session, DataSet allocation, string customerPayload)
        {
            try
            {
                if (allocation == null || allocation.Tables.Count == 0 || allocation.Tables[0].Rows.Count == 0
                    || !allocation.Tables[0].Columns.Contains("DeliveryScanId")) return;
                _db.ExecuteStoredProcedureDataSet("MES.usp_FVN_Delivery_SetScanCustomerLabel",
                    new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                    new SqlParameter("@DeliveryScanId", SqlDbType.BigInt) { Value = Convert.ToInt64(allocation.Tables[0].Rows[0]["DeliveryScanId"]) },
                    new SqlParameter("@CustomerQrPayload", SqlDbType.NVarChar, 1000) { Value = customerPayload });
            }
            catch (Exception ex)
            {
                Trace.TraceError("[DeliverySession] Không lưu được tem khách của scan: " + ex);
            }
        }

        /// <summary>
        /// Các dòng đơn của session phải ghép từ từ 2 LOT trở lên (theo allocation ALLOCATED/POSTED).
        /// MH = mã hàng FCC của dòng (mã in tem ghép), GG = giờ giao của session,
        /// LG = chuỗi "LOT-SL,LOT-SL" đúng định dạng dbo.usp_FVN_Delivery_StageGhepLotPrint / usp_FVN_Report_MergeLotLabel.
        /// </summary>
        public DataTable LoadGhepLotLines(Guid deliverySessionId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            const string sql = @"
SELECT l.DeliverySessionLineId,
       ISNULL(NULLIF(l.FactoryPartNo,N''),l.CustomerPartNo) AS MH,
       ISNULL(s.DeliveryHour,N'') AS GG,
       STUFF
       (
         (
           SELECT N','+ml.LotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,ROUND(q.Qty,0)))
           FROM
           (
             SELECT ax.SiteCode,ax.PartNo,ax.MaterialLotId,SUM(ax.AllocatedQty) AS Qty
             FROM MES.FVN_DeliveryAllocation ax
             WHERE ax.DeliverySessionId=l.DeliverySessionId
               AND ax.DeliverySessionLineId=l.DeliverySessionLineId
               AND ax.AllocationStatus IN('ALLOCATED','POSTED')
             GROUP BY ax.SiteCode,ax.PartNo,ax.MaterialLotId
           ) q
           INNER JOIN MES.FVN_MaterialLot ml
             ON ml.SiteCode=q.SiteCode AND ml.PartNo=q.PartNo AND ml.MaterialLotId=q.MaterialLotId
           ORDER BY ml.LotNo
           FOR XML PATH(''),TYPE
         ).value('.','nvarchar(max)'),1,1,N''
       ) AS LG
FROM MES.FVN_DeliverySessionLine l
INNER JOIN MES.FVN_DeliverySession s ON s.DeliverySessionId=l.DeliverySessionId
CROSS APPLY
(
    SELECT COUNT(DISTINCT ax.MaterialLotId) AS LotCount
    FROM MES.FVN_DeliveryAllocation ax
    WHERE ax.DeliverySessionId=l.DeliverySessionId
      AND ax.DeliverySessionLineId=l.DeliverySessionLineId
      AND ax.AllocationStatus IN('ALLOCATED','POSTED')
) c
WHERE l.DeliverySessionId=@DeliverySessionId AND c.LotCount>1
ORDER BY l.DeliverySessionLineId;";
            return _db.LoadData(sql,
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = deliverySessionId });
        }

        public DataTable LoadLine(Guid deliverySessionId, long deliverySessionLineId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            if (deliverySessionLineId <= 0) throw new ArgumentOutOfRangeException(nameof(deliverySessionLineId));
            const string sql = @"
SELECT DeliverySessionLineId,
       CustomerPartNo,
       FactoryPartNo,
       FactoryPartNo AS PartNo,
       SourcePayload,
       RequiredQty,
       AllocatedQty,
       ShippedQty,
       LineStatus
FROM MES.FVN_DeliverySessionLine
WHERE DeliverySessionId=@DeliverySessionId
  AND DeliverySessionLineId=@DeliverySessionLineId
  AND LineStatus IN('OPEN','ALLOCATED','PARTIAL');";
            return _db.LoadData(sql,
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = deliverySessionId },
                new SqlParameter("@DeliverySessionLineId", SqlDbType.BigInt) { Value = deliverySessionLineId });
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
            string qrPayload, decimal quantity, string actor, string scannerStationCode = null,
            string parsedPartNo = null, string parsedLotNo = null, string parsedOrderNo = null, string pairing = null)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));
            if (sessionLineId <= 0) throw new ArgumentOutOfRangeException(nameof(sessionLineId));
            if (string.IsNullOrWhiteSpace(qrPayload)) throw new ArgumentException("QR payload không được rỗng.", nameof(qrPayload));
            string labelError = PCTP.Modules.GiaoHangKhach.Services.DeliveryScanLabelPolicy.SessionError(qrPayload);
            if (labelError != null) throw new ArgumentException(labelError, nameof(qrPayload));
            if (qrPayload.Length > 1000) throw new ArgumentException("QR payload vượt 1000 ký tự.", nameof(qrPayload));
            if (quantity <= 0) throw new ArgumentOutOfRangeException(nameof(quantity));
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Actor không được rỗng.", nameof(actor));
            if (actor.Length > 128) throw new ArgumentException("Actor vượt 128 ký tự.", nameof(actor));
            if (scannerStationCode != null && scannerStationCode.Length > 100)
                throw new ArgumentException("ScannerStationCode vượt 100 ký tự.", nameof(scannerStationCode));
            if (parsedPartNo != null && parsedPartNo.Length > 100)
                throw new ArgumentException("ParsedPartNo vượt 100 ký tự.", nameof(parsedPartNo));
            if (parsedLotNo != null && parsedLotNo.Length > 120)
                throw new ArgumentException("ParsedLotNo vượt 120 ký tự.", nameof(parsedLotNo));
            if (parsedOrderNo != null && parsedOrderNo.Length > 100)
                throw new ArgumentException("ParsedOrderNo vượt 100 ký tự.", nameof(parsedOrderNo));
            if (!string.IsNullOrWhiteSpace(pairing))
            {
                pairing = pairing.Trim().ToUpperInvariant();
                if (pairing == "PO_PART")
                {
                    if (string.IsNullOrWhiteSpace(parsedPartNo) || string.IsNullOrWhiteSpace(parsedOrderNo) || parsedLotNo != null)
                        throw new ArgumentException("PO_PART cần ParsedPartNo + ParsedOrderNo và không nhận ParsedLotNo.", nameof(pairing));
                }
                else if (pairing == "LOT")
                {
                    if (string.IsNullOrWhiteSpace(parsedPartNo) || string.IsNullOrWhiteSpace(parsedLotNo) || parsedOrderNo != null)
                        throw new ArgumentException("LOT cần ParsedPartNo + ParsedLotNo và không nhận ParsedOrderNo.", nameof(pairing));
                }
                else throw new ArgumentException("Pairing chỉ nhận PO_PART hoặc LOT.", nameof(pairing));
            }

            try
            {
                // The procedure is idempotent per (DeliverySessionId, QrHash), so a deadlock retry is safe.
                return RunWithDeadlockRetry(() =>
                {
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
                        new SqlParameter("@ParsedPartNo", SqlDbType.NVarChar, 100) { Value = (object)parsedPartNo ?? DBNull.Value },
                        new SqlParameter("@ParsedLotNo", SqlDbType.NVarChar, 120) { Value = (object)parsedLotNo ?? DBNull.Value },
                        new SqlParameter("@ParsedOrderNo", SqlDbType.NVarChar, 100) { Value = (object)parsedOrderNo ?? DBNull.Value },
                        new SqlParameter("@Pairing", SqlDbType.VarChar, 20) { Value = (object)pairing ?? DBNull.Value },
                        scanId);
                });
            }
            catch (Exception ex)
            {
                // SQL rolls the scan row back on rejection; keep an append-only audit (migration 161).
                SqlException sql = FindSqlException(ex);
                if (sql != null && sql.Number >= ScanRejectionFirstError && sql.Number <= ScanRejectionLastError)
                    TryLogRejectedScan(session, sessionLineId, qrPayload, quantity, actor, scannerStationCode, sql);
                throw;
            }
        }

        /// <summary>
        /// Cancels an OPEN/PREPARING session and releases all of its reservations, scans and
        /// handling-unit claims in one SQL transaction (migration 161). Idempotent.
        /// Result set: DeliverySessionId, SessionStatus, ReleasedAllocationCount, RejectedScanCount.
        /// </summary>
        public DataSet Cancel(DeliverySessionContext session, string actor, string reason = null)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Người hủy không được rỗng.", nameof(actor));
            if (actor.Length > 128) throw new ArgumentException("Actor vượt 128 ký tự.", nameof(actor));
            if (reason != null && reason.Length > 400) throw new ArgumentException("Lý do vượt 400 ký tự.", nameof(reason));
            return RunWithDeadlockRetry(() => _db.ExecuteStoredProcedureDataSet("MES.usp_FVN_Delivery_CancelSession",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                new SqlParameter("@CancelledBy", SqlDbType.NVarChar, 128) { Value = actor },
                new SqlParameter("@Reason", SqlDbType.NVarChar, 400) { Value = string.IsNullOrWhiteSpace(reason) ? (object)DBNull.Value : reason }));
        }

        /// <summary>
        /// Releases idle sessions that still hold reservations (migration 161). Never called implicitly;
        /// run it from an explicit admin action or a scheduled job. Columns: DeliverySessionId, Outcome, Detail.
        /// </summary>
        public DataTable ReleaseStaleSessions(int idleHours, string actor, int maxSessions = 50, string siteCode = null)
        {
            if (idleHours < 1) throw new ArgumentOutOfRangeException(nameof(idleHours));
            if (maxSessions < 1 || maxSessions > 500) throw new ArgumentOutOfRangeException(nameof(maxSessions));
            if (string.IsNullOrWhiteSpace(actor)) throw new ArgumentException("Actor không được rỗng.", nameof(actor));
            if (actor.Length > 128) throw new ArgumentException("Actor vượt 128 ký tự.", nameof(actor));
            // M-06: SQL hiểu @SiteCode NULL là MỌI site. Không bao giờ gửi NULL: bỏ trống thì dùng site đang cấu hình.
            if (string.IsNullOrWhiteSpace(siteCode))
                siteCode = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
            if (string.IsNullOrWhiteSpace(siteCode)) throw new InvalidOperationException("Chưa cấu hình SiteCode; không giải phóng session.");
            siteCode = siteCode.Trim();
            if (siteCode.Length > 30) throw new ArgumentException("SiteCode vượt 30 ký tự.", nameof(siteCode));
            return _db.ExecuteStoredProcedure("MES.usp_FVN_Delivery_ReleaseStaleSessions",
                new SqlParameter("@IdleHours", SqlDbType.Int) { Value = idleHours },
                new SqlParameter("@Actor", SqlDbType.NVarChar, 128) { Value = actor },
                new SqlParameter("@MaxSessions", SqlDbType.Int) { Value = maxSessions },
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = siteCode });
        }

        // ---- migration 161 helpers -------------------------------------------------------------

        // SQL error range used by ScanAndAllocate (139: 58320-58326, 156: 58340-58346).
        private const int ScanRejectionFirstError = 58300;
        private const int ScanRejectionLastError = 58399;
        private const int DeadlockVictimError = 1205;

        private static SqlException FindSqlException(Exception ex)
        {
            for (Exception e = ex; e != null; e = e.InnerException)
            {
                var sql = e as SqlException;
                if (sql != null) return sql;
            }
            return null;
        }

        /// <summary>Retries only deadlock-victim errors, for commands that are idempotent in SQL.</summary>
        private static T RunWithDeadlockRetry<T>(Func<T> action)
        {
            const int maxAttempts = 3;
            for (int attempt = 1; ; attempt++)
            {
                try
                {
                    return action();
                }
                catch (Exception ex) when (attempt < maxAttempts
                                            && FindSqlException(ex) != null
                                            && FindSqlException(ex).Number == DeadlockVictimError)
                {
                    Thread.Sleep(50 * attempt * attempt);
                }
            }
        }

        private void TryLogRejectedScan(DeliverySessionContext session, long sessionLineId, string qrPayload,
            decimal quantity, string actor, string scannerStationCode, SqlException error)
        {
            try
            {
                string message = string.IsNullOrWhiteSpace(error.Message) ? "Scan rejected." : error.Message;
                if (message.Length > 500) message = message.Substring(0, 500);
                _db.ExecuteStoredProcedureNonQuery("MES.usp_FVN_Delivery_LogRejectedScan",
                    new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                    new SqlParameter("@DeliverySessionLineId", SqlDbType.BigInt) { Value = sessionLineId },
                    new SqlParameter("@QrPayload", SqlDbType.NVarChar, 1000) { Value = qrPayload },
                    new SqlParameter("@ScanQty", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = quantity },
                    new SqlParameter("@ScannedBy", SqlDbType.NVarChar, 128) { Value = actor },
                    new SqlParameter("@ScannerStationCode", SqlDbType.NVarChar, 100) { Value = (object)scannerStationCode ?? DBNull.Value },
                    new SqlParameter("@ErrorNumber", SqlDbType.Int) { Value = error.Number },
                    new SqlParameter("@ErrorMessage", SqlDbType.NVarChar, 500) { Value = message });
            }
            catch (Exception logEx)
            {
                // Auditing must never mask the original scan error (also covers DBs without migration 161).
                Debug.WriteLine("[DeliveryScanRejection] " + logEx.Message);
            }
        }


        /// <summary>
        /// Returns the session preflight summary and issue list as a DataSet.
        /// The procedure is read-only; it does not post or release reservations.
        /// </summary>
        public DataSet Preflight(DeliverySessionContext session, bool allowPartial = true)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));
            var canConfirm = new SqlParameter("@CanConfirm", SqlDbType.Bit)
            {
                Direction = ParameterDirection.Output
            };
            var parameters = new System.Collections.Generic.List<SqlParameter>
            {
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                canConfirm,
                new SqlParameter("@EmitDetails", SqlDbType.Bit) { Value = true }
            };
            // Sent only in strict mode so the call still works on a database without migration 161.
            if (!allowPartial) parameters.Add(new SqlParameter("@AllowPartial", SqlDbType.Bit) { Value = false });
            return _db.ExecuteStoredProcedureDataSet("MES.usp_FVN_Delivery_Preflight", parameters.ToArray());
        }

        /// <summary>
        /// Confirms a prepared delivery session. SQL releases reservation and posts
        /// ISSUE transactions atomically; result sets contain confirmation and posted allocations.
        /// </summary>
        public DataSet Confirm(DeliverySessionContext session, string confirmer, bool allowPartial = true)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));
            if (string.IsNullOrWhiteSpace(confirmer))
                throw new ArgumentException("Người xác nhận không được rỗng.", nameof(confirmer));
            // Confirm is idempotent per session/allocation in SQL (141), so a deadlock retry cannot double-post.
            return RunWithDeadlockRetry(() =>
            {
                var parameters = new System.Collections.Generic.List<SqlParameter>
                {
                    new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = session.DeliverySessionId },
                    new SqlParameter("@ConfirmedBy", SqlDbType.NVarChar, 128) { Value = confirmer }
                };
                // Sent only in strict mode so the call still works on a database without migration 161.
                if (!allowPartial) parameters.Add(new SqlParameter("@AllowPartial", SqlDbType.Bit) { Value = false });
                return _db.ExecuteStoredProcedureDataSet("MES.usp_FVN_Delivery_Confirm", parameters.ToArray());
            });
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

        public DataTable LoadTimeline(Guid deliverySessionId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            return _db.ExecuteStoredProcedure("MES.usp_FVN_DeliverySession_Timeline",
                new SqlParameter("@DeliverySessionId", SqlDbType.UniqueIdentifier) { Value = deliverySessionId });
        }
    }
}
