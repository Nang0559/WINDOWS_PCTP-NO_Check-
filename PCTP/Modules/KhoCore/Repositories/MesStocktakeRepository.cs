using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.KhoCore.Repositories
{
    /// <summary>Persistence boundary for MES stocktake documents. All quantity mutations are SQL procedures.</summary>
    public sealed class MesStocktakeRepository
    {
        private readonly string _connectionString;

        public MesStocktakeRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        /// <summary>
        /// Migration tối thiểu để màn hình chạy: <see cref="ListLines"/> gọi MES.usp_FVN_Stocktake_ListLines (208), dựa trên 206 (kiểm soát / đóng kho). Quy tắc: nâng hằng số này
        /// khi ứng dụng bắt đầu ĐỌC đối tượng do migration mới tạo / đổi. 207 (cờ ExemptAddedLines) là tuỳ chọn: ứng dụng không đọc cột đó.
        /// </summary>
        public const string RequiredMigration = "434";

        /// <summary>
        /// Kiểm tra migration <see cref="RequiredMigration"/> đã cài. Trả false (kèm lý do) thay vì để lỗi SQL "Invalid object / column name" nổ ra lúc nạp dòng.
        /// Không kiểm được (mất kết nối...) cũng trả false với lý do tương ứng.
        /// </summary>
        public bool IsSchemaReady(out string reason)
        {
            try
            {
                // Không tin riêng sổ MES.FVN_SchemaMigration: script 206 nhiều batch (GO) và từng ghi sổ dù batch ALTER VIEW phía trước đã lỗi.
                // Nên kiểm cả đối tượng / cột mà ứng dụng thật sự đọc.
                DataTable table = Fill(@"
SELECT CASE WHEN OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THEN 0
            WHEN EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion=@v) THEN 1 ELSE 0 END AS Ledger,
       CASE WHEN COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'IsFrozen') IS NOT NULL
             AND COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'FrozenAtUtc') IS NOT NULL
             AND COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'FrozenBy') IS NOT NULL
             AND COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'RecountRequiredLineCount') IS NOT NULL
             AND COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'ReasonMissingLineCount') IS NOT NULL
             AND OBJECT_ID(N'MES.vw_FVN_StocktakeLineControl',N'V') IS NOT NULL
             AND OBJECT_ID(N'MES.vw_FVN_StocktakeLineDrift',N'V') IS NOT NULL
             AND OBJECT_ID(N'MES.fn_FVN_StocktakePolicy',N'IF') IS NOT NULL
             AND COL_LENGTH(N'MES.FVN_StocktakeLine',N'VarianceReason') IS NOT NULL THEN 1 ELSE 0 END AS Objects;",
                    p => p.Add("@v", SqlDbType.VarChar, 10).Value = RequiredMigration);
                bool ledger = table.Rows.Count > 0 && Convert.ToInt32(table.Rows[0]["Ledger"]) == 1;
                bool objects = table.Rows.Count > 0 && Convert.ToInt32(table.Rows[0]["Objects"]) == 1;
                if (ledger && objects) { reason = null; return true; }

                reason = ledger
                    ? "Sổ migration ghi đã cài " + RequiredMigration + " nhưng view MES.vw_FVN_StocktakeSummary / vw_FVN_StocktakeLineControl / fn_FVN_StocktakePolicy " +
                      "vẫn thiếu cột hoặc đối tượng (có batch trong script lỗi giữa chừng). Chạy lại 206_MES_StocktakeControls.sql bằng sqlcmd -b (dừng ở lỗi đầu tiên) " +
                      "hoặc xem tab Messages trong SSMS, rồi chạy Diagnostics/206_StocktakeControlsVerify.sql để kiểm."
                    : "Chưa cài migration " + RequiredMigration + " (SQL/FVN_PCTP/05_MES/Migrations/206_MES_StocktakeControls.sql) trong FVN_PCTP. " +
                      "Cài 204 → 205 → 206 theo thứ tự trên CSDL trước khi dùng bản ứng dụng này.";
                return false;
            }
            catch (Exception ex)
            {
                reason = "Không kiểm tra được phiên bản CSDL kiểm kê: " + ex.GetBaseException().Message;
                return false;
            }
        }

        public DataTable List(string siteCode, string areaCode, int? warehouseId)
        {
            return Fill(@"
SELECT * FROM MES.vw_FVN_StocktakeSummary
WHERE SiteCode=@site AND AreaCode=@area AND (@warehouse IS NULL OR WarehouseId=@warehouse)
ORDER BY CreatedAtUtc DESC,StocktakeId DESC;",
                p =>
                {
                    p.Add("@site", SqlDbType.NVarChar, 30).Value = siteCode;
                    p.Add("@area", SqlDbType.VarChar, 8).Value = areaCode;
                    p.Add("@warehouse", SqlDbType.Int).Value = (object)warehouseId ?? DBNull.Value;
                });
        }

        public DataTable ListWarehouses(string siteCode, string areaCode)
        {
            return Fill(@"
SELECT WarehouseId,Name AS WarehouseName
FROM dbo.FVN_Warehouse
WHERE SiteCode=@site AND AreaCode=@area AND IsActive=1
 AND Name NOT IN(N'KHO_AO_PART',N'KHO_AO_WIP',N'KHO_AO_NHAP_LOAT')
ORDER BY Name;",
                p => { p.Add("@site", SqlDbType.NVarChar, 30).Value = siteCode; p.Add("@area", SqlDbType.VarChar, 8).Value = areaCode; });
        }

        /// <summary>
        /// Dòng kiểm kê qua MES.usp_FVN_Stocktake_ListLines (migration 208). Tồn hệ thống (Expected / Variance / tồn hiện tại / drift / %) chỉ được SQL trả khi
        /// <paramref name="includeSystemQty"/> = true VÀ <paramref name="actor"/> có STOCK_ADJUST / APPROVE trong phạm vi đợt; còn lại các cột này là NULL
        /// (DriftQty chỉ còn cờ 0/1). Đếm mù vì thế không chỉ là hộp kiểm trên form. Giới hạn chung: actor do client gửi.
        /// </summary>
        public DataTable ListLines(long stocktakeId, string actor, bool includeSystemQty)
        {
            return Fill("EXEC MES.usp_FVN_Stocktake_ListLines @StocktakeId=@id,@ActorCode=@actor,@IncludeSystemQty=@reveal;",
                p =>
                {
                    p.Add("@id", SqlDbType.BigInt).Value = stocktakeId;
                    p.Add("@actor", SqlDbType.NVarChar, 100).Value = (object)(actor ?? string.Empty).Trim();
                    p.Add("@reveal", SqlDbType.Bit).Value = includeSystemQty;
                });
        }

        public DataTable ListEvents(long stocktakeId)
        {
            return Fill(@"
SELECT e.StocktakeEventId,e.EventAtUtc,e.EventType,e.ActorCode,l.LocationNo,l.PartNo,l.LotNo,
 e.PreviousCountedQty,e.CountedQty,e.Reason,e.InventoryTransactionId
FROM MES.FVN_StocktakeEvent e
LEFT JOIN MES.FVN_StocktakeLine l ON l.StocktakeLineId=e.StocktakeLineId
WHERE e.StocktakeId=@id
ORDER BY e.StocktakeEventId;",
                p => p.Add("@id", SqlDbType.BigInt).Value = stocktakeId);
        }

        public long Create(string siteCode, string areaCode, int? warehouseId, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Stocktake_Create", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 120;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@AreaCode", SqlDbType.VarChar, 8).Value = areaCode;
                cmd.Parameters.Add("@WarehouseId", SqlDbType.Int).Value = (object)warehouseId ?? DBNull.Value;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                var output = cmd.Parameters.Add("@StocktakeId", SqlDbType.BigInt);
                output.Direction = ParameterDirection.Output;
                cn.Open();
                cmd.ExecuteNonQuery();
                return Convert.ToInt64(output.Value);
            }
        }

        public void SetCount(long stocktakeId, long lineId, decimal countedQty, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_SetCount", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@StocktakeLineId", SqlDbType.BigInt).Value = lineId;
                var qty = p.Add("@CountedQty", SqlDbType.Decimal); qty.Precision = 19; qty.Scale = 6; qty.Value = countedQty;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = (object)reason ?? DBNull.Value;
            });
        }

        public void Submit(long stocktakeId, string actor)
        {
            Execute("MES.usp_FVN_Stocktake_Submit", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public void ApproveAndPost(long stocktakeId, string actor)
        {
            Execute("MES.usp_FVN_Stocktake_ApproveAndPost", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
            });
        }

        public void Reject(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Reject", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
            });
        }

        public void Reopen(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Reopen", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
            });
        }

        public void Cancel(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Cancel", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
            });
        }

        /// <summary>Re-reads the ledger for a COUNTING stocktake; drifted lines get a new Expected and must be recounted. Returns lines changed/added.</summary>
        public int Rebase(long stocktakeId, string actor, string reason)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Stocktake_Rebase", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
                var count = cmd.Parameters.Add("@RebasedLineCount", SqlDbType.Int);
                count.Direction = ParameterDirection.Output;
                cn.Open();
                cmd.ExecuteNonQuery();
                return count.Value == null || count.Value == DBNull.Value ? 0 : Convert.ToInt32(count.Value);
            }
        }

        /// <summary>Adds a counted line for stock that was not in the snapshot (found stock). Reason is mandatory.</summary>
        public long AddLine(long stocktakeId, string locationNo, string partNo, string lotNo, string stockState,
            decimal countedQty, string actor, string reason, int? slotId = null)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Stocktake_AddLine", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                cmd.Parameters.Add("@LocationNo", SqlDbType.NVarChar, 100).Value = locationNo;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo;
                cmd.Parameters.Add("@LotNo", SqlDbType.NVarChar, 120).Value = lotNo;
                cmd.Parameters.Add("@StockState", SqlDbType.VarChar, 16).Value = stockState;
                var qty = cmd.Parameters.Add("@CountedQty", SqlDbType.Decimal); qty.Precision = 19; qty.Scale = 6; qty.Value = countedQty;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
                cmd.Parameters.Add("@SlotId", SqlDbType.Int).Value = (object)slotId ?? DBNull.Value;
                var id = cmd.Parameters.Add("@StocktakeLineId", SqlDbType.BigInt);
                id.Direction = ParameterDirection.Output;
                cn.Open();
                cmd.ExecuteNonQuery();
                return Convert.ToInt64(id.Value);
            }
        }

        /// <summary>Đóng kho (khoá giao dịch ledger) tại các Location của đợt kiểm kê. Cần WAREHOUSE.STOCKTAKE_FREEZE.CONFIRM.</summary>
        public void Freeze(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Freeze", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = (object)reason ?? DBNull.Value;
            });
        }

        /// <summary>Mở kho. Cần WAREHOUSE.STOCKTAKE_FREEZE.CANCEL; lý do bắt buộc.</summary>
        public void Unfreeze(long stocktakeId, string actor, string reason)
        {
            Execute("MES.usp_FVN_Stocktake_Unfreeze", p =>
            {
                p.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                p.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                p.Add("@Reason", SqlDbType.NVarChar, 1000).Value = reason;
            });
        }

        /// <summary>Kết quả import số đếm: bảng từng dòng file (Status APPLIED / REJECTED / NOT_APPLIED) và số liệu tổng.</summary>
        public sealed class ImportResult
        {
            public DataTable Rows { get; set; }
            public int Applied { get; set; }
            public int Rejected { get; set; }
            public long? ImportBatchId { get; set; }
        }

        /// <summary>
        /// Import số đếm từ Excel. <paramref name="rows"/> có các cột RowNo(int), LocationNo, PartNo, LotNo, StockState(null được), CountedQty(decimal), Note.
        /// allOrNothing=true: một dòng lỗi thì không ghi dòng nào. Cần WAREHOUSE.STOCKTAKE_UPLOAD.CREATE.
        /// </summary>
        public ImportResult ImportCounts(long stocktakeId, string actor, DataTable rows, string fileName, bool allOrNothing)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Stocktake_ImportCounts", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 300 })
            {
                cmd.Parameters.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                // Cột SlotId (tuỳ chọn) đi bằng TVP riêng; TVP số đếm giữ nguyên cấu trúc cũ.
                var countRows = rows.Copy();
                var slots = new DataTable();
                slots.Columns.Add("RowNo", typeof(int));
                slots.Columns.Add("SlotId", typeof(int));
                if (countRows.Columns.Contains("SlotId"))
                {
                    foreach (DataRow r in countRows.Rows)
                        if (r["SlotId"] != DBNull.Value) slots.Rows.Add(r["RowNo"], r["SlotId"]);
                    countRows.Columns.Remove("SlotId");
                }
                var tvp = cmd.Parameters.Add("@Rows", SqlDbType.Structured);
                tvp.TypeName = "MES.FVN_StocktakeCountImportRow";
                tvp.Value = countRows;
                if (slots.Rows.Count > 0)   // TVP rỗng phải bỏ hẳn tham số
                {
                    var slotTvp = cmd.Parameters.Add("@Slots", SqlDbType.Structured);
                    slotTvp.TypeName = "MES.FVN_StocktakeImportSlot";
                    slotTvp.Value = slots;
                }
                cmd.Parameters.Add("@FileName", SqlDbType.NVarChar, 260).Value = (object)fileName ?? DBNull.Value;
                cmd.Parameters.Add("@AllOrNothing", SqlDbType.Bit).Value = allOrNothing;
                var applied = cmd.Parameters.Add("@Applied", SqlDbType.Int); applied.Direction = ParameterDirection.Output;
                var rejected = cmd.Parameters.Add("@Rejected", SqlDbType.Int); rejected.Direction = ParameterDirection.Output;
                var batch = cmd.Parameters.Add("@ImportBatchId", SqlDbType.BigInt); batch.Direction = ParameterDirection.Output;
                cn.Open();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
                return new ImportResult
                {
                    Rows = result,
                    Applied = applied.Value == DBNull.Value ? 0 : Convert.ToInt32(applied.Value),
                    Rejected = rejected.Value == DBNull.Value ? 0 : Convert.ToInt32(rejected.Value),
                    ImportBatchId = batch.Value == DBNull.Value ? (long?)null : Convert.ToInt64(batch.Value)
                };
            }
        }

        /// <summary>Xác nhận "đếm = tồn hệ thống" cho các dòng CHƯA đếm. Cần WAREHOUSE.STOCKTAKE_UPLOAD.CONFIRM. Trả về (đã xác nhận, bỏ qua do drift, bỏ qua khác).</summary>
        public Tuple<int, int, int> ConfirmMatch(long stocktakeId, string actor, System.Collections.Generic.IEnumerable<long> lineIds, bool allUncounted)
        {
            var ids = new DataTable();
            ids.Columns.Add("StocktakeLineId", typeof(long));
            if (lineIds != null) foreach (long id in lineIds) ids.Rows.Add(id);
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Stocktake_ConfirmMatch", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 300 })
            {
                cmd.Parameters.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                var tvp = cmd.Parameters.Add("@LineIds", SqlDbType.Structured);
                tvp.TypeName = "MES.FVN_StocktakeLineIdList";
                tvp.Value = ids;
                cmd.Parameters.Add("@AllUncounted", SqlDbType.Bit).Value = allUncounted;
                var confirmed = cmd.Parameters.Add("@Confirmed", SqlDbType.Int); confirmed.Direction = ParameterDirection.Output;
                var drift = cmd.Parameters.Add("@SkippedDrift", SqlDbType.Int); drift.Direction = ParameterDirection.Output;
                var other = cmd.Parameters.Add("@SkippedOther", SqlDbType.Int); other.Direction = ParameterDirection.Output;
                cn.Open();
                cmd.ExecuteNonQuery();
                return Tuple.Create(ToInt(confirmed.Value), ToInt(drift.Value), ToInt(other.Value));
            }
        }

        /// <summary>Ghi lý do chênh lệch ở bước duyệt (đợt SUBMITTED). Cần WAREHOUSE.STOCK_ADJUST.APPROVE. Trả về số dòng được ghi.</summary>
        public int SetVarianceReasons(long stocktakeId, string actor, System.Collections.Generic.IDictionary<long, string> reasons)
        {
            var table = new DataTable();
            table.Columns.Add("StocktakeLineId", typeof(long));
            table.Columns.Add("Reason", typeof(string));
            foreach (var item in reasons) table.Rows.Add(item.Key, item.Value);
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_Stocktake_SetVarianceReason", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@StocktakeId", SqlDbType.BigInt).Value = stocktakeId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                var tvp = cmd.Parameters.Add("@Reasons", SqlDbType.Structured);
                tvp.TypeName = "MES.FVN_StocktakeLineReason";
                tvp.Value = table;
                var updated = cmd.Parameters.Add("@Updated", SqlDbType.Int); updated.Direction = ParameterDirection.Output;
                cn.Open();
                cmd.ExecuteNonQuery();
                return ToInt(updated.Value);
            }
        }

        /// <summary>Chính sách hiệu lực của Site/Area (đã áp dụng mặc định khi chưa cấu hình).</summary>
        public DataRow GetPolicy(string siteCode, string areaCode)
        {
            DataTable table = Fill("SELECT * FROM MES.fn_FVN_StocktakePolicy(@site,@area);", p =>
            {
                p.Add("@site", SqlDbType.NVarChar, 30).Value = siteCode;
                p.Add("@area", SqlDbType.VarChar, 8).Value = areaCode;
            });
            return table.Rows.Count == 0 ? null : table.Rows[0];
        }

        /// <summary>Chính sách có bắt buộc đóng kho trước khi đếm / nộp / duyệt không. Không đọc được thì coi là có (khớp mặc định SQL).</summary>
        public bool RequiresFreeze(string siteCode, string areaCode)
        {
            DataRow row = GetPolicy(siteCode, areaCode);
            return row == null || !row.Table.Columns.Contains("RequireFreeze") || row["RequireFreeze"] == DBNull.Value || Convert.ToBoolean(row["RequireFreeze"]);
        }

        private static int ToInt(object value)
        {
            return value == null || value == DBNull.Value ? 0 : Convert.ToInt32(value);
        }

        private DataTable Fill(string sql, Action<SqlParameterCollection> bind)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 90 })
            {
                bind(cmd.Parameters);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
            }
            return table;
        }

        private void Execute(string procedure, Action<SqlParameterCollection> bind)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                bind(cmd.Parameters);
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }
    }
}