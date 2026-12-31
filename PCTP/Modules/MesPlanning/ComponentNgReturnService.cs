using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Linh kiện NG trong khung "Xử lý hàng lỗi" (NguonXuLyBatThuong.LinhKienNG).
    /// Tồn kho đi qua MES canonical (migration 192), KHÔNG qua SlotLot/StockTP/GiaoBuNGService.
    /// </summary>
    public interface IComponentNgReturnService
    {
        DataTable Open(string siteCode, string defectTicketNo, long? productionPlanLineId, string reason);
        /// <summary>Mở hồ sơ NG gắn lệnh / LOT sản xuất (migration 193).</summary>
        DataTable Open(string siteCode, string defectTicketNo, long? productionPlanLineId, long? productionOrderId, long? productionLotId, string reason);
        /// <summary>Phiếu NG theo dòng kế hoạch / lệnh (badge node NG + danh sách trong console). openOnly=true: chỉ phiếu chưa xong.</summary>
        DataTable ListByContext(string siteCode, long? productionPlanLineId, long? productionOrderId, bool openOnly);
        /// <summary>Tự đóng yêu cầu giao bù khi mọi thùng cấp bù đã hết WIP; trả số yêu cầu đã đóng. Không ném lỗi nghiệp vụ ra UI.</summary>
        int AutoCloseDepletedReplacements(string siteCode);
        /// <summary>NG còn ở WIP → quarantine tại PART. Quyền riêng MES.COMPONENT_NG_RECEIVE.</summary>
        DataTable ReceiveWip(string siteCode, long ngReturnId, string handlingUnitQr, decimal quantity, int fromSlotId, int quarantineSlotId, string idempotencyKey);
        /// <summary>NG đã tiêu hao vào sản phẩm: scrap có truy vết genealogy, không trả về PART.</summary>
        DataTable ScrapConsumed(string siteCode, long ngReturnId, long consumeEventId, decimal quantity, string reason, string idempotencyKey);
        /// <summary>Tra thùng theo QR FVN v3 hoặc mã tem: bảng 0 = thùng, bảng 1 = slot WIP đã nhận (mới nhất trước).</summary>
        DataSet ResolveCarton(string siteCode, string qrOrContainerCode);
        DataTable LookupSlots(string siteCode, string areaCode, string partNo);
        DataTable LookupConsumeEvents(string siteCode, long ngReturnId);
        /// <summary>Bảng 0 = yêu cầu giao bù đang mở, bảng 1 = số lượng còn thiếu theo linh kiện.</summary>
        DataSet LookupReplacements(string siteCode);
        /// <summary>Xử lý hàng quarantine: RETURN_SUPPLIER / SCRAP / RELEASE.</summary>
        DataTable Dispose(string siteCode, long ngReturnLineId, string disposition, int? releaseToSlotId, string reason, string idempotencyKey);
        /// <summary>Tạo ComponentRequest giao bù RIÊNG (RequestType=REPLACEMENT), không tính vào net nhu cầu BOM.</summary>
        DataTable CreateReplacement(string siteCode, long ngReturnId, DateTime? neededAtLocal, string note);
        DataTable IssueReplacement(string siteCode, long componentRequestId, string handlingUnitQr, int fromSlotId, int toSlotId, decimal quantity, string idempotencyKey);
        void CloseReplacement(string siteCode, long componentRequestId);
        /// <summary>Header + dòng NG theo mã phiếu xử lý bất thường; bảng 0 = header (kèm trạng thái yêu cầu giao bù), bảng 1 = dòng.</summary>
        DataSet Get(string siteCode, string defectTicketNo);
    }

    public sealed class ComponentNgReturnService : IComponentNgReturnService
    {
        private const string ReceiveFunction = "MES.COMPONENT_NG_RECEIVE"; // quyền riêng: tiếp nhận/quarantine/xử lý NG tại PART
        private const string DemandFunction = "MES.COMPONENT_DEMAND";      // tạo yêu cầu giao bù (cùng cửa với yêu cầu linh kiện)
        private const string IssueFunction = "MES.COMPONENT_ISSUE";        // kho PART cấp bù (cùng cửa với cấp PART → WIP)
        private readonly string _cs;

        public ComponentNgReturnService(string connectionString = null)
        {
            _cs = connectionString ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable Open(string siteCode, string defectTicketNo, long? productionPlanLineId, string reason)
        {
            return Open(siteCode, defectTicketNo, productionPlanLineId, null, null, reason);
        }

        public DataTable Open(string siteCode, string defectTicketNo, long? productionPlanLineId, long? productionOrderId, long? productionLotId, string reason)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(ReceiveFunction, "CREATE", "SITE", siteCode, siteCode);
            return Run("MES.usp_FVN_ComponentNgReturn_Open", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@DefectTicketNo", SqlDbType.NVarChar, 60).Value = Nullable(defectTicketNo); // null => SP tự sinh mã
                c.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId.HasValue ? (object)productionPlanLineId.Value : DBNull.Value;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = Nullable(reason);
                c.Parameters.Add("@ProductionOrderId", SqlDbType.BigInt).Value = productionOrderId.HasValue && productionOrderId.Value > 0 ? (object)productionOrderId.Value : DBNull.Value;
                c.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId.HasValue && productionLotId.Value > 0 ? (object)productionLotId.Value : DBNull.Value;
            });
        }

        public DataTable ListByContext(string siteCode, long? productionPlanLineId, long? productionOrderId, bool openOnly)
        {
            siteCode = Site(siteCode);
            if (!CanReadNg() && !CanReadDemand())
                throw new UnauthorizedAccessException("Cần quyền xem MES.COMPONENT_NG_RECEIVE hoặc MES.COMPONENT_DEMAND.");
            AuthorizationGuard.DemandScope(CanReadNg() ? ReceiveFunction : DemandFunction, "SITE", siteCode, siteCode);
            return Run("MES.usp_FVN_ComponentNgReturn_ListByContext", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@ProductionPlanLineId", SqlDbType.BigInt).Value = productionPlanLineId.HasValue && productionPlanLineId.Value > 0 ? (object)productionPlanLineId.Value : DBNull.Value;
                c.Parameters.Add("@ProductionOrderId", SqlDbType.BigInt).Value = productionOrderId.HasValue && productionOrderId.Value > 0 ? (object)productionOrderId.Value : DBNull.Value;
                c.Parameters.Add("@OpenOnly", SqlDbType.Bit).Value = openOnly;
            });
        }

        public int AutoCloseDepletedReplacements(string siteCode)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(DemandFunction, "CREATE", "SITE", siteCode, siteCode);
            DataTable t = Run("MES.usp_FVN_ComponentReplacement_AutoCloseDepleted", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
            });
            return t.Rows.Count > 0 && t.Rows[0][0] != DBNull.Value ? Convert.ToInt32(t.Rows[0][0]) : 0;
        }

        public DataTable ReceiveWip(string siteCode, long ngReturnId, string handlingUnitQr, decimal quantity, int fromSlotId, int quarantineSlotId, string idempotencyKey)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(ReceiveFunction, "CONFIRM", "SITE", siteCode, siteCode);
            Positive(quantity);
            return Run("MES.usp_FVN_ComponentNgReturn_ReceiveWip", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@NgReturnId", SqlDbType.BigInt).Value = ngReturnId;
                c.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.MaxLength).Value = PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.RequireSupportedLength(Required(handlingUnitQr, "QR thùng"), "MES.usp_FVN_ComponentNgReturn_ReceiveWip");
                Qty(c, "@Quantity", quantity);
                c.Parameters.Add("@FromSlotId", SqlDbType.Int).Value = fromSlotId;
                c.Parameters.Add("@QuarantineSlotId", SqlDbType.Int).Value = quarantineSlotId;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 160).Value = Required(idempotencyKey, "IdempotencyKey");
            });
        }

        public DataTable ScrapConsumed(string siteCode, long ngReturnId, long consumeEventId, decimal quantity, string reason, string idempotencyKey)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(ReceiveFunction, "CONFIRM", "SITE", siteCode, siteCode);
            Positive(quantity);
            return Run("MES.usp_FVN_ComponentNgReturn_ScrapConsumed", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@NgReturnId", SqlDbType.BigInt).Value = ngReturnId;
                c.Parameters.Add("@ConsumeEventId", SqlDbType.BigInt).Value = consumeEventId;
                Qty(c, "@Quantity", quantity);
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = Required(reason, "Lý do");
                c.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 160).Value = Required(idempotencyKey, "IdempotencyKey");
            });
        }

        public DataTable Dispose(string siteCode, long ngReturnLineId, string disposition, int? releaseToSlotId, string reason, string idempotencyKey)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(ReceiveFunction, "APPROVE", "SITE", siteCode, siteCode);
            if (disposition == "RELEASE" && !releaseToSlotId.HasValue) throw new ArgumentException("Nhả dùng lại cần chọn slot PART nhận hàng.");
            return Run("MES.usp_FVN_ComponentNgReturn_Dispose", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@NgReturnLineId", SqlDbType.BigInt).Value = ngReturnLineId;
                c.Parameters.Add("@Disposition", SqlDbType.VarChar, 16).Value = Required(disposition, "Hướng xử lý");
                c.Parameters.Add("@ReleaseToSlotId", SqlDbType.Int).Value = releaseToSlotId.HasValue ? (object)releaseToSlotId.Value : DBNull.Value;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = Required(reason, "Lý do");
                c.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 160).Value = Required(idempotencyKey, "IdempotencyKey");
            });
        }

        public DataTable CreateReplacement(string siteCode, long ngReturnId, DateTime? neededAtLocal, string note)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(DemandFunction, "CREATE", "SITE", siteCode, siteCode);
            return Run("MES.usp_FVN_ComponentReplacement_Create", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@NgReturnId", SqlDbType.BigInt).Value = ngReturnId;
                c.Parameters.Add("@RequestedBy", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@NeededAtUtc", SqlDbType.DateTime2).Value = neededAtLocal.HasValue ? (object)neededAtLocal.Value.ToUniversalTime() : DBNull.Value;
                c.Parameters.Add("@Note", SqlDbType.NVarChar, 500).Value = Nullable(note);
            });
        }

        public DataTable IssueReplacement(string siteCode, long componentRequestId, string handlingUnitQr, int fromSlotId, int toSlotId, decimal quantity, string idempotencyKey)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(IssueFunction, "CONFIRM", "SITE", siteCode, siteCode);
            Positive(quantity);
            return Run("MES.usp_FVN_ComponentReplacement_IssueHandlingUnit", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@ComponentRequestId", SqlDbType.BigInt).Value = componentRequestId;
                c.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.MaxLength).Value = PCTP.Shared.Labels.LegacySqlHuQrParameterGuard.RequireSupportedLength(Required(handlingUnitQr, "QR thùng"), "MES.usp_FVN_ComponentReplacement_IssueHandlingUnit");
                c.Parameters.Add("@FromSlotId", SqlDbType.Int).Value = fromSlotId;
                c.Parameters.Add("@ToSlotId", SqlDbType.Int).Value = toSlotId;
                Qty(c, "@Quantity", quantity);
                c.Parameters.Add("@IssuedBy", SqlDbType.NVarChar, 100).Value = Actor();
                c.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 160).Value = Required(idempotencyKey, "IdempotencyKey");
            });
        }

        public void CloseReplacement(string siteCode, long componentRequestId)
        {
            siteCode = Site(siteCode);
            AuthorizationGuard.DemandActionAndScope(DemandFunction, "CREATE", "SITE", siteCode, siteCode);
            Run("MES.usp_FVN_ComponentReplacement_Close", c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                c.Parameters.Add("@ComponentRequestId", SqlDbType.BigInt).Value = componentRequestId;
                c.Parameters.Add("@ClosedBy", SqlDbType.NVarChar, 100).Value = Actor();
            });
        }

        public DataSet Get(string siteCode, string defectTicketNo)
        {
            siteCode = Site(siteCode);
            bool canReadNg = CanReadNg();
            bool canReadDemand = CanReadDemand();
            if (!canReadNg && !canReadDemand)
                throw new UnauthorizedAccessException("Cần quyền xem MES.COMPONENT_NG_RECEIVE hoặc MES.COMPONENT_DEMAND.");
            AuthorizationGuard.DemandScope(canReadNg ? ReceiveFunction : DemandFunction, "SITE", siteCode, siteCode);
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentNgReturn_Get", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 30 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@DefectTicketNo", SqlDbType.NVarChar, 60).Value = Required(defectTicketNo, "Mã phiếu xử lý bất thường");
                var ds = new DataSet();
                using (var a = new SqlDataAdapter(cmd)) a.Fill(ds);
                return ds;
            }
        }

        public DataSet ResolveCarton(string siteCode, string qrOrContainerCode)
        {
            return Lookup(siteCode, "MES.usp_FVN_ComponentNgReturn_ResolveCarton", c =>
                c.Parameters.Add("@Code", SqlDbType.NVarChar, 850).Value = Required(qrOrContainerCode, "QR / mã tem"));
        }

        public DataTable LookupSlots(string siteCode, string areaCode, string partNo)
        {
            return Lookup(siteCode, "MES.usp_FVN_ComponentNgReturn_SlotLookup", c =>
            {
                c.Parameters.Add("@AreaCode", SqlDbType.VarChar, 30).Value = areaCode;
                c.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = Nullable(partNo);
            }).Tables[0];
        }

        public DataTable LookupConsumeEvents(string siteCode, long ngReturnId)
        {
            return Lookup(siteCode, "MES.usp_FVN_ComponentNgReturn_ConsumeLookup", c =>
                c.Parameters.Add("@NgReturnId", SqlDbType.BigInt).Value = ngReturnId).Tables[0];
        }

        public DataSet LookupReplacements(string siteCode)
        {
            return Lookup(siteCode, "MES.usp_FVN_ComponentReplacement_Lookup", c => { });
        }

        /// <summary>Đọc lookup: người có quyền NG, Demand hoặc Issue (kho PART) đều được, trong phạm vi Site.</summary>
        private DataSet Lookup(string siteCode, string procedure, Action<SqlCommand> bind)
        {
            siteCode = Site(siteCode);
            bool issue = UserSession.Current != null && UserSession.Current.HasPermission(IssueFunction, "CONFIRM");
            if (!CanReadNg() && !CanReadDemand() && !issue)
                throw new UnauthorizedAccessException("Không có quyền tra cứu dữ liệu NG linh kiện.");
            AuthorizationGuard.DemandScope(CanReadNg() ? ReceiveFunction : CanReadDemand() ? DemandFunction : IssueFunction, "SITE", siteCode, siteCode);
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 30 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                bind(cmd);
                var ds = new DataSet();
                using (var a = new SqlDataAdapter(cmd)) a.Fill(ds);
                return ds;
            }
        }

        private static bool CanReadNg()
        {
            return UserSession.Current != null && (UserSession.Current.HasPermission(ReceiveFunction, "VIEW") ||
                UserSession.Current.HasPermission(ReceiveFunction, "CREATE") || UserSession.Current.HasPermission(ReceiveFunction, "CONFIRM") ||
                UserSession.Current.HasPermission(ReceiveFunction, "APPROVE"));
        }

        private static bool CanReadDemand()
        {
            return UserSession.Current != null && (UserSession.Current.HasPermission(DemandFunction, "VIEW") ||
                UserSession.Current.HasPermission(DemandFunction, "CREATE"));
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

        private static void Qty(SqlCommand c, string name, decimal v)
        {
            var p = c.Parameters.Add(name, SqlDbType.Decimal); p.Precision = 19; p.Scale = 6; p.Value = v;
        }
        private static void Positive(decimal q) { if (q <= 0) throw new ArgumentException("Số lượng phải lớn hơn 0."); }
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
