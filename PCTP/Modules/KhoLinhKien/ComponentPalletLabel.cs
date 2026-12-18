using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Printing;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.Framework.UiLayout;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.Labels;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// Tem palet: gom các tem nhỏ của một dòng PO theo SL / palet (MaxCloseQty của quy cách đóng gói).
    /// QR palet = "FVN2|&lt;PalletNo&gt;"; quét ở màn hình nhận hàng sẽ nhận toàn bộ tem nhỏ còn lại của palet.
    /// </summary>
    public static class ComponentPalletQr
    {
        public static string Prefix { get { return PCTP.Shared.QrKindRegistry.CanonicalPrefix(PCTP.Shared.QrKind.PalletOrProcess); } }

        public static bool IsPalletPayload(string payload)
        {
            return PCTP.Shared.QrKindRegistry.TryParsePalletNo(payload, out _);
        }
    }

    public interface IComponentPalletRepository
    {
        DataTable GetPallets(long purchaseOrderId, bool onlyUnprinted, string actor);
        /// <summary>Trả số tem palet thật sự được ghi (INITIAL_PRINT đã có người ghi trước đó thì không tính lại).</summary>
        int LogPrinted(long purchaseOrderId, string actionCode, string reason, string actor, IReadOnlyList<long> palletIds, Guid? claimToken = null);
        ComponentLabelClaim Reserve(long purchaseOrderId, IReadOnlyList<long> palletIds, string actor);
        void Release(Guid claimToken);
        /// <summary>Các tem nhỏ của một QR palet (cột ComponentLotId, LotNo, LotQrPayload, IssuedQty, ReceivedQty, Status, PalletNo).</summary>
        DataTable GetPalletLots(string siteCode, string palletQr);
    }

    public sealed class ComponentPalletRepository : IComponentPalletRepository
    {
        private readonly string _connectionString;

        public ComponentPalletRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetPallets(long purchaseOrderId, bool onlyUnprinted, string actor)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_PalletData", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@OnlyUnprinted", SqlDbType.Bit).Value = onlyUnprinted;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }

        public ComponentLabelClaim Reserve(long purchaseOrderId, IReadOnlyList<long> palletIds, string actor)
        {
            return ComponentLabelClaimSql.Reserve(_connectionString, purchaseOrderId, ComponentLabelClaim.Pallet, palletIds, actor);
        }

        public void Release(Guid claimToken)
        {
            ComponentLabelClaimSql.Release(_connectionString, claimToken);
        }

        public int LogPrinted(long purchaseOrderId, string actionCode, string reason, string actor, IReadOnlyList<long> palletIds, Guid? claimToken = null)
        {
            var json = new StringBuilder("[");
            for (int i = 0; i < palletIds.Count; i++)
            {
                if (i > 0) json.Append(',');
                json.Append(palletIds[i].ToString(CultureInfo.InvariantCulture));
            }
            json.Append(']');
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_PalletLabelLog", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@ActionCode", SqlDbType.VarChar, 20).Value = actionCode;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 300).Value =
                    string.IsNullOrWhiteSpace(reason) ? (object)DBNull.Value : reason;
                cmd.Parameters.Add("@RequestedBy", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@PalletIdsJson", SqlDbType.NVarChar, -1).Value = json.ToString();
                if (claimToken.HasValue) cmd.Parameters.Add("@ClaimToken", SqlDbType.UniqueIdentifier).Value = claimToken.Value;
                cn.Open();
                object logged = cmd.ExecuteScalar();   // LoggedPallets (063)
                return logged == null || logged == DBNull.Value ? palletIds.Count : Convert.ToInt32(logged, CultureInfo.InvariantCulture);
            }
        }

        public DataTable GetPalletLots(string siteCode, string palletQr)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPallet_Lots", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 500).Value = palletQr;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }
    }

    public sealed class ComponentPalletLabelService
    {
        private const string Function = ComponentPoStatus.Function;
        private readonly IComponentPalletRepository _repository;

        public ComponentPalletLabelService(IComponentPalletRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        /// <summary>Cần quyền CONFIRM theo Site của PO (như in tem nhỏ). Lần đầu gọi sẽ tạo palet cho các tem chưa có palet.</summary>
        public DataTable GetPallets(long purchaseOrderId, bool reprint)
        {
            Demand(purchaseOrderId);
            return _repository.GetPallets(purchaseOrderId, !reprint, AuthorizationGuard.ActorCode);
        }

        public int LogPrinted(long purchaseOrderId, bool reprint, string reason, IReadOnlyList<long> palletIds, Guid? claimToken = null)
        {
            Demand(purchaseOrderId);
            if (reprint && string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("Bắt buộc nhập lý do in lại.");
            return _repository.LogPrinted(purchaseOrderId, reprint ? "REPRINT" : "INITIAL_PRINT", reason, AuthorizationGuard.ActorCode, palletIds, claimToken);
        }

        public ComponentLabelClaim Reserve(long purchaseOrderId, IReadOnlyList<long> palletIds)
        {
            Demand(purchaseOrderId);
            return _repository.Reserve(purchaseOrderId, palletIds, AuthorizationGuard.ActorCode);
        }

        public void Release(long purchaseOrderId, Guid claimToken)
        {
            Demand(purchaseOrderId);
            _repository.Release(claimToken);
        }

        private static void Demand(long purchaseOrderId)
        {
            if (purchaseOrderId <= 0) throw new ArgumentException("Yêu cầu mua hàng không hợp lệ.");
            string site = new ComponentPurchaseOrderRepository().GetSiteCode(purchaseOrderId);
            if (string.IsNullOrWhiteSpace(site))
                throw new UnauthorizedAccessException("Không xác định được Site của yêu cầu mua hàng.");
            AuthorizationGuard.DemandActionAndScope(Function, "CONFIRM", "SITE", site, site);
        }
    }

    /// <summary>
    /// Phiếu quản lý nhập linh kiện palet: ComponentPalletLabelReport (A4 ngang, 1 phiếu / trang) cùng khung, font và vị trí QR với tem thùng.
    /// Bố cục chỉnh trong Report Designer.
    /// </summary>
    public static class ComponentPalletLabelSheet
    {
        public const int Columns = 1;
        public const int Rows = 1;
        public const int PerPage = Columns * Rows;

        public static int PageCount(int labels) { return (labels + PerPage - 1) / PerPage; }

        public static bool Print(IWin32Window owner, DataTable pallets, string title)
        {
            return LabelReportService.PreviewAndPrint(owner, ComponentLabelCatalog.Pallet, pallets, title);
        }
    }

    public static class ComponentPalletLabelFlow
    {
        /// <summary>Legacy PO pallet labels are retired; pallet/HU labels belong to confirmed physical receipt.</summary>
        public static string Run(IWin32Window owner, UiScreenRowContext row, bool reprint)
        {
            throw new InvalidOperationException(
                "Đã khóa tạo/in tem pallet từ PO trước khi nhận hàng. Hãy xác nhận nhận hàng và sử dụng mã thùng HU thực nhận.");
            object idValue = row.GetValue("PurchaseOrderId");
            if (idValue == null) throw new InvalidOperationException("Không đọc được Id của phiếu đặt hàng.");
            long id = Convert.ToInt64(idValue, CultureInfo.InvariantCulture);
            string poNo = row.GetText("PurchaseOrderNo") ?? id.ToString(CultureInfo.InvariantCulture);

            var service = new ComponentPalletLabelService(new ComponentPalletRepository());
            DataTable pallets = service.GetPallets(id, reprint);
            if (pallets.Rows.Count == 0)
                return reprint
                    ? "PO " + poNo + " chưa có tem palet nào để in."
                    : "PO " + poNo + ": mọi tem palet đã được in lần đầu. Dùng \"In lại tem palet\" nếu cần in lại.";

            string reasonNote = null;
            string reasonCode = null;
            string disposition = null;
            if (reprint)
            {
                pallets = ComponentLabelPicker.Pick(owner, pallets, "Chọn tem palet cần in lại - PO " + poNo, new[]
                {
                    new KeyValuePair<string, string>("LineNo", "Dòng"),
                    new KeyValuePair<string, string>("PalletNo", "Mã palet"),
                    new KeyValuePair<string, string>("PartNo", "Mã vật tư"),
                    new KeyValuePair<string, string>("TotalQty", "Số lượng"),
                    new KeyValuePair<string, string>("LotCount", "Số tem nhỏ")
                });
                if (pallets == null || pallets.Rows.Count == 0) return null;
                reasonNote = XtraInputBox.Show("Lý do in lại (rách / mờ / mất / lỗi in...):", "In lại tem palet " + poNo, string.Empty);
                if (string.IsNullOrWhiteSpace(reasonNote)) return null;
                reasonNote = reasonNote.Trim();
                reasonCode = NormalizeReason(reasonNote);
                disposition = XtraInputBox.Show(
                    "Cách xử lý tem cũ: REMOVED / DESTROYED / LOST / NOT_PRESENT / LEGACY_UNKNOWN (chỉ tem legacy)",
                    "Xử lý tem cũ", "REMOVED");
                if (string.IsNullOrWhiteSpace(disposition)) return null;
                disposition = disposition.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" }, disposition) < 0)
                    throw new InvalidOperationException("Cách xử lý tem cũ không hợp lệ.");
            }
            else
            {
                string ask = "In " + pallets.Rows.Count + " tem palet của PO " + poNo + " (" + ComponentPalletLabelSheet.PageCount(pallets.Rows.Count) +
                             " trang A4, " + ComponentPalletLabelSheet.PerPage + " tem/trang)?";
                if (XtraMessageBox.Show(owner, ask, "In tem palet", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return null;
            }

            Guid? claimToken = null;
            if (!reprint)
            {
                var wanted = pallets.Rows.Cast<DataRow>().Select(r => Convert.ToInt64(r["ComponentPalletId"], CultureInfo.InvariantCulture)).ToList();
                ComponentLabelClaim claim = service.Reserve(id, wanted);
                if (claim.Ids.Count == 0)
                    return "PO " + poNo + ": các tem palet này đang được người khác in (hoặc vừa được in xong). Đợi họ in xong rồi bấm lại, hoặc dùng \"In lại tem palet\" nếu cần.";
                claimToken = claim.Token;
                if (claim.Ids.Count < wanted.Count)
                {
                    pallets = ComponentLabelClaimSql.Filter(pallets, "ComponentPalletId", claim.Ids);
                    XtraMessageBox.Show(owner, (wanted.Count - claim.Ids.Count) + " tem palet đang được người khác in nên bị bỏ ra khỏi lần in này. Chỉ in " +
                                        claim.Ids.Count + " tem còn lại.", "In tem palet", MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
            }

            var printIds = new List<long>();
            bool keepClaimUntilExpiry = false;
            try
            {
                foreach (DataRow pallet in pallets.Rows)
                {
                    long palletId = Convert.ToInt64(pallet["ComponentPalletId"], CultureInfo.InvariantCulture);
                    string qr = Convert.ToString(pallet["QrPayload"], CultureInfo.InvariantCulture);
                    if (string.IsNullOrWhiteSpace(qr)) throw new InvalidOperationException("Tem palet thiếu QR.");
                    DataTable history = HandlingUnitLabelService.LabelPrintHistoryForSubject("COMPONENT_PALLET", palletId);
                    long? replaces = LatestPrinted(history);
                    DataTable request = HandlingUnitLabelService.RequestLabelPrintForSubject(
                        "COMPONENT_PALLET", palletId, qr, reprint ? "REPRINT" : "ORIGINAL",
                        reprint ? reasonCode : null, reprint ? reasonNote : null, reprint ? disposition : null,
                        replaces, ComponentLabelCatalog.PalletCode, LabelLayoutStore.GetVersion(ComponentLabelCatalog.PalletCode),
                        1, "COMPONENT-PALLET-" + palletId.ToString(CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1) throw new InvalidOperationException("Không tạo được yêu cầu in cho tem palet " + qr + ".");
                    printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                bool sent = ComponentPalletLabelSheet.Print(owner, pallets, "Tem palet " + poNo);
                if (!sent)
                {
                    Complete(printIds, "CANCELLED", null, Environment.MachineName, null);
                    return null;
                }

                keepClaimUntilExpiry = claimToken.HasValue;
                string confirm = "Máy in đã in đủ " + pallets.Rows.Count + " tem palet chưa? Chỉ chọn Có sau khi kiểm tra tem thực tế và QR đọc được.";
                bool confirmed = XtraMessageBox.Show(owner, confirm, "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (confirmed)
                    Complete(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName, null);
                else
                    Complete(printIds, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận tem in thiếu hoặc không đọc được.");
                keepClaimUntilExpiry = false;
                return confirmed
                    ? "Đã ghi nhận " + pallets.Rows.Count + " tem palet của PO " + poNo + " trong lịch sử in dùng chung."
                    : "Đã ghi nhận in không đạt. Có thể in lại cùng QR sau khi xử lý tem cũ.";
            }
            catch (Exception ex)
            {
                try { Complete(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { keepClaimUntilExpiry = claimToken.HasValue; }
                throw new InvalidOperationException("Không hoàn tất quy trình in tem palet PO " + poNo + ": " + ex.Message, ex);
            }
            finally
            {
                if (claimToken.HasValue && !keepClaimUntilExpiry)
                {
                    try { service.Release(id, claimToken.Value); }
                    catch { /* claim tự hết hạn sau 15 phút */ }
                }
            }
        }

        private static long? LatestPrinted(DataTable history)
        {
            if (history == null || !history.Columns.Contains("LabelPrintId") || !history.Columns.Contains("PrintStatus")) return null;
            foreach (DataRow row in history.Rows)
                if ((string.Equals(Convert.ToString(row["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase) || string.Equals(Convert.ToString(row["PrintStatus"], CultureInfo.InvariantCulture), "LEGACY_UNK", StringComparison.OrdinalIgnoreCase)))
                    return Convert.ToInt64(row["LabelPrintId"], CultureInfo.InvariantCulture);
            return null;
        }

        private static string NormalizeReason(string reason)
        {
            string code = (reason ?? string.Empty).Trim().ToUpperInvariant();
            return Array.IndexOf(new[] { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" }, code) >= 0
                ? code : "OTHER";
        }

        private static void Complete(IEnumerable<long> ids, string status, string printer, string workstation, string failure)
        {
            foreach (long id in ids)
                HandlingUnitLabelService.CompleteLabelPrint(id, status, printer, workstation, failure);
        }
    }
}
