using System;
using System.Collections.Generic;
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
using PCTP.ClassSQL;
using PCTP.Framework.UiLayout;
using PCTP.Infrastructure.Security;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Security;
using PCTP.Shared.Labels;
using PCTP.Shared.UiMd;

namespace PCTP.Modules.KhoLinhKien
{
    public interface IComponentPoLabelRepository
    {
        /// <summary>Tem PO đã phát hành (HU AWAITING_RECEIPT có LabelId): MES.usp_FVN_ComponentPO_LabelList (migration 387/388).</summary>
        DataTable GetLabels(long purchaseOrderId, bool onlyUnprinted);
    }

    public sealed class ComponentPoLabelRepository : IComponentPoLabelRepository
    {
        private readonly string _connectionString;

        public ComponentPoLabelRepository(string connectionString = null)
        {
            _connectionString = connectionString ?? SQLPROVIDER.GetConfiguredConnection();
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable GetLabels(long purchaseOrderId, bool onlyUnprinted)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_LabelList", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 120 })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@OnlyUnprinted", SqlDbType.Bit).Value = onlyUnprinted;
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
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

        /// <summary>Tem đã phát hành của PO (cần quyền CONFIRM theo Site). reprint = false chỉ lấy tem chưa in thành công.</summary>
        public DataTable GetLabels(long purchaseOrderId, bool reprint)
        {
            Demand(purchaseOrderId);
            return _repository.GetLabels(purchaseOrderId, !reprint);
        }

