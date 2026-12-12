using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Giao bù linh kiện từ NCC (migration 228/229). Hàng lỗi đã xuất trả NCC bằng RETURN_SUPPLIER (192);
    /// hàng NCC giao bù nhập kho qua phiếu nhập PO hiện có (RECEIPT). Service này chỉ đăng ký lô nhập vào đợt giao bù
    /// và phân bổ vào dòng lỗi, KHÔNG ghi tồn kho.
    /// </summary>
    public interface IComponentSupplierReplacementService
    {
        /// <summary>Dòng hàng lỗi đã trả NCC kèm số còn nợ. openOnly=true: chỉ dòng còn nợ.</summary>
        DataTable ListDebt(string siteCode, string supplierCode, bool openOnly);
        /// <summary>Giao dịch nhập RECEIPT của NCC chưa đăng ký đợt giao bù và có PartNo còn nợ.</summary>
        DataTable ListCandidateReceipts(string siteCode, string supplierCode, DateTime? sinceLocal);
        /// <summary>Bảng 0 = đợt, bảng 1 = dòng nhập (kèm chờ phân bổ), bảng 2 = các dòng phân bổ.</summary>
        DataSet GetBatch(string siteCode, string supplierCode, string deliveryNoteNo);
        DataTable RegisterReceipt(string siteCode, string supplierCode, string deliveryNoteNo, long receiptTransactionId, string note);
        DataTable AllocateFifo(string siteCode, long batchId);
        DataTable Allocate(string siteCode, long batchReceiptId, long ngReturnLineId, decimal quantity);
        DataTable Void(string siteCode, long allocationId, string reason);
    }

    public sealed class ComponentSupplierReplacementService : IComponentSupplierReplacementService
    {
        // Actions: VIEW = xem, CREATE = đăng ký nhập vào đợt, CONFIRM = phân bổ, APPROVE = hủy phân bổ.
        private const string Function = "MES.COMPONENT_SUPPLIER_REPLACEMENT";
        private readonly string _cs;

        public ComponentSupplierReplacementService(string connectionString = null)
        {
            _cs = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable ListDebt(string siteCode, string supplierCode, bool openOnly)
        {
            siteCode = Site(siteCode);
            DemandRead(siteCode);
            return Run("MES.usp_FVN_ComponentSupplierReplacement_ListDebt", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@SupplierCode", SqlDbType.NVarChar, 60).Value = Nullable(supplierCode);
                c.Parameters.Add("@OpenOnly", SqlDbType.Bit).Value = openOnly;
            });
        }

        public DataTable ListCandidateReceipts(string siteCode, string supplierCode, DateTime? sinceLocal)
        {
            siteCode = Site(siteCode);
            DemandRead(siteCode);
            return Run("MES.usp_FVN_ComponentSupplierReplacement_ListCandidateReceipts", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@SupplierCode", SqlDbType.NVarChar, 60).Value = Required(supplierCode, "Mã NCC");
                c.Parameters.Add("@SinceUtc", SqlDbType.DateTime2).Value = sinceLocal.HasValue ? (object)sinceLocal.Value.ToUniversalTime() : DBNull.Value;
            });
        }

        public DataSet GetBatch(string siteCode, string supplierCode, string deliveryNoteNo)
        {
            siteCode = Site(siteCode);
            DemandRead(siteCode);
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentSupplierReplacement_GetBatch", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 30 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@SupplierCode", SqlDbType.NVarChar, 60).Value = Required(supplierCode, "Mã NCC");
                cmd.Parameters.Add("@DeliveryNoteNo", SqlDbType.NVarChar, 60).Value = Required(deliveryNoteNo, "Số phiếu giao hàng NCC");
                var ds = new DataSet();
                using (var a = new SqlDataAdapter(cmd)) a.Fill(ds);
                return ds;
            }
        }

        public DataTable RegisterReceipt(string siteCode, string supplierCode, string deliveryNoteNo, long receiptTransactionId, string note)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", siteCode, siteCode);
            if (receiptTransactionId <= 0) throw new ArgumentException("Chưa chọn giao dịch nhập kho.");
            return Run("MES.usp_FVN_ComponentSupplierReplacement_RegisterReceipt", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@SupplierCode", SqlDbType.NVarChar, 60).Value = Required(supplierCode, "Mã NCC");
                c.Parameters.Add("@DeliveryNoteNo", SqlDbType.NVarChar, 60).Value = Required(deliveryNoteNo, "Số phiếu giao hàng NCC");
                c.Parameters.Add("@ReceiptTransactionId", SqlDbType.BigInt).Value = receiptTransactionId;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@Note", SqlDbType.NVarChar, 400).Value = Nullable(note);
            });
        }

        public DataTable AllocateFifo(string siteCode, long batchId)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CONFIRM", "SITE", siteCode, siteCode);
            if (batchId <= 0) throw new ArgumentException("Chưa có đợt giao bù.");
            return Run("MES.usp_FVN_ComponentSupplierReplacement_AllocateFifo", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@BatchId", SqlDbType.BigInt).Value = batchId;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
            });
        }

        public DataTable Allocate(string siteCode, long batchReceiptId, long ngReturnLineId, decimal quantity)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "CONFIRM", "SITE", siteCode, siteCode);
            if (batchReceiptId <= 0 || ngReturnLineId <= 0) throw new ArgumentException("Chọn một dòng nhập và một dòng lỗi để phân bổ.");
            if (quantity <= 0) throw new ArgumentException("Số lượng phải lớn hơn 0.");
            return Run("MES.usp_FVN_ComponentSupplierReplacement_Allocate", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@BatchReceiptId", SqlDbType.BigInt).Value = batchReceiptId;
                c.Parameters.Add("@NgReturnLineId", SqlDbType.BigInt).Value = ngReturnLineId;
                var q = c.Parameters.Add("@Quantity", SqlDbType.Decimal); q.Precision = 19; q.Scale = 6; q.Value = quantity;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
            });
        }

        public DataTable Void(string siteCode, long allocationId, string reason)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(Function, "APPROVE", "SITE", siteCode, siteCode);
            if (allocationId <= 0) throw new ArgumentException("Chưa chọn dòng phân bổ.");
            return Run("MES.usp_FVN_ComponentSupplierReplacement_Void", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@AllocationId", SqlDbType.BigInt).Value = allocationId;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = Required(reason, "Lý do hủy phân bổ");
            });
        }

        private static void DemandRead(string siteCode)
        {
            var u = UserSession.Current;
            bool can = u != null && (u.HasPermission(Function, "VIEW") || u.HasPermission(Function, "CREATE")
                || u.HasPermission(Function, "CONFIRM") || u.HasPermission(Function, "APPROVE"));
            if (!can) throw new UnauthorizedAccessException("Cần quyền xem MES.COMPONENT_SUPPLIER_REPLACEMENT.");
            AuthorizationGuard.DemandScope(Function, "SITE", siteCode, siteCode);
        }

        private DataTable Run(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 30 })
            {
                bind(cmd);
                var table = new DataTable();
                using (var a = new SqlDataAdapter(cmd)) a.Fill(table);
                return table;
            }
        }

        private static object Nullable(string s) { return string.IsNullOrWhiteSpace(s) ? (object)DBNull.Value : s.Trim(); }
        private static string Required(string s, string label)
        {
            if (string.IsNullOrWhiteSpace(s)) throw new ArgumentException(label + " là bắt buộc.");
            return s.Trim();
        }
        private static string Actor()
        {
            string a = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(a)) throw new ArgumentException("Thiếu người thao tác.");
            return a.Trim();
        }
        private static string Site(string siteCode) { return Required(siteCode, "SiteCode"); }
    }
}
