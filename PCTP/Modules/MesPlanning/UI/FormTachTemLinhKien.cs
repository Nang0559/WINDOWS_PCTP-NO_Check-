using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Security;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// TÁCH TEM LINH KIỆN (tương tự "IN TÁCH LOT" của Giao hàng): quét QR thùng, chọn tách 2 hoặc 3 phần, nhập SL phần 1 (và phần 2
    /// khi tách 3), phần cuối tự nhận phần còn lại; tổng các phần = SL thùng. Bấm TÁCH &amp; IN: MỌI phần đều là thùng mới có tem mới (chứng từ HU chung);
    /// thùng gốc bị khóa (RETIRED) sau khi tem mới đã in xong, không đổi tồn kho.
    /// </summary>
    public sealed class FormTachTemLinhKien : XtraForm
    {
        private readonly IComponentDemandService _service;
        private readonly string _site;
        private readonly DataTable _rows = BuildTable();

        private TextEdit _txtQr;
        private GridControl _grid;
        private GridView _view;
        private LabelControl _lblStatus;
        private SimpleButton _btnSplit;

        /// <summary>QR của các tem vừa được tạo / thay đổi (để màn hình gọi tải lại nếu cần).</summary>
        public bool Changed { get; private set; }

        public FormTachTemLinhKien(IComponentDemandService service, string siteCode)
            : this(service, siteCode, null)
        {
        }

        public FormTachTemLinhKien(IComponentDemandService service, string siteCode, string initialQr)
        {
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _site = (siteCode ?? string.Empty).Trim();
            if (_site.Length == 0) throw new ArgumentException("Thiếu Site.", nameof(siteCode));
            InitializeUi();
            if (!string.IsNullOrWhiteSpace(initialQr))
            {
                _txtQr.Text = initialQr.Trim();
                Shown += (s, e) => ReadCarton();
            }
        }

        private static DataTable BuildTable()
        {
            var t = new DataTable("TachTem");
            t.Columns.Add("STT", typeof(int));
            t.Columns.Add("QrPayload", typeof(string));
            t.Columns.Add("ContainerCode", typeof(string));
            t.Columns.Add("LotTem", typeof(string));
            t.Columns.Add("PartNo", typeof(string));
            t.Columns.Add("PartDescription", typeof(string));
            t.Columns.Add("Total", typeof(decimal));
            t.Columns.Add("Parts", typeof(int));
            t.Columns.Add("Qty1", typeof(decimal));
            t.Columns.Add("Qty2", typeof(decimal));
            t.Columns.Add("Qty3", typeof(decimal));
            t.Columns.Add("State", typeof(string));      // NEW / DONE / ERR
            t.Columns.Add("Message", typeof(string));
            t.Columns.Add("NewQrs", typeof(string));     // QR tem gốc + tem con sau khi tách, ngăn bởi ';'
            t.Columns.Add("Key", typeof(string));        // khóa idempotency cố định của dòng: bấm lại sau lỗi mạng không tách đôi
            return t;
        }

        private void InitializeUi()
        {
            Text = "TÁCH TEM LINH KIỆN";
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(1000, 640);
            Size = new Size(1320, 820);
            Font = new Font("Tahoma", 9F);

            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 1, RowCount = 3 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 92));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
            Controls.Add(root);

            var scanGroup = Group("QUÉT QR THÙNG CẦN TÁCH (FVN1|LOT|TEM hoặc FVN-HU:...) — CHỈ THÙNG CÒN NGUYÊN TẠI 20-PART");
            var scan = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, Padding = new Padding(8, 4, 8, 4) };
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120));
            _txtQr = new TextEdit { Dock = DockStyle.Fill, Font = new Font("Tahoma", 11F, FontStyle.Bold) };
            _txtQr.Properties.NullValuePrompt = "Quét QR thùng rồi nhấn Enter...";
            _txtQr.Properties.NullValuePromptShowForEmptyValue = true;
            _txtQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true; e.SuppressKeyPress = true;
                ReadCarton();
            };
            var btnRead = new SimpleButton { Text = "ĐỌC THÙNG", Dock = DockStyle.Fill };
            btnRead.Click += (s, e) => ReadCarton();
            scan.Controls.Add(_txtQr, 0, 0);
            scan.Controls.Add(btnRead, 1, 0);
            scanGroup.Controls.Add(scan);
            root.Controls.Add(scanGroup, 0, 0);

            var gridGroup = Group("DANH SÁCH THÙNG — CHỌN SỐ PHẦN (2/3), SỬA \"SL PHẦN 1\" (VÀ \"SL PHẦN 2\" KHI TÁCH 3); PHẦN CUỐI TỰ NHẬN PHẦN CÒN LẠI");
            _grid = new GridControl { Dock = DockStyle.Fill, DataSource = _rows };
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.MainView = _view;
            _view.OptionsBehavior.AutoPopulateColumns = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;

            var partsEdit = new RepositoryItemComboBox();
            partsEdit.Items.AddRange(new object[] { 2, 3 });
            partsEdit.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            var qtyEdit = new RepositoryItemSpinEdit { MinValue = 0, MaxValue = 100000000, Increment = 1 };
            _grid.RepositoryItems.Add(partsEdit);
            _grid.RepositoryItems.Add(qtyEdit);

            AddColumn("STT", "#", 45);
            AddColumn("ContainerCode", "Mã thùng", 150);
            AddColumn("LotTem", "LOT-Tem", 200);
            AddColumn("PartNo", "Mã linh kiện", 150);
            AddColumn("PartDescription", "Mô tả", 180);
            AddColumn("Total", "SL thùng", 90);
            AddColumn("Parts", "Số phần", 80, partsEdit);
            AddColumn("Qty1", "SL phần 1 (giữ tem gốc)", 150, qtyEdit);
            AddColumn("Qty2", "SL phần 2", 100, qtyEdit);
            AddColumn("Qty3", "SL phần 3", 100);
            AddColumn("Message", "Trạng thái", 360);
            AddColumn("NewQrs", "QR sau khi tách", 360);

            _view.ShowingEditor += (s, e) =>
            {
                DataRow row = _view.GetFocusedDataRow();
                string field = _view.FocusedColumn == null ? string.Empty : _view.FocusedColumn.FieldName;
                if (row == null || Txt(row, "State") == "DONE") { e.Cancel = true; return; }
                if (field == "Qty2" && Int(row, "Parts") != 3) e.Cancel = true;   // tách 2: phần 2 luôn là phần còn lại
            };
            _view.CellValueChanged += (s, e) =>
            {
                DataRow row = _view.GetDataRow(e.RowHandle);
                if (row == null || e.Column == null) return;
                Recalculate(row, e.Column.FieldName == "Qty2");
            };
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                DataRow row = _view.GetDataRow(e.RowHandle);
                if (row == null) return;
                string st = Txt(row, "State");
                if (st == "DONE") e.Appearance.BackColor = Color.FromArgb(225, 245, 225);
                else if (st == "ERR") e.Appearance.BackColor = Color.FromArgb(255, 225, 225);
            };
            gridGroup.Controls.Add(_grid);
            root.Controls.Add(gridGroup, 0, 1);

            var footer = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 700));
            _lblStatus = new LabelControl
            {
                Dock = DockStyle.Fill,
                AutoSizeMode = LabelAutoSizeMode.None,
                Text = "Quét QR thùng; chỉnh số lượng; bấm TÁCH & IN TEM."
            };
            _lblStatus.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            footer.Controls.Add(_lblStatus, 0, 0);
            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false, Padding = new Padding(0, 6, 0, 6) };
            var btnClose = new SimpleButton { Text = "ĐÓNG", Width = 90, Height = 36 };
            _btnSplit = new SimpleButton { Text = "TÁCH & IN TEM", Width = 150, Height = 36 };
            var btnReprintNew = new SimpleButton { Text = "IN LẠI TEM ĐÃ TÁCH", Width = 160, Height = 36 };
            var btnReprint = new SimpleButton { Text = "IN LẠI TEM GỐC", Width = 130, Height = 36 };
            var btnRemove = new SimpleButton { Text = "XÓA DÒNG", Width = 100, Height = 36 };
            btnClose.Click += (s, e) => Close();
            _btnSplit.Click += (s, e) => SplitAll();
            btnReprintNew.Click += (s, e) => ReprintSplit();
            btnReprint.Click += (s, e) => ReprintSource();
            btnRemove.Click += (s, e) => RemoveRow();
            _btnSplit.Enabled = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            actions.Controls.Add(btnClose);
            actions.Controls.Add(_btnSplit);
            actions.Controls.Add(btnReprintNew);
            actions.Controls.Add(btnReprint);
            actions.Controls.Add(btnRemove);
            footer.Controls.Add(actions, 1, 0);
            root.Controls.Add(footer, 0, 2);

            Shown += (s, e) => _txtQr.Focus();
        }

        private void AddColumn(string field, string caption, int width, RepositoryItem editor = null)
        {
            var c = new GridColumn { FieldName = field, Caption = caption, Visible = true, VisibleIndex = _view.Columns.Count, Width = width };
            c.OptionsColumn.AllowEdit = editor != null;
            c.OptionsColumn.ReadOnly = editor == null;
            if (editor != null) c.ColumnEdit = editor;
            if (field == "Total" || field.StartsWith("Qty", StringComparison.Ordinal))
            {
                c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                c.DisplayFormat.FormatString = "#,##0.###";
            }
            _view.Columns.Add(c);
        }

        private static GroupControl Group(string title)
        {
            var g = new GroupControl { Text = title, Dock = DockStyle.Fill };
            g.AppearanceCaption.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            g.AppearanceCaption.Options.UseFont = true;
            return g;
        }

        // ------------------------------------------------------------------ đọc thùng

        private void ReadCarton()
        {
            string qr = (_txtQr.Text ?? string.Empty).Trim();
            try
            {
                if (qr.Length == 0) return;
                if (ComponentTemSplitCombineRules.IsCombineQr(qr))
                    throw new InvalidOperationException("Đây là tem ghép LOT (FVNG|). Chỉ tách được tem thùng.");
                if (!WarehouseVoucherRules.IsHandlingUnitQr(qr))
                    throw new InvalidOperationException("QR không hợp lệ. Quét QR thùng (" + WarehouseVoucherRules.QrFormatHint + ").");
                if (_rows.Rows.Cast<DataRow>().Any(r => Txt(r, "State") != "DONE" &&
                        string.Equals(Txt(r, "QrPayload"), qr, StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException("Thùng này đã có trong danh sách.");

                DataTable data = _service.GetHandlingUnitLabels(_site, new List<string> { qr });
                if (data == null || data.Rows.Count == 0) throw new InvalidOperationException("Không tìm thấy thùng trong Site " + _site + ".");
                if (data.Rows.Count > 1) throw new InvalidOperationException("Thùng chứa nhiều mã / LOT, không tách được.");
                DataRow d = data.Rows[0];
                decimal total = Dec(d, "PartNotIssuedQty");
                if (Txt(d, "HandlingUnitStatus") != "SEALED")
                    throw new InvalidOperationException("Thùng ở trạng thái " + Txt(d, "HandlingUnitStatus") + " (đã tách/ghép hoặc chưa niêm phong), không tách được.");
                if (Txt(d, "CartonMaterialState") != "PART_AVAILABLE" || total <= 0M || total != Dec(d, "EffectivePackedQty"))
                    throw new InvalidOperationException("Chỉ tách được thùng còn nguyên tại 20-PART (chưa xuất một phần / chưa có WIP). Trạng thái: "
                        + Txt(d, "CartonMaterialState") + ", còn PART " + total.ToString("N3") + ".");

                int temNo = d.Table.Columns.Contains("TemNo") && d["TemNo"] != DBNull.Value ? Convert.ToInt32(d["TemNo"]) : 0;
                DataRow row = _rows.NewRow();
                row["STT"] = _rows.Rows.Count + 1;
                row["QrPayload"] = Txt(d, "QrPayload");
                row["ContainerCode"] = Txt(d, "ContainerCode");
                row["LotTem"] = PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.HumanText(Txt(d, "LotNo"), temNo);
                row["PartNo"] = Txt(d, "PartNo");
                row["PartDescription"] = Txt(d, "PartDescription");
                row["Total"] = total;
                row["Parts"] = 2;
                row["Qty1"] = decimal.Floor(total / 2M);
                row["Qty2"] = 0M;
                row["Qty3"] = 0M;
                row["State"] = "NEW";
                row["Key"] = "TACH-" + Guid.NewGuid().ToString("N");
                _rows.Rows.Add(row);
                Recalculate(row, false);
                _view.FocusedRowHandle = _view.GetRowHandle(_rows.Rows.IndexOf(row));
                _lblStatus.Text = "Đã đọc thùng " + Txt(row, "ContainerCode") + " — SL " + total.ToString("N3") + ". Chỉnh SL rồi bấm TÁCH & IN TEM.";
                _txtQr.EditValue = null;
            }
            catch (Exception ex)
            {
                _lblStatus.Text = "Không đọc được thùng.";
                XtraMessageBox.Show(this, ex.Message, "Tách tem linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                _txtQr.SelectAll();
            }
            finally { _txtQr.Focus(); }
        }

        /// <summary>2 phần: phần 2 = phần còn lại. 3 phần: phần 2 nhập được (mặc định dồn phần còn lại), phần 3 = phần còn lại cuối.</summary>
        private void Recalculate(DataRow row, bool secondEdited)
        {
            if (Txt(row, "State") == "DONE") return;
            int parts = Int(row, "Parts") == 3 ? 3 : 2;
            decimal total = Dec(row, "Total");
            decimal first = Math.Max(0M, Math.Min(Dec(row, "Qty1"), total));
            decimal? second = parts == 3 && (secondEdited || Dec(row, "Qty2") > 0M) ? Dec(row, "Qty2") : (decimal?)null;
            decimal[] q = ComponentTemSplitCombineRules.SplitQuantities(total, parts, first, second);
            if (q == null) return;
            SetIfChanged(row, "Parts", parts);
            SetIfChanged(row, "Qty1", q[0]);
            SetIfChanged(row, "Qty2", q[1]);
            SetIfChanged(row, "Qty3", parts == 3 ? q[2] : 0M);
            string error = ComponentTemSplitCombineRules.ValidateSplit(total, Parts(row));
            SetIfChanged(row, "State", error == null ? "NEW" : "ERR");
            SetIfChanged(row, "Message", error ?? "Sẵn sàng tách " + parts + " phần.");
        }

        private static void SetIfChanged(DataRow row, string column, object value)
        {
            if (!Equals(row[column], value)) row[column] = value;
        }

        private static List<decimal> Parts(DataRow row)
        {
            var list = new List<decimal> { Dec(row, "Qty1"), Dec(row, "Qty2") };
            if (Int(row, "Parts") == 3) list.Add(Dec(row, "Qty3"));
            return list;
        }

        // ------------------------------------------------------------------ tách và in

        private void SplitAll()
        {
            _view.CloseEditor();
            _view.UpdateCurrentRow();
            List<DataRow> todo = _rows.Rows.Cast<DataRow>().Where(r => Txt(r, "State") != "DONE").ToList();
            if (todo.Count == 0) { _lblStatus.Text = "Không có thùng nào chờ tách."; return; }
            DataRow invalid = todo.FirstOrDefault(r => ComponentTemSplitCombineRules.ValidateSplit(Dec(r, "Total"), Parts(r)) != null);
            if (invalid != null)
            {
                XtraMessageBox.Show(this, "Thùng " + Txt(invalid, "ContainerCode") + ": " +
                    ComponentTemSplitCombineRules.ValidateSplit(Dec(invalid, "Total"), Parts(invalid)), "Tách tem linh kiện",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            string summary = string.Join("\r\n", todo.Select(r => Txt(r, "ContainerCode") + ": " +
                string.Join(" + ", Parts(r).Select(x => x.ToString("#,##0.###", CultureInfo.CurrentCulture)))));
            if (XtraMessageBox.Show(this, "Tách " + todo.Count + " thùng (mọi phần là tem MỚI; tem thùng gốc bị khóa sau khi in xong, không dùng lại QR gốc):\r\n" + summary +
                    "\r\n\r\nTồn kho và LOT không thay đổi. Tiếp tục?", "Xác nhận tách tem", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                return;
            string reason = Convert.ToString(XtraInputBox.Show("Lý do tách tem", "Lý do lưu vào lịch sử tách / ghép thùng:", "Tách tem theo yêu cầu kho linh kiện"));
            if (string.IsNullOrWhiteSpace(reason)) return;

            int ok = 0, failed = 0;
            UseWaitCursor = true;
            _btnSplit.Enabled = false;
            try
            {
                foreach (DataRow row in todo)
                {
                    try
                    {
                        // Giai đoạn 4: tách qua chứng từ HU chung. Mọi phần đều là thùng MỚI; tem gốc FVN1|LOT|TEM thì tem tách cũng FVN1|LOT|<số tem kế tiếp> (migration 348); thùng gốc chỉ bị
                        // khóa (RETIRED) khi chứng từ được ghi sổ, và chỉ ghi sổ sau khi tem mới đã in xong (PRINTED).
                        List<decimal> parts = Parts(row);
                        string template = PCTP.Modules.KhoLinhKien.ComponentLabelCatalog.CartonCode;
                        HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftSplit(
                            _site, Txt(row, "QrPayload"), parts, reason.Trim(), Txt(row, "Key"), template,
                            PCTP.Shared.Labels.LabelLayoutStore.GetVersion(template));
                        if (draft.Outputs.Count != parts.Count)
                            throw new InvalidOperationException("Chứng từ tách không đủ " + parts.Count + " thùng mới.");
                        List<string> qrs = draft.OutputQrs.ToList();
                        row["NewQrs"] = string.Join(";", qrs);

                        // Thử lại cùng khóa: tem đã PRINTED ở lần trước không in lại; chỉ in các tem còn REQUESTED.
                        List<HandlingUnitOperationOutput> toPrint = draft.Outputs.Where(o => o.PendingPrintId.HasValue).ToList();
                        bool printedOk = true;
                        if (toPrint.Count > 0)
                        {
                            DataTable labels = _service.GetHandlingUnitLabels(_site, toPrint.Select(o => o.QrPayload).ToList());
                            printedOk = labels != null && labels.Rows.Count == toPrint.Count &&
                                ComponentTemLabelPrinter.PrintPendingCartons(this, labels,
                                    toPrint.Select(o => o.PendingPrintId.Value).ToList(), "Tem tách linh kiện");
                        }
                        if (!printedOk)
                        {
                            HandlingUnitOperationService.Cancel(draft.OperationId, "Tem mới chưa in xong; hủy chứng từ tách, thùng gốc giữ nguyên.");
                            row["State"] = "ERR";
                            row["Message"] = "Chưa in xong tem mới: đã hủy chứng từ, thùng gốc giữ nguyên. Bấm TÁCH IN TEM để tách lại.";
                            // Chứng từ đã CANCELLED và các QR mới đã VOID: bỏ QR cũ và đổi khóa idempotency,
                            // nếu không lần bấm lại sẽ dùng lại chứng từ đã hủy ("Chỉ được thêm dòng khi chứng từ còn DRAFT").
                            row["NewQrs"] = string.Empty;
                            row["Key"] = "TACH-" + Guid.NewGuid().ToString("N");
                            failed++;
                            continue;
                        }
                        HandlingUnitOperationService.Post(draft.OperationId);
                        row["State"] = "DONE";
                        row["Message"] = "Đã tách " + qrs.Count + " tem mới; tem gốc đã khóa.";
                        ok++;
                        Changed = true;
                    }
                    catch (Exception ex)
                    {
                        row["State"] = "ERR";
                        row["Message"] = "Lỗi: " + ex.Message;
                        // Chứng từ của khóa này không còn DRAFT (đã hủy/ghi sổ ở lần trước): lần sau phải dùng khóa mới.
                        if (ex.Message.IndexOf("còn DRAFT", StringComparison.OrdinalIgnoreCase) >= 0)
                        {
                            row["NewQrs"] = string.Empty;
                            row["Key"] = "TACH-" + Guid.NewGuid().ToString("N");
                            row["Message"] = "Lỗi: chứng từ tách lần trước đã đóng. Bấm TÁCH IN TEM lần nữa để tách lại bằng chứng từ mới.";
                        }
                        failed++;
                    }
                }
            }
            finally
            {
                UseWaitCursor = false;
                _btnSplit.Enabled = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            }
            _lblStatus.Text = "Đã tách " + ok + "/" + todo.Count + " thùng" + (failed > 0 ? "; " + failed + " thùng lỗi (xem cột Trạng thái)." : ".");
        }

        private void ReprintSplit()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null || Txt(row, "State") != "DONE") { _lblStatus.Text = "Chọn dòng đã tách để in lại."; return; }
            PrintSafe(Txt(row, "NewQrs").Split(';').Where(x => x.Length > 0).ToList(), "Tem tách linh kiện");
        }

        /// <summary>In lại tem gốc (rách / không đọc được) với số lượng hiện có của thùng, không tách.</summary>
        private void ReprintSource()
        {
            DataRow row = _view.GetFocusedDataRow();
            string qr = row == null ? (_txtQr.Text ?? string.Empty).Trim() : Txt(row, "QrPayload");
            if (qr.Length == 0) { _lblStatus.Text = "Quét hoặc chọn một thùng để in lại tem gốc."; return; }
            PrintSafe(new List<string> { qr }, "In lại tem thùng linh kiện");
        }

        private void PrintSafe(IList<string> qrs, string title)
        {
            try { ComponentTemLabelPrinter.PrintCartons(this, _service, _site, qrs, title); }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Đã tách xong nhưng chưa in được tem: " + ex.Message + "\r\nDùng IN LẠI TEM ĐÃ TÁCH để in lại.",
                    "In tem", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void RemoveRow()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) return;
            _rows.Rows.Remove(row);
            int i = 1;
            foreach (DataRow r in _rows.Rows) r["STT"] = i++;
        }

        private static string Txt(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]).Trim();
        }

        private static decimal Dec(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0M : Convert.ToDecimal(row[name]);
        }

        private static int Int(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0 : Convert.ToInt32(row[name]);
        }
    }
}