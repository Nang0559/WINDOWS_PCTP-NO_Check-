using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Thông tin phiếu yêu cầu linh kiện được truyền sang màn hình xuất (chụp lúc mở).</summary>
    public sealed class ComponentIssueRequestInfo
    {
        public string SiteCode = string.Empty;
        public long ComponentRequestId;
        public string RequestNo = string.Empty;
        public string ProductPartNo = string.Empty;
        public string ProductDescription = string.Empty;
        public decimal PlannedQty;
        public DateTime? NeededAt;
        public DateTime? RequestedAt;
        public string RequestedBy = string.Empty;

        public static ComponentIssueRequestInfo FromRow(DataRow row)
        {
            if (row == null) throw new ArgumentNullException("row");
            return new ComponentIssueRequestInfo
            {
                SiteCode = Text(row, "SiteCode"),
                ComponentRequestId = row.Table.Columns.Contains("ComponentRequestId") && row["ComponentRequestId"] != DBNull.Value
                    ? Convert.ToInt64(row["ComponentRequestId"]) : 0L,
                RequestNo = Text(row, "RequestNo"),
                ProductPartNo = Text(row, "ProductPartNo"),
                ProductDescription = Text(row, "ProductDescription"),
                PlannedQty = row.Table.Columns.Contains("PlannedQty") && row["PlannedQty"] != DBNull.Value ? Convert.ToDecimal(row["PlannedQty"]) : 0M,
                NeededAt = Date(row, "NeededAtUtc"),
                RequestedAt = Date(row, "RequestedAtUtc"),
                RequestedBy = Text(row, "RequestedBy")
            };
        }

        private static string Text(DataRow row, string name)
        {
            return !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]);
        }

        private static DateTime? Date(DataRow row, string name)
        {
            if (!row.Table.Columns.Contains(name) || row[name] == DBNull.Value) return null;
            // cột *Utc: đổi sang giờ máy để hiển thị đúng ngày làm việc
            DateTime value = Convert.ToDateTime(row[name]);
            return DateTime.SpecifyKind(value, DateTimeKind.Utc).ToLocalTime();
        }
    }

    /// <summary>
    /// Màn hình "Xuất linh kiện sản xuất" (kiểu Bravo) mở từ một phiếu yêu cầu linh kiện: đầu phiếu + lưới mỗi linh kiện của phiếu
    /// kèm các LOT đã quét (SL yêu cầu / SL xuất / Số lô / SL lot / Chênh lệch). QR thùng được quét ngay tại màn hình này và
    /// kiểm tra điều kiện từng tem (<see cref="ComponentIssueScanValidator"/>); tem lỗi không bao giờ được xuất.
    /// Xuất = chuyển PART → slot WIP (<c>MES.usp_FVN_ComponentIssue_Post</c>), mỗi tem một giao dịch idempotent.
    /// </summary>
    public sealed class FormXuatLinhKienSanXuat : XtraForm
    {
        private readonly IComponentDemandService _service;
        private readonly IComponentRequestService _requests;
        private readonly ComponentIssueRequestInfo _info;

        private readonly TextEdit _issueNo = new TextEdit();
        private readonly TextEdit _scan = new TextEdit();
        private readonly LookUpEdit _wipSlots = new LookUpEdit();
        private readonly LabelControl _scanInfo = new LabelControl();
        private readonly LabelControl _queueInfo = new LabelControl();
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view;
        private readonly GridControl _rejectGrid = new GridControl();
        private readonly GridView _rejectView;
        private readonly SimpleButton _postButton = new SimpleButton();
        private readonly SimpleButton _removeButton = new SimpleButton();
        private readonly SimpleButton _clearButton = new SimpleButton();
        private readonly SimpleButton _closeButton = new SimpleButton();
        private FvnConsoleScreenFrame _frame;

        private DataTable _lines = new DataTable();
        private readonly DataTable _queue = BuildQueueTable();
        private readonly DataTable _display = BuildDisplayTable();
        private bool _posting;

        public FormXuatLinhKienSanXuat(IComponentDemandService service, IComponentRequestService requests, ComponentIssueRequestInfo info)
        {
            AuthorizationGuard.Demand("MES.COMPONENT_ISSUE", "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _requests = requests ?? throw new ArgumentNullException(nameof(requests));
            _info = info ?? throw new ArgumentNullException(nameof(info));
            _view = new GridView(_grid);
            _rejectView = new GridView(_rejectGrid);
            Text = "Xuất linh kiện sản xuất - " + _info.RequestNo;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            Size = new Size(1360, 850);
            MinimumSize = new Size(1050, 680);
            BuildUi();
            Load += (s, e) => { LoadWipSlots(); LoadLines(); _scan.Focus(); };
            FormClosing += OnFormClosing;
        }

        // ------------------------------------------------------------------ giao diện

        private void BuildUi()
        {
            _issueNo.Text = "WIP-" + DateTime.Now.ToString("yyyyMMddHHmmss");
            _issueNo.Properties.MaxLength = 40;
            _wipSlots.Properties.NullText = string.Empty;
            _wipSlots.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.Standard;
            _wipSlots.Properties.PopupFilterMode = PopupFilterMode.Contains;

            string user = UserSession.Current == null ? Environment.UserName
                : (string.IsNullOrWhiteSpace(UserSession.Current.DisplayName) ? UserSession.Current.UserName : UserSession.Current.DisplayName);
            DateTime? needed = _info.NeededAt ?? _info.RequestedAt;

            // Đầu phiếu 2 cột như Bravo: trái = người lập / ngày xuất / số phiếu xuất / slot đích; phải = phiếu yêu cầu / thành phẩm / ngày & SL yêu cầu.
            var head = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 4, BackColor = Color.White, Padding = new Padding(8, 6, 8, 4) };
            head.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 150));
            head.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            head.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 170));
            head.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            for (int i = 0; i < 4; i++) head.RowStyles.Add(new RowStyle(SizeType.Percent, 25));
            AddHeadRow(head, 0, "3. Người lập", ReadOnly(user), "4. Số phiếu yêu cầu", ReadOnly(_info.RequestNo));
            AddHeadRow(head, 1, "7. Ngày xuất", ReadOnly(DateTime.Today.ToString("dd/MM/yyyy")), "6. Mã thành phẩm",
                ReadOnly(_info.ProductPartNo + (_info.ProductDescription.Length > 0 ? ": " + _info.ProductDescription : string.Empty)));
            AddHeadRow(head, 2, "9. Số phiếu xuất", _issueNo, "8. Ngày yêu cầu",
                ReadOnly(needed.HasValue ? needed.Value.ToString("dd/MM/yyyy") : string.Empty));
            AddHeadRow(head, 3, "a. Slot đích WIP", _wipSlots, "c. SL yêu cầu", ReadOnly(_info.PlannedQty.ToString("N0")));
            var headCard = new FvnCardPanel { Dock = DockStyle.Fill };
            headCard.Controls.Add(head);

            // Ô quét QR
            var scanBar = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, BackColor = Color.White, Padding = new Padding(4, 6, 0, 0) };
            scanBar.Controls.Add(FvnConsoleScreen.Caption("Quét QR thùng"));
            _scan.Width = 360;
            _scan.Properties.NullValuePrompt = "Quét liên tục từng tem (máy quét tự Enter)";
            _scan.Properties.NullValuePromptShowForEmptyValue = true;
            _scan.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.SuppressKeyPress = true;
                ScanLot();
            };
            scanBar.Controls.Add(_scan);
            _scanInfo.AutoSizeMode = LabelAutoSizeMode.None;
            _scanInfo.Width = 900;
            _scanInfo.Height = 28;
            _scanInfo.Padding = new Padding(8, 7, 0, 0);
            scanBar.Controls.Add(_scanInfo);
            var scanCard = new FvnCardPanel { Dock = DockStyle.Fill };
            scanCard.Controls.Add(scanBar);

            // Lưới chính kiểu Bravo
            FvnConsoleScreen.StyleGrid(_grid, _view);
            _view.OptionsView.ShowAutoFilterRow = false;
            _grid.DataSource = _display;
            _view.PopulateColumns();
            FormatDisplayColumns();
            _view.RowStyle += DisplayRowStyle;

            // Tem bị từ chối (lý do hiện rõ, không bao giờ xuất)
            FvnConsoleScreen.StyleGrid(_rejectGrid, _rejectView);
            _rejectView.OptionsView.ShowAutoFilterRow = false;
            _queue.DefaultView.RowFilter = "Status = 'ERR'";
            _rejectGrid.DataSource = _queue.DefaultView;
            _rejectView.PopulateColumns();
            FormatRejectColumns();
            _rejectView.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                e.Appearance.BackColor = Color.FromArgb(255, 222, 226);
                e.Appearance.Options.UseBackColor = true;
            };

            bool canIssue = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, BackColor = Color.White, Padding = new Padding(4, 8, 0, 0) };
            FvnConsoleScreen.StyleButton(_postButton, "XUẤT PART → WIP", 190, PostAllClick, canIssue);
            FvnConsoleScreen.StyleButton(_removeButton, "BỎ DÒNG CHỌN", 140, (s, e) => RemoveSelectedLot());
            FvnConsoleScreen.StyleButton(_clearButton, "XÓA HÀNG CHỜ", 140, (s, e) => ClearQueue());
            FvnConsoleScreen.StyleButton(_closeButton, "ĐÓNG", 100, (s, e) => Close());
            _queueInfo.AutoSizeMode = LabelAutoSizeMode.None;
            _queueInfo.Width = 640;
            _queueInfo.Height = 32;
            _queueInfo.Padding = new Padding(8, 8, 0, 0);
            bar.Controls.Add(_postButton);
            bar.Controls.Add(_removeButton);
            bar.Controls.Add(_clearButton);
            bar.Controls.Add(_closeButton);
            bar.Controls.Add(_queueInfo);
            var barCard = new FvnCardPanel { Dock = DockStyle.Fill };
            barCard.Controls.Add(bar);

            var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 5, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 150));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 50));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 70));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 30));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 52));
            body.Controls.Add(headCard, 0, 0);
            body.Controls.Add(scanCard, 0, 1);
            body.Controls.Add(Card(_grid), 0, 2);
            body.Controls.Add(Card(_rejectGrid), 0, 3);
            body.Controls.Add(barCard, 0, 4);

            _frame = FvnConsoleScreen.Compose(this,
                "XUẤT LINH KIỆN SẢN XUẤT",
                "Phiếu " + _info.RequestNo + " | Quét QR thùng → kiểm tra từng tem → xuất PART → WIP | Site " + _info.SiteCode,
                null, 0, body);
            _frame.SetRuntime("Site " + _info.SiteCode, true);
            RefreshQueueInfo();
        }

        private static Control Card(Control grid)
        {
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1), Margin = new Padding(0, 0, 0, 8) };
            card.Controls.Add(grid);
            return card;
        }

        private static TextEdit ReadOnly(string text)
        {
            var edit = new TextEdit { Text = text ?? string.Empty };
            edit.Properties.ReadOnly = true;
            return edit;
        }

        private static void AddHeadRow(TableLayoutPanel table, int row, string leftCaption, Control left, string rightCaption, Control right)
        {
            table.Controls.Add(new LabelControl { Text = leftCaption, Padding = new Padding(0, 4, 0, 0) }, 0, row);
            table.Controls.Add(new LabelControl { Text = rightCaption, Padding = new Padding(0, 4, 0, 0) }, 2, row);
            left.Dock = DockStyle.Top; left.Margin = new Padding(0, 2, 12, 2);
            right.Dock = DockStyle.Top; right.Margin = new Padding(0, 2, 0, 2);
            table.Controls.Add(left, 1, row);
            table.Controls.Add(right, 3, row);
        }

        private void SetStatus(string text, bool warning)
        {
            if (_frame != null) _frame.SetStatus(text, warning);
        }

        private void ShowScan(string text, bool error)
        {
            _scanInfo.Text = text;
            _scanInfo.Appearance.ForeColor = error ? Color.FromArgb(176, 0, 32) : Color.FromArgb(0, 110, 60);
            _scanInfo.Appearance.Options.UseForeColor = true;
        }

        // ------------------------------------------------------------------ dữ liệu

        private static DataTable BuildQueueTable()
        {
            var t = new DataTable("ComponentIssueQueue");
            t.Columns.Add("Seq", typeof(int));
            t.Columns.Add("Status", typeof(string));      // OK / WARN / ERR / DONE / FAILED
            t.Columns.Add("LotNo", typeof(string));
            t.Columns.Add("PartNo", typeof(string));
            t.Columns.Add("PartDescription", typeof(string));
            t.Columns.Add("LabelQty", typeof(decimal));
            t.Columns.Add("AvailableQty", typeof(decimal));
            t.Columns.Add("PlanQty", typeof(decimal));
            t.Columns.Add("Message", typeof(string));
            t.Columns.Add("DemandLineId", typeof(long));
            t.Columns.Add("MaterialLotId", typeof(long));
            t.Columns.Add("FromSlotId", typeof(int));
            t.Columns.Add("IdempotencyKey", typeof(string));
            return t;
        }

        private static DataTable BuildDisplayTable()
        {
            var t = new DataTable("ComponentIssueDisplay");
            t.Columns.Add("PartNo", typeof(string));
            t.Columns.Add("PartDescription", typeof(string));
            t.Columns.Add("UomCode", typeof(string));
            t.Columns.Add("RequestDate", typeof(DateTime));
            t.Columns.Add("RequestQty", typeof(decimal));
            t.Columns.Add("IssueDate", typeof(DateTime));
            t.Columns.Add("IssueQty", typeof(decimal));
            t.Columns.Add("LotNo", typeof(string));
            t.Columns.Add("LotQty", typeof(decimal));
            t.Columns.Add("Diff", typeof(decimal));
            t.Columns.Add("Note", typeof(string));
            t.Columns.Add("RowState", typeof(string));    // OPEN / OK / WARN / DONE / FAILED / FULL
            return t;
        }

        private void LoadWipSlots()
        {
            try
            {
                DataTable slots = _service.GetWipSlots(_info.SiteCode);
                _wipSlots.Properties.DataSource = slots;
                _wipSlots.Properties.DisplayMember = "SlotDisplay";
                _wipSlots.Properties.ValueMember = "SlotId";
                _wipSlots.Properties.PopulateColumns();
                if (_wipSlots.Properties.Columns["SlotId"] != null) _wipSlots.Properties.Columns["SlotId"].Visible = false;
                if (slots != null && slots.Rows.Count == 1) _wipSlots.EditValue = slots.Rows[0]["SlotId"];   // chỉ một slot: chọn sẵn
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        /// <summary>Tải lại dòng linh kiện của phiếu (SL yêu cầu / đã xuất / còn phải cấp lấy từ CSDL) rồi vẽ lại lưới.</summary>
        private void LoadLines()
        {
            try
            {
                DataTable lines = _requests.GetLines(_info.SiteCode, _info.ComponentRequestId) ?? new DataTable();
                if (lines.Columns.Count > 0 && !lines.Columns.Contains("OutstandingQty"))
                    lines.Columns.Add("OutstandingQty", typeof(decimal), "OpenQty");
                _lines = lines;
                RebuildDisplay();
                SetStatus(lines.Rows.Count == 0
                    ? "Phiếu này chưa có dòng linh kiện cần xuất."
                    : "Quét QR thùng để xuất linh kiện cho phiếu " + _info.RequestNo + ". Tem hợp lệ vào lưới; tem lỗi hiện ở bảng dưới kèm lý do.", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private static string Txt(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]);
        }

        private static decimal Dec(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0M : Convert.ToDecimal(row[name]);
        }

        private static long Lng(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0L : Convert.ToInt64(row[name]);
        }

        private static bool IsPending(string status) { return status == "OK" || status == "WARN" || status == "FAILED"; }

        /// <summary>
        /// Mỗi linh kiện của phiếu = một nhóm dòng như Bravo. Dòng đầu mang SL yêu cầu / SL xuất / chênh lệch, mỗi dòng có một số lô.
        /// SL xuất = đã xuất (CSDL) + các tem đang chờ xuất; tem vừa xuất xong (DONE) đã nằm trong số đã xuất của CSDL sau khi tải lại.
        /// Chênh lệch = SL xuất − SL yêu cầu (âm = còn thiếu).
        /// </summary>
        private void RebuildDisplay()
        {
            _display.BeginLoadData();
            _display.Rows.Clear();
            DateTime today = DateTime.Today;
            DateTime? needed = _info.NeededAt ?? _info.RequestedAt;
            foreach (DataRow line in _lines.Rows)
            {
                long lineId = Lng(line, "ComponentDemandLineId");
                decimal requested = Dec(line, "RequestedQty");
                decimal posted = Dec(line, "IssuedQty");
                var lots = new List<DataRow>();
                decimal pending = 0M;
                foreach (DataRow q in _queue.Rows)
                {
                    string st = Txt(q, "Status");
                    if (st == "ERR" || Lng(q, "DemandLineId") != lineId) continue;
                    lots.Add(q);
                    if (IsPending(st)) pending += Dec(q, "PlanQty");
                }
                decimal issued = posted + pending;
                string lineState = issued >= requested && requested > 0M ? "FULL" : "OPEN";

                if (lots.Count == 0)
                {
                    AddDisplay(line, true, requested, issued, needed, today, null, lineState,
                        posted > 0M ? "Đã xuất " + posted.ToString("N3") + " trước đó; chưa quét tem mới." : "Chưa quét tem.");
                    continue;
                }
                for (int i = 0; i < lots.Count; i++)
                {
                    DataRow q = lots[i];
                    string st = Txt(q, "Status");
                    AddDisplay(line, i == 0, requested, issued, needed, today, q, st, Txt(q, "Message"));
                }
            }
            _display.EndLoadData();
            RefreshQueueInfo();
        }

        private void AddDisplay(DataRow line, bool first, decimal requested, decimal issued, DateTime? needed, DateTime today,
            DataRow lot, string state, string note)
        {
            DataRow r = _display.NewRow();
            r["PartNo"] = Txt(line, "ComponentPartNo");
            r["PartDescription"] = Txt(line, "ComponentDescription");
            if (first)
            {
                r["UomCode"] = Txt(line, "UomCode");
                if (needed.HasValue) r["RequestDate"] = needed.Value.Date;
                r["RequestQty"] = requested;
                r["IssueDate"] = today;
                r["IssueQty"] = issued;
                r["Diff"] = issued - requested;
            }
            if (lot != null)
            {
                r["LotNo"] = Txt(lot, "LotNo");
                r["LotQty"] = Dec(lot, "PlanQty");
                if (!first) r["IssueDate"] = today;
            }
            r["Note"] = note;
            r["RowState"] = state;
            _display.Rows.Add(r);
        }

        private void FormatDisplayColumns()
        {
            string[,] captions =
            {
                { "PartNo", "Mã linh kiện" }, { "PartDescription", "Tên linh kiện" }, { "UomCode", "Đvt" },
                { "RequestDate", "Ngày yêu cầu" }, { "RequestQty", "SL yêu cầu" }, { "IssueDate", "Ngày xuất" },
                { "IssueQty", "SL xuất" }, { "LotNo", "Số lô" }, { "LotQty", "SL lot" }, { "Diff", "Chênh lệch" }, { "Note", "Ghi chú" }
            };
            for (int i = 0; i < captions.GetLength(0); i++)
                if (_view.Columns[captions[i, 0]] != null) _view.Columns[captions[i, 0]].Caption = captions[i, 1];
            if (_view.Columns["RowState"] != null) _view.Columns["RowState"].Visible = false;
            foreach (string date in new[] { "RequestDate", "IssueDate" })
                if (_view.Columns[date] != null)
                {
                    _view.Columns[date].DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                    _view.Columns[date].DisplayFormat.FormatString = "dd/MM/yyyy";
                }
            foreach (string qty in new[] { "RequestQty", "IssueQty", "LotQty", "Diff" })
                if (_view.Columns[qty] != null)
                {
                    _view.Columns[qty].DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                    _view.Columns[qty].DisplayFormat.FormatString = "N0";
                }
            _view.OptionsView.ColumnAutoWidth = false;
            if (_view.Columns["PartNo"] != null) _view.Columns["PartNo"].Width = 170;
            if (_view.Columns["PartDescription"] != null) _view.Columns["PartDescription"].Width = 230;
            if (_view.Columns["LotNo"] != null) _view.Columns["LotNo"].Width = 190;
            if (_view.Columns["Note"] != null) _view.Columns["Note"].Width = 420;
        }

        private void FormatRejectColumns()
        {
            string[,] captions =
            {
                { "Seq", "#" }, { "LotNo", "Tem / LOT bị từ chối" }, { "PartNo", "Mã linh kiện" }, { "PartDescription", "Mô tả" },
                { "LabelQty", "SL trên tem" }, { "Message", "Lý do từ chối" }
            };
            for (int i = 0; i < captions.GetLength(0); i++)
                if (_rejectView.Columns[captions[i, 0]] != null) _rejectView.Columns[captions[i, 0]].Caption = captions[i, 1];
            foreach (string hidden in new[] { "Status", "AvailableQty", "PlanQty", "DemandLineId", "MaterialLotId", "FromSlotId", "IdempotencyKey" })
                if (_rejectView.Columns[hidden] != null) _rejectView.Columns[hidden].Visible = false;
            _rejectView.OptionsView.ColumnAutoWidth = false;
            if (_rejectView.Columns["Message"] != null) _rejectView.Columns["Message"].Width = 640;
            if (_rejectView.Columns["LotNo"] != null) _rejectView.Columns["LotNo"].Width = 220;
        }

        private void DisplayRowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            DataRow row = _view.GetDataRow(e.RowHandle);
            string state = Txt(row, "RowState");
            Color? back = null;
            if (state == "FAILED") back = Color.FromArgb(255, 222, 226);
            else if (state == "WARN") back = Color.FromArgb(255, 243, 205);
            else if (state == "DONE" || state == "FULL") back = Color.FromArgb(222, 245, 230);
            if (back.HasValue)
            {
                e.Appearance.BackColor = back.Value;
                e.Appearance.Options.UseBackColor = true;
            }
        }

        // ------------------------------------------------------------------ hàng chờ

        private bool HasPending()
        {
            foreach (DataRow r in _queue.Rows) if (IsPending(Txt(r, "Status"))) return true;
            return false;
        }

        private void RefreshQueueInfo()
        {
            int ok = 0, warn = 0, err = 0, done = 0;
            decimal total = 0M;
            foreach (DataRow r in _queue.Rows)
            {
                string st = Txt(r, "Status");
                if (st == "OK") { ok++; total += Dec(r, "PlanQty"); }
                else if (st == "WARN") { warn++; total += Dec(r, "PlanQty"); }
                else if (st == "FAILED") { err++; total += Dec(r, "PlanQty"); }
                else if (st == "ERR") err++;
                else if (st == "DONE") done++;
            }
            _queueInfo.Text = "Hàng chờ: " + (ok + warn) + " tem hợp lệ (" + warn + " xuất một phần), tổng " + total.ToString("N3") +
                " | lỗi " + err + " | đã xuất " + done;
        }

        private int QueuedSeqOfLot(string lotNo)
        {
            foreach (DataRow r in _queue.Rows)
            {
                if (!string.Equals(Txt(r, "LotNo"), lotNo, StringComparison.OrdinalIgnoreCase)) continue;
                string st = Txt(r, "Status");
                if (st == "OK" || st == "WARN" || st == "FAILED") return Convert.ToInt32(r["Seq"]);
            }
            return 0;
        }

        private decimal QueuedQty(long demandLineId)
        {
            decimal sum = 0M;
            foreach (DataRow r in _queue.Rows)
                if (Lng(r, "DemandLineId") == demandLineId && IsPending(Txt(r, "Status"))) sum += Dec(r, "PlanQty");
            return sum;
        }

        private void RemoveErrRows(string lotNo)
        {
            for (int i = _queue.Rows.Count - 1; i >= 0; i--)
            {
                DataRow r = _queue.Rows[i];
                if (Txt(r, "Status") == "ERR" && string.Equals(Txt(r, "LotNo"), lotNo, StringComparison.OrdinalIgnoreCase)) _queue.Rows.RemoveAt(i);
            }
        }

        private void AddQueueRow(ComponentIssueScanResult r, string status)
        {
            int seq = 0;
            foreach (DataRow q in _queue.Rows) seq = Math.Max(seq, Convert.ToInt32(q["Seq"]));
            DataRow row = _queue.NewRow();
            row["Seq"] = seq + 1;
            row["Status"] = status;
            row["LotNo"] = r.LotNo;
            row["PartNo"] = r.PartNo;
            row["PartDescription"] = r.PartDescription;
            row["LabelQty"] = r.LabelQty;
            row["AvailableQty"] = r.AvailableQty;
            row["PlanQty"] = r.PlanQty;
            row["Message"] = r.Message;
            row["DemandLineId"] = r.DemandLineId;
            row["MaterialLotId"] = r.MaterialLotId;
            row["FromSlotId"] = r.FromSlotId;
            row["IdempotencyKey"] = Guid.NewGuid().ToString("N");   // ổn định cho tem này: xuất lại sau lỗi mạng không xuất đôi
            _queue.Rows.Add(row);
        }

        private void ScanFail(string message)
        {
            ShowScan("✖ " + message, true);
            SetStatus(message, true);
            System.Media.SystemSounds.Exclamation.Play();
        }

        /// <summary>Một lần quét một tem. Ô quét được xóa ngay và luôn giữ focus để máy quét bắn liên tục; không hộp thoại.</summary>
        private void ScanLot()
        {
            string raw = (_scan.Text ?? string.Empty).Trim();
            _scan.Text = string.Empty;
            if (raw.Length == 0) return;
            try
            {
                if (_posting) { ScanFail("Đang xuất hàng chờ, chờ xong rồi quét tiếp."); return; }
                ComponentIssueScanResult r = ComponentIssueScanValidator.Evaluate(raw, _info.RequestNo, _lines,
                    lot => _service.GetScannedLot(_info.SiteCode, lot), QueuedSeqOfLot, QueuedQty);

                if (r.Status == ComponentIssueScanStatus.Duplicate) { ScanFail(r.Message); return; }
                RemoveErrRows(r.LotNo);   // quét lại tem lỗi cũ: chỉ giữ kết quả mới nhất
                if (r.Status == ComponentIssueScanStatus.Err)
                {
                    AddQueueRow(r, "ERR");
                    RebuildDisplay();
                    ScanFail("LOT " + r.LotNo + ": " + r.Message);
                    return;
                }
                AddQueueRow(r, r.Status == ComponentIssueScanStatus.Warn ? "WARN" : "OK");
                RebuildDisplay();
                ShowScan("✔ " + r.LotNo + " | " + r.PartNo + " | xuất " + r.PlanQty.ToString("N3")
                    + (r.Status == ComponentIssueScanStatus.Warn ? "  ⚠ " + r.Message : string.Empty), false);
                SetStatus("Đã thêm LOT " + r.LotNo + " vào phiếu xuất.", false);
            }
            catch (Exception ex) { ScanFail(ex.Message); }
            finally { _scan.Focus(); }
        }

        private void RemoveSelectedLot()
        {
            if (_posting) return;
            DataRow shown = _view.GetFocusedDataRow();
            string lotNo = Txt(shown, "LotNo");
            if (lotNo.Length == 0) { SetStatus("Chọn dòng có số lô cần bỏ.", true); return; }
            for (int i = _queue.Rows.Count - 1; i >= 0; i--)
            {
                DataRow q = _queue.Rows[i];
                if (string.Equals(Txt(q, "LotNo"), lotNo, StringComparison.OrdinalIgnoreCase) && IsPending(Txt(q, "Status"))) { _queue.Rows.RemoveAt(i); break; }
            }
            RebuildDisplay();
            _scan.Focus();
        }

        private void ClearQueue()
        {
            if (_posting) return;
            if (HasPending() && XtraMessageBox.Show(this, "Xóa toàn bộ tem chưa xuất (phải quét lại)?", Text,
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            for (int i = _queue.Rows.Count - 1; i >= 0; i--)
                if (Txt(_queue.Rows[i], "Status") != "DONE") _queue.Rows.RemoveAt(i);
            RebuildDisplay();
            _scan.Focus();
        }

        private void SetPosting(bool posting)
        {
            _posting = posting;
            _postButton.Enabled = !posting && UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            _removeButton.Enabled = !posting;
            _clearButton.Enabled = !posting;
            _closeButton.Enabled = !posting;
            UseWaitCursor = posting;
        }

        /// <summary>
        /// Xuất tất cả tem hợp lệ. Mỗi tem là một giao dịch riêng (tem lỗi không làm hỏng tem khác) với khóa idempotency cố định của tem:
        /// bấm lại sau lỗi mạng/timeout chỉ xuất những tem chưa thành công.
        /// </summary>
        private async void PostAllClick(object sender, EventArgs e)
        {
            if (_posting) return;
            try
            {
                var pending = new List<DataRow>();
                decimal total = 0M;
                foreach (DataRow r in _queue.Rows)
                    if (IsPending(Txt(r, "Status"))) { pending.Add(r); total += Dec(r, "PlanQty"); }
                if (pending.Count == 0) { SetStatus("Chưa có tem hợp lệ để xuất.", true); return; }

                if (_wipSlots.EditValue == null || _wipSlots.EditValue == DBNull.Value)
                    throw new InvalidOperationException("Chọn Slot đích WIP trước khi xuất.");
                string issueNo = (_issueNo.Text ?? string.Empty).Trim();
                if (issueNo.Length == 0) throw new InvalidOperationException("Nhập Số phiếu xuất.");
                int toSlot = Convert.ToInt32(_wipSlots.EditValue);

                if (XtraMessageBox.Show(this,
                        "Xuất " + pending.Count + " tem, tổng " + total.ToString("N3") + ", từ PART sang slot WIP \"" + _wipSlots.Text +
                        "\" (số phiếu " + issueNo + ")?", Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;

                SetPosting(true);
                string user = Environment.UserName;
                string site = _info.SiteCode;
                int ok = 0, failed = 0, index = 0;
                foreach (DataRow row in pending)
                {
                    index++;
                    long line = Lng(row, "DemandLineId"), lot = Lng(row, "MaterialLotId");
                    int from = Convert.ToInt32(row["FromSlotId"]);
                    decimal qty = Dec(row, "PlanQty");
                    string key = Txt(row, "IdempotencyKey");
                    SetStatus("Đang xuất " + index + "/" + pending.Count + "…", false);
                    try
                    {
                        DataTable result = await Task.Run(() => _service.PostIssue(site, issueNo, line, lot, from, toSlot, qty, user, key));
                        row["Status"] = "DONE";
                        row["Message"] = "Đã xuất. Giao dịch MES #" +
                            (result != null && result.Rows.Count > 0 && result.Columns.Contains("InventoryTransactionId") ? Convert.ToString(result.Rows[0]["InventoryTransactionId"]) : "?");
                        ok++;
                    }
                    catch (Exception ex)
                    {
                        row["Status"] = "FAILED";
                        row["Message"] = ex.Message;
                        failed++;
                    }
                    RebuildDisplay();
                }
                SetStatus((failed == 0 ? "✔  " : "⚠  ") + "Đã xuất " + ok + "/" + pending.Count + " tem" +
                    (failed > 0 ? "; " + failed + " tem lỗi (xem cột Ghi chú, sửa rồi bấm XUẤT PART → WIP để thử lại đúng các tem lỗi)." : "."), failed > 0);
                LoadLines();   // đã xuất / còn phải cấp của phiếu đã đổi (trigger 183)
            }
            catch (Exception ex)
            {
                SetStatus(ex.Message, true);
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally
            {
                SetPosting(false);
                RefreshQueueInfo();
                _scan.Focus();
            }
        }

        private void OnFormClosing(object sender, FormClosingEventArgs e)
        {
            if (_posting) { e.Cancel = true; return; }
            if (HasPending() && XtraMessageBox.Show(this, "Còn tem đã quét chưa xuất sẽ bị bỏ. Đóng màn hình?", Text,
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                e.Cancel = true;
        }
    }
}