        /// <summary>Phát hành phần tem còn thiếu: SQL cấp LabelId theo kế hoạch, C# dựng QR v3, SQL đối chiếu và tạo HU AWAITING_RECEIPT. Trả số tem mới.</summary>
        public int IssueMissing(long purchaseOrderId)
        {
            Demand(purchaseOrderId);
            IList<FvnIssuedLabel> labels;
            ComponentPoLabelIssueService.IssueAll(purchaseOrderId, null, out labels);
            return labels.Count;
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
    /// Tem HU linh kiện gửi nhà cung cấp dùng bố cục chuẩn FVN_CARTON (A4 ngang, 4 cột x 4 hàng = 16 tem/trang) có
    /// Date | Stt | Time, PartNo, PartName, Maker, Quantity, QR v3. PartNo / LOT / số lượng lấy từ snapshot trong QR (xem <see cref="ComponentPoLabelData"/>).
    /// Tem in lại từng thùng ở nơi khác (FVN_CARTON, chuẩn A4 16 tem/trang) dùng cùng chuẩn bố cục.
    /// </summary>
    public static class ComponentPoLabelSheet
    {
        public const int Columns = 4;
        public const int Rows = 4;
        public const int PerPage = Columns * Rows;

        public static int PageCount(int labels) { return LabelSheetPagination.PageCount(labels, PerPage); }

        public static bool Print(IWin32Window owner, DataTable labels, string title)
        {
            FvnLabelBatchValidator.DemandFvnV3(labels);
            // PrepareData của định nghĩa dựng cột chữ và kiểm chữ in khớp QR; xem trước, chỉ trả true khi người dùng thật sự bấm In.
            return LabelReportService.PreviewAndPrint(owner, LabelCatalog.Get(FvnLabelCatalog.CartonCode),
                ComponentPoLabelData.BuildStandard(labels, DateTime.Now), title);
        }
    }

    public static class ComponentPoLabelFlow
    {
        /// <summary>Có thể in tem khi PO đã phát hành (HU chờ nhận đã có LabelId từ lúc in/phát hành tem).</summary>
        public static bool CanPrint(UiScreenRowContext row, bool reprint)
        {
            if (row == null) return false;
            int status;
            if (!ComponentPoStatus.TryFromName(row.GetText("Status"), out status)) return false;
            return status == ComponentPoStatus.Released ||
                   status == ComponentPoStatus.PartiallyReceived ||
                   status == ComponentPoStatus.Received;
        }

        /// <summary>
        /// Ngay sau khi PO chuyển RELEASED: phát hành HU chờ nhận (LabelId + QR v3) theo quy cách đóng gói, rồi hỏi có in ngay bộ tem
        /// 16 tem/A4 gửi nhà cung cấp không. PO đã phát hành thành công từ trước nên lỗi ở đây KHÔNG hoàn tác PO: trả thông báo
        /// hướng dẫn làm lại ở hồ sơ PO → tab Tem đã phát hành (nút PHÁT HÀNH TEM HU / IN BỘ TEM HU). Phát hành lặp là an toàn (chỉ tạo phần còn thiếu).
        /// </summary>
        public static string AfterRelease(IWin32Window owner, long purchaseOrderId, string poNo)
        {
            int created;
            try
            {
                created = new ComponentPoLabelService(new ComponentPoLabelRepository()).IssueMissing(purchaseOrderId);
            }
            catch (Exception ex)
            {
                return " PO đã phát hành nhưng CHƯA phát hành được tem HU: " + ex.Message
                    + " Mở hồ sơ PO → tab Tem đã phát hành → bấm PHÁT HÀNH TEM HU để làm lại.";
            }

            string text = created > 0
                ? " Đã phát hành " + created + " tem HU (QR v3) theo quy cách đóng gói."
                : " Tem HU của PO đã được phát hành đủ.";
            if (XtraMessageBox.Show(owner,
                    "PO " + poNo + " đã phát hành." + text + "\r\n\r\nIn ngay bộ tem HU gửi nhà cung cấp (A4, " + ComponentPoLabelSheet.PerPage + " tem/trang)?",
                    "In tem HU gửi nhà cung cấp", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                return text + " Chưa in: mở hồ sơ PO → tab Tem đã phát hành → IN BỘ TEM HU GỬI NHÀ CUNG CẤP (16 TEM/A4).";
            try
            {
                string printed = PrintSupplierSet(owner, purchaseOrderId, poNo);
                return text + (string.IsNullOrWhiteSpace(printed) ? " Chưa in." : " " + printed);
            }
            catch (Exception ex)
            {
                return text + " In tem chưa hoàn tất: " + ex.Message + " Mở hồ sơ PO → tab Tem đã phát hành để in lại.";
            }
        }

        /// <summary>Phát hành tem HU còn thiếu của PO rồi in bộ tem ORIGINAL bằng mẫu chuẩn FVN_CARTON để gửi nhà cung cấp.</summary>
        public static string PrintSupplierSet(IWin32Window owner, long purchaseOrderId, string poNo, long? selectedComponentLotId = null)
        {
            if (purchaseOrderId <= 0) throw new ArgumentOutOfRangeException(nameof(purchaseOrderId));
            var service = new ComponentPoLabelService(new ComponentPoLabelRepository());
            service.IssueMissing(purchaseOrderId);
            DataTable labels = service.GetLabels(purchaseOrderId, false);
            // Mã tem cho người vận hành được dựng từ dữ liệu PO hiện có; LabelId/QR vẫn là định danh nội bộ.
            if (!labels.Columns.Contains("PurchaseOrderNo")) labels.Columns.Add("PurchaseOrderNo", typeof(string));
            foreach (DataRow row in labels.Rows) row["PurchaseOrderNo"] = poNo ?? string.Empty;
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
                ComponentPoLabelSheet.PageCount(labels.Rows.Count) + " trang A4, " + ComponentPoLabelSheet.PerPage + " tem/trang) để gửi nhà cung cấp?";
            if (XtraMessageBox.Show(owner, ask, "In tem HU gửi nhà cung cấp",
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return null;

            // REQUESTED không được tự hết hạn hoặc tự đổi trạng thái: phải có xác nhận vật lý của người vận hành.
            PendingPoPrintResolution reconciliation = ReconcilePendingPoRequests(owner, labels, purchaseOrderId, poNo);
            if (reconciliation == null) return null; // Người dùng chọn giữ nguyên các REQUESTED chưa rõ kết quả.
            if (reconciliation.PrintedQrs.Count > 0)
            {
                DataTable remaining = labels.Clone();
                foreach (DataRow row in labels.Rows)
                {
                    string qr = Convert.ToString(row["QrPayload"], CultureInfo.InvariantCulture);
                    if (!reconciliation.PrintedQrs.Contains(qr)) remaining.ImportRow(row);
                }
                labels = remaining;
            }
            if (labels.Rows.Count == 0)
                return "PO " + poNo + ": các yêu cầu in đang chờ đã được đối soát PRINTED; không còn tem cần in.";

            var printIds = new List<long>();
            // Mọi QR đã có lần PRINTED/FAILED đều phải đi theo REPRINT, không tạo ORIGINAL lần hai.
            var retryQrs = new HashSet<string>(labels.Rows.Cast<DataRow>()
                .Select(r => Convert.ToString(r["QrPayload"], CultureInfo.InvariantCulture))
                .Where(qr => !reconciliation.ResumeRequestIds.ContainsKey(qr) && HasPreviousPrintAttempt(qr)),
                StringComparer.OrdinalIgnoreCase);
            string retryDisposition = null;
            try
            {
                if (retryQrs.Count > 0)
                {
                    bool allowLegacyUnknown = retryQrs.Count > 0 && retryQrs.All(LatestSuccessfulPrintIsLegacy);
                    retryDisposition = ComponentTemLabelPrinter.SelectPreviousLabelDisposition(owner, allowLegacyUnknown);
                    if (string.IsNullOrWhiteSpace(retryDisposition)) return null;
                }

                string template = FvnLabelCatalog.CartonCode;
                foreach (DataRow row in labels.Rows)
                {
                    string qr = Convert.ToString(row["QrPayload"], CultureInfo.InvariantCulture);
                    bool retry = retryQrs.Contains(qr);
                    long lotId = Convert.ToInt64(row["ComponentLotId"], CultureInfo.InvariantCulture);
                    long resumedPrintId;
                    if (reconciliation.ResumeRequestIds.TryGetValue(qr, out resumedPrintId))
                    {
                        // Tiếp tục đúng LabelPrintId REQUESTED đã được xác nhận chắc chắn chưa có tem vật lý.
                        printIds.Add(resumedPrintId);
                        continue;
                    }

                    HandlingUnitLabelService.EnsureLabelIdentityForPrint(qr);
                    long? replacesLabelPrintId = retry ? LatestSuccessfulPrintId(qr) : (long?)null;
                    DataTable request = HandlingUnitLabelService.RequestLabelPrint(
                        qr, retry ? "REPRINT" : "ORIGINAL", retry ? "PRINT_ERROR" : null,
                        retry ? retryDisposition : null, replacesLabelPrintId,
                        template, LabelLayoutStore.GetVersion(template),
                        1, "COMPONENT-PO-" + purchaseOrderId.ToString(CultureInfo.InvariantCulture) +
                           "-LOT-" + lotId.ToString(CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1)
                        throw new InvalidOperationException("Không tạo được yêu cầu in cho QR " + qr + ".");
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
                catch { /* lịch sử HU tự giữ trạng thái REQUESTED để in lại */ }
                throw new InvalidOperationException("Không hoàn tất in bộ tem HU PO " + poNo + ": " + ex.Message, ex);
            }
        }


        private static bool HasPreviousPrintAttempt(string qrPayload)
        {
            HandlingUnitLabelService.EnsureLabelIdentityForPrint(qrPayload);
            return HandlingUnitLabelService.NeedsReprint(HandlingUnitLabelService.LabelPrintHistory(qrPayload));
        }

        /// <summary>
        /// Đối soát REQUESTED theo từng HU trước khi mở batch mới. Không dùng timeout, không tự hủy,
        /// và chỉ xử lý request có đúng subject/QR/PO/LOT do chính luồng in bộ tem PO tạo ra.
        /// Yes = người vận hành xác nhận tem vật lý đã in đủ, đọc được; No = xác nhận chắc chắn không có tem vật lý.
        /// Cancel/đóng hộp thoại giữ nguyên REQUESTED để điều tra tiếp.
        /// </summary>
        private sealed class PendingPoPrintResolution
        {
            public HashSet<string> PrintedQrs { get; } = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            public Dictionary<string, long> ResumeRequestIds { get; } = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
        }

        private static PendingPoPrintResolution ReconcilePendingPoRequests(
            IWin32Window owner, DataTable labels, long purchaseOrderId, string poNo)
        {
            var result = new PendingPoPrintResolution();
            string template = FvnLabelCatalog.CartonCode;
            string currentTemplateVersion = LabelLayoutStore.GetVersion(template);

            foreach (DataRow row in labels.Rows)
            {
                string qr = Convert.ToString(row["QrPayload"], CultureInfo.InvariantCulture);
                long huId = Convert.ToInt64(row["HandlingUnitId"], CultureInfo.InvariantCulture);
                long lotId = Convert.ToInt64(row["ComponentLotId"], CultureInfo.InvariantCulture);
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(qr);
                if (history == null || !history.Columns.Contains("PrintStatus")) continue;

                var pending = history.Rows.Cast<DataRow>()
                    .Where(h => string.Equals(Convert.ToString(h["PrintStatus"], CultureInfo.InvariantCulture),
                        "REQUESTED", StringComparison.OrdinalIgnoreCase)).ToList();
                if (pending.Count == 0) continue;
                if (pending.Count != 1)
                    throw new InvalidOperationException("HU " + huId + " có " + pending.Count
                        + " yêu cầu REQUESTED đồng thời. Dừng in và đối soát lịch sử theo LabelPrintId.");

                DataRow request = pending[0];
                long subjectId = request.Table.Columns.Contains("LabelSubjectId")
                    ? Convert.ToInt64(request["LabelSubjectId"], CultureInfo.InvariantCulture) : 0L;
                string subjectType = request.Table.Columns.Contains("LabelSubjectType")
                    ? Convert.ToString(request["LabelSubjectType"], CultureInfo.InvariantCulture) : string.Empty;
                string qrSnapshot = request.Table.Columns.Contains("QrPayloadSnapshot")
                    ? Convert.ToString(request["QrPayloadSnapshot"], CultureInfo.InvariantCulture) : string.Empty;
                string key = request.Table.Columns.Contains("IdempotencyKey")
                    ? Convert.ToString(request["IdempotencyKey"], CultureInfo.InvariantCulture) : string.Empty;
                string expectedKeyPrefix = "COMPONENT-PO-" + purchaseOrderId.ToString(CultureInfo.InvariantCulture)
                    + "-LOT-" + lotId.ToString(CultureInfo.InvariantCulture) + "-";

                bool belongsToThisPoBatch =
                    string.Equals(subjectType, "HU", StringComparison.OrdinalIgnoreCase)
                    && subjectId == huId
                    && string.Equals(qrSnapshot, qr, StringComparison.Ordinal)
                    && key.StartsWith(expectedKeyPrefix, StringComparison.OrdinalIgnoreCase)
                    && request.Table.Columns.Contains("LabelTemplateCode")
                    && string.Equals(Convert.ToString(request["LabelTemplateCode"], CultureInfo.InvariantCulture),
                        template, StringComparison.OrdinalIgnoreCase)
                    && request.Table.Columns.Contains("CopyCount")
                    && Convert.ToInt32(request["CopyCount"], CultureInfo.InvariantCulture) == 1;

                if (!belongsToThisPoBatch)
                {
                    long pendingId = request.Table.Columns.Contains("LabelPrintId")
                        ? Convert.ToInt64(request["LabelPrintId"], CultureInfo.InvariantCulture) : 0L;
                    throw new InvalidOperationException("HU " + huId + " đang có REQUESTED LabelPrintId="
                        + pendingId + " nhưng không khớp khóa PO/LOT hoặc mẫu in của batch này. Không tự đối soát; mở lịch sử in tem để kiểm tra.");
                }

                long labelPrintId = Convert.ToInt64(request["LabelPrintId"], CultureInfo.InvariantCulture);
                DialogResult decision = XtraMessageBox.Show(owner,
                    "HU " + huId + " / LOT " + Convert.ToString(row["LotNo"], CultureInfo.InvariantCulture)
                    + " đang có yêu cầu in REQUESTED (LabelPrintId=" + labelPrintId + ").\r\n\r\n"
                    + "YES: Bạn đã kiểm tra và xác nhận tem vật lý của yêu cầu này đã in đủ, QR đọc được → ghi PRINTED và không in lại tem này.\r\n"
                    + "NO: Bạn đã kiểm tra máy in/khay giấy và xác nhận chắc chắn không có tem vật lý → ghi FAILED có lý do, sau đó mới tạo yêu cầu REPRINT.\r\n"
                    + "CANCEL: Chưa xác định được kết quả → giữ nguyên REQUESTED và dừng batch.\r\n\r\n"
                    + "Không chọn YES/NO nếu chưa kiểm tra tem thực tế.",
                    "Đối soát yêu cầu in đang chờ - PO " + poNo,
                    MessageBoxButtons.YesNoCancel, MessageBoxIcon.Warning);

                if (decision == DialogResult.Cancel) return null;
                if (decision == DialogResult.Yes)
                {
                    HandlingUnitLabelService.CompleteLabelPrint(labelPrintId, "PRINTED",
                        HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName,
                        "Đối soát thủ công PO " + poNo + ": người vận hành xác nhận tem vật lý đã in đủ và QR đọc được.");
                    result.PrintedQrs.Add(qr);
                }
                else if (decision == DialogResult.No)
                {
                    string requestedVersion = request.Table.Columns.Contains("LabelTemplateVersion")
                        ? Convert.ToString(request["LabelTemplateVersion"], CultureInfo.InvariantCulture) : string.Empty;
                    if (string.Equals(requestedVersion, currentTemplateVersion, StringComparison.Ordinal))
                    {
                        // Layout không đổi: tiếp tục cùng yêu cầu ORIGINAL, không tạo request mới hay đổi lịch sử.
                        result.ResumeRequestIds.Add(qr, labelPrintId);
                    }
                    else
                    {
                        // Layout đã đổi: đóng request cũ thành FAILED có bằng chứng, batch mới sẽ tạo REPRINT.
                        HandlingUnitLabelService.CompleteLabelPrint(labelPrintId, "FAILED", null,
                            Environment.MachineName,
                            "Đối soát thủ công PO " + poNo + ": không có tem vật lý; phiên bản mẫu in đã đổi nên không thể resume request cũ.");
                    }
                }
                else
                {
                    return null;
                }
            }

            return result;
        }

        private static bool LatestSuccessfulPrintIsLegacy(string qrPayload)
        {
            DataTable history = HandlingUnitLabelService.LabelPrintHistory(qrPayload);
            if (history == null || !history.Columns.Contains("PrintStatus") || !history.Columns.Contains("LegacySourceType"))
                return false;
            DataRow latest = history.Rows.Cast<DataRow>()
                .Where(r => string.Equals(Convert.ToString(r["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(r => history.Columns.Contains("LabelPrintId") && r["LabelPrintId"] != DBNull.Value
                    ? Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture) : 0L)
                .FirstOrDefault();
            return latest != null && !string.IsNullOrWhiteSpace(Convert.ToString(latest["LegacySourceType"], CultureInfo.InvariantCulture));
        }

        private static long? LatestSuccessfulPrintId(string qrPayload)
        {
            DataTable history = HandlingUnitLabelService.LabelPrintHistory(qrPayload);
            if (history == null || !history.Columns.Contains("PrintStatus") || !history.Columns.Contains("LabelPrintId"))
                return null;
            DataRow latest = history.Rows.Cast<DataRow>()
                .Where(r => string.Equals(Convert.ToString(r["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(r => r["LabelPrintId"] == DBNull.Value ? 0L : Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture))
                .FirstOrDefault();
            return latest == null || latest["LabelPrintId"] == DBNull.Value
                ? (long?)null : Convert.ToInt64(latest["LabelPrintId"], CultureInfo.InvariantCulture);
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
                    "mở hồ sơ PO → tab Tem đã phát hành.");
            string initialQr = qrs.Count == 1 ? qrs[0] : null;
            using (var form = initialQr == null
                ? new PCTP.Modules.KhoLinhKien.UI.FormComponentHuLabelReprint(new[] { site })
                : new PCTP.Modules.KhoLinhKien.UI.FormComponentHuLabelReprint(new[] { site }, initialQr))
                form.ShowDialog(owner);
            return initialQr == null
                ? "PO " + poNo + " có " + qrs.Count + " thùng HU; đã mở màn in lại tem, hãy quét / nhập QR thùng cần in."
                : "Đã mở in lại tem thùng " + initialQr + ".";
        }
    }
}
