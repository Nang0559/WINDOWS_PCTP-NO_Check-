using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using PCTP.Modules.KhoLinhKien;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using PCTP.Shared.Labels;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// In tem cho TÁCH TEM / GHÉP LOT THỦ CÔNG linh kiện bằng đúng mẫu tem thùng linh kiện (ComponentLabelCatalog.Carton),
    /// nên bố cục chỉnh ở "Thiết kế layout tem" áp dụng chung cho tem PO, tem con sau tách và tem ghép.
    /// </summary>
    internal static class ComponentTemLabelPrinter
    {
        /// <summary>In tem thùng theo QR (usp_FVN_ComponentHU_LabelData). Trả true khi người dùng thật sự bấm In.</summary>
        public static bool PrintCartons(IWin32Window owner, IComponentDemandService service, string site, IList<string> qrs, string title)
        {
            if (qrs == null || qrs.Count == 0) return false;
            DataTable labels = CollapseToOneRowPerHu(service.GetHandlingUnitLabels(site, qrs));
            if (labels == null || labels.Rows.Count == 0)
                throw new InvalidOperationException("Không đọc được dữ liệu tem của các thùng cần in.");
            if (labels.Rows.Count != qrs.Count)
                throw new InvalidOperationException("Chỉ đọc được " + labels.Rows.Count + "/" + qrs.Count + " tem; kiểm tra lại QR thùng.");
            return PrintHandlingUnitLabels(owner, labels, title);
        }

        /// <summary>
        /// In một yêu cầu ORIGINAL đã được tạo cùng giao dịch receipt; không tạo request thứ hai.
        /// Dùng cho HU mới sinh ra khi nhận linh kiện một phần.
        /// </summary>
        public static bool PrintPendingCartons(IWin32Window owner, DataTable labels, IList<long> printIds, string title)
        {
            if (labels == null || labels.Rows.Count == 0 || printIds == null || printIds.Count != labels.Rows.Count)
                throw new ArgumentException("Danh sách tem và LabelPrintId không khớp.");
            if (!labels.Columns.Contains("QrPayload"))
                throw new InvalidOperationException("Dữ liệu tem thùng linh kiện thiếu QrPayload.");

            for (int i = 0; i < labels.Rows.Count; i++)
            {
                string qr = Txt(labels.Rows[i], "QrPayload");
                if (qr.Length == 0) throw new InvalidOperationException("Tem thùng linh kiện thiếu QR.");
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(qr);
                DataRow pending = history.Rows.Cast<DataRow>().FirstOrDefault(row =>
                    history.Columns.Contains("LabelPrintId") &&
                    Convert.ToInt64(row["LabelPrintId"], CultureInfo.InvariantCulture) == printIds[i]);
                string purpose = pending == null ? string.Empty : Txt(pending, "PrintPurpose");
                if (pending == null ||
                    !string.Equals(Txt(pending, "PrintStatus"), "REQUESTED", StringComparison.OrdinalIgnoreCase) ||
                    (!string.Equals(purpose, "ORIGINAL", StringComparison.OrdinalIgnoreCase) &&
                     !string.Equals(purpose, "REPRINT", StringComparison.OrdinalIgnoreCase)) ||
                    !string.Equals(Txt(pending, "QrPayloadSnapshot"), qr, StringComparison.Ordinal) ||
                    !string.Equals(Txt(pending, "LabelTemplateCode"), ComponentLabelCatalog.CartonCode, StringComparison.OrdinalIgnoreCase) ||
                    !string.Equals(Txt(pending, "LabelTemplateVersion"), LabelLayoutStore.GetVersion(ComponentLabelCatalog.CartonCode), StringComparison.Ordinal))
                    throw new InvalidOperationException("Yêu cầu in ORIGINAL/REPRINT không còn ở trạng thái REQUESTED, không khớp QR hoặc đã đổi phiên bản layout " + qr + ".");
            }

            try
            {
                bool sent = Print(owner, labels, title);
                if (!sent)
                {
                    Complete(printIds, "CANCELLED", null, Environment.MachineName, null);
                    return false;
                }

                bool confirmed = XtraMessageBox.Show(owner,
                    "Máy in đã in đủ " + labels.Rows.Count + " tem thùng linh kiện và QR đọc được chưa?",
                    "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (confirmed)
                    Complete(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName, null);
                else
                    Complete(printIds, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận tem in thiếu hoặc QR không đọc được.");
                return confirmed;
            }
            catch (Exception ex)
            {
                try { Complete(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* pending rows remain visible for reconciliation */ }
                throw new InvalidOperationException("Không hoàn tất in tem HU nhận linh kiện: " + ex.Message, ex);
            }
        }

        /// <summary>
        /// HU nhiều LOT trả nhiều dòng (mỗi dòng một LOT) cho cùng một QR. Tem in theo HU, không theo LOT: gộp về một dòng cho mỗi QR
        /// (giữ thứ tự), cộng số lượng các dòng LOT; chi tiết từng LOT đã nằm trong MergedLotCode / LotListText của dòng đầu.
        /// </summary>
        public static DataTable CollapseToOneRowPerHu(DataTable labels)
        {
            if (labels == null || !labels.Columns.Contains("QrPayload")) return labels;
            DataTable result = labels.Clone();
            var first = new Dictionary<string, DataRow>(StringComparer.Ordinal);
            string[] sums = { "IssuedQty", "PartNotIssuedQty", "EffectivePackedQty" };
            foreach (DataRow r in labels.Rows)
            {
                string qr = Txt(r, "QrPayload");
                DataRow target;
                if (!first.TryGetValue(qr, out target))
                {
                    target = result.NewRow();
                    target.ItemArray = r.ItemArray;
                    result.Rows.Add(target);
                    first[qr] = target;
                    continue;
                }
                foreach (string col in sums)
                    if (labels.Columns.Contains(col) && r[col] != DBNull.Value)
                        target[col] = (target[col] == DBNull.Value ? 0m : Convert.ToDecimal(target[col], CultureInfo.InvariantCulture))
                            + Convert.ToDecimal(r[col], CultureInfo.InvariantCulture);
            }
            return result;
        }

        /// <summary>In/reprint trực tiếp từ dữ liệu tem đã được lấy theo quyền của workflow gọi.</summary>
        public static bool PrintCartons(IWin32Window owner, DataTable labels, string title)
        {
            if (labels == null || labels.Rows.Count == 0) return false;
            if (labels.Rows.Count == 1 && labels.Columns.Contains("QrPayload"))
            {
                string qr = Txt(labels.Rows[0], "QrPayload");
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(qr);
                DataRow pending = history.Rows.Cast<DataRow>().FirstOrDefault(row =>
                    string.Equals(Txt(row, "PrintStatus"), "REQUESTED", StringComparison.OrdinalIgnoreCase));
                if (pending != null)
                    return PrintPendingCartons(owner, labels,
                        new List<long> { Convert.ToInt64(pending["LabelPrintId"], CultureInfo.InvariantCulture) }, title);
            }
            return PrintHandlingUnitLabels(owner, labels, title);
        }

        /// <summary>
        /// Giai đoạn 4: in các tem ORIGINAL đang chờ của chứng từ HU DRAFT rồi ghi sổ. Không in xong (hoặc người dùng hủy)
        /// thì hủy chứng từ (HU đầu ra VOID, thùng nguồn giữ nguyên) và trả false. Tem đã PRINTED ở lần thử trước không in lại.
        /// </summary>
        public static bool PrintAndPostDraft(IWin32Window owner, IComponentDemandService service, string site,
            HandlingUnitOperationDraft draft, string title, string cancelReason)
        {
            if (draft == null || draft.OperationId <= 0) throw new ArgumentException("Thiếu chứng từ HU.", "draft");
            List<HandlingUnitOperationOutput> toPrint = draft.Outputs.Where(o => o.PendingPrintId.HasValue).ToList();
            bool printed = true;
            if (toPrint.Count > 0)
            {
                DataTable labels = CollapseToOneRowPerHu(service.GetHandlingUnitLabels(site, toPrint.Select(o => o.QrPayload).ToList()));
                printed = labels != null && labels.Rows.Count == toPrint.Count &&
                    PrintPendingCartons(owner, labels, toPrint.Select(o => o.PendingPrintId.Value).ToList(), title);
            }
            if (!printed)
            {
                HandlingUnitOperationService.Cancel(draft.OperationId, cancelReason);
                return false;
            }
            HandlingUnitOperationService.Post(draft.OperationId);
            return true;
        }

        /// <summary>Chỉ in tem ORIGINAL đang chờ của chứng từ HU; ghi sổ / hủy chứng từ do service gọi quyết định.</summary>
        public static bool PrintDraftOnly(IWin32Window owner, IComponentDemandService service, string site,
            HandlingUnitOperationDraft draft, string title)
        {
            List<HandlingUnitOperationOutput> toPrint = draft.Outputs.Where(o => o.PendingPrintId.HasValue).ToList();
            if (toPrint.Count == 0) return true;
            DataTable labels = CollapseToOneRowPerHu(service.GetHandlingUnitLabels(site, toPrint.Select(o => o.QrPayload).ToList()));
            return labels != null && labels.Rows.Count == toPrint.Count &&
                PrintPendingCartons(owner, labels, toPrint.Select(o => o.PendingPrintId.Value).ToList(), title);
        }

        private static bool PrintHandlingUnitLabels(IWin32Window owner, DataTable labels, string title, bool forceReprint = false)
        {
            if (!labels.Columns.Contains("QrPayload"))
                throw new InvalidOperationException("Dữ liệu tem thùng linh kiện thiếu QrPayload.");
            var rows = new List<Tuple<string, long?, bool, bool>>();
            bool hasPrior = false;
            foreach (DataRow row in labels.Rows)
            {
                string qr = Txt(row, "QrPayload");
                if (qr.Length == 0) throw new InvalidOperationException("Tem thùng linh kiện thiếu QR.");
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(qr);
                long? replaces = null;
                bool replacesLegacy = false;
                if (history.Columns.Contains("LabelPrintId") && history.Columns.Contains("PrintStatus"))
                    foreach (DataRow h in history.Rows)
                        if (string.Equals(Txt(h, "PrintStatus"), "PRINTED", StringComparison.OrdinalIgnoreCase))
                        {
                            replaces = Convert.ToInt64(h["LabelPrintId"], CultureInfo.InvariantCulture);
                            replacesLegacy = history.Columns.Contains("LegacySourceType")
                                && !h.IsNull("LegacySourceType")
                                && !string.IsNullOrWhiteSpace(Convert.ToString(h["LegacySourceType"], CultureInfo.InvariantCulture));
                            break;
                        }
                bool needsReprint = replaces.HasValue || HandlingUnitLabelService.NeedsReprint(history) || forceReprint;
                if (needsReprint) hasPrior = true;
                rows.Add(Tuple.Create(qr, replaces, needsReprint, replacesLegacy));
            }

            string reason = null;
            string disposition = null;
            if (hasPrior)
            {
                reason = SelectReprintReason(owner, "In lại tem thùng linh kiện");
                if (string.IsNullOrWhiteSpace(reason)) return false;
                bool allowLegacyUnknown = rows.Where(x => x.Item3).All(x => x.Item4);
                disposition = SelectPreviousLabelDisposition(owner, allowLegacyUnknown);
                if (string.IsNullOrWhiteSpace(disposition)) return false;
            }

            var printIds = new List<long>();
            try
            {
                foreach (Tuple<string, long?, bool, bool> item in rows)
                {
                    bool reprint = item.Item3;
                    DataTable request = HandlingUnitLabelService.RequestLabelPrint(
                        item.Item1, reprint ? "REPRINT" : "ORIGINAL", reprint ? reason : null,
                        reprint ? disposition : null, item.Item2, ComponentLabelCatalog.CartonCode,
                        LabelLayoutStore.GetVersion(ComponentLabelCatalog.CartonCode), 1,
                        "COMPONENT-HU-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1) throw new InvalidOperationException("Không tạo được yêu cầu in cho QR " + item.Item1 + ".");
                    printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                bool printed = Print(owner, labels, title);
                if (!printed)
                {
                    Complete(printIds, "CANCELLED", null, Environment.MachineName, null);
                    return false;
                }
                bool confirmed = XtraMessageBox.Show(owner,
                    "Máy in đã in đủ " + labels.Rows.Count + " tem thùng linh kiện và QR đọc được chưa?",
                    "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (confirmed)
                    Complete(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName, null);
                else
                    Complete(printIds, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận tem in thiếu hoặc QR không đọc được.");
                return confirmed;
            }
            catch (SqlException ex) when (!forceReprint && ex.Number == 59629)
            {
                // Tem đã in từ luồng cũ (INITIAL_PRINT của LOT, trước migration 320) nên lịch sử HU còn trống: SQL bắt buộc REPRINT.
                // Hủy các yêu cầu vừa tạo rồi làm lại theo đường REPRINT (hỏi lý do, mặc định xử lý tem cũ = LEGACY_UNKNOWN).
                try { Complete(printIds, "CANCELLED", null, Environment.MachineName, null); }
                catch { /* yêu cầu REQUESTED còn lại sẽ hiện ra để đối soát */ }
                return PrintHandlingUnitLabels(owner, labels, title, true);
            }
            catch (Exception ex)
            {
                try { Complete(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* preserve terminal audit state; pending rows require reconciliation */ }
                throw new InvalidOperationException("Không hoàn tất in tem thùng linh kiện: " + ex.Message, ex);
            }
        }

        /// <summary>Lookup mã lý do in lại; UI hiển thị mã và diễn giải tiếng Việt, DB chỉ lưu mã ổn định.</summary>
        public static string SelectReprintReason(IWin32Window owner, string title)
        {
            return SelectCode(owner, title ?? "Lý do in lại tem", new[]
            {
                new[] { "DAMAGED", "Tem bị rách, hỏng hoặc bong tróc" },
                new[] { "FADED", "Tem bị mờ, phai mực, khó nhìn" },
                new[] { "UNREADABLE", "Mã QR không thể quét hoặc đọc được" },
                new[] { "LOST", "Tem bị thất lạc" },
                new[] { "PRINT_ERROR", "Máy in lỗi, tem in sai hoặc thiếu nội dung" },
                new[] { "OTHER", "Lý do khác theo xác nhận của người phụ trách" }
            });
        }

        /// <summary>Lookup cách xử lý tem cũ để tránh nhập mã disposition tự do.</summary>
        public static string SelectPreviousLabelDisposition(IWin32Window owner)
        {
            return SelectPreviousLabelDisposition(owner, false);
        }

        public static string SelectPreviousLabelDisposition(IWin32Window owner, bool allowLegacyUnknown)
        {
            var options = new List<string[]>
            {
                new[] { "REMOVED", "Đã bóc tem cũ khỏi thùng" },
                new[] { "DESTROYED", "Đã thu hồi và tiêu hủy tem cũ" },
                new[] { "LOST", "Tem cũ bị thất lạc, không thể thu hồi" },
                new[] { "NOT_PRESENT", "Thùng không còn tem cũ" }
            };
            // SQL 296 chỉ cho LEGACY_UNKNOWN khi bản in bị thay thế có LegacySourceType xác định.
            if (allowLegacyUnknown)
                options.Add(new[] { "LEGACY_UNKNOWN", "Tem legacy, không xác định được tình trạng tem cũ" });
            return SelectCode(owner, "Xử lý tem cũ trước khi in lại", options.ToArray());
        }

        private static string SelectCode(IWin32Window owner, string title, string[][] options)
        {
            var table = new DataTable();
            table.Columns.Add("Code", typeof(string));
            table.Columns.Add("Description", typeof(string));
            table.Columns.Add("DisplayText", typeof(string));
            foreach (string[] option in options) table.Rows.Add(option[0], option[1], option[0] + " - " + option[1]);

            using (var dialog = new XtraForm())
            {
                dialog.Text = title;
                dialog.Width = 650;
                dialog.Height = 205;
                dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
                dialog.StartPosition = FormStartPosition.CenterParent;
                dialog.MinimizeBox = false;
                dialog.MaximizeBox = false;
                dialog.ShowInTaskbar = false;

                var lookup = new LookUpEdit { Dock = DockStyle.Fill };
                lookup.Properties.DataSource = table;
                lookup.Properties.DisplayMember = "DisplayText";
                lookup.Properties.ValueMember = "Code";
                lookup.Properties.NullText = "Chọn mã và xem diễn giải tiếng Việt";
                lookup.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
                lookup.Properties.ShowHeader = true;
                lookup.Properties.ShowFooter = false;
                lookup.Properties.PopupWidth = 600;
                lookup.Properties.Columns.Add(new LookUpColumnInfo("Code", "Mã", 115));
                lookup.Properties.Columns.Add(new LookUpColumnInfo("Description", "Giải thích tiếng Việt", 450));
                // Không tự chọn sẵn DAMAGED/REMOVED: người dùng phải chủ động chọn đúng nguyên nhân và tình trạng tem cũ.
                lookup.EditValue = null;

                var note = new LabelControl
                {
                    Text = "Chọn một mã trong danh sách. Mã được lưu vào lịch sử in; phần giải thích giúp kho chọn đúng nguyên nhân.",
                    AutoSizeMode = LabelAutoSizeMode.Vertical,
                    Dock = DockStyle.Fill
                };
                var ok = new SimpleButton { Text = "OK", Width = 105, Height = 32, DialogResult = DialogResult.OK };
                var cancel = new SimpleButton { Text = "Hủy", Width = 105, Height = 32, DialogResult = DialogResult.Cancel };
                var buttons = new FlowLayoutPanel
                {
                    Dock = DockStyle.Fill,
                    FlowDirection = FlowDirection.RightToLeft,
                    WrapContents = false,
                    Padding = new Padding(0, 4, 0, 0)
                };
                buttons.Controls.Add(cancel);
                buttons.Controls.Add(ok);

                var layout = new TableLayoutPanel
                {
                    Dock = DockStyle.Fill,
                    Padding = new Padding(16),
                    ColumnCount = 1,
                    RowCount = 3
                };
                layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
                layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
                layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
                layout.Controls.Add(note, 0, 0);
                layout.Controls.Add(lookup, 0, 1);
                layout.Controls.Add(buttons, 0, 2);
                dialog.Controls.Add(layout);
                dialog.AcceptButton = ok;
                dialog.CancelButton = cancel;

                if (dialog.ShowDialog(owner) != DialogResult.OK) return null;
                string selected = Convert.ToString(lookup.EditValue, CultureInfo.InvariantCulture);
                return options.Any(x => string.Equals(x[0], selected, StringComparison.OrdinalIgnoreCase))
                    ? selected : null;
            }
        }

        private static void Complete(IEnumerable<long> ids, string status, string printer, string workstation, string failure)
        {
            foreach (long id in ids)
                HandlingUnitLabelService.CompleteLabelPrint(id, status, printer, workstation, failure);
        }

        /// <summary>
        /// In tem ghép LOT: mỗi tem ghép là MỘT tem, QR = FVNG|id (quét một lần ở màn hình xuất), dòng LOT = chuỗi LOT1-SL1,LOT2-SL2,
        /// số lượng = tổng SL ghép, ô Maker ghi số tem ghép.
        /// </summary>
        public static bool PrintCombines(IWin32Window owner, IEnumerable<DataTable> combines, string title, bool forceReprint = false)
        {
            DataTable labels = CartonTable();
            int seq = 0;
            foreach (DataTable rows in combines)
            {
                if (rows == null || rows.Rows.Count == 0) continue;
                DataRow h = rows.Rows[0];
                seq++;
                labels.Rows.Add(
                    Convert.ToInt64(h["ComponentLotCombineId"], CultureInfo.InvariantCulture),
                    DateTime.Today,
                    seq,
                    Txt(h, "PartNo"),
                    rows.Rows.Cast<DataRow>().Select(r => Txt(r, "PartDescription")).FirstOrDefault(x => x.Length > 0) ?? string.Empty,
                    0,
                    string.Empty,
                    "TEM GHÉP " + Txt(h, "CombineNo"),
                    Txt(h, "CombineQrPayload"),
                    Txt(h, "LotChain"),
                    0,
                    Convert.ToDecimal(h["TotalQty"], CultureInfo.InvariantCulture));
            }
            if (labels.Rows.Count == 0) return false;
            return PrintCombineLabels(owner, labels, title, forceReprint);
        }

        private static bool PrintCombineLabels(IWin32Window owner, DataTable labels, string title, bool forceReprint)
        {
            var subjects = new List<Tuple<long, string, long?, bool>>();
            bool hasPrior = false;
            foreach (DataRow row in labels.Rows)
            {
                long id = Convert.ToInt64(row["ComponentLotId"], CultureInfo.InvariantCulture);
                string qr = Txt(row, "QrPayload");
                if (string.IsNullOrWhiteSpace(qr)) throw new InvalidOperationException("Tem ghép linh kiện thiếu QR.");
                DataTable history = HandlingUnitLabelService.LabelPrintHistoryForSubject("COMPONENT_LOT_COMBINE", id);
                long? replaces = LatestPrinted(history);
                if (forceReprint && history.Rows.Count == 0)
                {
                    if (XtraMessageBox.Show(owner,
                        "Chưa có lịch sử in cũ cho tem ghép này. Bạn xác nhận tem vật lý đã từng được in trước khi chuyển sang lịch sử dùng chung và hiện cần thay thế?",
                        "Xác nhận lịch sử tem cũ", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes)
                        return false;
                    HandlingUnitLabelService.RegisterLegacyPrintedComponentCombine(
                        id, qr, ComponentLabelCatalog.CartonCode);
                    history = HandlingUnitLabelService.LabelPrintHistoryForSubject("COMPONENT_LOT_COMBINE", id);
                    replaces = LatestPrinted(history);
                }
                bool needsReprint = replaces.HasValue || HandlingUnitLabelService.NeedsReprint(history) || forceReprint;
                if (needsReprint) hasPrior = true;
                subjects.Add(Tuple.Create(id, qr, replaces, needsReprint));
            }

            string reasonNote = null;
            string reasonCode = null;
            string disposition = null;
            if (hasPrior)
            {
                reasonNote = XtraInputBox.Show(
                    "Lý do in lại tem ghép (rách / mờ / mất / lỗi in...):",
                    "In lại tem ghép LOT", string.Empty);
                if (string.IsNullOrWhiteSpace(reasonNote)) return false;
                reasonNote = reasonNote.Trim();
                reasonCode = NormalizeReason(reasonNote);
                disposition = XtraInputBox.Show(
                    "Cách xử lý tem cũ: REMOVED / DESTROYED / LOST / NOT_PRESENT / LEGACY_UNKNOWN (chỉ tem legacy)",
                    "Xử lý tem ghép cũ", "REMOVED");
                if (string.IsNullOrWhiteSpace(disposition)) return false;
                disposition = disposition.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" }, disposition) < 0)
                    throw new InvalidOperationException("Cách xử lý tem cũ không hợp lệ.");
            }

            var printIds = new List<long>();
            try
            {
                foreach (Tuple<long, string, long?, bool> item in subjects)
                {
                    bool reprint = item.Item4;
                    DataTable request = HandlingUnitLabelService.RequestLabelPrintForSubject(
                        "COMPONENT_LOT_COMBINE", item.Item1, item.Item2,
                        reprint ? "REPRINT" : "ORIGINAL", reprint ? reasonCode : null,
                        reprint ? reasonNote : null, reprint ? disposition : null, item.Item3,
                        ComponentLabelCatalog.CartonCode, LabelLayoutStore.GetVersion(ComponentLabelCatalog.CartonCode),
                        1, "COMPONENT-COMBINE-" + item.Item1.ToString(CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1) throw new InvalidOperationException("Không tạo được yêu cầu in tem ghép " + item.Item2 + ".");
                    printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                bool sent = Print(owner, labels, title);
                if (!sent)
                {
                    Complete(printIds, "CANCELLED", null, Environment.MachineName, null);
                    return false;
                }
                bool confirmed = XtraMessageBox.Show(owner,
                    "Máy in đã in đủ " + labels.Rows.Count + " tem ghép linh kiện và QR đọc được chưa?",
                    "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (confirmed)
                    Complete(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName, null);
                else
                    Complete(printIds, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận tem ghép in thiếu hoặc QR không đọc được.");
                return confirmed;
            }
            catch (Exception ex)
            {
                try { Complete(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* pending requests remain visible for reconciliation */ }
                throw new InvalidOperationException("Không hoàn tất in tem ghép linh kiện: " + ex.Message, ex);
            }
        }

        private static long? LatestPrinted(DataTable history)
        {
            if (history == null || !history.Columns.Contains("LabelPrintId") || !history.Columns.Contains("PrintStatus")) return null;
            foreach (DataRow row in history.Rows)
                if ((string.Equals(Txt(row, "PrintStatus"), "PRINTED", StringComparison.OrdinalIgnoreCase) || string.Equals(Txt(row, "PrintStatus"), "LEGACY_UNK", StringComparison.OrdinalIgnoreCase)))
                    return Convert.ToInt64(row["LabelPrintId"], CultureInfo.InvariantCulture);
            return null;
        }

        private static string NormalizeReason(string reason)
        {
            string code = (reason ?? string.Empty).Trim().ToUpperInvariant();
            return Array.IndexOf(new[] { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" }, code) >= 0
                ? code : "OTHER";
        }

        private static bool Print(IWin32Window owner, DataTable labels, string title)
        {
            // UNIFIED_LABEL_STANDARD §5/#22: tem đã là QR FVN v3 in từ snapshot (từng dòng LOT/Qty/Uom), không qua mẫu cũ.
            if (FvnLabelPrintRouter.Classify(labels) == FvnPrintRoute.Fvn)
                return LabelReportService.PreviewAndPrint(owner, FvnLabelCatalog.Carton, FvnLabelPrintRouter.BuildFvnTable(labels), title);

            IList<string> overflow = ComponentPoLabelData.FindOverflow(ComponentPoLabelData.PrepareCarton(labels, DateTime.Now));
            if (overflow.Count > 0)
            {
                string warn = overflow.Count + " tem có chữ không vừa ô, sẽ bị co nhỏ hoặc cắt:\r\n" +
                              string.Join("\r\n", overflow.Take(8)) + (overflow.Count > 8 ? "\r\n..." : string.Empty) +
                              "\r\n\r\nVẫn tiếp tục in?";
                if (XtraMessageBox.Show(owner, warn, "Tem có chữ quá dài", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes)
                    return false;
            }
            return ComponentPoLabelSheet.Print(owner, labels, title);
        }

        /// <summary>Cùng cột với MES.usp_FVN_ComponentPO_LabelData / usp_FVN_ComponentHU_LabelData.</summary>
        private static DataTable CartonTable()
        {
            var t = new DataTable();
            t.Columns.Add("ComponentLotId", typeof(long));
            t.Columns.Add("LotIssueDate", typeof(DateTime));
            t.Columns.Add("Seq", typeof(int));
            t.Columns.Add("PartNo", typeof(string));
            t.Columns.Add("PartDescription", typeof(string));
            t.Columns.Add("LineNo", typeof(int));
            t.Columns.Add("SupplierCode", typeof(string));
            t.Columns.Add("SupplierName", typeof(string));
            t.Columns.Add("QrPayload", typeof(string));
            t.Columns.Add("LotNo", typeof(string));
            t.Columns.Add("TemNo", typeof(int));
            t.Columns.Add("IssuedQty", typeof(decimal));
            return t;
        }

        private static string Txt(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]).Trim();
        }
    }
}