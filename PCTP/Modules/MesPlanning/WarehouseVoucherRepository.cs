using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.MesPlanning
{
    public interface IWarehouseVoucherRepository
    {
        DataTable Create(string siteCode, string voucherType, long? productionPlanLineId, string reason, string receiverName, string note, string actorCode);
        DataTable AddLine(long voucherId, string partNo, decimal? plannedQty, long? componentDemandLineId, string actorCode);
        DataTable ListNoTrackRequirements(string siteCode, DateTime? fromDate, DateTime? toDate);
        /// <summary>Migration 451: cây yêu cầu thành phẩm → BTP NO_TRACK → linh kiện cần xuất từ PART.</summary>
        DataTable ListNoTrackTree(string siteCode, DateTime? fromDate, DateTime? toDate);
        /// <summary>Các mã đã khai báo NO_TRACK còn hiệu lực (chính sách MES.FVN_ProductionPartTrackingPolicy), không phụ thuộc kế hoạch Firm.</summary>
        DataTable ListNoTrackPolicies(string siteCode);
        /// <summary>Migration 454: sản xuất gửi đề xuất cấp NO_TRACK (không tạo chứng từ, không đụng tồn).</summary>
        DataTable CreateNoTrackProposal(string siteCode, long productionPlanLineId, string actorCode);
        /// <summary>Migration 454: đề xuất còn chờ kho xử lý tại Site.</summary>
        DataTable ListNoTrackProposals(string siteCode);
        DataTable ListMakers();
        DataTable ListVoucherIdsByMaker(string siteCode, string makerCode);
        DataTable ResolveIssueCarton(string siteCode, string qrPayload);
        DataTable ResolveReturnCarton(string siteCode, string qrPayload);
        DataTable PostCarton(long voucherLineId, string qrPayload, int fromSlotId, int toSlotId, decimal quantity, string actorCode, string idempotencyKey);
        void SetLineNote(long voucherLineId, string shortageNote, string actorCode);
        void RemoveLine(long voucherLineId, string actorCode);
        DataTable List(string siteCode, string status, string voucherType, DateTime? fromDate, DateTime? toDate);
        DataTable GetLines(long voucherId);
        DataTable GetPostings(long voucherId);
        /// <summary>3 bảng: [0] header, [1] dòng, [2] thùng đã ghi. Ném lỗi nếu chưa được in (chưa ghi nhận / thiếu ghi chú giao bù).</summary>
        DataSet GetPrint(long voucherId, string actorCode, bool markPrinted);
        DataTable Reconcile(string siteCode, bool onlyMismatch);
        DataTable GetSlots(string siteCode, string areaCode);
    }

    /// <summary>Chứng từ kho linh kiện tự khai báo (migration 196): cấp NO_TRACK, cấp bổ sung ngoài BOM, trả thừa về PART.</summary>
    public sealed class WarehouseVoucherRepository : IWarehouseVoucherRepository
    {
        private readonly string _connectionString;

        public WarehouseVoucherRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable Create(string siteCode, string voucherType, long? productionPlanLineId, string reason, string receiverName, string note, string actorCode)
        {
            return Table("MES.usp_FVN_WhVoucher_Create", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@VoucherType", SqlDbType.VarChar, 16).Value = voucherType;
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId.HasValue ? (object)productionPlanLineId.Value : DBNull.Value;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 300).Value = reason ?? string.Empty;
                cmd.Parameters.Add("@ReceiverName", SqlDbType.NVarChar, 100).Value = Opt(receiverName);
                cmd.Parameters.Add("@Note", SqlDbType.NVarChar, 400).Value = Opt(note);
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
            });
        }

        public DataTable AddLine(long voucherId, string partNo, decimal? plannedQty, long? componentDemandLineId, string actorCode)
        {
            return Table("MES.usp_FVN_WhVoucher_AddLine", cmd =>
            {
                cmd.Parameters.Add("@VoucherId", SqlDbType.BigInt).Value = voucherId;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = Opt(partNo);
                AddDecimal(cmd, "@PlannedQty", plannedQty);
                cmd.Parameters.Add("@ComponentDemandLineId", SqlDbType.BigInt).Value = componentDemandLineId.HasValue ? (object)componentDemandLineId.Value : DBNull.Value;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
            });
        }

        public DataTable ListNoTrackPolicies(string siteCode)
        {
            DataTable all = Table("MES.usp_FVN_ProductionPartTrackingPolicy_List", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@AsOfDate", SqlDbType.Date).Value = DateTime.Today;
            });
            DataTable result = all.Clone();
            DateTime today = DateTime.Today;
            foreach (DataRow r in all.Rows)
            {
                if (!string.Equals(Convert.ToString(r["TrackingMode"]), "NO_TRACK", StringComparison.OrdinalIgnoreCase)) continue;
                if (r["IsActive"] == DBNull.Value || !Convert.ToBoolean(r["IsActive"])) continue;
                if (Convert.ToDateTime(r["EffectiveFrom"]).Date > today) continue;
                if (r["EffectiveTo"] != DBNull.Value && Convert.ToDateTime(r["EffectiveTo"]).Date < today) continue;
                result.ImportRow(r);
            }
            return result;
        }

        /// <summary>Maker của LOT linh kiện dùng SupplierCode; danh sách lấy từ master IFS.FVN_Supplier.</summary>
        public DataTable ListMakers()
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("SELECT SupplierCode, SupplierName FROM IFS.FVN_Supplier ORDER BY SupplierCode;", cn))
            {
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public DataTable ListVoucherIdsByMaker(string siteCode, string makerCode)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT DISTINCT po.VoucherId
FROM MES.FVN_WhComponentVoucherPosting po
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = po.MaterialLotId
JOIN MES.FVN_WhComponentVoucher v ON v.VoucherId = po.VoucherId
WHERE v.SiteCode = @SiteCode AND ml.SupplierCode = @MakerCode;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@MakerCode", SqlDbType.NVarChar, 60).Value = makerCode;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public DataTable ListNoTrackRequirements(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            return Table("MES.usp_FVN_WhVoucher_ListNoTrackRequirements", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@FromDate", SqlDbType.Date).Value = fromDate.HasValue ? (object)fromDate.Value.Date : DBNull.Value;
                cmd.Parameters.Add("@ToDate", SqlDbType.Date).Value = toDate.HasValue ? (object)toDate.Value.Date : DBNull.Value;
            });
        }

        public DataTable CreateNoTrackProposal(string siteCode, long productionPlanLineId, string actorCode)
        {
            return Table("MES.usp_FVN_NoTrackProposal_Create", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
            });
        }

        public DataTable ListNoTrackProposals(string siteCode)
        {
            return Table("MES.usp_FVN_NoTrackProposal_ListPending",
                cmd => cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode);
        }

        public DataTable ListNoTrackTree(string siteCode, DateTime? fromDate, DateTime? toDate)
        {
            return Table("MES.usp_FVN_WhVoucher_ListNoTrackTree", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@FromDate", SqlDbType.Date).Value = fromDate.HasValue ? (object)fromDate.Value.Date : DBNull.Value;
                cmd.Parameters.Add("@ToDate", SqlDbType.Date).Value = toDate.HasValue ? (object)toDate.Value.Date : DBNull.Value;
            });
        }

        /// <summary>Thùng còn hàng tại PART (dùng lại thủ tục resolve của luồng cấp PART → WIP, migration 186).</summary>
        public DataTable ResolveIssueCarton(string siteCode, string qrPayload)
        {
            return Table("MES.usp_FVN_ComponentIssue_ResolveHandlingUnit", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.MaxLength).Value = PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.RequireSupportedLength(qrPayload, "MES.usp_FVN_ComponentIssue_ResolveHandlingUnit");
            });
        }

        /// <summary>Thùng còn hàng tại WIP (theo từng slot WIP) để trả về PART.</summary>
        public DataTable ResolveReturnCarton(string siteCode, string qrPayload)
        {
            return Table("MES.usp_FVN_WhVoucher_ResolveReturnCarton", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.MaxLength).Value = PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.RequireSupportedLength(qrPayload, "MES.usp_FVN_WhVoucher_ResolveReturnCarton");
            });
        }

        /// <summary>
        /// Ghi tồn ngay cho MỘT thùng. Với chứng từ NO_TRACK, thủ tục cấp cũ trả thêm một result set riêng:
        /// result set CUỐI CÙNG luôn là kết quả của usp_FVN_WhVoucher_PostCarton nên lấy bảng cuối.
        /// </summary>
        public DataTable PostCarton(long voucherLineId, string qrPayload, int fromSlotId, int toSlotId, decimal quantity, string actorCode, string idempotencyKey)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_WhVoucher_PostCarton", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 60;
                cmd.Parameters.Add("@VoucherLineId", SqlDbType.BigInt).Value = voucherLineId;
                cmd.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.MaxLength).Value = PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.RequireSupportedLength(qrPayload, "MES.usp_FVN_WhVoucher_PostCarton");
                cmd.Parameters.Add("@FromSlotId", SqlDbType.Int).Value = fromSlotId;
                cmd.Parameters.Add("@ToSlotId", SqlDbType.Int).Value = toSlotId;
                AddDecimal(cmd, "@Quantity", quantity);
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 170).Value = idempotencyKey;
                var set = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(set);
                if (set.Tables.Count == 0) return new DataTable();
                return set.Tables[set.Tables.Count - 1];
            }
        }

        public void SetLineNote(long voucherLineId, string shortageNote, string actorCode)
        {
            Table("MES.usp_FVN_WhVoucher_SetLineNote", cmd =>
            {
                cmd.Parameters.Add("@VoucherLineId", SqlDbType.BigInt).Value = voucherLineId;
                cmd.Parameters.Add("@ShortageNote", SqlDbType.NVarChar, 300).Value = shortageNote ?? string.Empty;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
            });
        }

        public void RemoveLine(long voucherLineId, string actorCode)
        {
            Table("MES.usp_FVN_WhVoucher_RemoveLine", cmd =>
            {
                cmd.Parameters.Add("@VoucherLineId", SqlDbType.BigInt).Value = voucherLineId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
            });
        }

        public DataTable List(string siteCode, string status, string voucherType, DateTime? fromDate, DateTime? toDate)
        {
            return Table("MES.usp_FVN_WhVoucher_List", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@Status", SqlDbType.VarChar, 12).Value = Opt(status);
                cmd.Parameters.Add("@VoucherType", SqlDbType.VarChar, 16).Value = Opt(voucherType);
                cmd.Parameters.Add("@FromDate", SqlDbType.Date).Value = fromDate.HasValue ? (object)fromDate.Value.Date : DBNull.Value;
                cmd.Parameters.Add("@ToDate", SqlDbType.Date).Value = toDate.HasValue ? (object)toDate.Value.Date : DBNull.Value;
            });
        }

        public DataTable GetLines(long voucherId)
        {
            return Table("MES.usp_FVN_WhVoucher_GetLines", cmd =>
                cmd.Parameters.Add("@VoucherId", SqlDbType.BigInt).Value = voucherId);
        }

        public DataTable GetPostings(long voucherId)
        {
            return Table("MES.usp_FVN_WhVoucher_GetPostings", cmd =>
                cmd.Parameters.Add("@VoucherId", SqlDbType.BigInt).Value = voucherId);
        }

        public DataSet GetPrint(long voucherId, string actorCode, bool markPrinted)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_WhVoucher_GetPrint", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 30;
                cmd.Parameters.Add("@VoucherId", SqlDbType.BigInt).Value = voucherId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actorCode;
                cmd.Parameters.Add("@MarkPrinted", SqlDbType.Bit).Value = markPrinted;
                var set = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(set);
                return set;
            }
        }

        public DataTable Reconcile(string siteCode, bool onlyMismatch)
        {
            return Table("MES.usp_FVN_WhVoucher_Reconcile", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@OnlyMismatch", SqlDbType.Bit).Value = onlyMismatch;
            });
        }

        /// <summary>Slot đang hoạt động của một khu vực (PART / WIP) có map Location MES; cùng điều kiện với GetWipSlots.</summary>
        public DataTable GetSlots(string siteCode, string areaCode)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(@"
SELECT s.SlotId,CONCAT(w.Name,N' / ',r.RackName,N' / Slot ',s.SlotNumber,N' / ',sm.LocationNo) AS SlotDisplay
FROM dbo.FVN_Slot s
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId AND sm.IsPrimary=1 AND sm.IsActive=1
JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=s.SiteCode AND ar.SlotId=s.SlotId AND ar.AreaCode=@AreaCode AND ar.IsActive=1
WHERE s.SiteCode=@SiteCode AND s.IsActive=1 ORDER BY w.Name,r.RackName,s.SlotNumber;", cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@AreaCode", SqlDbType.VarChar, 16).Value = areaCode;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        private static object Opt(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? (object)DBNull.Value : value.Trim();
        }

        private static void AddDecimal(SqlCommand cmd, string name, decimal? value)
        {
            var p = cmd.Parameters.Add(name, SqlDbType.Decimal);
            p.Precision = 19;
            p.Scale = 6;
            p.Value = value.HasValue ? (object)value.Value : DBNull.Value;
        }

        private DataTable Table(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 30;
                bind(cmd);
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }
    }
}
