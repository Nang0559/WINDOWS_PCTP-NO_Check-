using System;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.Utils;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// Xử lý thiếu hàng của một PO đã phát hành (migration 220): lưới dòng PO (đặt / đã nhận / đã chốt thiếu / còn chờ) và lưới tem/LOT.
    /// Chốt thiếu dòng · Cấp tem bù (giao bù khác quy cách, nhận dư, mở lại phần đã chốt) · Thu hồi tem chưa nhận.
    /// Nút chỉ bật khi thao tác có thể thành công; service kiểm lại quyền theo Site, SQL kiểm lại trạng thái thật.
    /// </summary>
    public sealed class FormComponentPoShortfall : XtraForm
    {
        private const string QtyFormat = "#,##0.###";

        private readonly IComponentPoShortfallService _service;
        private readonly long _purchaseOrderId;
        private readonly string _poNo;
        private readonly GridControl _linesGrid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _linesView;
        private readonly GridControl _lotsGrid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _lotsView;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, AutoSizeMode = LabelAutoSizeMode.None, Height = 24 };
        private readonly SimpleButton _shortClose = new SimpleButton { Text = "Chốt thiếu dòng…", Width = 140 };
        private readonly SimpleButton _reissue = new SimpleButton { Text = "Cấp tem bù…", Width = 120 };
        private readonly SimpleButton _void = new SimpleButton { Text = "Thu hồi tem…", Width = 120 };
        private int _poStatusCode;

        /// <summary>Đã có thay đổi dữ liệu: màn hình PO tải lại lưới khi đóng hộp thoại.</summary>
        public bool Changed { get; private set; }

        public FormComponentPoShortfall(IComponentPoShortfallService service, long purchaseOrderId, string poNo)
        {
            _service = service ?? throw new ArgumentNullException("service");
            if (purchaseOrderId <= 0) throw new ArgumentException("Yêu cầu mua hàng không hợp lệ.", "purchaseOrderId");
            _purchaseOrderId = purchaseOrderId;
            _poNo = poNo ?? purchaseOrderId.ToString(CultureInfo.InvariantCulture);
            _linesView = FvnGridLocalizer.Attach(new GridView(_linesGrid));
            _lotsView = FvnGridLocalizer.Attach(new GridView(_lotsGrid));
            Text = "Xử lý thiếu hàng - PO " + _poNo;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 700);
            MinimumSize = new Size(900, 520);
            KeyPreview = true;
            KeyDown += (s, e) => { if (e.KeyCode == Keys.F5) { e.Handled = true; Reload(); } };
            BuildUi();
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0), WrapContents = false };
            var reload = new SimpleButton { Text = "Tải lại (F5)", Width = 100 };
            reload.Click += (s, e) => Reload();
            _shortClose.Click += (s, e) => Guard(ShortCloseFocusedLine);
            _reissue.Click += (s, e) => Guard(ReissueFocusedLine);
            _void.Click += (s, e) => Guard(VoidFocusedLot);
            bar.Controls.AddRange(new Control[] { reload, _shortClose, _reissue, _void });

            ConfigureGrid(_linesGrid, _linesView);
            ConfigureGrid(_lotsGrid, _lotsView);
            _linesView.FocusedRowChanged += (s, e) => UpdateButtons();
            _lotsView.FocusedRowChanged += (s, e) => UpdateButtons();

            var split = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = false, SplitterPosition = 260 };
            var linesBox = new GroupControl { Text = "Dòng PO (chọn dòng để chốt thiếu / cấp tem bù)", Dock = DockStyle.Fill };
            linesBox.Controls.Add(_linesGrid);
            var lotsBox = new GroupControl { Text = "Tem / LOT của PO (chọn tem để thu hồi)", Dock = DockStyle.Fill };
            lotsBox.Controls.Add(_lotsGrid);
            split.Panel1.Controls.Add(linesBox);
            split.Panel2.Controls.Add(lotsBox);

            Controls.Add(split);
            Controls.Add(_status);
            Controls.Add(bar);
        }

        private static void ConfigureGrid(GridControl grid, GridView view)
        {
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
        }

        private void Reload()
        {
            long lineId = FocusedLineId();
            long lotId = FocusedLotId();
            DataTable lines = _service.ListLines(_purchaseOrderId);
            DataTable lots = _service.ListLots(_purchaseOrderId);
            _linesGrid.DataSource = lines;
            _lotsGrid.DataSource = lots;
            Caption(_linesView, "LineNo", "Dòng", 55, false);
            Caption(_linesView, "PurchaseOrderLineId", "Id dòng", 70, false);
            Caption(_linesView, "PartNo", "Mã vật tư", 150, false);
            Caption(_linesView, "PartDescription", "Tên phụ tùng", 220, false);
            Caption(_linesView, "UnitCode", "Đvt", 50, false);
            Caption(_linesView, "OrderQty", "SL đặt", 90, true);
            Caption(_linesView, "ReceivedQty", "Đã nhận", 90, true);
            Caption(_linesView, "ShortClosedQty", "Đã chốt thiếu", 100, true);
            Caption(_linesView, "OutstandingQty", "Còn chờ nhận", 100, true);
            Caption(_linesView, "ActiveIssuedQty", "SL trên tem hoạt động", 130, true);
            Caption(_linesView, "OpenLots", "Tem chờ nhận", 90, false);
            Caption(_linesView, "ShortCloseReason", "Lý do chốt thiếu", 240, false);
            Caption(_lotsView, "LineNo", "Dòng", 55, false);
            Caption(_lotsView, "PartNo", "Mã vật tư", 150, false);
            Caption(_lotsView, "LotNo", "LOT", 200, false);
            Caption(_lotsView, "TemNo", "Tem", 55, false);
            Caption(_lotsView, "IssuedQty", "SL tem", 90, true);
            Caption(_lotsView, "ReceivedQty", "Đã nhận", 90, true);
            Caption(_lotsView, "DiffQty", "Chênh lệch", 90, true);
            Caption(_lotsView, "LotStatus", "Trạng thái", 130, false);
            Caption(_lotsView, "OriginalIssuedQty", "SL tem gốc", 100, true);
            Caption(_lotsView, "IsPrinted", "Đã in", 60, false);
            Hide(_lotsView, "ComponentLotId");
            Hide(_lotsView, "PurchaseOrderLineId");
            FocusRow(_linesView, "PurchaseOrderLineId", lineId);
            FocusRow(_lotsView, "ComponentLotId", lotId);
            _poStatusCode = ReadPoStatus();
            UpdateButtons();
        }

        private int ReadPoStatus()
        {
            // Trạng thái PO suy ra từ dữ liệu vừa nạp: còn nhận được gì không. SQL vẫn kiểm lại trạng thái thật khi thực hiện.
            DataTable lines = _linesGrid.DataSource as DataTable;
            if (lines == null) return ComponentPoStatus.Released;
            bool anyReceived = false, anyOutstanding = false;
            foreach (DataRow r in lines.Rows)
            {
                if (Convert.ToDecimal(r["ReceivedQty"], CultureInfo.InvariantCulture) > 0) anyReceived = true;
                if (Convert.ToDecimal(r["OutstandingQty"], CultureInfo.InvariantCulture) > 0) anyOutstanding = true;
            }
            if (!anyReceived) return ComponentPoStatus.Released;
            return anyOutstanding ? ComponentPoStatus.PartiallyReceived : ComponentPoStatus.Received;
        }

        private void UpdateButtons()
        {
            DataRow line = _linesView.GetFocusedDataRow();
            DataRow lot = _lotsView.GetFocusedDataRow();
            decimal outstanding = line == null ? 0 : Convert.ToDecimal(line["OutstandingQty"], CultureInfo.InvariantCulture);
            _shortClose.Enabled = line != null && outstanding > 0 && ComponentPoShortfallRules.CanShortCloseLine(_poStatusCode);
            _reissue.Enabled = line != null && ComponentPoShortfallRules.CanReissue(_poStatusCode);
            _void.Enabled = lot != null && ComponentPoShortfallRules.CanVoidLot(_poStatusCode,
                Convert.ToString(lot["LotStatus"]), Convert.ToDecimal(lot["ReceivedQty"], CultureInfo.InvariantCulture));
        }

        private void ShortCloseFocusedLine()
        {
            DataRow line = _linesView.GetFocusedDataRow();
            if (line == null) throw new InvalidOperationException("Chưa chọn dòng PO.");
            decimal outstanding = Convert.ToDecimal(line["OutstandingQty"], CultureInfo.InvariantCulture);
            string reason = XtraInputBox.Show("Nhà cung cấp không giao thêm " + outstanding.ToString("#,##0.###", CultureInfo.InvariantCulture)
                + " của dòng " + line["LineNo"] + " (" + line["PartNo"] + ").\r\nNhập lý do chốt thiếu (bắt buộc):",
                "Chốt thiếu dòng " + line["LineNo"], string.Empty);
            if (string.IsNullOrWhiteSpace(reason)) return;
            _service.ShortCloseLine(Convert.ToInt64(line["PurchaseOrderLineId"], CultureInfo.InvariantCulture), reason);
            Changed = true;
            Reload();
            SetStatus("Đã chốt thiếu dòng " + line["LineNo"] + ".");
        }

        private void ReissueFocusedLine()
        {
            DataRow line = _linesView.GetFocusedDataRow();
            if (line == null) throw new InvalidOperationException("Chưa chọn dòng PO.");
            using (var dialog = new ReissueDialog(Convert.ToString(line["LineNo"]), Convert.ToString(line["PartNo"]),
                Convert.ToDecimal(line["ShortClosedQty"], CultureInfo.InvariantCulture) > 0))
            {
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                DataTable result = _service.ReissueRemaining(Convert.ToInt64(line["PurchaseOrderLineId"], CultureInfo.InvariantCulture),
                    dialog.Reason, dialog.PackQty, dialog.ReplaceUnreceived, dialog.ReopenShortClosed, dialog.ExtraQty);
                Changed = true;
                Reload();
                SetStatus("Đã cấp " + result.Rows.Count + " tem mới cho dòng " + line["LineNo"] + ". Bấm \"In tem\" ở màn hình PO để in.");
            }
        }

        private void VoidFocusedLot()
        {
            DataRow lot = _lotsView.GetFocusedDataRow();
            if (lot == null) throw new InvalidOperationException("Chưa chọn tem.");
            string reason = XtraInputBox.Show("Thu hồi tem " + lot["LotNo"] + " #" + lot["TemNo"] + ".\r\nTem đã in phải được thu lại khỏi thùng hàng. Nhập lý do (bắt buộc):",
                "Thu hồi tem", string.Empty);
            if (string.IsNullOrWhiteSpace(reason)) return;
            _service.VoidLot(Convert.ToInt64(lot["ComponentLotId"], CultureInfo.InvariantCulture), reason);
            Changed = true;
            Reload();
            SetStatus("Đã thu hồi tem " + lot["LotNo"] + " #" + lot["TemNo"] + ". QR này không còn nhận được.");
        }

        private void Guard(Action action)
        {
            try { action(); }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void SetStatus(string text) { _status.Text = text; }

        private long FocusedLineId()
        {
            DataRow r = _linesView.GetFocusedDataRow();
            return r == null ? 0 : Convert.ToInt64(r["PurchaseOrderLineId"], CultureInfo.InvariantCulture);
        }

        private long FocusedLotId()
        {
            DataRow r = _lotsView.GetFocusedDataRow();
            return r == null ? 0 : Convert.ToInt64(r["ComponentLotId"], CultureInfo.InvariantCulture);
        }

        private static void FocusRow(GridView view, string keyColumn, long key)
        {
            if (key <= 0) return;
            for (int i = 0; i < view.RowCount; i++)
            {
                DataRow r = view.GetDataRow(i);
                if (r != null && Convert.ToInt64(r[keyColumn], CultureInfo.InvariantCulture) == key) { view.FocusedRowHandle = i; return; }
            }
        }

        private static void Hide(GridView view, string name)
        {
            if (view.Columns[name] != null) view.Columns[name].Visible = false;
        }

        private static void Caption(GridView view, string name, string caption, int width, bool qty)
        {
            var col = view.Columns[name];
            if (col == null) return;
            col.Caption = caption;
            col.Width = width;
            if (qty)
            {
                col.DisplayFormat.FormatType = FormatType.Numeric;
                col.DisplayFormat.FormatString = QtyFormat;
            }
        }

        /// <summary>Hỏi các lựa chọn khi cấp tem bù cho một dòng.</summary>
        private sealed class ReissueDialog : XtraForm
        {
            private readonly SpinEdit _pack = new SpinEdit { Width = 160 };
            private readonly SpinEdit _extra = new SpinEdit { Width = 160 };
            private readonly CheckEdit _replace = new CheckEdit { Text = "Thu hồi các tem chưa nhận rồi cấp lại (giao bù khác quy cách)", Width = 520 };
            private readonly CheckEdit _reopen = new CheckEdit { Text = "Mở lại phần đã chốt thiếu (nhà cung cấp quyết định giao bù)", Width = 520 };
            private readonly MemoEdit _reason = new MemoEdit { Width = 520, Height = 70 };

            public ReissueDialog(string lineNo, string partNo, bool hasShortClosed)
            {
                Text = "Cấp tem bù - dòng " + lineNo + " (" + partNo + ")";
                StartPosition = FormStartPosition.CenterParent;
                FormBorderStyle = FormBorderStyle.FixedDialog;
                MaximizeBox = false; MinimizeBox = false;
                ClientSize = new Size(560, 330);
                _pack.Properties.MinValue = 0; _pack.Properties.MaxValue = 100000000; _pack.Properties.Increment = 1;
                _pack.Properties.DisplayFormat.FormatType = FormatType.Numeric; _pack.Properties.DisplayFormat.FormatString = QtyFormat;
                _extra.Properties.MinValue = 0; _extra.Properties.MaxValue = 100000000; _extra.Properties.Increment = 1;
                _extra.Properties.DisplayFormat.FormatType = FormatType.Numeric; _extra.Properties.DisplayFormat.FormatString = QtyFormat;
                _reopen.Enabled = hasShortClosed;

                var table = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, Padding = new Padding(12), AutoSize = false };
                table.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 190));
                table.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
                table.Controls.Add(new LabelControl { Text = "SL / thùng (0 = theo quy cách):", AutoSizeMode = LabelAutoSizeMode.None, Width = 185 }, 0, 0);
                table.Controls.Add(_pack, 1, 0);
                table.Controls.Add(new LabelControl { Text = "Nhận thêm (nhận dư):", AutoSizeMode = LabelAutoSizeMode.None, Width = 185 }, 0, 1);
                table.Controls.Add(_extra, 1, 1);
                table.Controls.Add(_replace, 0, 2); table.SetColumnSpan(_replace, 2);
                table.Controls.Add(_reopen, 0, 3); table.SetColumnSpan(_reopen, 2);
                table.Controls.Add(new LabelControl { Text = "Lý do (bắt buộc):" }, 0, 4);
                table.Controls.Add(_reason, 0, 5); table.SetColumnSpan(_reason, 2);

                var ok = new SimpleButton { Text = "Cấp tem", DialogResult = DialogResult.None, Width = 100 };
                var cancel = new SimpleButton { Text = "Hủy", DialogResult = DialogResult.Cancel, Width = 100 };
                ok.Click += (s, e) =>
                {
                    if (string.IsNullOrWhiteSpace(_reason.Text)) { XtraMessageBox.Show(this, "Bắt buộc nhập lý do.", Text); return; }
                    DialogResult = DialogResult.OK;
                };
                var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 44, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(8) };
                buttons.Controls.Add(cancel);
                buttons.Controls.Add(ok);
                Controls.Add(table);
                Controls.Add(buttons);
                AcceptButton = null;
                CancelButton = cancel;
            }

            public string Reason { get { return _reason.Text.Trim(); } }
            public decimal? PackQty { get { decimal v = _pack.Value; return v > 0 ? (decimal?)v : null; } }
            public decimal ExtraQty { get { return _extra.Value; } }
            public bool ReplaceUnreceived { get { return _replace.Checked; } }
            public bool ReopenShortClosed { get { return _reopen.Checked && _reopen.Enabled; } }
        }
    }
}
