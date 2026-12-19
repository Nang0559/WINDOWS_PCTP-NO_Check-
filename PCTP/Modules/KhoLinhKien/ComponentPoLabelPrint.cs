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
using DevExpress.XtraPrinting.BarCode;
using DevExpress.XtraReports.UI;
using PCTP.Framework.UiLayout;
using PCTP.Infrastructure.Security;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Security;
using PCTP.Shared.Labels;
using PCTP.Shared.UiMd;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>Kết quả giữ chỗ tem trước khi in lần đầu (migration 215): chỉ in các Id trong <see cref="Ids"/>.</summary>
    public sealed class ComponentLabelClaim
    {
        public const string Lot = "LOT";
        public const string Pallet = "PALLET";
        public Guid Token { get; set; }
        public IReadOnlyList<long> Ids { get; set; } = new long[0];
    }

    /// <summary>Gọi MES.usp_FVN_ComponentLabel_Reserve / _Release: dùng chung cho tem thùng và tem palet.</summary>
    public static class ComponentLabelClaimSql
    {
        public static ComponentLabelClaim Reserve(string connectionString, long purchaseOrderId, string kind, IReadOnlyList<long> ids, string actor)
        {
            var json = new StringBuilder("[");
            for (int i = 0; i < ids.Count; i++)
            {
                if (i > 0) json.Append(',');
                json.Append(ids[i].ToString(CultureInfo.InvariantCulture));
            }
            json.Append(']');
            var claim = new ComponentLabelClaim();
            var got = new List<long>();
            using (var cn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentLabel_Reserve", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@TargetKind", SqlDbType.VarChar, 10).Value = kind;
                cmd.Parameters.Add("@TargetIdsJson", SqlDbType.NVarChar, -1).Value = json.ToString();
                cmd.Parameters.Add("@ClaimedBy", SqlDbType.NVarChar, 100).Value = actor;
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                    while (rd.Read())
                    {
                        claim.Token = rd.GetGuid(0);
                        got.Add(Convert.ToInt64(rd.GetValue(1), CultureInfo.InvariantCulture));
                    }
            }
            claim.Ids = got;
            return claim;
        }

        public static void Release(string connectionString, Guid token)
        {
            using (var cn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentLabel_Release", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@ClaimToken", SqlDbType.UniqueIdentifier).Value = token;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        /// <summary>Giữ lại các dòng của bảng có Id nằm trong <paramref name="keep"/> (giữ thứ tự và schema).</summary>
        public static DataTable Filter(DataTable table, string idColumn, IReadOnlyList<long> keep)
        {
            var set = new HashSet<long>(keep);
            DataTable result = table.Clone();
            foreach (DataRow r in table.Rows)
                if (set.Contains(Convert.ToInt64(r[idColumn], CultureInfo.InvariantCulture))) result.ImportRow(r);
            return result;
        }
    }

    public interface IComponentPoLabelRepository
    {
        DataTable GetLabels(long purchaseOrderId, bool onlyUnprinted);
        /// <summary>Trả số tem thật sự được ghi (INITIAL_PRINT đã có người ghi trước đó thì không tính lại).</summary>
        int LogPrinted(long purchaseOrderId, string actionCode, string reason, string actor, IReadOnlyList<long> lotIds, Guid? claimToken = null);
        /// <summary>Giữ chỗ tem trước khi in lần đầu (migration 215): hai người không nhận cùng một tem.</summary>
        ComponentLabelClaim Reserve(long purchaseOrderId, IReadOnlyList<long> lotIds, string actor);
        void Release(Guid claimToken);
    }

    public sealed class ComponentPoLabelRepository : IComponentPoLabelRepository
    {
        private readonly string _connectionString;

        public ComponentPoLabelRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetLabels(long purchaseOrderId, bool onlyUnprinted)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_LabelData", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@OnlyUnprinted", SqlDbType.Bit).Value = onlyUnprinted;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }

        public ComponentLabelClaim Reserve(long purchaseOrderId, IReadOnlyList<long> lotIds, string actor)
        {
            return ComponentLabelClaimSql.Reserve(_connectionString, purchaseOrderId, ComponentLabelClaim.Lot, lotIds, actor);
        }

        public void Release(Guid claimToken)
        {
            ComponentLabelClaimSql.Release(_connectionString, claimToken);
        }

        public int LogPrinted(long purchaseOrderId, string actionCode, string reason, string actor, IReadOnlyList<long> lotIds, Guid? claimToken = null)
        {
            var json = new StringBuilder("[");
            for (int i = 0; i < lotIds.Count; i++)
            {
                if (i > 0) json.Append(',');
                json.Append(lotIds[i].ToString(CultureInfo.InvariantCulture));
            }
            json.Append(']');
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_LabelLog", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@ActionCode", SqlDbType.VarChar, 20).Value = actionCode;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 300).Value =
                    string.IsNullOrWhiteSpace(reason) ? (object)DBNull.Value : reason;
                cmd.Parameters.Add("@RequestedBy", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@LotIdsJson", SqlDbType.NVarChar, -1).Value = json.ToString();
                if (claimToken.HasValue) cmd.Parameters.Add("@ClaimToken", SqlDbType.UniqueIdentifier).Value = claimToken.Value;
                cn.Open();
                object logged = cmd.ExecuteScalar();   // LoggedLots (062)
                return logged == null || logged == DBNull.Value ? lotIds.Count : Convert.ToInt32(logged, CultureInfo.InvariantCulture);
            }
        }
    }

    public sealed class ComponentPoLabelService
    {
        private const string Function = ComponentPoStatus.Function;
        private readonly IComponentPoLabelRepository _repository;

        public ComponentPoLabelService(IComponentPoLabelRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        /// <summary>In tem cần quyền CONFIRM theo Site của PO. reprint = false chỉ lấy tem chưa in lần đầu.</summary>
        public DataTable GetLabels(long purchaseOrderId, bool reprint)
        {
            Demand(purchaseOrderId);
            return _repository.GetLabels(purchaseOrderId, !reprint);
        }

        public int LogPrinted(long purchaseOrderId, bool reprint, string reason, IReadOnlyList<long> lotIds, Guid? claimToken = null)
        {
            Demand(purchaseOrderId);
            if (reprint && string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("Bắt buộc nhập lý do in lại.");
            return _repository.LogPrinted(purchaseOrderId, reprint ? "REPRINT" : "INITIAL_PRINT", reason, AuthorizationGuard.ActorCode, lotIds, claimToken);
        }

        /// <summary>In lần đầu: giữ chỗ các tem chưa in. Chỉ in những tem trong kết quả; tem bị người khác giữ / đã in thì bỏ ra.</summary>
        public ComponentLabelClaim Reserve(long purchaseOrderId, IReadOnlyList<long> lotIds)
        {
            Demand(purchaseOrderId);
            return _repository.Reserve(purchaseOrderId, lotIds, AuthorizationGuard.ActorCode);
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

    /// <summary>Chuẩn bị dữ liệu cho báo cáo tem: thêm các cột chữ đã định dạng (ngày, giờ, số lượng...) để bố cục trong Report Designer chỉ cần gắn [Cột].</summary>
    public static class ComponentPoLabelData
    {
        private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

        public static DataTable PrepareCarton(DataTable source, DateTime printedAt)
        {
            DataTable t = source.Copy();
            foreach (string c in new[] { "DateText", "SeqText", "TimeText", "QtyText", "LotTemText", "LotDisplayText", "LotListMultiline" }) t.Columns.Add(c, typeof(string));
            bool hasTem = t.Columns.Contains("TemNo");
            foreach (DataRow r in t.Rows)
            {
                r["DateText"] = DateText(r["LotIssueDate"], "dd-MMM");
                r["SeqText"] = Convert.ToString(r["Seq"], Inv);
                /* Chữ cho người đọc: LotNo-TemNo (tem cũ giữ nguyên LotNo). QR vẫn lấy từ QrPayload. */
                int temNo = hasTem && r["TemNo"] != DBNull.Value ? Convert.ToInt32(r["TemNo"], Inv) : 0;
                r["LotTemText"] = PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.HumanText(Convert.ToString(r["LotNo"], Inv), temNo);
                /* Tem ghép: ô LOT in "TEM GHÉP <mã lô ghép>" (QR vẫn chỉ mang mã lô ghép + STT); ô trống bên trái in danh sách "LOT: SL" từng dòng. */
                string merged = t.Columns.Contains("MergedLotCode") && !r.IsNull("MergedLotCode") ? Convert.ToString(r["MergedLotCode"], Inv).Trim() : string.Empty;
                string lotList = t.Columns.Contains("LotListText") && !r.IsNull("LotListText") ? Convert.ToString(r["LotListText"], Inv).Trim() : string.Empty;
                bool isMerged = merged.Length > 0 || PCTP.Shared.QrKindRegistry.IsMergedLotCode(Convert.ToString(r["LotNo"], Inv));
                if (isMerged && merged.Length == 0) merged = Convert.ToString(r["LotNo"], Inv).Trim();
                r["LotDisplayText"] = isMerged ? "TEM GHÉP " + merged : Convert.ToString(r["LotNo"], Inv);
                r["LotListMultiline"] = isMerged ? lotList.Replace(" | ", "\n") : string.Empty;
                r["TimeText"] = PrintHour(t, r, printedAt).ToString(Inv) + "h";
                r["QtyText"] = QtyText(r["IssuedQty"]);
            }
            return t;
        }

        /// <summary>Giờ in của tem: giờ in lần đầu đã ghi trong lịch sử (migration 214) để in lại ra đúng tem cũ; chưa in thì giờ hiện tại.</summary>
        private static int PrintHour(DataTable t, DataRow r, DateTime printedAt)
        {
            if (t.Columns.Contains("FirstPrintedAtUtc") && !r.IsNull("FirstPrintedAtUtc"))
            {
                DateTime utc = DateTime.SpecifyKind(Convert.ToDateTime(r["FirstPrintedAtUtc"], Inv), DateTimeKind.Utc);
                return utc.ToLocalTime().Hour;
            }
            return printedAt.Hour;
        }

        /// <summary>
        /// Tem có chữ không vừa ô cố định (PartNo / PartName / Maker / Số lượng / LOT): LabelLayoutGuard khóa chiều cao ô nên chữ dài bị co hoặc cắt
        /// mà không báo. Trả danh sách mô tả để hỏi người in trước khi in. Ước lượng theo layout gốc (font, bề rộng ô trong ComponentCartonLabelReport).
        /// </summary>
        public static IList<string> FindOverflow(DataTable prepared)
        {
            var result = new List<string>();
            foreach (DataRow r in prepared.Rows)
            {
                var bad = new List<string>();
                Check(bad, "PartNo", "PartNo: " + Str(r, "PartNo"), 9.5f, 265, 20);
                Check(bad, "PartName", "PartName: " + Str(r, "PartDescription"), 9.5f, 265, 20);
                Check(bad, "Maker", "Maker: " + Str(r, "SupplierCode") + " " + Str(r, "SupplierName"), 8f, 132, 20);
                Check(bad, "Quantity", Str(r, "QtyText"), 22f, 191, 30);
                Check(bad, "LOT", Str(r, "LotDisplayText").Length > 0 ? Str(r, "LotDisplayText") : Str(r, "LotNo"), 12f, 265, 20);
                if (bad.Count > 0)
                    result.Add("Dòng " + Str(r, "LineNo") + " / Stt " + Str(r, "SeqText") + " (" + Str(r, "LotNo") + "): " + string.Join(", ", bad));
            }
            return result;
        }

        private static string Str(DataRow r, string column)
        {
            return r.Table.Columns.Contains(column) && !r.IsNull(column) ? Convert.ToString(r[column], Inv).Trim() : string.Empty;
        }

        private static void Check(List<string> bad, string name, string text, float points, int cellWidthPx, int cellHeightPx)
        {
            if (text.Length == 0) return;
            const int padding = 6;   // Padding 3 + 3 của ô
            // Font tính bằng pixel (pt x 96 / 72) để kết quả không đổi theo DPI màn hình.
            using (var font = new Font("Arial", points * 96f / 72f, FontStyle.Bold, GraphicsUnit.Pixel))
            {
                Size size = TextRenderer.MeasureText(text, font, new Size(cellWidthPx - padding, int.MaxValue),
                    TextFormatFlags.WordBreak | TextFormatFlags.NoPadding);
                if (size.Height > cellHeightPx) bad.Add(name);
            }
        }

        public static DataTable PreparePallet(DataTable source)
        {
            DataTable t = source.Copy();
            foreach (string c in new[] { "PalletText", "DateText", "QtyText", "SeqText" }) t.Columns.Add(c, typeof(string));
            foreach (DataRow r in t.Rows)
            {
                string seq = Convert.ToString(r["PalletSeq"], Inv) + " / " + Convert.ToString(r["PalletCount"], Inv);
                r["SeqText"] = seq;
                r["PalletText"] = "PALLET " + seq;
                r["DateText"] = DateText(r["LotIssueDate"], "dd-MMM-yyyy");
                r["QtyText"] = QtyText(r["TotalQty"]);
            }
            return t;
        }

        private static string DateText(object value, string format)
        {
            return value == null || value == DBNull.Value ? string.Empty : Convert.ToDateTime(value, Inv).ToString(format, Inv);
        }

        private static string QtyText(object value)
        {
            return value == null || value == DBNull.Value ? string.Empty : Convert.ToDecimal(value, Inv).ToString("#,##0.###", Inv);
        }
    }

    /// <summary>
    /// Tem thùng linh kiện: ComponentCartonLabelReport (A4 ngang, 4 cột x 4 hàng = 16 tem/trang, mỗi ô khoảng 72 x 47 mm).
    /// Bố cục chỉnh trong Report Designer (menu Quản trị → Thiết kế layout tem); mỗi tem một LOT: Date | Stt | Time, PartNo, PartName, Maker | Quantity,
    /// mã QR (QrPayload của LOT), Quantity / DeptName-INVOICE và số LOT ở dòng cuối.
    /// </summary>
    public static class ComponentPoLabelSheet
    {
        public const int Columns = 4;
        public const int Rows = 4;
        public const int PerPage = Columns * Rows;

        public static int PageCount(int labels) { return (labels + PerPage - 1) / PerPage; }

        public static bool Print(IWin32Window owner, DataTable labels, string title)
        {
            // Xem trước như Ghép LOT; chỉ trả true (để luồng ghi lịch sử in) khi người dùng thật sự bấm In.
            if (FvnLabelPrintRouter.Classify(labels) == FvnPrintRoute.Fvn)
                return LabelReportService.PreviewAndPrint(owner, FvnLabelCatalog.Carton, FvnLabelPrintRouter.BuildFvnTable(labels), title);
            return LabelReportService.PreviewAndPrint(owner, ComponentLabelCatalog.Carton, labels, title);
        }
    }

    public static class ComponentPoLabelFlow
    {
        /// <summary>
        /// HU is allocated with the PO LOT at release. The original supplier set can therefore be printed
        /// before receipt; the QR is still the same HU QR later scanned at receiving.
        /// </summary>
        public static bool CanPrint(UiScreenRowContext row, bool reprint)
        {
            if (row == null) return false;
            int status;
            if (!ComponentPoStatus.TryFromName(row.GetText("Status"), out status)) return false;
            return status == ComponentPoStatus.Released ||
                   status == ComponentPoStatus.PartiallyReceived ||
                   status == ComponentPoStatus.Received;
        }

        public static string Run(IWin32Window owner, UiScreenRowContext row, bool reprint)
        {
            object idValue = row.GetValue("PurchaseOrderId");
            if (idValue == null) throw new InvalidOperationException("Không đọc được Id của phiếu đặt hàng.");
            long id = Convert.ToInt64(idValue, CultureInfo.InvariantCulture);
            string poNo = row.GetText("PurchaseOrderNo") ?? id.ToString(CultureInfo.InvariantCulture);

            var legacyService = new ComponentPoLabelService(new ComponentPoLabelRepository());
            DataTable labels = legacyService.GetLabels(id, reprint);
            if (labels.Rows.Count == 0)
                return reprint
                    ? "PO " + poNo + " chưa có tem (LOT) nào để in."
                    : "PO " + poNo + ": mọi tem đã được in lần đầu. Dùng \"In lại tem\" nếu cần in lại.";

            string reasonCode = null;
            string previousDisposition = null;
            if (reprint)
            {
                labels = ComponentLabelPicker.Pick(owner, labels, "Chọn tem cần in lại - PO " + poNo, new[]
                {
                    new KeyValuePair<string, string>("LineNo", "Dòng"),
                    new KeyValuePair<string, string>("Seq", "Stt"),
                    new KeyValuePair<string, string>("LotNo", "Số lô"),
                    new KeyValuePair<string, string>("TemNo", "Tem"),
                    new KeyValuePair<string, string>("PartNo", "Mã vật tư"),
                    new KeyValuePair<string, string>("IssuedQty", "Số lượng")
                });
                if (labels == null || labels.Rows.Count == 0) return null;
                reasonCode = ComponentTemLabelPrinter.SelectReprintReason(owner, "Lý do in lại tem " + poNo);
                if (string.IsNullOrWhiteSpace(reasonCode)) return null;
                bool allowLegacyUnknown = labels.Rows.Cast<DataRow>().All(label =>
                    LatestSuccessfulPrintIsLegacy(Convert.ToString(label["QrPayload"], CultureInfo.InvariantCulture)));
                previousDisposition = ComponentTemLabelPrinter.SelectPreviousLabelDisposition(owner, allowLegacyUnknown);
                if (string.IsNullOrWhiteSpace(previousDisposition)) return null;
            }
            else
            {
                string ask = "In " + labels.Rows.Count + " tem QR của PO " + poNo + " (" + ComponentPoLabelSheet.PageCount(labels.Rows.Count) +
                             " trang A4, " + ComponentPoLabelSheet.PerPage + " tem/trang)?";
                if (XtraMessageBox.Show(owner, ask, "In tem PO", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return null;
            }

            // Claim cũ vẫn dùng để khóa cạnh tranh INITIAL_PRINT; lịch sử mới được ghi duy nhất ở HU label print.
            Guid? claimToken = null;
            if (!reprint)
            {
                var wanted = labels.Rows.Cast<DataRow>().Select(r => Convert.ToInt64(r["ComponentLotId"], CultureInfo.InvariantCulture)).ToList();
                ComponentLabelClaim claim = legacyService.Reserve(id, wanted);
                if (claim.Ids.Count == 0)
                    return "PO " + poNo + ": các tem này đang được người khác in (hoặc vừa được in xong). Hãy tải lại trước khi in.";
                claimToken = claim.Token;
                if (claim.Ids.Count < wanted.Count)
                {
                    labels = ComponentLabelClaimSql.Filter(labels, "ComponentLotId", claim.Ids);
                    XtraMessageBox.Show(owner, (wanted.Count - claim.Ids.Count) + " tem đang được người khác in nên bị bỏ khỏi lần này. Chỉ in " +
                                        claim.Ids.Count + " tem còn lại.", "In tem PO", MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
            }

            var printIds = new List<long>();
            bool keepClaimUntilExpiry = false;
            try
            {
                // Tem FVN v3 in từ snapshot bằng FvnLabelReport (tự giãn dòng LOT): không dùng kiểm tràn của mẫu cũ.
                IList<string> overflow = FvnLabelPrintRouter.Classify(labels) == FvnPrintRoute.Fvn
                    ? new List<string>()
                    : ComponentPoLabelData.FindOverflow(ComponentPoLabelData.PrepareCarton(labels, DateTime.Now));
                if (overflow.Count > 0)
                {
                    string warn = overflow.Count + " tem có chữ không vừa ô, sẽ bị co nhỏ hoặc cắt:\r\n" +
                                  string.Join("\r\n", overflow.Take(8)) + (overflow.Count > 8 ? "\r\n..." : string.Empty) +
                                  "\r\n\r\nVẫn tiếp tục in?";
                    if (XtraMessageBox.Show(owner, warn, "Tem có chữ quá dài", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes)
                        return null;
                }

                foreach (DataRow label in labels.Rows)
                {
                    string qr = Convert.ToString(label["QrPayload"], CultureInfo.InvariantCulture);
                    long componentLotId = Convert.ToInt64(label["ComponentLotId"], CultureInfo.InvariantCulture);
                    HandlingUnitLabelService.EnsureLabelIdentityForPrint(qr);
                    long? replaces = LatestSuccessfulPrintId(qr);
                    DataTable request = HandlingUnitLabelService.RequestLabelPrint(
                        qr, reprint ? "REPRINT" : "ORIGINAL", reasonCode, previousDisposition, replaces,
                        ComponentLabelCatalog.CartonCode, LabelLayoutStore.GetVersion(ComponentLabelCatalog.CartonCode),
                        1, "COMPONENT-LOT-" + componentLotId.ToString(CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1)
                        throw new InvalidOperationException("Không nhận được mã yêu cầu in cho tem " + qr + ".");
                    printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                bool sentToPrinter = ComponentPoLabelSheet.Print(owner, labels, "Tem PO " + poNo);
                if (!sentToPrinter)
                {
                    CompleteRequests(printIds, "CANCELLED", null, null, null);
                    return null;
                }

                string confirm = "Máy in đã in đủ " + labels.Rows.Count + " tem chưa?\r\n" +
                                 "Chọn Có chỉ khi đã kiểm tra tem ra đủ và đọc được QR. Chọn Không để ghi nhận in chưa hoàn tất.";
                bool confirmed = XtraMessageBox.Show(owner, confirm, "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (!confirmed)
                {
                    CompleteRequests(printIds, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận bản in chưa đủ hoặc không đạt.");
                    return "PO " + poNo + ": đã ghi nhận bản in chưa hoàn tất; tem vẫn có thể được in lại.";
                }

                string printer = HandlingUnitLabelService.GetDefaultPrinterName();
                CompleteRequests(printIds, "PRINTED", printer, Environment.MachineName, null);
                return "Đã ghi nhận " + labels.Rows.Count + " tem của PO " + poNo + " (" + (reprint ? "in lại" : "in lần đầu") + ") trong lịch sử HU dùng chung.";
            }
            catch (Exception ex)
            {
                try { CompleteRequests(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { keepClaimUntilExpiry = claimToken.HasValue; }
                throw new InvalidOperationException("Không hoàn tất được quy trình in tem PO " + poNo + ": " + ex.Message, ex);
            }
            finally
            {
                if (claimToken.HasValue && !keepClaimUntilExpiry)
                {
                    try { legacyService.Release(id, claimToken.Value); }
                    catch { /* claim tự hết hạn sau 15 phút */ }
                }
            }
        }

        /// <summary>In bộ tem HU ORIGINAL 16 tem/A4 ngay sau khi phát hành PO để gửi nhà cung cấp.</summary>
        public static string PrintSupplierSet(IWin32Window owner, long purchaseOrderId, string poNo, long? selectedComponentLotId = null)
        {
            if (purchaseOrderId <= 0) throw new ArgumentOutOfRangeException(nameof(purchaseOrderId));
            var service = new ComponentPoLabelService(new ComponentPoLabelRepository());
            DataTable labels = service.GetLabels(purchaseOrderId, false);
            if (selectedComponentLotId.HasValue)
            {
                DataTable selected = labels.Clone();
                foreach (DataRow row in labels.Rows)
                    if (Convert.ToInt64(row["ComponentLotId"], CultureInfo.InvariantCulture) == selectedComponentLotId.Value)
                        selected.ImportRow(row);
                labels = selected;
            }
            if (labels.Rows.Count == 0)
                return selectedComponentLotId.HasValue
                    ? "HU được chọn không còn tem ORIGINAL chưa in hoặc không thuộc PO này. Nếu tem đã in, dùng chức năng in lại và khai báo lý do."
                    : "PO " + poNo + ": không còn HU nào chưa in tem ORIGINAL.";

            string ask = "In " + labels.Rows.Count + " tem HU" +
                (selectedComponentLotId.HasValue ? " đang chọn" : " của PO " + poNo) + " (" +
                ComponentPoLabelSheet.PageCount(labels.Rows.Count) + " trang A4, 16 tem/trang) để gửi nhà cung cấp?";
            if (XtraMessageBox.Show(owner, ask, "In tem HU gửi nhà cung cấp",
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return null;

            var wanted = labels.Rows.Cast<DataRow>()
                .Select(r => Convert.ToInt64(r["ComponentLotId"], CultureInfo.InvariantCulture)).ToList();
            ComponentLabelClaim claim = service.Reserve(purchaseOrderId, wanted);
            if (claim.Ids.Count == 0)
                return "Các HU đang được người khác in hoặc đã in xong. Hãy tải lại danh sách.";
            if (claim.Ids.Count < wanted.Count)
                XtraMessageBox.Show(owner,
                    (wanted.Count-claim.Ids.Count) + " HU đang được người khác in hoặc vừa in xong nên được loại khỏi đợt này. Chỉ in " +
                    claim.Ids.Count + " HU còn lại.", "In tem HU gửi nhà cung cấp",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
            labels = ComponentLabelClaimSql.Filter(labels, "ComponentLotId", claim.Ids);
            var printIds = new List<long>();
            // Tem từng in hỏng (FAILED, chưa lần nào PRINTED) giữ nguyên QR nhưng SQL chỉ nhận REPRINT, không nhận ORIGINAL.
            var retryQrs = new HashSet<string>(labels.Rows.Cast<DataRow>()
                .Select(r => Convert.ToString(r["QrPayload"], CultureInfo.InvariantCulture))
                .Where(HasOnlyFailedPrint), StringComparer.OrdinalIgnoreCase);
            string retryDisposition = null;
            bool keepClaim = false;
            try
            {
                IList<string> overflow = FvnLabelPrintRouter.Classify(labels) == FvnPrintRoute.Fvn
                    ? new List<string>()
                    : ComponentPoLabelData.FindOverflow(ComponentPoLabelData.PrepareCarton(labels, DateTime.Now));
                if (overflow.Count > 0)
                {
                    string warning = overflow.Count + " tem có nội dung dài, có thể bị co chữ/cắt:\r\n" +
                        string.Join("\r\n", overflow.Take(8)) + (overflow.Count > 8 ? "\r\n..." : string.Empty) +
                        "\r\n\r\nBạn vẫn muốn tiếp tục?";
                    if (XtraMessageBox.Show(owner, warning, "Kiểm tra bố cục tem",
                        MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return null;
                }

                if (retryQrs.Count > 0)
                {
                    retryDisposition = ComponentTemLabelPrinter.SelectPreviousLabelDisposition(owner);
                    if (string.IsNullOrWhiteSpace(retryDisposition)) return null;
                }

                foreach (DataRow row in labels.Rows)
                {
                    string qr = Convert.ToString(row["QrPayload"], CultureInfo.InvariantCulture);
                    bool retry = retryQrs.Contains(qr);
                    long lotId = Convert.ToInt64(row["ComponentLotId"], CultureInfo.InvariantCulture);
                    HandlingUnitLabelService.EnsureLabelIdentityForPrint(qr);
                    DataTable request = HandlingUnitLabelService.RequestLabelPrint(
                        qr, retry ? "REPRINT" : "ORIGINAL", retry ? "PRINT_ERROR" : null,
                        retry ? retryDisposition : null, null,
                        ComponentLabelCatalog.CartonCode, LabelLayoutStore.GetVersion(ComponentLabelCatalog.CartonCode),
                        1, "COMPONENT-PO-" + purchaseOrderId.ToString(CultureInfo.InvariantCulture) +
                           "-LOT-" + lotId.ToString(CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1)
                        throw new InvalidOperationException("Không tạo được yêu cầu in ORIGINAL cho QR " + qr + ".");
                    printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                if (!ComponentPoLabelSheet.Print(owner, labels, "Tem HU gửi NCC - PO " + poNo))
                {
                    CompleteRequests(printIds, "CANCELLED", null, null, null);
                    return null;
                }

                bool confirmed = XtraMessageBox.Show(owner,
                    "Máy in đã in đủ " + labels.Rows.Count + " tem HU và tất cả QR đọc được chưa?",
                    "Xác nhận in tem gửi nhà cung cấp", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (!confirmed)
                {
                    CompleteRequests(printIds, "FAILED", null, Environment.MachineName,
                        "Người vận hành xác nhận bản in chưa đủ hoặc QR không đọc được.");
                    return "PO " + poNo + ": đã ghi nhận in chưa hoàn tất; các HU chưa được xác nhận PRINTED.";
                }

                CompleteRequests(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(),
                    Environment.MachineName, null);
                return "Đã in và ghi nhận " + labels.Rows.Count + " tem HU (" +
                    ComponentPoLabelSheet.PageCount(labels.Rows.Count) + " trang A4) cho nhà cung cấp PO " + poNo + ".";
            }
            catch (Exception ex)
            {
                try { CompleteRequests(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { keepClaim = true; }
                throw new InvalidOperationException("Không hoàn tất in bộ tem HU PO " + poNo + ": " + ex.Message, ex);
            }
            finally
            {
                if (!keepClaim)
                {
                    try { service.Release(purchaseOrderId, claim.Token); }
                    catch { /* claim tự hết hạn nếu không thể giải phóng */ }
                }
            }
        }

        private static bool HasOnlyFailedPrint(string qrPayload)
        {
            HandlingUnitLabelService.EnsureLabelIdentityForPrint(qrPayload);
            DataTable history = HandlingUnitLabelService.LabelPrintHistory(qrPayload);
            if (!history.Columns.Contains("PrintStatus")) return false;
            var statuses = history.Rows.Cast<DataRow>()
                .Select(r => Convert.ToString(r["PrintStatus"], CultureInfo.InvariantCulture)).ToList();
            return statuses.Contains("FAILED", StringComparer.OrdinalIgnoreCase)
                && !statuses.Contains("PRINTED", StringComparer.OrdinalIgnoreCase);
        }

        private static bool LatestSuccessfulPrintIsLegacy(string qrPayload)
        {
            DataTable history = HandlingUnitLabelService.LabelPrintHistory(qrPayload);
            if (!history.Columns.Contains("PrintStatus") || !history.Columns.Contains("LegacySourceType")) return false;
            foreach (DataRow row in history.Rows)
            {
                if (!string.Equals(Convert.ToString(row["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase))
                    continue;
                return !row.IsNull("LegacySourceType")
                    && !string.IsNullOrWhiteSpace(Convert.ToString(row["LegacySourceType"], CultureInfo.InvariantCulture));
            }
            return false;
        }

        private static long? LatestSuccessfulPrintId(string qrPayload)
        {
            DataTable history = HandlingUnitLabelService.LabelPrintHistory(qrPayload);
            if (!history.Columns.Contains("LabelPrintId") || !history.Columns.Contains("PrintStatus")) return null;
            foreach (DataRow row in history.Rows)
                if (string.Equals(Convert.ToString(row["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase))
                    return Convert.ToInt64(row["LabelPrintId"], CultureInfo.InvariantCulture);
            return null;
        }

        private static void CompleteRequests(IEnumerable<long> ids, string status, string printer, string workstation, string failure)
        {
            foreach (long printId in ids)
                HandlingUnitLabelService.CompleteLabelPrint(printId, status, printer, workstation, failure);
        }

    }

    /// <summary>Nút "In tem" / "In lại tem" trên màn hình Phiếu đặt hàng linh kiện.</summary>
    public static class ComponentPoLabelActions
    {
        public static IList<UiScreenAction> Create()
        {
            return new List<UiScreenAction>
            {
                SupplierSetStep(),
                ReprintAfterReceiptStep()
            };
        }

        private static UiScreenAction SupplierSetStep()
        {
            return new UiScreenAction("In bộ tem thùng gửi nhà cung cấp (16 tem/A4)", 300, "PurchaseOrderId",
                () =>
                {
                    var session = UserSession.Current;
                    return session != null && session.HasPermission(ComponentPoStatus.Function, "CONFIRM");
                },
                row =>
                {
                    if (row == null || !row.HasRow) return false;
                    int status;
                    return ComponentPoStatus.TryFromName(row.GetText("Status"), out status)
                        && (status == ComponentPoStatus.Released || status == ComponentPoStatus.PartiallyReceived || status == ComponentPoStatus.Received);
                },
                (owner, site, row) =>
                {
                    if (row == null || !row.HasRow) throw new InvalidOperationException("Chưa chọn PO.");
                    long id = Convert.ToInt64(row.GetValue("PurchaseOrderId"), CultureInfo.InvariantCulture);
                    string poNo = row.GetText("PurchaseOrderNo") ?? id.ToString(CultureInfo.InvariantCulture);
                    AuthorizationGuard.DemandActionAndScope(ComponentPoStatus.Function, "CONFIRM", "SITE", site, site);
                    return ComponentPoLabelFlow.PrintSupplierSet(owner, id, poNo);
                });
        }

        private static UiScreenAction ReprintAfterReceiptStep()
        {
            return new UiScreenAction("In lại tem thùng (sau nhận hàng)", 250, "PurchaseOrderId",
                () =>
                {
                    var session = UserSession.Current;
                    return session != null && session.HasPermission("WAREHOUSE.COMPONENT_RECEIPT", "CONFIRM");
                },
                row => row != null && row.HasRow,
                (owner, site, row) => OpenReprintForPo(owner, site, row));
        }

        private static string OpenReprintForPo(IWin32Window owner, string site, UiScreenRowContext row)
        {
            if (row == null || !row.HasRow) throw new InvalidOperationException("Chưa chọn PO.");
            long id = Convert.ToInt64(row.GetValue("PurchaseOrderId"), CultureInfo.InvariantCulture);
            string poNo = row.GetText("PurchaseOrderNo") ?? id.ToString(CultureInfo.InvariantCulture);
            AuthorizationGuard.DemandActionAndScope("WAREHOUSE.COMPONENT_RECEIPT", "CONFIRM", "SITE", site, site);
            var service = new ComponentPurchaseOrderService(
                new ComponentPurchaseOrderRepository(),
                new WorkflowTransitionService(new ComponentPoWorkflowRepository()));
            DataTable lots = service.ListLotReceipts(id);
            var qrs = new List<string>();
            if (lots != null && lots.Columns.Contains("ReceivedHuQr"))
                foreach (DataRow r in lots.Rows)
                {
                    string qr = r.IsNull("ReceivedHuQr") ? string.Empty : Convert.ToString(r["ReceivedHuQr"], CultureInfo.InvariantCulture).Trim();
                    if (qr.Length > 0 && !qrs.Contains(qr, StringComparer.OrdinalIgnoreCase)) qrs.Add(qr);
                }
            if (qrs.Count == 0)
                throw new InvalidOperationException("PO " + poNo + " chưa có thùng thực nhận. Tem thùng đã phát hành từ lúc phát hành PO; muốn in lại trước khi nhận, " +
                    "mở hồ sơ PO → tab 4.");
            string initialQr = qrs.Count == 1 ? qrs[0] : null;
            using (var form = initialQr == null
                ? new PCTP.Modules.KhoLinhKien.UI.FormComponentHuLabelReprint(new[] { site })
                : new PCTP.Modules.KhoLinhKien.UI.FormComponentHuLabelReprint(new[] { site }, initialQr))
                form.ShowDialog(owner);
            return initialQr == null
                ? "PO " + poNo + " có " + qrs.Count + " thùng HU; đã mở màn in lại tem, hãy quét / nhập QR thùng cần in."
                : "Đã mở in lại tem thùng " + initialQr + ".";
        }

        private static UiScreenAction Step(string caption, int width, bool reprint)
        {
            return new UiScreenAction(caption, width, "PurchaseOrderId",
                () =>
                {
                    var session = UserSession.Current;
                    return session != null && session.HasPermission(ComponentPoStatus.Function, "CONFIRM");
                },
                row => ComponentPoLabelFlow.CanPrint(row, reprint),
                (owner, site, row) => ComponentPoLabelFlow.Run(owner, row, reprint));
        }

        private static UiScreenAction PalletStep(string caption, int width, bool reprint)
        {
            return new UiScreenAction(caption, width, "PurchaseOrderId",
                () =>
                {
                    var session = UserSession.Current;
                    return session != null && session.HasPermission(ComponentPoStatus.Function, "CONFIRM");
                },
                row => ComponentPoLabelFlow.CanPrint(row, reprint),
                (owner, site, row) => ComponentPalletLabelFlow.Run(owner, row, reprint));
        }
    }
}
