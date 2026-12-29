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
using System.Drawing.Printing;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Thông tin phiếu yêu cầu linh kiện được truyền sang màn hình xuất (chụp lúc mở).</summary>
    public sealed class ComponentIssueRequestInfo
    {
        public string SiteCode = string.Empty;
        public long ComponentRequestId;
        public long ProductionPlanLineId;
        public string RequestNo = string.Empty;
        public string ProductPartNo = string.Empty;
        public string ProductDescription = string.Empty;
        public decimal PlannedQty;
        public DateTime? NeededAt;
        public DateTime? RequestedAt;
        public string RequestedBy = string.Empty;
        public string Status = string.Empty;   // REQUESTED / PARTIAL / ISSUED / CANCELLED (chụp lúc mở)

        public static ComponentIssueRequestInfo FromRow(DataRow row)
        {
            if (row == null) throw new ArgumentNullException("row");
            return new ComponentIssueRequestInfo
            {
                SiteCode = Text(row, "SiteCode"),
                ComponentRequestId = row.Table.Columns.Contains("ComponentRequestId") && row["ComponentRequestId"] != DBNull.Value
                    ? Convert.ToInt64(row["ComponentRequestId"]) : 0L,
                ProductionPlanLineId = row.Table.Columns.Contains("ProductionPlanLineId") && row["ProductionPlanLineId"] != DBNull.Value
                    ? Convert.ToInt64(row["ProductionPlanLineId"]) : 0L,
                RequestNo = Text(row, "RequestNo"),
                ProductPartNo = Text(row, "ProductPartNo"),
                ProductDescription = Text(row, "ProductDescription"),
                PlannedQty = row.Table.Columns.Contains("PlannedQty") && row["PlannedQty"] != DBNull.Value ? Convert.ToDecimal(row["PlannedQty"]) : 0M,
                NeededAt = Date(row, "NeededAtUtc"),
                RequestedAt = Date(row, "RequestedAtUtc"),
                RequestedBy = Text(row, "RequestedBy"),
                Status = Text(row, "Status")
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
        private readonly SimpleButton _printButton = new SimpleButton();
        private readonly SimpleButton _mergeButton = new SimpleButton();
        private readonly SimpleButton _planButton = new SimpleButton();
        private readonly SimpleButton _lotLabelButton = new SimpleButton();
        private readonly SimpleButton _closeButton = new SimpleButton();
        private readonly SimpleButton _splitTemButton = new SimpleButton();
        private FvnConsoleScreenFrame _frame;

        // Stepper + dòng hướng dẫn (chỉ hiển thị, trạng thái do SyncActionStates() quyết định)
        private static readonly string[] StepTitles =
            { "1. Tách tem/Chuẩn bị", "2. Quét & Hàng chờ", "3. Ghép LOT/FIFO", "4. Xuất PART → WIP", "5. In phiếu/Tem" };
        private readonly LabelControl[] _steps = new LabelControl[5];
        private readonly LabelControl _guide = new LabelControl();
        private string _scanLock = string.Empty;   // khác rỗng = không nhận tem, kèm lý do

        private DataTable _lines = new DataTable();
        private readonly DataTable _queue = BuildQueueTable();
        private readonly DataTable _display = BuildDisplayTable();
        private bool _posting;
        private bool _planning;
        private readonly Queue<string> _scanBacklog = new Queue<string>();   // máy quét bắn liên tục: xử lý lần lượt, không song song
        private bool _scanRunning;

        public FormXuatLinhKienSanXuat(IComponentDemandService service, IComponentRequestService requests, ComponentIssueRequestInfo info)
        {
            AuthorizationGuard.Demand("MES.COMPONENT_ISSUE", "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _requests = requests ?? throw new ArgumentNullException(nameof(requests));
            _info = info ?? throw new ArgumentNullException(nameof(info));
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            _rejectView = FvnGridLocalizer.Attach(new GridView(_rejectGrid));
            Text = "Xuất linh kiện sản xuất - " + _info.RequestNo;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            Size = new Size(1360, 850);
            MinimumSize = new Size(1050, 680);
            BuildUi();
            Load += (s, e) => { LoadWipSlots(); LoadLines(); FormatDisplayColumns(); FormatRejectColumns(); _scan.Focus(); };
            Shown += (s, e) => { FormatDisplayColumns(); FormatRejectColumns(); };
            FormClosing += OnFormClosing;
        }

        // ------------------------------------------------------------------ giao diện

        private void BuildUi()
        {
            if (_info.ProductionPlanLineId <= 0) throw new InvalidOperationException("Phiếu yêu cầu thiếu ProductionPlanLineId; không thể gom các lần cấp bù vào cùng phiếu bàn giao.");
            _issueNo.Text = "WIP-" + _info.ProductionPlanLineId.ToString("D10");
            _issueNo.Properties.ReadOnly = true;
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
            _scan.Properties.NullValuePrompt = "Quét liên tục từng tem thùng hoặc tem ghép LOT FVNG| (máy quét tự Enter)";
            _scan.Properties.NullValuePromptShowForEmptyValue = true;
            _scan.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.SuppressKeyPress = true;
                EnqueueScan();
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
            BuildColumns(_view, _display);
            FormatDisplayColumns();
            _view.CustomColumnDisplayText += (s, e) =>
            {
                if (e.Column.FieldName != "CartonMaterialState") return;
                switch (Convert.ToString(e.Value))
                {
                    case "PART_AVAILABLE": e.DisplayText = "Còn tại 20-PART"; break;
                    case "SPLIT_PART_WIP": e.DisplayText = "Một phần ở PART + WIP"; break;
                    case "SPLIT_IN_USE": e.DisplayText = "Đang dùng; còn PART + WIP"; break;
                    case "WIP_AVAILABLE": e.DisplayText = "Còn tại 30-WIP"; break;
                    case "WIP_IN_USE": e.DisplayText = "Đang tiêu hao tại WIP"; break;
                    case "CONSUMED": e.DisplayText = "Đã dùng hết"; break;
                    default: e.DisplayText = "Chưa ghi nhận"; break;
                }
            };
            _view.RowStyle += DisplayRowStyle;

            // Tem bị từ chối (lý do hiện rõ, không bao giờ xuất)
            FvnConsoleScreen.StyleGrid(_rejectGrid, _rejectView);
            _rejectView.OptionsView.ShowAutoFilterRow = false;
            _queue.DefaultView.RowFilter = "Status = 'ERR'";
            _rejectGrid.DataSource = _queue.DefaultView;
            BuildColumns(_rejectView, _queue);
            FormatRejectColumns();
            _rejectView.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                e.Appearance.BackColor = Color.FromArgb(255, 222, 226);
                e.Appearance.Options.UseBackColor = true;
            };

            bool canIssue = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            var bar = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                WrapContents = false,
                AutoScroll = true,
                FlowDirection = FlowDirection.LeftToRight,
                BackColor = Color.White,
                Padding = new Padding(4, 2, 4, 2),
                Margin = new Padding(0)
            };
            FvnConsoleScreen.StyleButton(_postButton, "2. XUẤT PART → WIP", 190, PostAllClick, canIssue);
            FvnConsoleScreen.StyleButton(_removeButton, "BỎ DÒNG CHỌN", 140, (s, e) => RemoveSelectedLot());
            FvnConsoleScreen.StyleButton(_clearButton, "XÓA HÀNG CHỜ", 140, (s, e) => ClearQueue());
            FvnConsoleScreen.StyleButton(_printButton, "3. IN PHIẾU BÀN GIAO", 180, (s, e) => PrintHandoverSlip());
            FvnConsoleScreen.StyleButton(_mergeButton, "GHÉP BÙ THÙNG (FIFO)", 180, MergeCartons, canIssue);
            FvnConsoleScreen.StyleButton(_closeButton, "ĐÓNG", 100, (s, e) => Close());
            FvnConsoleScreen.StyleButton(_planButton, "1. GHÉP LOT TỰ ĐỘNG", 180, AutoPlanClick, canIssue);
            FvnConsoleScreen.StyleButton(_lotLabelButton, "IN TEM GHÉP LOT", 150, (s, e) => PrintLotChainLabels());
            FvnConsoleScreen.StyleButton(_splitTemButton, "TÁCH TEM", 110, (s, e) => OpenSplitTem(), canIssue);
            _clearButton.Appearance.ForeColor = Color.FromArgb(176, 0, 32);
            _clearButton.Appearance.Options.UseForeColor = true;
            // Luồng chính 1 → 2 → 3 | công cụ tem/thùng | sửa/xóa hàng chờ | đóng
            bar.Controls.Add(_planButton);
            bar.Controls.Add(_postButton);
            bar.Controls.Add(_printButton);
            bar.Controls.Add(Separator());
            bar.Controls.Add(_splitTemButton);
            bar.Controls.Add(_mergeButton);
            bar.Controls.Add(_lotLabelButton);
            bar.Controls.Add(Separator());
            bar.Controls.Add(new LabelControl { Text = "Sửa/Xóa:", Margin = new Padding(3, 11, 3, 0) });
            bar.Controls.Add(_removeButton);
            bar.Controls.Add(_clearButton);
            bar.Controls.Add(Separator());
            bar.Controls.Add(_closeButton);
            var barCard = new FvnCardPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(4, 2, 4, 2),
                Margin = new Padding(0)
            };
            barCard.Controls.Add(bar);

            var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 6, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 150));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 50));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 70));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 30));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 64));
            body.Controls.Add(BuildStepper(), 0, 0);
            body.Controls.Add(headCard, 0, 1);
            body.Controls.Add(scanCard, 0, 2);
            body.Controls.Add(Card(_grid), 0, 3);
            body.Controls.Add(Card(_rejectGrid), 0, 4);
            body.Controls.Add(barCard, 0, 5);

            _frame = FvnConsoleScreen.Compose(this,
                "XUẤT LINH KIỆN SẢN XUẤT",
                "Phiếu " + _info.RequestNo + " | Quét QR thùng → kiểm tra từng tem → xuất PART → WIP | Site " + _info.SiteCode,
                null, 0, body);
            _frame.SetRuntime("Site " + _info.SiteCode, true);
            _wipSlots.EditValueChanged += (s, e) => SyncActionStates();
            _view.FocusedRowChanged += (s, e) => SyncActionStates();
            RefreshQueueInfo();
        }

        private Control BuildStepper()
        {
            var steps = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Margin = new Padding(0) };
            for (int i = 0; i < StepTitles.Length; i++)
            {
                if (i > 0) steps.Controls.Add(new LabelControl { Text = "→", Margin = new Padding(6, 4, 6, 0) });
                _steps[i] = new LabelControl { Text = StepTitles[i], Padding = new Padding(8, 3, 8, 3), Margin = new Padding(0, 1, 0, 0) };
                steps.Controls.Add(_steps[i]);
            }

            var info = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, Margin = new Padding(0) };
            info.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            info.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 500));
            foreach (LabelControl label in new[] { _guide, _queueInfo })
            {
                label.AutoSizeMode = LabelAutoSizeMode.None;
                label.Dock = DockStyle.Fill;
                label.Margin = new Padding(0);
            }
            info.Controls.Add(_guide, 0, 0);
            info.Controls.Add(_queueInfo, 1, 0);

            var table = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, BackColor = Color.White, Padding = new Padding(8, 2, 8, 2) };
            table.RowStyles.Add(new RowStyle(SizeType.Percent, 55));
            table.RowStyles.Add(new RowStyle(SizeType.Percent, 45));
            table.Controls.Add(steps, 0, 0);
            table.Controls.Add(info, 0, 1);
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 0, 4) };
            card.Controls.Add(table);
            return card;
        }

        private static Control Separator()
        {
            return new Panel { Width = 1, Height = 30, BackColor = Color.Silver, Margin = new Padding(10, 4, 10, 0) };
        }

        private static Control Card(Control grid)
        {
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1), Margin = new Padding(0, 0, 0, 8) };
            grid.Dock = DockStyle.Fill;
            grid.Margin = new Padding(0);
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
            t.Columns.Add("Status", typeof(string));      // PLAN / OK / WARN / ERR / DONE / FAILED
            t.Columns.Add("LotNo", typeof(string));
            t.Columns.Add("ContainerCode", typeof(string));
            t.Columns.Add("FromSlotDisplay", typeof(string));
            t.Columns.Add("CartonMaterialState", typeof(string));
            t.Columns.Add("PartRemainingQty", typeof(decimal));
            t.Columns.Add("WipRemainingQty", typeof(decimal));
            t.Columns.Add("HandlingUnitQrPayload", typeof(string));
            t.Columns.Add("HandlingUnitId", typeof(long));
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
            t.Columns.Add("CombineQr", typeof(string));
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
            t.Columns.Add("ContainerCode", typeof(string));
            t.Columns.Add("FromSlotDisplay", typeof(string));
            t.Columns.Add("CartonMaterialState", typeof(string));
            t.Columns.Add("PartRemainingQty", typeof(decimal));
            t.Columns.Add("WipRemainingQty", typeof(decimal));
            t.Columns.Add("HandlingUnitQrPayload", typeof(string));
            t.Columns.Add("LotQty", typeof(decimal));
            t.Columns.Add("LotChain", typeof(string));
            t.Columns.Add("QueueSeq", typeof(int));
            t.Columns.Add("Diff", typeof(decimal));
            t.Columns.Add("Note", typeof(string));
            t.Columns.Add("RowState", typeof(string));    // OPEN / PLAN / OK / WARN / DONE / FAILED / FULL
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

        /// <summary>Đang giữ chỗ trong phiếu: tem đã quét (chờ xuất) hoặc thùng trong kế hoạch ghép LOT chưa quét.</summary>
        private static bool IsReserved(string status) { return status == "PLAN" || IsPending(status); }

        private string LineLotChain(long demandLineId, bool includePlan)
        {
            return ComponentLotAllocationPlanner.BuildLotChain(_queue.Rows.Cast<DataRow>()
                .Where(q => Lng(q, "DemandLineId") == demandLineId &&
                    (Txt(q, "Status") == "DONE" || (includePlan ? IsReserved(Txt(q, "Status")) : Txt(q, "Status") == "OK" || Txt(q, "Status") == "WARN")))
                .Select(q => new KeyValuePair<string, decimal>(Txt(q, "LotNo"), Dec(q, "PlanQty"))));
        }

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
                    if (i == 0) _display.Rows[_display.Rows.Count - 1]["LotChain"] = LineLotChain(lineId, true);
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
                r["LotNo"] = LotTemText(Txt(lot, "HandlingUnitQrPayload"), Txt(lot, "LotNo"));
                r["ContainerCode"] = Txt(lot, "ContainerCode");
                r["FromSlotDisplay"] = Txt(lot, "FromSlotDisplay");
                r["CartonMaterialState"] = Txt(lot, "CartonMaterialState");
                r["PartRemainingQty"] = Dec(lot, "PartRemainingQty");
                r["WipRemainingQty"] = Dec(lot, "WipRemainingQty");
                r["HandlingUnitQrPayload"] = Txt(lot, "HandlingUnitQrPayload");
                r["LotQty"] = Dec(lot, "PlanQty");
                r["QueueSeq"] = Convert.ToInt32(lot["Seq"]);
                if (!first) r["IssueDate"] = today;
            }
            r["Note"] = note;
            r["RowState"] = state;
            _display.Rows.Add(r);
        }

        /// <summary>Tạo cột tường minh từ DataTable (không phụ thuộc PopulateColumns/tự sinh cột của lưới), để tiêu đề tiếng Việt luôn áp dụng.</summary>
        private static void BuildColumns(GridView view, DataTable table)
        {
            view.OptionsBehavior.AutoPopulateColumns = false;
            view.Columns.Clear();
            foreach (DataColumn c in table.Columns) view.Columns.AddVisible(c.ColumnName);
        }

        private void FormatDisplayColumns()
        {
            GridView v = _grid.MainView as GridView ?? _view;
            string[,] captions =
            {
                { "PartNo", "Mã linh kiện" }, { "PartDescription", "Tên linh kiện" }, { "UomCode", "Đvt" },
                { "RequestDate", "Ngày yêu cầu" }, { "RequestQty", "SL yêu cầu" }, { "IssueDate", "Ngày xuất" },
                { "IssueQty", "SL xuất" }, { "ContainerCode", "Mã thùng" }, { "LotNo", "LOT - Tem" }, { "FromSlotDisplay", "Vị trí Rack / Slot PART" }, { "CartonMaterialState", "Trạng thái tồn thùng" }, { "PartRemainingQty", "Còn tại PART" }, { "WipRemainingQty", "Còn tại WIP" }, { "LotQty", "SL thùng" }, { "LotChain", "LOT ghép" }, { "Diff", "Chênh lệch" }, { "Note", "Ghi chú" }
            };
            for (int i = 0; i < captions.GetLength(0); i++)
                if (v.Columns[captions[i, 0]] != null) v.Columns[captions[i, 0]].Caption = captions[i, 1];
            if (v.Columns["RowState"] != null) v.Columns["RowState"].Visible = false;
            if (v.Columns["QueueSeq"] != null) v.Columns["QueueSeq"].Visible = false;
            foreach (string date in new[] { "RequestDate", "IssueDate" })
                if (v.Columns[date] != null)
                {
                    v.Columns[date].DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                    v.Columns[date].DisplayFormat.FormatString = "dd/MM/yyyy";
                }
            foreach (string qty in new[] { "RequestQty", "IssueQty", "LotQty", "Diff", "PartRemainingQty", "WipRemainingQty" })
                if (v.Columns[qty] != null)
                {
                    v.Columns[qty].DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                    v.Columns[qty].DisplayFormat.FormatString = "N3";
                }
            v.OptionsView.ColumnAutoWidth = false;
            if (v.Columns["PartNo"] != null) v.Columns["PartNo"].Width = 170;
            if (v.Columns["PartDescription"] != null) v.Columns["PartDescription"].Width = 230;
            if (v.Columns["ContainerCode"] != null) v.Columns["ContainerCode"].Width = 150;
            if (v.Columns["FromSlotDisplay"] != null) v.Columns["FromSlotDisplay"].Width = 240;
            if (v.Columns["CartonMaterialState"] != null) v.Columns["CartonMaterialState"].Width = 140;
            if (v.Columns["PartRemainingQty"] != null) v.Columns["PartRemainingQty"].Width = 115;
            if (v.Columns["WipRemainingQty"] != null) v.Columns["WipRemainingQty"].Width = 115;
            if (v.Columns["LotNo"] != null) v.Columns["LotNo"].Width = 190;
            if (v.Columns["HandlingUnitQrPayload"] != null) v.Columns["HandlingUnitQrPayload"].Visible = false;
            if (v.Columns["LotChain"] != null) v.Columns["LotChain"].Width = 330;
            if (v.Columns["Note"] != null) v.Columns["Note"].Width = 420;
        }

        private void FormatRejectColumns()
        {
            GridView v = _rejectGrid.MainView as GridView ?? _rejectView;
            string[,] captions =
            {
                { "Seq", "#" }, { "ContainerCode", "Mã thùng" }, { "LotNo", "LOT / QR bị từ chối" }, { "PartNo", "Mã linh kiện" }, { "PartDescription", "Mô tả" },
                { "LabelQty", "SL trên tem" }, { "Message", "Lý do từ chối" }
            };
            for (int i = 0; i < captions.GetLength(0); i++)
                if (v.Columns[captions[i, 0]] != null) v.Columns[captions[i, 0]].Caption = captions[i, 1];
            foreach (string hidden in new[] { "Status", "AvailableQty", "PlanQty", "DemandLineId", "MaterialLotId", "FromSlotId", "IdempotencyKey", "HandlingUnitId", "HandlingUnitQrPayload", "PartRemainingQty", "WipRemainingQty", "FromSlotDisplay", "CartonMaterialState" })
                if (v.Columns[hidden] != null) v.Columns[hidden].Visible = false;
            v.OptionsView.ColumnAutoWidth = false;
            if (v.Columns["Message"] != null) v.Columns["Message"].Width = 640;
            if (v.Columns["ContainerCode"] != null) v.Columns["ContainerCode"].Width = 150;
            if (v.Columns["LotNo"] != null) v.Columns["LotNo"].Width = 220;
        }

        private void DisplayRowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            DataRow row = _view.GetDataRow(e.RowHandle);
            string state = Txt(row, "RowState");
            Color? back = null;
            if (state == "FAILED") back = Color.FromArgb(255, 222, 226);
            else if (state == "PLAN") back = Color.FromArgb(221, 235, 255);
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
            foreach (DataRow r in _queue.Rows) if (IsReserved(Txt(r, "Status"))) return true;
            return false;
        }

        private void RefreshQueueInfo()
        {
            int ok = 0, warn = 0, err = 0, done = 0, plan = 0;
            decimal total = 0M;
            foreach (DataRow r in _queue.Rows)
            {
                string st = Txt(r, "Status");
                if (st == "OK") { ok++; total += Dec(r, "PlanQty"); }
                else if (st == "WARN") { warn++; total += Dec(r, "PlanQty"); }
                else if (st == "FAILED") { err++; total += Dec(r, "PlanQty"); }
                else if (st == "ERR") err++;
                else if (st == "DONE") done++;
                else if (st == "PLAN") plan++;
            }
            _queueInfo.Text = "Hàng chờ: " + (ok + warn) + " tem hợp lệ (" + warn + " xuất một phần), tổng " + total.ToString("N3") +
                (plan > 0 ? " | chờ quét " + plan : string.Empty) + " | lỗi " + err + " | đã xuất " + done;
            SyncActionStates();
        }

        /// <summary>
        /// Nơi DUY NHẤT quyết định Enabled / khóa quét / bước hiện tại. Trạng thái phiếu suy từ số liệu dòng phiếu mới nhất:
        /// DRAFT = chưa xuất gì (REQUESTED), PARTIAL = đã xuất một phần, CLOSED = đã xuất đủ (ISSUED) hoặc đã hủy.
        /// Handler vẫn tự kiểm tra lại và CSDL vẫn là chốt cuối.
        /// </summary>
        private void SyncActionStates()
        {
            bool canConfirm = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            var rows = _queue.Rows.Cast<DataRow>().ToList();
            var lines = _lines.Rows.Cast<DataRow>().ToList();

            int pending = rows.Count(q => IsPending(Txt(q, "Status")));
            int planned = rows.Count(q => Txt(q, "Status") == "PLAN");
            bool posted = lines.Any(l => Dec(l, "IssuedQty") > 0M) || rows.Any(q => Txt(q, "Status") == "DONE");

            bool cancelled = string.Equals(_info.Status, "CANCELLED", StringComparison.OrdinalIgnoreCase);
            bool closed = cancelled || (lines.Count > 0 && lines.All(l => Dec(l, "RequestedQty") <= Dec(l, "IssuedQty")));

            // Dòng còn nhận được tem: chưa đủ sau khi trừ số đã xuất và tem đã quét (kế hoạch PLAN vẫn phải quét).
            var open = new List<string>();
            foreach (DataRow line in lines)
            {
                long lineId = Lng(line, "ComponentDemandLineId");
                decimal need = Dec(line, "RequestedQty") - Dec(line, "IssuedQty") -
                    rows.Where(q => Lng(q, "DemandLineId") == lineId && IsPending(Txt(q, "Status"))).Sum(q => Dec(q, "PlanQty"));
                if (need > 0M) open.Add(Txt(line, "ComponentPartNo") + " (còn " + need.ToString("N0") + ")");
            }

            _scanLock = cancelled ? "Phiếu đã hủy: không nhận thêm tem."
                : closed ? "Phiếu đã xuất đủ (CLOSED): không nhận thêm tem."
                : lines.Count == 0 ? "Phiếu chưa có dòng linh kiện: chưa nhận tem."
                : open.Count == 0 ? "Hàng chờ đã đủ số lượng. Xuất PART → WIP, hoặc bỏ dòng chờ nếu muốn đổi thùng."
                : string.Empty;

            object slot = _wipSlots.EditValue;
            bool slotOk = slot != null && slot != DBNull.Value && _wipSlots.Properties.GetDataSourceRowByKeyValue(slot) != null;
            bool hasIssueNo = (_issueNo.Text ?? string.Empty).Trim().StartsWith("WIP-", StringComparison.OrdinalIgnoreCase);
            bool idle = !_posting && !_planning && !_scanRunning;

            DataRow focused = _view.GetFocusedDataRow();
            long focusedSeq = Lng(focused, "QueueSeq");
            bool canRemove = rows.Any(q => Convert.ToInt32(q["Seq"]) == focusedSeq && IsReserved(Txt(q, "Status")));
            bool hasLotChain = lines.Any(l => LineLotChain(Lng(l, "ComponentDemandLineId"), false).IndexOf(',') >= 0);

            _scan.Properties.ReadOnly = _scanLock.Length > 0;   // không dùng Enabled=false để focus máy quét không nhảy sang nút
            _planButton.Enabled = idle && canConfirm && !closed && open.Count > 0;
            _postButton.Enabled = idle && canConfirm && !closed && pending > 0 && slotOk;
            _printButton.Enabled = idle && hasIssueNo && posted;
            _removeButton.Enabled = idle && canRemove;
            _clearButton.Enabled = idle && rows.Any(q => Txt(q, "Status") != "DONE");
            _splitTemButton.Enabled = idle && canConfirm;
            _mergeButton.Enabled = idle && canConfirm;
            _lotLabelButton.Enabled = idle && hasLotChain;
            _closeButton.Enabled = !_posting;

            string state = cancelled ? "CANCELLED" : closed ? "CLOSED" : posted ? "PARTIAL" : "DRAFT";
            string hint;
            if (_posting) hint = "Đang xử lý, vui lòng chờ…";
            else if (_planning) hint = "Đang lập kế hoạch ghép LOT…";
            else if (_scanLock.Length > 0 && pending == 0) hint = _scanLock;
            else if (!canConfirm) hint = "Tài khoản không có quyền xác nhận xuất.";
            else if (pending > 0 && !slotOk) hint = "Chọn Slot đích WIP hợp lệ để bật nút 2. XUẤT PART → WIP.";
            else if (_scanLock.Length > 0) hint = _scanLock;
            else if (planned > 0) hint = "Còn " + planned + " thùng trong kế hoạch: quét xác nhận theo lưới.";
            else hint = (state == "PARTIAL" ? "CHỈ quét tem của: " : "Cần quét: ") + string.Join(", ", open);
            _guide.Text = "[" + state + "] " + hint;
            _guide.ToolTip = _guide.Text;
            _guide.Appearance.ForeColor = state == "DRAFT" && _scanLock.Length == 0 ? Color.FromArgb(60, 60, 60) : Color.FromArgb(156, 87, 0);
            _guide.Appearance.Options.UseForeColor = true;

            int step = cancelled ? 0   // phiếu hủy: không sáng bước nào
                : _planning ? 3
                : _posting ? 4
                : closed ? 5
                : lines.Count == 0 ? 1
                : planned > 0 ? 2
                : pending > 0 && open.Count == 0 ? 4
                : 2;
            for (int i = 0; i < _steps.Length; i++)
            {
                bool current = i == step - 1;
                _steps[i].Appearance.BackColor = current ? Color.FromArgb(0, 99, 177) : Color.FromArgb(238, 241, 245);
                _steps[i].Appearance.ForeColor = current ? Color.White : Color.FromArgb(70, 70, 70);
                _steps[i].Appearance.Options.UseBackColor = true;
                _steps[i].Appearance.Options.UseForeColor = true;
            }
        }

        private int QueuedSeqOfHandlingUnit(string qrPayload)
        {
            foreach (DataRow r in _queue.Rows)
            {
                if (!string.Equals(Txt(r, "HandlingUnitQrPayload"), qrPayload, StringComparison.OrdinalIgnoreCase)) continue;
                string st = Txt(r, "Status");
                if (IsReserved(st)) return Convert.ToInt32(r["Seq"]);
            }
            return 0;
        }

        private decimal QueuedQty(long demandLineId)
        {
            decimal sum = 0M;
            foreach (DataRow r in _queue.Rows)
                if (Lng(r, "DemandLineId") == demandLineId && IsReserved(Txt(r, "Status"))) sum += Dec(r, "PlanQty");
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
            FillQueueRow(row, r, status);
            _queue.Rows.Add(row);
        }

        private static void FillQueueRow(DataRow row, ComponentIssueScanResult r, string status)
        {
            row["Status"] = status;
            row["LotNo"] = r.LotNo;
            row["ContainerCode"] = r.ContainerCode;
            row["FromSlotDisplay"] = r.FromSlotDisplay;
            row["CartonMaterialState"] = r.CartonMaterialState;
            row["PartRemainingQty"] = r.PartRemainingQty;
            row["WipRemainingQty"] = r.WipRemainingQty;
            row["HandlingUnitQrPayload"] = r.HandlingUnitQrPayload;
            row["HandlingUnitId"] = r.HandlingUnitId;
            row["PartNo"] = r.PartNo;
            row["PartDescription"] = r.PartDescription;
            row["LabelQty"] = r.LabelQty;
            row["AvailableQty"] = r.AvailableQty;
            row["PlanQty"] = r.PlanQty;
            row["Message"] = r.Message;
            row["DemandLineId"] = r.DemandLineId;
            row["MaterialLotId"] = r.MaterialLotId;
            row["FromSlotId"] = r.FromSlotId;
            row["IdempotencyKey"] = Guid.NewGuid().ToString("N");   // ổn định cho thùng này: retry không xuất đôi
        }

        private void ScanFail(string message)
        {
            ShowScan("✖ " + message, true);
            SetStatus(message, true);
            System.Media.SystemSounds.Exclamation.Play();
        }

        private static string BuildSplitIdempotencyKey(string site, string issueNo, long demandLineId,
            string sourceQr, decimal splitQty, decimal outstandingQty)
        {
            string raw = (site ?? string.Empty) + "|" + (issueNo ?? string.Empty) + "|" +
                demandLineId.ToString(CultureInfo.InvariantCulture) + "|" + (sourceQr ?? string.Empty) + "|" +
                splitQty.ToString(CultureInfo.InvariantCulture) + "|" + outstandingQty.ToString(CultureInfo.InvariantCulture);
            using (SHA256 sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Encoding.UTF8.GetBytes(raw));
                return "ISSUE-SPLIT-" + BitConverter.ToString(hash).Replace("-", string.Empty);
            }
        }

        /// <summary>Một lần quét một tem. Ô quét được xóa ngay và luôn giữ focus để máy quét bắn liên tục; không hộp thoại.</summary>
        private DataRow FindDemandLine(string partNo)
        {
            foreach (DataRow line in _lines.Rows)
                if (string.Equals(Txt(line, "ComponentPartNo"), partNo, StringComparison.OrdinalIgnoreCase))
                    return line;
            return null;
        }

        /// <summary>Scan exact carton QR (FVN v3). One row is queued per carton, while the issue slip remains stable for the production plan line.</summary>
        /// <summary>Lấy mã đang gõ/quét vào hàng đợi rồi xử lý lần lượt (tra cứu SQL chạy nền, UI không đứng).</summary>
        private async void EnqueueScan()
        {
            string raw = (_scan.Text ?? string.Empty).Trim();
            _scan.Text = string.Empty;
            // Khóa trước khi tra cứu: tem không rơi vào bảng từ chối
            if (_scanLock.Length > 0 && !_scanRunning) { ScanFail(_scanLock); return; }
            if (raw.Length == 0) return;
            _scanBacklog.Enqueue(raw);
            if (_scanRunning) return;
            _scanRunning = true;
            try
            {
                SyncActionStates();   // khóa Xóa / Bỏ / Tách / Ghép trong lúc còn tem đang tra cứu
                while (_scanBacklog.Count > 0 && !IsDisposed)
                    await ScanLotAsync(_scanBacklog.Dequeue());
            }
            finally
            {
                _scanRunning = false;
                if (!IsDisposed)
                {
                    SyncActionStates();
                    _scan.Focus();
                }
            }
        }

        private async Task ScanLotAsync(string raw)
        {
            try
            {
                if (_posting) { ScanFail("Đang xuất hàng chờ, chờ xong rồi quét tiếp."); return; }
                if (_planning) { ScanFail("Đang lập kế hoạch ghép LOT, chờ xong rồi quét tiếp."); return; }
                if (_scanLock.Length > 0) { ScanFail(_scanLock); return; }   // tem còn trong hàng đợi khi phiếu vừa đủ
                if (!WarehouseVoucherRules.IsHandlingUnitQr(raw))
                    throw new InvalidOperationException("QR không hợp lệ. Kho phải quét QR thùng (" + WarehouseVoucherRules.QrFormatHint + "), không quét LOT rời.");

                DataRow planRow = _queue.Rows.Cast<DataRow>().FirstOrDefault(q => Txt(q, "Status") == "PLAN" &&
                    string.Equals(Txt(q, "HandlingUnitQrPayload"), raw, StringComparison.OrdinalIgnoreCase));
                int duplicate = planRow == null ? QueuedSeqOfHandlingUnit(raw) : 0;
                if (duplicate > 0) { ScanFail("Thùng này đã nằm trong hàng chờ tại dòng #" + duplicate + "."); return; }

                string siteCode = _info.SiteCode;
                DataTable hu = await Task.Run(() => _service.GetHandlingUnitForIssue(siteCode, raw));
                if (IsDisposed) return;
                if (hu == null || hu.Rows.Count == 0)
                    throw new InvalidOperationException("Không tìm thấy thùng còn khả dụng tại 20-PART." + DescribeUnavailable(siteCode, raw));
                DataRow carton = hu.Rows[0];
                string partNo = Txt(carton, "PartNo");
                string lotNo = Txt(carton, "LotNo");
                string containerCode = Txt(carton, "ContainerCode");
                DataRow demand = planRow == null ? FindDemandLine(partNo)
                    : _lines.Rows.Cast<DataRow>().FirstOrDefault(x => Lng(x, "ComponentDemandLineId") == Lng(planRow, "DemandLineId"));
                if (demand == null)
                    throw new InvalidOperationException("Linh kiện " + partNo + " của thùng " + containerCode +
                        " không thuộc phiếu yêu cầu " + _info.RequestNo + ".");

                long lineId = Lng(demand, "ComponentDemandLineId");
                decimal remaining = Dec(demand, "RequestedQty") - Dec(demand, "IssuedQty") - QueuedQty(lineId) +
                    (planRow == null ? 0M : Dec(planRow, "PlanQty"));
                if (remaining <= 0M)
                    throw new InvalidOperationException("Dòng " + partNo + " đã đủ số lượng yêu cầu (kể cả hàng chờ / kế hoạch ghép LOT; muốn đổi thùng thì bỏ dòng chờ quét trước).");
                decimal wanted = planRow == null ? remaining : Math.Min(remaining, Dec(planRow, "PlanQty"));
                // FIFO theo LOT; trong cùng LOT ưu tiên tem lẻ / thùng đã cấp dở trước thùng nguyên.
                DataTable fifo = _service.GetHandlingUnitIssueCandidates(_info.SiteCode, partNo);
                // Thùng trong kế hoạch đã được chọn theo FIFO. Mã tắt FIFO (Cấu hình FIFO) được quét thùng bất kỳ.
                if (planRow == null && EnforcesFifo(fifo, new[] { raw }))
                {
                    DataRow expected = null;
                    string heldCombineNo = string.Empty;
                    string heldQr = string.Empty;
                    decimal heldByOpenCombineQty = 0M;
                    if (fifo != null)
                    {
                        foreach (DataRow candidate in fifo.Rows)
                        {
                            if (QueuedSeqOfHandlingUnit(Txt(candidate, "QrPayload")) > 0) continue;
                            // Chỉ phần đã được phiếu ghép giữ mới bị loại khỏi FIFO; phần PartFreeQty còn lại vẫn được phép xuất.
                            if (candidate.Table.Columns.Contains("PartFreeQty") && candidate["PartFreeQty"] != DBNull.Value &&
                                Dec(candidate, "PartFreeQty") <= 0M)
                            {
                                decimal candidateHeldQty = candidate.Table.Columns.Contains("HeldByOpenCombineQty")
                                    ? Dec(candidate, "HeldByOpenCombineQty") : 0M;
                                if (candidateHeldQty > heldByOpenCombineQty)
                                {
                                    heldByOpenCombineQty = candidateHeldQty;
                                    heldCombineNo = candidate.Table.Columns.Contains("OpenCombineNo")
                                        ? Txt(candidate, "OpenCombineNo") : string.Empty;
                                    heldQr = Txt(candidate, "QrPayload");
                                }
                                continue;
                            }
                            expected = candidate;
                            break;
                        }
                    }
                    if (expected == null)
                    {
                        if (heldByOpenCombineQty > 0M)
                            throw new InvalidOperationException("Thùng PART " + heldQr + " đang được giữ " +
                                heldByOpenCombineQty.ToString("N0", CultureInfo.InvariantCulture) +
                                " cho phiếu ghép " + (string.IsNullOrWhiteSpace(heldCombineNo) ? "(không rõ mã)" : heldCombineNo) +
                                ". Không thể xuất phần số lượng đã giữ.");
                        throw new InvalidOperationException("Không còn thùng PART khả dụng theo FIFO cho linh kiện " + partNo + ".");
                    }
                    string nextQr = Txt(expected, "QrPayload");
                    if (!string.Equals(nextQr, raw, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("Sai thứ tự FIFO. Hãy quét thùng " + Txt(expected, "ContainerCode") +
                            " | LOT " + Txt(expected, "LotNo") + " | QR " + nextQr +
                            ". Quy tắc: LOT nhập trước, tem lẻ trước trong cùng LOT.");
                }

                // Giữ lại thông tin chọn tách cho thùng quét ngoài thứ tự gợi ý.
                DataRow nextCarton = fifo == null ? null : fifo.Rows.Cast<DataRow>()
                    .FirstOrDefault(x => string.Equals(Txt(x, "QrPayload"), raw, StringComparison.OrdinalIgnoreCase));
                decimal partRemaining = Dec(carton, "PartNotIssuedQty");
                decimal available = Dec(carton, "AvailableQty");
                decimal planned = Math.Min(wanted, Math.Min(partRemaining, available));
                if (planned <= 0M)
                    throw new InvalidOperationException("Thùng không còn số lượng có thể giao tại vị trí PART.");

                // Chỉ tách khi đây là thùng PART nguyên vẹn, còn tồn canonical đủ cho cả thùng,
                // và số lượng còn phải cấp nhỏ hơn thùng. Các thùng lẻ FIFO đã được ưu tiên ở bước trên.
                bool canSplit = planned < partRemaining && available >= partRemaining &&
                    nextCarton != null && nextCarton.Table.Columns.Contains("CanSplit") && Convert.ToInt32(nextCarton["CanSplit"]) == 1;
                if (canSplit && XtraMessageBox.Show(this,
                    "Cần xuất " + wanted.ToString("N3") + " nhưng thùng " + containerCode +
                    " có " + partRemaining.ToString("N3") + ". Tách thành tem xuất " + planned.ToString("N3") +
                    " và thùng còn lại " + (partRemaining - planned).ToString("N3") +
                    " (giữ nguyên MaterialLot / tồn kho)?",
                    "Tách tem theo số lượng xuất", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes)
                {
                    string splitKey = BuildSplitIdempotencyKey(_info.SiteCode, _issueNo.Text, lineId, raw, planned, remaining);
                    string reason = "Tách tem để cấp đúng số lượng còn thiếu theo phiếu " + _issueNo.Text + ", dòng " + lineId + ".";
                    // Giai đoạn 4: tách qua chứng từ HU chung. Thùng gốc bị khóa (RETIRED) khi ghi sổ; cả phần xuất lẫn phần
                    // còn lại đều là thùng mới, có tem mới in trước khi ghi sổ. Không còn dùng usp_FVN_ComponentHU_Split (233).
                    string tplCode = PCTP.Shared.Labels.FvnLabelCatalog.CartonCode;
                    HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftSplit(
                        _info.SiteCode, raw, new List<decimal> { planned, partRemaining - planned }, reason, splitKey, tplCode,
                        PCTP.Shared.Labels.LabelLayoutStore.GetVersion(tplCode));
                    if (!ComponentTemLabelPrinter.PrintAndPostDraft(this, _service, _info.SiteCode, draft, "Tem tách khi xuất linh kiện",
                            "Tem mới chưa in xong khi tách để xuất; hủy chứng từ, thùng gốc giữ nguyên."))
                        throw new InvalidOperationException("Chưa in xong tem mới: đã hủy việc tách, thùng gốc giữ nguyên. Quét lại để thử lại.");
                    string childQr = draft.Outputs[0].QrPayload;
                    if (childQr.Length == 0)
                        throw new InvalidOperationException("Chứng từ tách không trả về QR thùng xuất.");
                    int childQueued = QueuedSeqOfHandlingUnit(childQr);
                    if (childQueued > 0)
                        throw new InvalidOperationException("Tem con " + childQr + " đã nằm trong hàng chờ tại dòng #" + childQueued + ".");
                    DataTable child = _service.GetHandlingUnitForIssue(_info.SiteCode, childQr);
                    if (child == null || child.Rows.Count == 0)
                        throw new InvalidOperationException("Đã tách thùng nhưng chưa resolve được QR tem con " + childQr + "; kiểm tra lại bằng timeline trước khi thao tác tiếp.");
                    carton = child.Rows[0];
                    raw = childQr;
                    lotNo = Txt(carton, "LotNo");
                    containerCode = Txt(carton, "ContainerCode");
                    partRemaining = Dec(carton, "PartNotIssuedQty");
                    available = Dec(carton, "AvailableQty");
                    planned = Math.Min(wanted, Math.Min(partRemaining, available));
                    if (planned <= 0M)
                        throw new InvalidOperationException("Tem con vừa tách không còn số lượng khả dụng để xuất.");
                }

                var result = new ComponentIssueScanResult
                {
                    Status = planned < remaining ? ComponentIssueScanStatus.Warn : ComponentIssueScanStatus.Ok,
                    LotNo = lotNo,
                    PartNo = partNo,
                    PartDescription = Txt(carton, "PartDescription"),
                    LabelQty = Dec(carton, "PackedQty"),
                    AvailableQty = available,
                    PlanQty = planned,
                    DemandLineId = lineId,
                    MaterialLotId = Lng(carton, "MaterialLotId"),
                    FromSlotId = Convert.ToInt32(carton["FromSlotId"]),
                    HandlingUnitId = Lng(carton, "HandlingUnitId"),
                    HandlingUnitQrPayload = raw,
                    ContainerCode = containerCode,
                    FromSlotDisplay = Txt(carton, "SourceDisplay"),
                    CartonMaterialState = Txt(carton, "CartonMaterialState"),
                    PartRemainingQty = partRemaining,
                    WipRemainingQty = Dec(carton, "WipRemainingQty"),
                    Message = planned < remaining
                        ? "Thùng cấp " + planned.ToString("N3") + "; dòng yêu cầu còn " + remaining.ToString("N3") + "."
                        : "Thùng hợp lệ, sẵn sàng giao."
                };
                string status = result.Status == ComponentIssueScanStatus.Warn ? "WARN" : "OK";
                if (planRow == null) AddQueueRow(result, status);
                else FillQueueRow(planRow, result, status);   // giữ vị trí trong hàng chờ = thứ tự xuất FIFO
                RebuildDisplay();
                ShowScan("✔ " + containerCode + " | " + partNo + " | LOT-Tem " + LotTemText(raw, lotNo) +
                    " | giao " + planned.ToString("N3"), false);
                SetStatus("Đã thêm thùng " + containerCode + " vào phiếu bàn giao " + _issueNo.Text + ".", false);
            }
            catch (Exception ex)
            {
                var rejected = new ComponentIssueScanResult
                {
                    Status = ComponentIssueScanStatus.Err,
                    LotNo = raw,
                    HandlingUnitQrPayload = raw,
                    Message = ExplainScanError(raw, ex) + ReplacementHint(raw)
                };
                AddQueueRow(rejected, "ERR");
                RebuildDisplay();
                ScanFail(rejected.Message);
            }
        }

        /// <summary>Chỉ đọc: nêu trạng thái thật của QR bị từ chối. Không nới điều kiện chọn thùng.</summary>
        private static string DescribeUnavailable(string siteCode, string qr)
        {
            try
            {
                using (var cn = new System.Data.SqlClient.SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new System.Data.SqlClient.SqlCommand(@"SELECT TOP (1) h.HandlingUnitStatus,l.LifecycleState,b.PartNotIssuedQty
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId
WHERE h.SiteCode=@Site AND h.QrPayload=@Qr", cn))
                {
                    cmd.Parameters.AddWithValue("@Site", siteCode);
                    cmd.Parameters.AddWithValue("@Qr", qr);
                    cn.Open();
                    using (var r = cmd.ExecuteReader())
                    {
                        if (!r.Read()) return " QR chưa đăng ký thùng (HU) tại site " + siteCode + ".";
                        return " Trạng thái thùng: " + Convert.ToString(r[0]) + " / " + Convert.ToString(r[1]) +
                            ", còn tại PART: " + Convert.ToString(r[2]) + ".";
                    }
                }
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("DescribeUnavailable: " + ex.Message);
                return string.Empty;
            }
        }

        private void OpenSplitTem()
        {
            if (_posting || _planning || _scanRunning) return;
            try
            {
                using (var form = new FormTachTemLinhKien(_service, _info.SiteCode))
                {
                    form.ShowDialog(this);
                    if (form.Changed) SetStatus("Đã tách tem. Quét tem con / tem gốc để xuất.", false);
                }
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
            finally { _scan.Focus(); }
        }

        /// <summary>Tem đã tách / ghép: chỉ ra tem đang hiệu lực (migration 306). Không tra được thì để trống.</summary>
        private string ReplacementHint(string raw)
        {
            try
            {
                var found = PCTP.Modules.MesPlanning.HandlingUnitOperationService.FindReplacements(raw, _info.SiteCode);
                return found.Count == 0 ? string.Empty : " Tem này đã được thay bằng: " + string.Join(", ", found) + ".";
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("ReplacementHint: " + ex.Message);
                return string.Empty;
            }
        }

        /// <summary>Tem nhận hàng trước migration 224 chưa có thùng: báo rõ nguyên nhân thay vì "QR thùng không tồn tại".</summary>
        private static string ExplainScanError(string raw, Exception ex)
        {
            string message = ex == null ? string.Empty : ex.Message ?? string.Empty;
            bool notFound = message.IndexOf("không tồn tại", StringComparison.OrdinalIgnoreCase) >= 0;
            if (notFound && PCTP.Shared.QrKindRegistry.Is(raw, PCTP.Shared.QrKind.Component))
                return "Tem này nhận hàng trước migration 224 nên chưa có thùng (chưa có QR thùng). Nhờ quản trị chạy script back-fill " +
                    "ComponentTemHandlingUnitBackfill.sql (xem danh sách trước khi áp dụng) rồi quét lại.";
            return message;
        }

        /// <summary>LOT-Tem (vd 261207A0021A02E3-2) để phân biệt các tem cùng một LOT gộp; tem cũ giữ nguyên LOT.</summary>
        private static string LotTemText(string qrPayload, string lotNo)
        {
            string lot, error; int tem;
            if (!string.IsNullOrEmpty(qrPayload) &&
                PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.TryParse(qrPayload, true, out lot, out tem, out error))
                return PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.HumanText(lot, tem);
            return lotNo ?? string.Empty;
        }

        private void RemoveSelectedLot()
        {
            if (_posting || _planning || _scanRunning) return;
            DataRow shown = _view.GetFocusedDataRow();
            string qrPayload = Txt(shown, "HandlingUnitQrPayload");
            if (qrPayload.Length == 0) { SetStatus("Chọn dòng có mã thùng cần bỏ.", true); return; }
            for (int i = _queue.Rows.Count - 1; i >= 0; i--)
            {
                DataRow q = _queue.Rows[i];
                // Theo số dòng chờ: một thùng tách cho 2 dòng yêu cầu có 2 dòng kế hoạch cùng QR.
                if (Convert.ToInt32(q["Seq"]) == (int)Lng(shown, "QueueSeq") && IsReserved(Txt(q, "Status")))
                {
                    _queue.Rows.RemoveAt(i);
                    break;
                }
            }
            RebuildDisplay();
            _scan.Focus();
        }

        private void ClearQueue()
        {
            if (_posting || _planning || _scanRunning) return;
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
            SyncActionStates();
            UseWaitCursor = posting;
        }

        /// <summary>
        /// Xuất tất cả tem hợp lệ. Mỗi tem là một giao dịch riêng (tem lỗi không làm hỏng tem khác) với khóa idempotency cố định của tem:
        /// bấm lại sau lỗi mạng/timeout chỉ xuất những tem chưa thành công.
        /// </summary>
        private async void PostAllClick(object sender, EventArgs e)
        {
            if (_posting) return;
            if (_scanRunning || _planning) { SetStatus("Đang xử lý tem / kế hoạch ghép LOT, chờ xong rồi bấm xuất.", true); return; }
            try
            {
                var pending = new List<DataRow>();
                decimal total = 0M;
                foreach (DataRow r in _queue.Rows)
                    if (IsPending(Txt(r, "Status"))) { pending.Add(r); total += Dec(r, "PlanQty"); }
                if (pending.Count == 0) { SetStatus("Chưa có tem hợp lệ để xuất.", true); return; }

                if (string.Equals(_info.Status, "CANCELLED", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Phiếu đã hủy: không được xuất.");
                if (_lines.Rows.Count > 0 && _lines.Rows.Cast<DataRow>().All(l => Dec(l, "RequestedQty") <= Dec(l, "IssuedQty")))
                    throw new InvalidOperationException("Phiếu đã xuất đủ: không được xuất thêm.");

                if (_wipSlots.EditValue == null || _wipSlots.EditValue == DBNull.Value
                    || _wipSlots.Properties.GetDataSourceRowByKeyValue(_wipSlots.EditValue) == null)
                    throw new InvalidOperationException("Chọn Slot đích WIP trước khi xuất.");
                string issueNo = (_issueNo.Text ?? string.Empty).Trim();
                if (issueNo.Length == 0) throw new InvalidOperationException("Nhập Số phiếu xuất.");
                int toSlot = Convert.ToInt32(_wipSlots.EditValue);

                if (XtraMessageBox.Show(this,
                        "Xuất " + pending.Count + " tem, tổng " + total.ToString("N3") + ", từ PART sang slot WIP \"" + _wipSlots.Text +
                        "\" (số phiếu " + issueNo + ")?" + UnscannedPlanNote(), Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;

                SetPosting(true);
                string user = Environment.UserName;
                string site = _info.SiteCode;
                int ok = 0, failed = 0, index = 0;
                foreach (DataRow row in pending)
                {
                    index++;
                    long line = Lng(row, "DemandLineId");
                    string qrPayload = Txt(row, "HandlingUnitQrPayload");
                    int from = Convert.ToInt32(row["FromSlotId"]);
                    decimal qty = Dec(row, "PlanQty");
                    string key = Txt(row, "IdempotencyKey");
                    string combineQr = Txt(row, "CombineQr");   // rỗng = xuất thùng lẻ, mọi phần đang giữ vẫn bị chặn
                    SetStatus("Đang xuất " + index + "/" + pending.Count + "…", false);
                    try
                    {
                        DataTable result = await Task.Run(() => _service.PostIssueHandlingUnit(site, issueNo, line, qrPayload, from, toSlot, qty, user, key, combineQr));
                        row["Status"] = "DONE";
                        row["Message"] = "Đã giao thùng. Giao dịch MES #" +
                            (result != null && result.Rows.Count > 0 && result.Columns.Contains("InventoryTransactionId") ? Convert.ToString(result.Rows[0]["InventoryTransactionId"]) : "?");
                        try
                        {
                            DataTable balance = await Task.Run(() => _service.GetHandlingUnitMaterialBalance(site, qrPayload));
                            if (balance != null && balance.Rows.Count > 0)
                            {
                                DataRow b = balance.Rows[0];
                                foreach (DataRow queued in _queue.Rows)
                                {
                                    if (!string.Equals(Txt(queued, "HandlingUnitQrPayload"), qrPayload, StringComparison.OrdinalIgnoreCase)) continue;
                                    queued["PartRemainingQty"] = Dec(b, "PartNotIssuedQty");
                                    queued["WipRemainingQty"] = Dec(b, "WipRemainingQty");
                                    queued["CartonMaterialState"] = Txt(b, "CartonMaterialState");
                                }
                                row["Message"] = Convert.ToString(row["Message"]) +
                                    " | Còn PART " + Dec(b, "PartNotIssuedQty").ToString("N3") +
                                    " | Còn WIP " + Dec(b, "WipRemainingQty").ToString("N3");
                            }
                        }
                        catch (Exception balanceError)
                        {
                            row["Message"] = Convert.ToString(row["Message"]) +
                                " | Chưa tải lại được tồn thùng: " + balanceError.Message;
                        }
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

        // ------------------------------------------------------------------ ghép LOT tự động

        /// <param name="cartonQrs">Thùng đang quét: quy tắc theo Location (237) xét đúng nơi thùng được lấy. Null / không có trong danh sách = xét cả mã.</param>
        private static bool EnforcesFifo(DataTable candidates, IEnumerable<string> cartonQrs = null)
        {
            // Chỉ mã được thiết lập EnforceFifo = 1 (Cấu hình FIFO) mới buộc FIFO khi xuất; mã chưa cấu hình thì không.
            bool present = candidates != null && candidates.Columns.Contains("EnforceFifo");
            return ComponentFifoPolicy.IsEnforced(present, present
                ? ComponentFifoPolicy.RowsFor(candidates.Rows.Cast<DataRow>().ToList(), r => Convert.ToString(r["QrPayload"]), cartonQrs)
                    .Select(r => r["EnforceFifo"] == DBNull.Value ? (bool?)null : Convert.ToBoolean(r["EnforceFifo"]))
                : null);
        }

        private string UnscannedPlanNote()
        {
            int plan = _queue.Rows.Cast<DataRow>().Count(q => Txt(q, "Status") == "PLAN");
            return plan == 0 ? string.Empty
                : "\n\nCòn " + plan + " thùng trong kế hoạch ghép LOT CHƯA QUÉT sẽ không được xuất (mã bắt buộc FIFO có thể bị chặn nếu bỏ qua LOT cũ).";
        }

        /// <summary>
        /// Từ số còn phải cấp của phiếu yêu cầu và tồn từng LOT/thùng, tự chọn thùng theo FIFO và ghép LOT. Kết quả chỉ vào phiếu ở
        /// trạng thái "chờ quét": kho vẫn quét QR từng thùng để xác nhận, tem chỉ được tách khi quét đúng thùng đó.
        /// </summary>
        private async void AutoPlanClick(object sender, EventArgs e)
        {
            if (_posting || _planning) return;
            if (_scanRunning) { SetStatus("Đang xử lý các tem vừa quét, chờ xong rồi ghép LOT.", true); return; }
            try
            {
                _planning = true;
                SyncActionStates();
                UseWaitCursor = true;
                var demands = new List<ComponentLotDemand>();
                foreach (DataRow line in _lines.Rows)
                {
                    long lineId = Lng(line, "ComponentDemandLineId");
                    decimal queued = _queue.Rows.Cast<DataRow>()
                        .Where(q => Lng(q, "DemandLineId") == lineId && IsPending(Txt(q, "Status"))).Sum(q => Dec(q, "PlanQty"));
                    decimal outstanding = Dec(line, "RequestedQty") - Dec(line, "IssuedQty") - queued;
                    if (outstanding > 0M)
                        demands.Add(new ComponentLotDemand { DemandLineId = lineId, PartNo = Txt(line, "ComponentPartNo"), Outstanding = outstanding });
                }
                if (demands.Count == 0) { SetStatus("Phiếu đã đủ số lượng (kể cả tem đang chờ xuất).", false); return; }

                string site = _info.SiteCode;
                var cartons = new List<ComponentLotCarton>();
                foreach (string part in demands.Select(x => x.PartNo).Distinct(StringComparer.OrdinalIgnoreCase).ToList())
                {
                    DataTable candidates = await Task.Run(() => _service.GetHandlingUnitIssueCandidates(site, part));
                    if (candidates == null) continue;
                    bool enforceFifo = EnforcesFifo(candidates);
                    foreach (DataRow c in candidates.Rows)
                        cartons.Add(new ComponentLotCarton
                        {
                            PartNo = part,
                            QrPayload = Txt(c, "QrPayload"),
                            ContainerCode = Txt(c, "ContainerCode"),
                            LotNo = Txt(c, "LotNo"),
                            MaterialLotId = Lng(c, "MaterialLotId"),
                            // 235: bỏ phần tem ghép FVNG đang giữ (CSDL chưa có cột => dùng PartNotIssuedQty như trước)
                            PartRemainingQty = c.Table.Columns.Contains("PartFreeQty") && c["PartFreeQty"] != DBNull.Value
                                ? Math.Max(0M, Dec(c, "PartFreeQty")) : Dec(c, "PartNotIssuedQty"),
                            LotHeldQty = c.Table.Columns.Contains("LotHeldQty") && c["LotHeldQty"] != DBNull.Value ? Dec(c, "LotHeldQty") : 0M,
                            LotAvailableQty = c.Table.Columns.Contains("LotAvailableQty") && c["LotAvailableQty"] != DBNull.Value
                                ? (decimal?)Convert.ToDecimal(c["LotAvailableQty"]) : null,
                            CanSplit = c.Table.Columns.Contains("CanSplit") && c["CanSplit"] != DBNull.Value && Convert.ToInt32(c["CanSplit"]) == 1,
                            EnforceFifo = enforceFifo
                        });
                }

                var pendingRows = _queue.Rows.Cast<DataRow>().Where(q => IsPending(Txt(q, "Status"))).ToList();
                List<ComponentLotLinePlan> plan = ComponentLotAllocationPlanner.Plan(demands, cartons,
                    pendingRows.Select(q => Txt(q, "HandlingUnitQrPayload")).ToList(),
                    pendingRows.GroupBy(q => Lng(q, "MaterialLotId")).ToDictionary(g => g.Key, g => g.Sum(q => Dec(q, "PlanQty"))));
                if (IsDisposed) return;

                using (var preview = new FormGhepLotLinhKien(plan))
                    if (preview.ShowDialog(this) != DialogResult.OK) return;

                // Đọc đủ slot nguồn của mọi thùng trước, lỗi giữa chừng thì hàng chờ giữ nguyên.
                var planned = new List<ComponentIssueScanResult>();
                foreach (ComponentLotPick pick in plan.SelectMany(x => x.Picks))
                {
                    string qr = pick.QrPayload;
                    DataTable hu = await Task.Run(() => _service.GetHandlingUnitForIssue(site, qr));
                    if (hu == null || hu.Rows.Count == 0)
                        throw new InvalidOperationException("Thùng " + pick.ContainerCode + " không còn khả dụng, hãy ghép LOT lại.");
                    DataRow carton = hu.Rows[0];
                    planned.Add(new ComponentIssueScanResult
                    {
                        Status = ComponentIssueScanStatus.Ok,
                        LotNo = pick.LotNo,
                        PartNo = pick.PartNo,
                        PartDescription = Txt(carton, "PartDescription"),
                        LabelQty = Dec(carton, "PackedQty"),
                        AvailableQty = Dec(carton, "AvailableQty"),
                        PlanQty = pick.Qty,
                        DemandLineId = pick.DemandLineId,
                        MaterialLotId = pick.MaterialLotId,
                        FromSlotId = Convert.ToInt32(carton["FromSlotId"]),
                        HandlingUnitId = Lng(carton, "HandlingUnitId"),
                        HandlingUnitQrPayload = qr,
                        ContainerCode = pick.ContainerCode,
                        FromSlotDisplay = Txt(carton, "SourceDisplay"),
                        CartonMaterialState = Txt(carton, "CartonMaterialState"),
                        PartRemainingQty = Dec(carton, "PartNotIssuedQty"),
                        WipRemainingQty = Dec(carton, "WipRemainingQty"),
                        Message = "Chờ quét xác nhận: lấy " + pick.Qty.ToString("N3") + " / thùng " + pick.CartonQty.ToString("N3") +
                            (pick.NeedsSplit ? " (tách tem khi quét)." : ".")
                    });
                }

                for (int i = _queue.Rows.Count - 1; i >= 0; i--)
                    if (Txt(_queue.Rows[i], "Status") == "PLAN") _queue.Rows.RemoveAt(i);
                foreach (ComponentIssueScanResult item in planned) AddQueueRow(item, "PLAN");
                RebuildDisplay();

                decimal shortage = plan.Sum(x => x.Shortage);
                SetStatus("Đã ghép LOT " + planned.Count + " thùng. Quét QR từng thùng theo lưới để xác nhận rồi bấm XUẤT PART → WIP." +
                    (shortage > 0M ? " Còn thiếu " + shortage.ToString("N3") + "." : string.Empty), shortage > 0M);
            }
            catch (Exception ex)
            {
                SetStatus("Không thể ghép LOT: " + ex.Message, true);
                XtraMessageBox.Show(this, ex.Message, "Ghép LOT tự động", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally
            {
                _planning = false;
                if (!IsDisposed)
                {
                    SyncActionStates();
                    UseWaitCursor = false;
                    _scan.Focus();
                }
            }
        }

        /// <summary>In tem ghép LOT bằng đúng luồng in của thành phẩm, cho các dòng có từ 2 LOT trở lên (chỉ tính tem đã quét / đã xuất).</summary>
        private void PrintLotChainLabels()
        {
            try
            {
                var qrs = new List<string>();
                foreach (DataRow line in _lines.Rows)
                {
                    long demandLineId = Lng(line, "ComponentDemandLineId");
                    string chain = LineLotChain(demandLineId, false);
                    if (chain.IndexOf(',') < 0) continue;
                    foreach (DataRow queued in _queue.Rows)
                    {
                        if (Txt(queued, "Status") != "OK" && Txt(queued, "Status") != "DONE") continue;
                        if (Convert.ToInt64(queued["DemandLineId"], CultureInfo.InvariantCulture) != demandLineId) continue;
                        string qr = Txt(queued, "HandlingUnitQrPayload");
                        if (!string.IsNullOrWhiteSpace(qr)) qrs.Add(qr);
                    }
                }
                qrs = qrs.Distinct(StringComparer.Ordinal).ToList();
                if (qrs.Count == 0)
                    throw new InvalidOperationException("Không có HU đã xác nhận trong hàng chờ cho các dòng ghép từ nhiều LOT.");
                int count = PCTP.Modules.GiaoHangKhach.SubForm.FormTachLotGiaoHang.PreviewCartonLabels(qrs);
                SetStatus("Đã mở xem trước " + count + " tem HU FVN v3 cho các dòng ghép LOT.", false);
            }
            catch (Exception ex)
            {
                SetStatus("Không thể in tem HU ghép LOT: " + ex.Message, true);
                XtraMessageBox.Show(this, ex.Message, "Tem HU ghép LOT", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
        private static string BuildMergeIdempotencyKey(string site, IEnumerable<string> sourceQrs)
        {
            string raw = (site ?? string.Empty) + "|" + string.Join("|", sourceQrs.OrderBy(x => x, StringComparer.OrdinalIgnoreCase));
            using (SHA256 sha = SHA256.Create())
            {
                byte[] hash = sha.ComputeHash(Encoding.UTF8.GetBytes(raw));
                return "ISSUE-MERGE-" + BitConverter.ToString(hash).Replace("-", string.Empty);
            }
        }

        private void MergeCartons(object sender, EventArgs e)
        {
            if (_posting || _planning || _scanRunning) return;
            if (UserSession.Current == null || !UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM"))
            {
                SetStatus("Bạn không có quyền ghép thùng linh kiện.", true);
                return;
            }

            string baseQr = Convert.ToString(XtraInputBox.Show("Ghép bù thùng lẻ", "Quét QR thùng lẻ cần ghép:", string.Empty)).Trim();
            if (baseQr.Length == 0) return;
            if (QueuedSeqOfHandlingUnit(baseQr) > 0)
            {
                SetStatus("Thùng đang nằm trong hàng chờ xuất. Hãy xử lý dòng chờ trước.", true);
                return;
            }
            try
            {
                LoadTopUpItem(baseQr, out string partNo, out decimal packQty);
                var candidates = _service.GetHandlingUnitIssueCandidates(_info.SiteCode, partNo);
                // Thùng đã nằm trong hàng chờ xuất thì không cho chọn làm thùng thứ hai.
                var queued = candidates.Rows.Cast<DataRow>().Select(r => Convert.ToString(r["QrPayload"]))
                    .Where(q => QueuedSeqOfHandlingUnit(q) > 0).ToList();
                string donorQr; decimal take;
                using (var form = new PCTP.Modules.KhoLinhKien.UI.FormGhepHaiLotHu(candidates, baseQr, packQty, queued))
                {
                    if (form.ShowDialog(this) != DialogResult.OK) return;
                    donorQr = form.DonorQr; take = form.TakeQty;
                }
                SetPosting(true);
                string tplCode = PCTP.Shared.Labels.FvnLabelCatalog.CartonCode;
                HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftMergeTopUp(
                    _info.SiteCode, baseQr, donorQr, take, "Ghép bù thùng lẻ khác LOT (xuất linh kiện)",
                    "XUAT-TOPUP-" + Guid.NewGuid().ToString("N"), tplCode, PCTP.Shared.Labels.LabelLayoutStore.GetVersion(tplCode));
                if (!ComponentTemLabelPrinter.PrintAndPostDraft(this, _service, _info.SiteCode, draft, "Tem ghép thùng linh kiện",
                        "Tem chưa in xong; hủy chứng từ, hai thùng nguồn giữ nguyên."))
                    throw new InvalidOperationException("Chưa in xong tem: đã hủy chứng từ, hai thùng nguồn giữ nguyên.");
                SetStatus("Đã ghép. QR thùng ghép: " + draft.Outputs[0].QrPayload, false);
                LoadLines();
            }
            catch (Exception ex)
            {
                SetStatus("Không thể ghép thùng: " + ex.Message, true);
                XtraMessageBox.Show(this, ex.Message, "Ghép bù thùng lẻ", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally
            {
                SetPosting(false);
                _scan.Focus();
            }
        }

        /// <summary>Mã hàng và quy cách đóng gói của thùng được quét (cùng nguồn quy cách với SQL 362).</summary>
        private void LoadTopUpItem(string qr, out string partNo, out decimal packQty)
        {
            using (var cn = new System.Data.SqlClient.SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new System.Data.SqlClient.SqlCommand(@"SELECT TOP (1) c.PartNo,
 (SELECT TOP(1) CONVERT(decimal(18,3),s.UnitsPerCarton)
  FROM MES.FVN_PackagingSpec s
  WHERE s.SiteCode=h.SiteCode AND s.PartNo=c.PartNo AND s.LabelCategory='COMPONENT' AND s.IsActive=1
    AND s.EffectiveFromUtc<=SYSUTCDATETIME() AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME())
  ORDER BY s.EffectiveFromUtc DESC,s.PackagingSpecId DESC)
FROM MES.FVN_HandlingUnit h JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId=h.HandlingUnitId
WHERE h.SiteCode=@Site AND h.QrPayload=@Qr", cn))
            {
                cmd.Parameters.AddWithValue("@Site", _info.SiteCode);
                cmd.Parameters.AddWithValue("@Qr", qr);
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    if (!reader.Read()) throw new InvalidOperationException("Không tìm thấy thùng với QR này.");
                    partNo = reader.GetString(0);
                    packQty = reader.IsDBNull(1) ? 0m : reader.GetDecimal(1);
                }
            }
        }

        private void PrintHandoverSlip()
        {
            // Phiếu xuất linh kiện (XtraReport, QR = số phiếu xuất) — thay cho bản vẽ text cũ.
            PCTP.Modules.KhoLinhKien.ComponentSlipPrinter.PrintIssueSlip(this, _info.SiteCode, (_issueNo.Text ?? string.Empty).Trim());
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
