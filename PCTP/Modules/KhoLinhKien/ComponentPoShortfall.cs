using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Framework.UiLayout;
using PCTP.Infrastructure.Security;
using PCTP.Modules.KhoLinhKien.UI;
using PCTP.Security;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// Xử lý PO đã phát hành mà nhà cung cấp không giao đủ / giao bù (migration 220):
    /// chốt thiếu theo dòng, cấp tem bù cho phần chưa có tem, thu hồi tem chưa nhận.
    /// </summary>
    public interface IComponentPoShortfallRepository
    {
        DataTable ListLines(long purchaseOrderId);
        DataTable ListLots(long purchaseOrderId);
        string GetSiteCodeOfLine(long purchaseOrderLineId);
        string GetSiteCodeOfLot(long componentLotId);
        DataTable ShortCloseLine(long purchaseOrderLineId, string actor, string reason, Guid correlationId);
        DataTable VoidLot(long componentLotId, string actor, string reason, Guid correlationId);
        DataTable ReissueRemaining(long purchaseOrderLineId, string actor, string reason, decimal? packQty,
            bool replaceUnreceived, bool reopenShortClosed, decimal extraQty, Guid correlationId);
    }

    public interface IComponentPoShortfallService
    {
        DataTable ListLines(long purchaseOrderId);
        DataTable ListLots(long purchaseOrderId);
        /// <summary>Chốt phần còn thiếu của một dòng (quyền APPROVE theo Site, lý do bắt buộc).</summary>
        DataTable ShortCloseLine(long purchaseOrderLineId, string reason);
        /// <summary>Thu hồi một tem/LOT chưa nhận (quyền CANCEL theo Site, lý do bắt buộc).</summary>
        DataTable VoidLot(long componentLotId, string reason);
        /// <summary>Cấp tem cho phần chưa có tem hoạt động phủ (quyền APPROVE theo Site, lý do bắt buộc). Trả về các tem mới.</summary>
        DataTable ReissueRemaining(long purchaseOrderLineId, string reason, decimal? packQty,
            bool replaceUnreceived, bool reopenShortClosed, decimal extraQty);
    }

    public sealed class ComponentPoShortfallRepository : IComponentPoShortfallRepository
    {
        private const string LineSql = @"
SELECT l.PurchaseOrderLineId, l.[LineNo], l.PartNo, l.PartDescription, l.UnitCode,
       l.OrderQty, l.ReceivedQty, l.ShortClosedQty,
       l.OrderQty - l.ReceivedQty - l.ShortClosedQty AS OutstandingQty,
       ISNULL(a.ActiveIssuedQty, 0) AS ActiveIssuedQty,
       ISNULL(a.OpenLots, 0) AS OpenLots,
       l.ShortCloseReason
FROM MES.FVN_ComponentPurchaseOrderLine l
OUTER APPLY (SELECT SUM(x.IssuedQty) AS ActiveIssuedQty,
                    SUM(CASE WHEN x.Status IN ('ISSUED','PARTIALLY_RECEIVED') THEN 1 ELSE 0 END) AS OpenLots
             FROM MES.FVN_ComponentLot x
             WHERE x.PurchaseOrderLineId = l.PurchaseOrderLineId AND x.Status <> 'CANCELLED') a
WHERE l.PurchaseOrderId = @PurchaseOrderId
ORDER BY l.[LineNo];";

        private const string LotSql = @"
SELECT c.ComponentLotId, c.PurchaseOrderLineId, l.[LineNo], c.PartNo, c.LotNo, c.TemNo,
       c.IssuedQty, c.ReceivedQty, c.IssuedQty - c.ReceivedQty AS DiffQty, c.Status AS LotStatus, c.OriginalIssuedQty,
       CONVERT(bit, CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
                                       WHERE p.LabelSubjectType = 'HU' AND p.LabelSubjectId = c.HandlingUnitId
                                         AND p.PrintStatus = 'PRINTED') THEN 1 ELSE 0 END) AS IsPrinted
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId = c.PurchaseOrderLineId
WHERE l.PurchaseOrderId = @PurchaseOrderId
ORDER BY l.[LineNo], c.ComponentLotId;";

        private readonly string _connectionString;

        public ComponentPoShortfallRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable ListLines(long purchaseOrderId)
        {
            return Fill(LineSql, c => c.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId);
        }

        public DataTable ListLots(long purchaseOrderId)
        {
            return Fill(LotSql, c => c.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId);
        }

        public string GetSiteCodeOfLine(long purchaseOrderLineId)
        {
            return Scalar("SELECT SiteCode FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId=@Id", purchaseOrderLineId);
        }

        public string GetSiteCodeOfLot(long componentLotId)
        {
            return Scalar("SELECT SiteCode FROM MES.FVN_ComponentLot WHERE ComponentLotId=@Id", componentLotId);
        }

        public DataTable ShortCloseLine(long purchaseOrderLineId, string actor, string reason, Guid correlationId)
        {
            return Exec("MES.usp_FVN_ComponentPoLine_ShortClose", c =>
            {
                c.Parameters.Add("@PurchaseOrderLineId", SqlDbType.BigInt).Value = purchaseOrderLineId;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                c.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value = reason;
                c.Parameters.Add("@CorrelationId", SqlDbType.UniqueIdentifier).Value = correlationId;
            });
        }

        public DataTable VoidLot(long componentLotId, string actor, string reason, Guid correlationId)
        {
            return Exec("MES.usp_FVN_ComponentLot_Void", c =>
            {
                c.Parameters.Add("@ComponentLotId", SqlDbType.BigInt).Value = componentLotId;
                c.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                c.Parameters.Add("@Reason", SqlDbType.NVarChar, 300).Value = reason;
                c.Parameters.Add("@CorrelationId", SqlDbType.UniqueIdentifier).Value = correlationId;
            });
        }

        public DataTable ReissueRemaining(long purchaseOrderLineId, string actor, string reason, decimal? packQty,
            bool replaceUnreceived, bool reopenShortClosed, decimal extraQty, Guid correlationId)
        {
            if (replaceUnreceived || reopenShortClosed || extraQty > 0 || packQty.HasValue)
                throw new InvalidOperationException(
                    "Thủ tục legacy ReissueRemaining đã bị loại bỏ ở migration 383. " +
                    "Để cấp tem bù theo chuẩn FVN v3, hãy thu hồi tem chưa nhận (nếu cần), cập nhật PackSpec/SL dòng PO, rồi dùng PlanLabels + IssueLabels.");

            long poId = 0;
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("SELECT PurchaseOrderId FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId=@Id", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = purchaseOrderLineId;
                cn.Open();
                object value = cmd.ExecuteScalar();
                if (value == null || value == DBNull.Value)
                    throw new InvalidOperationException("Không tìm thấy dòng PO " + purchaseOrderLineId + ".");
                poId = Convert.ToInt64(value);
            }

            System.Collections.Generic.IList<PCTP.Shared.Labels.FvnIssuedLabel> issuedLabels;
            return ComponentPoLabelIssueService.IssueAll(poId, null, out issuedLabels);
        }

        private string Scalar(string sql, long id)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = id;
                cn.Open();
                object value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value);
            }
        }

        private DataTable Exec(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                bind(cmd);
                var set = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(set);
                return set.Tables.Count == 0 ? new DataTable() : set.Tables[set.Tables.Count - 1];
            }
        }

        private DataTable Fill(string sql, Action<SqlCommand> bind)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                bind(cmd);
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }
    }

    public sealed class ComponentPoShortfallService : IComponentPoShortfallService
    {
        private const string Function = ComponentPoStatus.Function;
        private readonly IComponentPoShortfallRepository _repository;
        private readonly IComponentPurchaseOrderRepository _orders;

        public ComponentPoShortfallService(IComponentPoShortfallRepository repository, IComponentPurchaseOrderRepository orders)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
            _orders = orders ?? throw new ArgumentNullException(nameof(orders));
        }

        public DataTable ListLines(long purchaseOrderId)
        {
            DemandOrderScope(purchaseOrderId, "VIEW");
            return _repository.ListLines(purchaseOrderId);
        }

        public DataTable ListLots(long purchaseOrderId)
        {
            DemandOrderScope(purchaseOrderId, "VIEW");
            return _repository.ListLots(purchaseOrderId);
        }

        public DataTable ShortCloseLine(long purchaseOrderLineId, string reason)
        {
            string actor = AuthorizationGuard.ActorCode;
            RequireId(purchaseOrderLineId, "dòng PO");
            string clean = ComponentPoShortfallRules.RequireReason(reason, "chốt thiếu");
            DemandLineScope(purchaseOrderLineId, "APPROVE");
            return _repository.ShortCloseLine(purchaseOrderLineId, actor, clean, Guid.NewGuid());
        }

        public DataTable VoidLot(long componentLotId, string reason)
        {
            string actor = AuthorizationGuard.ActorCode;
            RequireId(componentLotId, "tem/LOT");
            string clean = ComponentPoShortfallRules.RequireReason(reason, "thu hồi tem");
            if (clean.Length > 300) clean = clean.Substring(0, 300);
            string site = _repository.GetSiteCodeOfLot(componentLotId);
            if (string.IsNullOrWhiteSpace(site))
                throw new UnauthorizedAccessException("Không xác định được Site của tem/LOT.");
            AuthorizationGuard.DemandActionAndScope(Function, "CANCEL", "SITE", site, site);
            return _repository.VoidLot(componentLotId, actor, clean, Guid.NewGuid());
        }

        public DataTable ReissueRemaining(long purchaseOrderLineId, string reason, decimal? packQty,
            bool replaceUnreceived, bool reopenShortClosed, decimal extraQty)
        {
            string actor = AuthorizationGuard.ActorCode;
            RequireId(purchaseOrderLineId, "dòng PO");
            string clean = ComponentPoShortfallRules.RequireReason(reason, "cấp tem bù");
            if (packQty.HasValue && packQty.Value <= 0) throw new ArgumentException("SL / thùng phải lớn hơn 0.");
            if (extraQty < 0) throw new ArgumentException("Số lượng nhận thêm không được âm.");
            DemandLineScope(purchaseOrderLineId, "APPROVE");
            return _repository.ReissueRemaining(purchaseOrderLineId, actor, clean, packQty,
                replaceUnreceived, reopenShortClosed, extraQty, Guid.NewGuid());
        }

        private static void RequireId(long id, string what)
        {
            if (id <= 0) throw new ArgumentException("Không xác định được " + what + ".");
        }

        private void DemandOrderScope(long purchaseOrderId, string actionCode)
        {
            RequireId(purchaseOrderId, "yêu cầu mua hàng");
            string site = _orders.GetSiteCode(purchaseOrderId);
            if (string.IsNullOrWhiteSpace(site))
                throw new UnauthorizedAccessException("Không xác định được Site của yêu cầu mua hàng.");
            AuthorizationGuard.DemandActionAndScope(Function, actionCode, "SITE", site, site);
        }

        private void DemandLineScope(long purchaseOrderLineId, string actionCode)
        {
            string site = _repository.GetSiteCodeOfLine(purchaseOrderLineId);
            if (string.IsNullOrWhiteSpace(site))
                throw new UnauthorizedAccessException("Không xác định được Site của dòng PO.");
            AuthorizationGuard.DemandActionAndScope(Function, actionCode, "SITE", site, site);
        }
    }

    /// <summary>Nút "Xử lý thiếu hàng…" trên màn hình Phiếu đặt hàng linh kiện: mở hộp thoại theo PO đang chọn.</summary>
    public static class ComponentPoShortfallAction
    {
        public static UiScreenAction Create()
        {
            return new UiScreenAction("Xử lý thiếu hàng…", 140, "PurchaseOrderId",
                () =>
                {
                    var session = UserSession.Current;
                    return session != null && session.HasPermission(ComponentPoStatus.Function, "APPROVE");
                },
                row =>
                {
                    int code;
                    return row != null && row.HasRow
                        && ComponentPoStatus.TryFromName(row.GetText("Status"), out code)
                        && ComponentPoShortfallRules.CanReissue(code);
                },
                (owner, site, row) =>
                {
                    if (row == null || !row.HasRow) throw new InvalidOperationException("Chưa chọn phiếu đặt hàng nào.");
                    object idValue = row.GetValue("PurchaseOrderId");
                    if (idValue == null) throw new InvalidOperationException("Không đọc được Id của phiếu đặt hàng.");
                    long id = Convert.ToInt64(idValue);
                    string poNo = row.GetText("PurchaseOrderNo") ?? id.ToString();
                    var service = new ComponentPoShortfallService(new ComponentPoShortfallRepository(), new ComponentPurchaseOrderRepository());
                    bool changed;
                    using (var form = new FormComponentPoShortfall(service, id, poNo))
                    {
                        form.ShowDialog(owner);
                        changed = form.Changed;
                    }
                    // null = không tải lại lưới PO khi chưa thay đổi gì.
                    return changed ? "PO " + poNo + ": đã xử lý thiếu hàng. Bấm \"In tem\" để in tem mới (nếu có)." : null;
                });
        }
    }
}
