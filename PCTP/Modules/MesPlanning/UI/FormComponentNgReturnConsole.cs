using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.MesPlanning;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Console NG linh kiện gắn với phiếu xử lý bất thường chung.
    /// Tồn kho chỉ ghi qua MES canonical; không dùng SlotLot/StockTP.
    /// </summary>
    public sealed class FormComponentNgReturnConsole : XtraForm
    {
        private const string ReceiveFunction = "MES.COMPONENT_NG_RECEIVE";
        private const string DemandFunction = "MES.COMPONENT_DEMAND";
        private const string IssueFunction = "MES.COMPONENT_ISSUE";
        private static readonly Size DesignMin = new Size(1060, 720);

        private readonly IComponentNgReturnService _service;
        private readonly long? _planLineId;
        private readonly long? _orderId;
        private readonly long? _lotId;
        private readonly string _frameworkTicket;   // mã phiếu do khung Xử lý hàng lỗi truyền sang

        private readonly XtraScrollableControl _scroll = new XtraScrollableControl();
        private readonly TextEdit _siteCode = new TextEdit();
        private readonly TextEdit _ticket = new TextEdit();
        private readonly TextEdit _reason = new TextEdit();
        private readonly ComboBoxEdit _openTickets = new ComboBoxEdit();
        private readonly CheckEdit _showClosed = new CheckEdit { Text = "Cả phiếu đã xong" };
        private readonly List<string> _openTicketNos = new List<string>();
        private readonly SimpleButton _newTicketBtn = Button("TẠO PHIẾU NG MỚI");
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly LabelControl _status = Hint();

        // 1. WIP -> PART quarantine
        private readonly TextEdit _qr = new TextEdit();
        private readonly TextEdit _qty = new TextEdit();
        private readonly SearchLookUpEdit _fromSlot = new SearchLookUpEdit();
        private readonly SearchLookUpEdit _quarantineSlot = new SearchLookUpEdit();
        private readonly LabelControl _qrInfo = Hint();
        private readonly SimpleButton _resolveBtn = Button("TRA CỨU");
        private readonly SimpleButton _receiveBtn = Button("TIẾP NHẬN && CÁCH LY");
        private DataRow _carton;

        // 2. Scrap genealogy
        private readonly SearchLookUpEdit _consumeEvent = new SearchLookUpEdit();
        private readonly TextEdit _scrapQty = new TextEdit();
        private readonly TextEdit _scrapReason = new TextEdit();
        private readonly LabelControl _consumeInfo = Hint();
        private readonly SimpleButton _scrapBtn = Button("GHI SCRAP TRUY VẾT");

        // 3. Disposition
        private readonly ComboBoxEdit _disposition = new ComboBoxEdit();
        private readonly SearchLookUpEdit _disposeSlot = new SearchLookUpEdit();
        private readonly TextEdit _note = new TextEdit();
        private readonly LabelControl _lineInfo = Hint();
        private readonly SimpleButton _disposeBtn = Button("XÁC NHẬN XỬ LÝ DÒNG NG");

        // 4. Replacement
        private readonly SearchLookUpEdit _replacement = new SearchLookUpEdit();
        private readonly TextEdit _issueQr = new TextEdit();
        private readonly SearchLookUpEdit _issueFrom = new SearchLookUpEdit();
        private readonly SearchLookUpEdit _issueTo = new SearchLookUpEdit();
        private readonly TextEdit _issueQty = new TextEdit();
        private readonly LabelControl _issueInfo = Hint();
        private readonly SimpleButton _createReplBtn = Button("TẠO YÊU CẦU GIAO BÙ");
        private readonly SimpleButton _resolveIssueBtn = Button("TRA CỨU");
        private readonly SimpleButton _issueBtn = Button("KHO XUẤT GIAO BÙ");
        private readonly SimpleButton _closeReplBtn = Button("ĐÓNG YÊU CẦU (SX ĐÃ DÙNG)");
        private DataRow _issueCarton;
        private DataTable _replacementLines;

        // Giữ nguyên key cho tới khi thao tác thành công: bấm lại sau timeout không ghi sổ hai lần.
        private readonly Dictionary<string, string> _idempotency = new Dictionary<string, string>();
        private long _ngReturnId;
        private string _ngStatus;
        private long _requestId;          // yêu cầu giao bù của phiếu đang mở
        private bool _contextMismatch;
        private bool _changed;
        private bool _busy;
        private bool _loading;

        public FormComponentNgReturnConsole(string siteCode, long? productionPlanLineId, string defectTicketNo = null,
            long? productionOrderId = null, long? productionLotId = null)
        {
            _planLineId = Positive(productionPlanLineId);
            _orderId = Positive(productionOrderId);
            _lotId = Positive(productionLotId);
            _frameworkTicket = string.IsNullOrWhiteSpace(defectTicketNo) ? null : defectTicketNo.Trim();
            _service = new ComponentNgReturnService();
            SuspendLayout();
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            Text = "MES - Xử lý linh kiện NG / cách ly PART / giao bù";
            StartPosition = FormStartPosition.CenterParent;
            ClientSize = new Size(1300, 800);
            BuildUi();
            ResumeLayout(false);
            _siteCode.Text = siteCode ?? string.Empty;
            _siteCode.Properties.ReadOnly = !string.IsNullOrWhiteSpace(siteCode);
            _ticket.Text = _frameworkTicket ?? string.Empty;
            WireEvents();
            UpdateState();
        }

        protected override void OnLoad(EventArgs e)
        {
            base.OnLoad(e);
            FitToScreen();
            if (!string.IsNullOrWhiteSpace(_siteCode.Text)) Safe(LoadSite);
            else _status.Text = "Nhập SiteCode (VN2W...) rồi Tab để tải dữ liệu.";
        }

        protected override void OnDpiChanged(DpiChangedEventArgs e)
        {
            base.OnDpiChanged(e);
            FitToScreen();
        }

        /// <summary>Cửa sổ không lớn hơn vùng làm việc; thiếu chỗ thì cuộn thay vì cắt nút.</summary>
        private void FitToScreen()
        {
            float k = DeviceDpi / 96f;
            Rectangle area = Screen.FromControl(this).WorkingArea;
            _scroll.AutoScrollMinSize = new Size((int)(DesignMin.Width * k), (int)(DesignMin.Height * k));
            MinimumSize = new Size(Math.Min((int)(900 * k), area.Width), Math.Min((int)(600 * k), area.Height));
            if (WindowState != FormWindowState.Normal) return;
            Size = new Size(Math.Min(Width, area.Width), Math.Min(Height, area.Height));
            Location = new Point(Math.Max(area.Left, Math.Min(Left, area.Right - Width)), Math.Max(area.Top, Math.Min(Top, area.Bottom - Height)));
        }

        // ---------------------------------------------------------------- layout
        private void BuildUi()
        {
            var root = Table(1);
            root.Dock = DockStyle.Fill; root.AutoSize = false; root.Padding = new Padding(8);
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            var header = Table(6);
            float[] widths = { 0, 40, 0, 60, 0, 0 };
            header.ColumnStyles.Clear();
            foreach (float w in widths) header.ColumnStyles.Add(w > 0 ? new ColumnStyle(SizeType.Percent, w) : new ColumnStyle(SizeType.AutoSize));
            _ticket.Properties.ReadOnly = true;
            _ticket.Properties.NullValuePrompt = "Tự sinh khi tạo phiếu";
            _reason.Properties.NullValuePrompt = "Mô tả nguyên nhân / hiện tượng";
            _reason.Properties.MaxLength = 400;
            _siteCode.Properties.NullValuePrompt = "SiteCode";
            _siteCode.MinimumSize = new Size(100, 0);
            _openTickets.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _openTickets.Properties.NullValuePrompt = "Chọn phiếu NG đã tạo";
            header.Controls.Add(Caption("Mã phiếu xử lý lỗi"), 0, 0); header.Controls.Add(Stretch(_ticket), 1, 0);
            header.Controls.Add(Caption("Lý do NG"), 2, 0); header.Controls.Add(Stretch(_reason), 3, 0);
            header.Controls.Add(_newTicketBtn, 4, 0); header.Controls.Add(Stretch(_siteCode), 5, 0);
            header.Controls.Add(Caption("Phiếu đã tạo"), 0, 1); header.Controls.Add(Stretch(_openTickets), 1, 1);
            header.SetColumnSpan(_openTickets, 3);
            header.Controls.Add(_showClosed, 4, 1); header.SetColumnSpan(_showClosed, 2);

            _grid.Dock = DockStyle.Fill; _grid.MainView = _view; _grid.ViewCollection.Add(_view);
            _grid.MinimumSize = new Size(0, 140);
            _view.GridControl = _grid; _view.OptionsBehavior.Editable = false; _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ShowAutoFilterRow = true; _view.OptionsView.ColumnAutoWidth = false;

            var actions = Table(2);

            var g1 = Table(4);
            AddField(g1, 0, 0, "QR thùng FVN v3 / mã tem (Enter)", _qr, 3); g1.Controls.Add(_resolveBtn, 3, 1);
            AddFull(g1, _qrInfo, 2);
            AddField(g1, 0, 3, "Số lượng NG (nguyên thùng)", _qty, 1);
            AddField(g1, 1, 3, "Slot WIP nguồn", _fromSlot, 1);
            AddField(g1, 2, 3, "Slot PART cách ly", _quarantineSlot, 1);
            g1.Controls.Add(_receiveBtn, 3, 4);
            _qty.Properties.ReadOnly = true;

            var g2 = Table(4);
            AddField(g2, 0, 0, "Lần tiêu hao của lệnh / LOT", _consumeEvent, 4);
            AddFull(g2, _consumeInfo, 2);
            AddField(g2, 0, 3, "Số lượng NG", _scrapQty, 1);
            AddField(g2, 1, 3, "Lý do scrap", _scrapReason, 2);
            g2.Controls.Add(_scrapBtn, 3, 4);

            var g3 = Table(4);
            AddFull(g3, _lineInfo, 0);
            AddField(g3, 0, 1, "Disposition", _disposition, 1);
            AddField(g3, 1, 1, "Slot PART nhận lại (RELEASE)", _disposeSlot, 3);
            AddField(g3, 0, 3, "Lý do xử lý", _note, 3);
            g3.Controls.Add(_disposeBtn, 3, 4);
            _disposition.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _disposition.Properties.Items.AddRange(new object[] { "RETURN_SUPPLIER", "SCRAP", "RELEASE" });
            _disposition.SelectedIndex = 0;

            var g4 = Table(4);
            AddField(g4, 0, 0, "Yêu cầu giao bù đang mở", _replacement, 3); g4.Controls.Add(_createReplBtn, 3, 1);
            AddField(g4, 0, 2, "QR thùng FVN v3 / mã tem (Enter)", _issueQr, 3); g4.Controls.Add(_resolveIssueBtn, 3, 3);
            AddFull(g4, _issueInfo, 4);
            AddField(g4, 0, 5, "Slot PART", _issueFrom, 1);
            AddField(g4, 1, 5, "Slot WIP", _issueTo, 2);
            AddField(g4, 3, 5, "Số lượng (nguyên thùng)", _issueQty, 1);
            g4.Controls.Add(_issueBtn, 0, 7); g4.SetColumnSpan(_issueBtn, 2);
            g4.Controls.Add(_closeReplBtn, 2, 7); g4.SetColumnSpan(_closeReplBtn, 2);
            _issueQty.Properties.ReadOnly = true;

            SetNullText("Chọn slot WIP", _fromSlot, _issueTo);
            SetNullText("Chọn slot PART", _quarantineSlot, _disposeSlot, _issueFrom);
            SetNullText("Chọn lần tiêu hao", _consumeEvent);
            SetNullText("Chọn yêu cầu giao bù", _replacement);

            actions.Controls.Add(Group("1. NG CHƯA TIÊU HAO - WIP → PART QUARANTINE", g1), 0, 0);
            actions.Controls.Add(Group("2. NG PHÁT HIỆN SAU TIÊU HAO - SCRAP GENEALOGY", g2), 1, 0);
            actions.Controls.Add(Group("3. QUYẾT ĐỊNH QC / KHO CHO DÒNG ĐANG CHỌN", g3), 0, 1);
            actions.Controls.Add(Group("4. GIAO BÙ - QR thùng, PART → WIP", g4), 1, 1);

            var bottom = Table(4);
            bottom.ColumnStyles.Clear();
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            var supplierBtn = Button("GIAO BÙ NCC");
            supplierBtn.Click += (s, e) => Safe(OpenSupplierReplacement);
            var refresh = Button("LÀM MỚI");
            refresh.Click += (s, e) => Safe(LoadSite);
            var close = Button("ĐÓNG");
            close.Click += (s, e) => Close();
            bottom.Controls.Add(supplierBtn, 0, 0); bottom.Controls.Add(_status, 1, 0);
            bottom.Controls.Add(refresh, 2, 0); bottom.Controls.Add(close, 3, 0);

            root.Controls.Add(header, 0, 0); root.Controls.Add(_grid, 0, 1);
            root.Controls.Add(actions, 0, 2); root.Controls.Add(bottom, 0, 3);
            _scroll.Dock = DockStyle.Fill;
            _scroll.Controls.Add(root);
            Controls.Add(_scroll);
        }

        private static TableLayoutPanel Table(int columns)
        {
            var t = new TableLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, ColumnCount = columns };
            for (int i = 0; i < columns; i++) t.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f / columns));
            return t;
        }

        private static GroupBox Group(string caption, Control body)
        {
            var g = new GroupBox { Text = caption, Dock = DockStyle.Fill, AutoSize = true, Padding = new Padding(6) };
            g.Controls.Add(body);
            return g;
        }

        private static SimpleButton Button(string text)
        {
            return new SimpleButton { Text = text, Size = new Size(190, 32), MinimumSize = new Size(110, 32), Anchor = AnchorStyles.Left | AnchorStyles.Right };
        }

        private static LabelControl Hint()
        {
            var l = new LabelControl { AutoSizeMode = LabelAutoSizeMode.Vertical, Anchor = AnchorStyles.Left | AnchorStyles.Right };
            l.Appearance.ForeColor = Color.DarkSlateBlue;
            l.Appearance.Options.UseForeColor = true;
            return l;
        }

        private static LabelControl Caption(string text) { return new LabelControl { Text = text, Anchor = AnchorStyles.Left }; }
        private static Control Stretch(Control c) { c.Anchor = AnchorStyles.Left | AnchorStyles.Right; return c; }

        private static void AddField(TableLayoutPanel host, int col, int row, string caption, Control editor, int span)
        {
            var label = Caption(caption);
            host.Controls.Add(label, col, row); host.SetColumnSpan(label, span);
            host.Controls.Add(Stretch(editor), col, row + 1); host.SetColumnSpan(editor, span);
        }

        private static void AddFull(TableLayoutPanel host, Control c, int row)
        {
            host.Controls.Add(c, 0, row); host.SetColumnSpan(c, host.ColumnCount);
        }

        private static void SetNullText(string text, params SearchLookUpEdit[] editors)
        {
            foreach (var e in editors) { e.Properties.NullText = text; e.Properties.PopupFormMinSize = new Size(640, 300); }
        }

        private static void Bind(SearchLookUpEdit editor, DataTable data, string value, string display, params string[] hidden)
        {
            editor.EditValue = null;
            editor.Properties.DataSource = data;
            editor.Properties.ValueMember = value;
            editor.Properties.DisplayMember = display;
            editor.Properties.PopulateViewColumns();
            foreach (string name in hidden.Concat(new[] { value, display }))
            {
                var column = editor.Properties.View.Columns[name];
                if (column != null) column.Visible = false;
            }
        }

        // ---------------------------------------------------------------- events + state
        private void WireEvents()
        {
            _newTicketBtn.Click += (s, e) => Safe(CreateTicket);
            _siteCode.Leave += (s, e) => { if (!_siteCode.Properties.ReadOnly && !string.IsNullOrWhiteSpace(_siteCode.Text)) Safe(LoadSite); };
            _showClosed.CheckedChanged += (s, e) => Safe(LoadContextTickets);
            _openTickets.SelectedIndexChanged += (s, e) =>
            {
                int i = _openTickets.SelectedIndex;
                if (_loading || i < 0 || i >= _openTicketNos.Count) return;
                _ticket.Text = _openTicketNos[i];
                Safe(LoadTicket);
            };
            _view.FocusedRowChanged += (s, e) => UpdateState();

            _qr.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; Safe(ResolveNgCarton); } };
            _resolveBtn.Click += (s, e) => Safe(ResolveNgCarton);
            _qr.EditValueChanged += (s, e) => { if (_carton != null) { ClearNgCarton(); UpdateState(); } };
            _receiveBtn.Click += (s, e) => Safe(ReceiveWip);

            _consumeEvent.EditValueChanged += (s, e) => UpdateState();
            _scrapQty.EditValueChanged += (s, e) => UpdateState();
            _scrapReason.EditValueChanged += (s, e) => UpdateState();
            _scrapBtn.Click += (s, e) => Safe(ScrapConsumed);

            _disposition.SelectedIndexChanged += (s, e) => UpdateState();
            _disposeSlot.EditValueChanged += (s, e) => UpdateState();
            _note.EditValueChanged += (s, e) => UpdateState();
            _disposeBtn.Click += (s, e) => Safe(DisposeSelected);

            _createReplBtn.Click += (s, e) => Safe(CreateReplacement);
            _replacement.EditValueChanged += (s, e) => UpdateState();
            _issueQr.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; Safe(ResolveIssueCarton); } };
            _resolveIssueBtn.Click += (s, e) => Safe(ResolveIssueCarton);
            _issueQr.EditValueChanged += (s, e) => { if (_issueCarton != null) { ClearIssueCarton(); UpdateState(); } };
            _fromSlot.EditValueChanged += (s, e) => UpdateState();
            _quarantineSlot.EditValueChanged += (s, e) => UpdateState();
            _issueFrom.EditValueChanged += (s, e) => UpdateState();
            _issueTo.EditValueChanged += (s, e) => UpdateState();
            _issueBtn.Click += (s, e) => Safe(IssueReplacement);
            _closeReplBtn.Click += (s, e) => Safe(CloseReplacement);

            FormClosing += (s, e) =>
            {
                if (_busy) { e.Cancel = true; return; }
                DialogResult = _changed ? DialogResult.OK : DialogResult.Cancel;
            };
        }

        private static bool Can(string function, string action)
        {
            return UserSession.Current != null && UserSession.Current.HasPermission(function, action);
        }

        private static bool CanAny(string function)
        {
            return new[] { "VIEW", "CREATE", "CONFIRM", "APPROVE" }.Any(a => Can(function, a));
        }

        /// <summary>Một nơi duy nhất quyết định Enable/Disable; SP vẫn kiểm lại toàn bộ.</summary>
        private void UpdateState()
        {
            bool site = !string.IsNullOrWhiteSpace(_siteCode.Text);
            bool hasContext = _planLineId.HasValue || _orderId.HasValue || _lotId.HasValue;
            bool frameworkPending = _frameworkTicket != null && _ngReturnId == 0 && _ticket.Text == _frameworkTicket;
            _newTicketBtn.Text = frameworkPending ? "TẠO HỒ SƠ NG" : "TẠO PHIẾU NG MỚI";
            _newTicketBtn.Enabled = !_busy && site && (hasContext || frameworkPending) && Can(ReceiveFunction, "CREATE");

            bool open = _ngReturnId > 0 && !_contextMismatch && _ngStatus != "DISPOSED" && _ngStatus != "CANCELLED";
            bool canAddLine = open && _requestId == 0 && Can(ReceiveFunction, "CONFIRM");

            _qr.Enabled = _resolveBtn.Enabled = !_busy && canAddLine;
            _fromSlot.Enabled = _quarantineSlot.Enabled = canAddLine && _carton != null;
            _receiveBtn.Enabled = !_busy && canAddLine && _carton != null && Id(_fromSlot) > 0 && Id(_quarantineSlot) > 0;

            _consumeEvent.Enabled = _scrapQty.Enabled = _scrapReason.Enabled = canAddLine;
            DataRowView ev = SelectedRow(_consumeEvent);
            decimal left = ev == null ? 0 : Convert.ToDecimal(ev["ConLai"]);
            decimal q;
            bool qtyOk = TryQty(_scrapQty.Text, out q) && q <= left;
            _consumeInfo.Text = ev == null ? "Chỉ hiện lần tiêu hao còn số lượng để scrap."
                : "Đã dùng " + ev["DaDung"] + " | đã scrap " + ev["DaScrap"] + " | còn " + ev["ConLai"] +
                  (_scrapQty.Text.Length > 0 && !qtyOk ? "  → SỐ LƯỢNG NG KHÔNG HỢP LỆ" : string.Empty);
            _scrapBtn.Enabled = !_busy && canAddLine && qtyOk && !string.IsNullOrWhiteSpace(_scrapReason.Text);

            DataRow line = _view.GetFocusedDataRow();
            bool pending = line != null && Convert.ToString(line["SourceType"]) == "WIP_UNCONSUMED" && line["Disposition"] == DBNull.Value;
            bool release = Convert.ToString(_disposition.EditValue) == "RELEASE";
            _lineInfo.Text = line == null ? "Chưa chọn dòng NG trên lưới."
                : "Dòng #" + line["NgReturnLineId"] + " | " + line["PartNo"] + " | " + line["Quantity"] +
                  (pending ? string.Empty : " | không còn chờ xử lý") +
                  (release && _requestId > 0 ? " | đã có yêu cầu giao bù: không được RELEASE" : string.Empty);
            bool canDispose = _ngReturnId > 0 && !_contextMismatch && pending && Can(ReceiveFunction, "APPROVE");
            _disposition.Enabled = _note.Enabled = canDispose;
            _disposeSlot.Enabled = canDispose && release;
            _disposeBtn.Enabled = !_busy && canDispose && !string.IsNullOrWhiteSpace(_note.Text) &&
                                  (!release || (_requestId == 0 && Id(_disposeSlot) > 0));

            _createReplBtn.Enabled = !_busy && _ngReturnId > 0 && !_contextMismatch && _requestId == 0 &&
                                     _view.DataRowCount > 0 && Can(DemandFunction, "CREATE");
            DataRowView req = SelectedRow(_replacement);
            string reqStatus = req == null ? null : Convert.ToString(req["Status"]);
            bool issuable = (reqStatus == "REQUESTED" || reqStatus == "PARTIAL") && Can(IssueFunction, "CONFIRM");
            _replacement.Enabled = !_busy && site;
            _issueQr.Enabled = _resolveIssueBtn.Enabled = !_busy && issuable;
            _issueFrom.Enabled = _issueTo.Enabled = issuable && _issueCarton != null;
            string block = IssueBlockReason();
            if (_issueCarton != null) _issueInfo.Text = CartonText(_issueCarton) + (block == null ? string.Empty : "  → " + block);
            else _issueInfo.Text = req == null ? "Chọn yêu cầu, rồi quét thùng." : "Linh kiện: " + req["LinhKien"] + " | đã cấp " + req["DaCap"] + " / " + req["YeuCau"];
            _issueBtn.Enabled = !_busy && issuable && block == null && Id(_issueFrom) > 0 && Id(_issueTo) > 0;
            _closeReplBtn.Enabled = !_busy && reqStatus == "ISSUED" && Can(DemandFunction, "CREATE");
        }

        private string IssueBlockReason()
        {
            if (_issueCarton == null) return "Chưa quét thùng.";
            long request = Id(_replacement);
            if (request <= 0 || _replacementLines == null) return "Chưa chọn yêu cầu.";
            decimal packed = Convert.ToDecimal(_issueCarton["PackedQty"]);
            if (Convert.ToDecimal(_issueCarton["PartNotIssuedQty"]) != packed) return "Thùng không còn nguyên tại PART.";
            DataRow line = _replacementLines.Select("ComponentRequestId = " + request)
                .FirstOrDefault(x => Convert.ToString(x["ComponentPartNo"]) == Convert.ToString(_issueCarton["PartNo"]));
            if (line == null) return "Thùng không khớp linh kiện còn thiếu.";
            if (packed > Convert.ToDecimal(line["OpenQty"])) return "Thùng lớn hơn số còn thiếu (" + line["OpenQty"] + "): tách thùng trước.";
            return null;
        }

        // ---------------------------------------------------------------- load
        private void LoadSite()
        {
            string site = CurrentSite();
            _loading = true;
            try
            {
                Bind(_fromSlot, _service.LookupSlots(site, "WIP", null), "SlotId", "SlotDisplay");
                Bind(_issueTo, _service.LookupSlots(site, "WIP", null), "SlotId", "SlotDisplay");
                DataTable part = _service.LookupSlots(site, "PART", null);
                Bind(_quarantineSlot, part, "SlotId", "SlotDisplay", "TonPartTaiLocation");
                Bind(_disposeSlot, part.Copy(), "SlotId", "SlotDisplay", "TonPartTaiLocation");
                Bind(_issueFrom, part.Copy(), "SlotId", "SlotDisplay", "TonPartTaiLocation");
                ClearNgCarton(); ClearIssueCarton();
                LoadReplacements();
            }
            finally { _loading = false; }
            LoadContextTickets();
            if (!string.IsNullOrWhiteSpace(_ticket.Text)) LoadTicket();
        }

        private void LoadReplacements()
        {
            long keep = Id(_replacement);
            DataSet ds = _service.LookupReplacements(CurrentSite());
            _replacementLines = ds.Tables.Count > 1 ? ds.Tables[1] : null;
            Bind(_replacement, ds.Tables[0], "ComponentRequestId", "Display");
            if (keep <= 0) keep = _requestId;
            if (ds.Tables[0].Select("ComponentRequestId = " + keep).Length > 0) _replacement.EditValue = keep;
        }

        /// <summary>Phiếu NG của dòng kế hoạch / lệnh đang chọn (không có ngữ cảnh: toàn Site).</summary>
        private void LoadContextTickets()
        {
            if (string.IsNullOrWhiteSpace(_siteCode.Text)) return;
            // Kho PART chỉ có quyền xuất vẫn dùng được mục 4.
            if (!CanAny(ReceiveFunction) && !CanAny(DemandFunction)) return;
            _openTicketNos.Clear();
            bool was = _loading; _loading = true;
            try
            {
                _openTickets.Properties.Items.Clear();
                _openTickets.EditValue = null;
                DataTable t = _service.ListByContext(CurrentSite(), _planLineId, _orderId, !_showClosed.Checked);
                foreach (DataRow r in t.Rows)
                {
                    if (_lotId.HasValue && r["ProductionLotId"] != DBNull.Value && Convert.ToInt64(r["ProductionLotId"]) != _lotId.Value) continue;
                    _openTicketNos.Add(Convert.ToString(r["DefectTicketNo"]));
                    _openTickets.Properties.Items.Add(Convert.ToString(r["DefectTicketNo"]) + " | " + Convert.ToString(r["NgReturnNo"]) +
                        " | " + Convert.ToString(r["NgStatus"]) + " | còn " + Convert.ToString(r["PendingLineCount"]) + " dòng chờ xử lý" +
                        (r["ReplacementStatus"] == DBNull.Value ? string.Empty : " | giao bù " + Convert.ToString(r["ReplacementStatus"])));
                }
                if (_ngReturnId == 0)
                    _status.Text = _openTicketNos.Count == 0
                        ? "Chưa có phiếu NG đang mở. Bấm TẠO PHIẾU NG MỚI (mã tự sinh, gắn với lệnh/LOT đang chọn)."
                        : "Có " + _openTicketNos.Count + " phiếu NG; chọn ở ô \"Phiếu đã tạo\".";
            }
            finally { _loading = was; }
        }

        private void CreateTicket()
        {
            string site = CurrentSite();
            // Mã của khung Xử lý hàng lỗi được giữ; còn lại để null cho SP tự sinh.
            string ticket = _ngReturnId == 0 && _frameworkTicket != null && _ticket.Text == _frameworkTicket ? _frameworkTicket : null;
            var created = _service.Open(site,ticket,_planLineId,_orderId,_lotId,_reason.Text);
            _ticket.Text = Convert.ToString(created.Rows[0]["DefectTicketNo"]);
            _changed = true;
            LoadContextTickets();
            LoadTicket();
        }

        private void LoadTicket()
        {
            DataSet ds = _service.Get(CurrentSite(), Required(_ticket.Text, "Mã phiếu xử lý bất thường"));
            _ngReturnId = 0; _requestId = 0; _ngStatus = null; _contextMismatch = false;
            _grid.DataSource = null;
            ClearNgCarton();
            Bind(_consumeEvent, null, "ConsumeEventId", "Display");
            if (ds.Tables.Count == 0 || ds.Tables[0].Rows.Count == 0)
            {
                _status.Text = "Phiếu chưa có hồ sơ NG linh kiện.";
                return;
            }
            DataRow h = ds.Tables[0].Rows[0];
            _ngReturnId = Convert.ToInt64(h["NgReturnId"]);
            _ngStatus = Convert.ToString(h["NgStatus"]);
            _requestId = h["ComponentRequestId"] == DBNull.Value ? 0 : Convert.ToInt64(h["ComponentRequestId"]);
            _contextMismatch = Differs(h, "ProductionPlanLineId", _planLineId) || Differs(h, "ProductionOrderId", _orderId) ||
                               Differs(h, "ProductionLotId", _lotId);
            _grid.DataSource = ds.Tables.Count > 1 ? ds.Tables[1] : null;
            _view.BestFitColumns();
            if (!_contextMismatch) Bind(_consumeEvent, _service.LookupConsumeEvents(CurrentSite(), _ngReturnId), "ConsumeEventId", "Display", "ProductionLotId");
            LoadReplacements();
            _status.Text = _contextMismatch
                ? "Phiếu " + h["NgReturnNo"] + " thuộc lệnh/LOT khác với lệnh đang chọn: chỉ xem."
                : "Phiếu NG " + h["NgReturnNo"] + " | " + _ngStatus + " | Giao bù: " +
                  (h["ReplacementStatus"] == DBNull.Value ? "chưa tạo" : Convert.ToString(h["ReplacementStatus"]));
        }

        private static bool Differs(DataRow header, string column, long? expected)
        {
            return expected.HasValue && header[column] != DBNull.Value && Convert.ToInt64(header[column]) != expected.Value;
        }

        // ---------------------------------------------------------------- actions
        private DataSet Resolve(TextEdit input)
        {
            DataSet ds = _service.ResolveCarton(CurrentSite(), Required(input.Text, "QR / mã tem"));
            if (ds.Tables[0].Rows.Count == 0) throw new InvalidOperationException("Không tìm thấy thùng theo QR / mã tem trong Site.");
            if (ds.Tables[0].Rows.Count > 1) throw new InvalidOperationException("Mã này khớp nhiều dòng nội dung thùng; hãy quét đúng QR thùng một LOT.");
            return ds;
        }

        private static string CartonText(DataRow c)
        {
            return c["ContainerCode"] + " | " + c["PartNo"] + " | LOT " + c["LotNo"] + " | thùng " + c["PackedQty"] +
                   " | WIP " + c["WipRemainingQty"] + " | chưa xuất " + c["PartNotIssuedQty"];
        }

        private void ClearNgCarton()
        {
            _carton = null; _qty.Text = string.Empty; _qrInfo.Text = string.Empty;
            _fromSlot.EditValue = null; _quarantineSlot.EditValue = null;
        }

        private void ClearIssueCarton()
        {
            _issueCarton = null; _issueQty.Text = string.Empty;
            _issueFrom.EditValue = null; _issueTo.EditValue = null;
        }

        private void ResolveNgCarton()
        {
            ClearNgCarton();
            _qr.SelectAll(); // lần quét sau ghi đè, không nối chuỗi
            DataSet ds = Resolve(_qr);
            DataRow c = ds.Tables[0].Rows[0];
            decimal packed = Convert.ToDecimal(c["PackedQty"]);
            _qrInfo.Text = CartonText(c);
            if (Convert.ToDecimal(c["WipRemainingQty"]) != packed || Convert.ToDecimal(c["ConsumedQty"]) != 0)
            {
                _qrInfo.Text += "  → Không trả được: thùng phải còn nguyên ở WIP (đã dùng thì theo mục 2; trả một phần phải tách thùng).";
                return;
            }
            _carton = c;
            _qty.Text = packed.ToString("0.######", CultureInfo.CurrentCulture);
            Bind(_quarantineSlot, _service.LookupSlots(CurrentSite(), "PART", Convert.ToString(c["PartNo"])), "SlotId", "SlotDisplay");
            if (ds.Tables.Count > 1 && ds.Tables[1].Rows.Count > 0) _fromSlot.EditValue = Convert.ToInt32(ds.Tables[1].Rows[0]["SlotId"]);
        }

        private void ResolveIssueCarton()
        {
            ClearIssueCarton();
            _issueQr.SelectAll();
            DataRow c = Resolve(_issueQr).Tables[0].Rows[0];
            _issueCarton = c;
            _issueQty.Text = Convert.ToDecimal(c["PackedQty"]).ToString("0.######", CultureInfo.CurrentCulture);
            Bind(_issueFrom, _service.LookupSlots(CurrentSite(), "PART", Convert.ToString(c["PartNo"])), "SlotId", "SlotDisplay");
        }

        private string Key(string signature)
        {
            string key;
            if (!_idempotency.TryGetValue(signature, out key)) _idempotency[signature] = key = Guid.NewGuid().ToString("N");
            return key;
        }

        private void ReceiveWip()
        {
            if (_carton == null) throw new InvalidOperationException("Quét thùng trước.");
            int from = (int)Id(_fromSlot), to = (int)Id(_quarantineSlot);
            string signature = "RCV|" + _ngReturnId + "|" + _carton["HandlingUnitId"] + "|" + from + "|" + to;
            _service.ReceiveWip(CurrentSite(), _ngReturnId, Convert.ToString(_carton["QrPayload"]),
                Convert.ToDecimal(_carton["PackedQty"]), from, to, Key(signature));
            Done(signature);
            _qr.Text = string.Empty;
            LoadTicket();
        }

        private void ScrapConsumed()
        {
            long ev = Id(_consumeEvent);
            decimal q = Qty(_scrapQty.Text, "Số lượng NG");
            string signature = "SCR|" + _ngReturnId + "|" + ev + "|" + q.ToString(CultureInfo.InvariantCulture);
            _service.ScrapConsumed(CurrentSite(), _ngReturnId, ev, q, Required(_scrapReason.Text, "Lý do scrap"), Key(signature));
            Done(signature);
            _scrapQty.Text = string.Empty; _scrapReason.Text = string.Empty;
            LoadTicket();
        }

        private void DisposeSelected()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) throw new InvalidOperationException("Chọn dòng NG trong danh sách.");
            string disposition = Convert.ToString(_disposition.EditValue);
            int? slot = disposition == "RELEASE" ? (int?)Id(_disposeSlot) : null;
            if (XtraMessageBox.Show(this, disposition + " dòng #" + row["NgReturnLineId"] + " (" + row["PartNo"] + " x " + row["Quantity"] + ")?",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            string signature = "DSP|" + row["NgReturnLineId"] + "|" + disposition + "|" + slot;
            _service.Dispose(CurrentSite(), Convert.ToInt64(row["NgReturnLineId"]), disposition, slot,
                Required(_note.Text, "Lý do xử lý"), Key(signature));
            Done(signature);
            _note.Text = string.Empty; _disposeSlot.EditValue = null;
            LoadTicket();
        }

        private void CreateReplacement()
        {
            DataTable result = _service.CreateReplacement(CurrentSite(), _ngReturnId, null, _reason.Text);
            _changed = true;
            _replacement.EditValue = null;
            if (result.Rows.Count > 0) _requestId = Convert.ToInt64(result.Rows[0]["ComponentRequestId"]);
            LoadTicket();
        }

        private void IssueReplacement()
        {
            string block = IssueBlockReason();
            if (block != null) throw new InvalidOperationException(block);
            long request = Id(_replacement);
            int from = (int)Id(_issueFrom), to = (int)Id(_issueTo);
            string signature = "ISS|" + request + "|" + _issueCarton["HandlingUnitId"] + "|" + from + "|" + to;
            _service.IssueReplacement(CurrentSite(), request, Convert.ToString(_issueCarton["QrPayload"]), from, to,
                Convert.ToDecimal(_issueCarton["PackedQty"]), Key(signature));
            Done(signature);
            _issueQr.Text = string.Empty;
            ClearIssueCarton();
            ReloadAfterReplacement();
        }

        private void CloseReplacement()
        {
            _service.CloseReplacement(CurrentSite(), Id(_replacement));
            _changed = true;
            _replacement.EditValue = null;
            ReloadAfterReplacement();
        }

        private void ReloadAfterReplacement()
        {
            LoadReplacements();
            if (_ngReturnId > 0) LoadTicket();
        }

        private void Done(string signature) { _idempotency.Remove(signature); _changed = true; }

        /// <summary>Mở màn hình nhập giao bù từ NCC (đăng ký lô nhập vào đợt và phân bổ vào dòng hàng lỗi).</summary>
        private void OpenSupplierReplacement()
        {
            using (var form = new FormComponentSupplierReplacement(CurrentSite()))
                form.ShowDialog(this);
        }

        // ---------------------------------------------------------------- helpers
        private void Safe(Action action)
        {
            if (_busy) return;
            _busy = true;
            Cursor = Cursors.WaitCursor;
            try { UpdateState(); action(); }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { _busy = false; Cursor = Cursors.Default; UpdateState(); }
        }

        private static DataRowView SelectedRow(SearchLookUpEdit editor)
        {
            return editor.EditValue == null ? null : editor.GetSelectedDataRow() as DataRowView;
        }

        private static long Id(SearchLookUpEdit editor)
        {
            object v = editor.EditValue;
            return v == null || v == DBNull.Value ? 0 : Convert.ToInt64(v);
        }

        private static long? Positive(long? v) { return v.HasValue && v.Value > 0 ? v : null; }
        private string CurrentSite() { return Required(_siteCode.Text, "SiteCode"); }

        private static string Required(string s, string name)
        {
            if (string.IsNullOrWhiteSpace(s)) throw new InvalidOperationException(name + " là bắt buộc.");
            return s.Trim();
        }

        private static bool TryQty(string s, out decimal v)
        {
            return decimal.TryParse(s, NumberStyles.Number, CultureInfo.CurrentCulture, out v) && v > 0;
        }

        private static decimal Qty(string s, string name)
        {
            decimal v;
            if (!TryQty(s, out v)) throw new InvalidOperationException(name + " phải lớn hơn 0.");
            return v;
        }
    }
}
