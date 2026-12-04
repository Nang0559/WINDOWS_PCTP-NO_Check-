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
    /// <summary>
    /// Phiếu yêu cầu linh kiện do sản xuất đã GỬI (MES.FVN_ComponentRequest, migration 183/184) và xuất PART → WIP theo phiếu.
    /// Lưới trên = phiếu yêu cầu đang mở; lưới dưới = dòng linh kiện còn thiếu của phiếu (BOM − tồn WIP, đã tính lúc gửi).
    /// Kế hoạch FIRM chưa gửi yêu cầu KHÔNG hiển thị ở đây (xem màn Điều hành sản xuất, công đoạn 02 Cấp linh kiện).
    /// </summary>
    public sealed class FormYeuCauVaXuatLinhKien : XtraForm
    {
        private readonly IComponentDemandService _service;
        private readonly IComponentRequestService _requests = MesComponentRequestComposition.Create();
        private readonly GridControl _plans = new GridControl();
        private readonly GridControl _demands = new GridControl();
        private readonly GridView _planView;
        private readonly GridView _demandView;
        private readonly FvnSiteLookupEdit _site = new FvnSiteLookupEdit();
        private FvnConsoleScreenFrame _frame;
        private readonly TextEdit _issueNo = new TextEdit();
        private readonly TextEdit _scan = new TextEdit();
        private readonly LabelControl _scanInfo = new LabelControl();
        private readonly LookUpEdit _lots = new LookUpEdit();
        private readonly LookUpEdit _wipSlots = new LookUpEdit();
        private readonly SpinEdit _qty = new SpinEdit();
        private readonly SimpleButton _postButton = new SimpleButton();

        // Hàng chờ xuất: quét liên tục nhiều tem, kiểm tra từng tem, rồi xuất cả loạt một lần.
        private readonly GridControl _queueGrid = new GridControl();
        private readonly GridView _queueView;
        private readonly DataTable _queue = BuildQueueTable();
        private readonly LabelControl _queueInfo = new LabelControl();
        private readonly SimpleButton _postAllButton = new SimpleButton();
        private readonly SimpleButton _removeButton = new SimpleButton();
        private readonly SimpleButton _clearButton = new SimpleButton();
        private long _queueRequestId;
        private bool _posting;

        public FormYeuCauVaXuatLinhKien()
            : this(new ComponentDemandService(new ComponentDemandRepository()))
        {
        }

        public FormYeuCauVaXuatLinhKien(IComponentDemandService service)
        {
            AuthorizationGuard.Demand("MES.COMPONENT_DEMAND", "VIEW");
            AuthorizationGuard.Demand("MES.COMPONENT_ISSUE", "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _planView = new GridView(_plans);
            _demandView = new GridView(_demands);
            _queueView = new GridView(_queueGrid);
            Text = "Yêu cầu linh kiện và điều chuyển PART → WIP";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            Size = new Size(1360, 850);
            MinimumSize = new Size(1050, 680);
            BuildUi();
            Load += (s, e) =>
            {
                // Site chuẩn: dbo.vFVN_Site ∩ phạm vi của cả nhu cầu linh kiện lẫn xuất PART → WIP.
                _site.LoadForFunctions(new[] { "MES.COMPONENT_DEMAND", "MES.COMPONENT_ISSUE" });
                if (_site.SiteCount == 0)
                {
                    SetStatus(string.IsNullOrEmpty(_site.LastError)
                        ? "Không tìm thấy Site trong phạm vi được cấp cho tài khoản."
                        : _site.LastError, true);
                    return;
                }
                LoadPlans();
            };
        }

        private void BuildUi()
        {
            _site.Width = 150;
            _site.SiteChanged += (s, e) => LoadPlans();
            var reload = new SimpleButton();
            FvnConsoleScreen.StyleButton(reload, "TẢI PHIẾU YÊU CẦU", 160, (s, e) => LoadPlans());
            var reconcile = new SimpleButton();
            FvnConsoleScreen.StyleButton(reconcile, "ĐỒNG BỘ YÊU CẦU BOM", 190, GenerateClick,
                UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "CREATE"));
            var board = new SimpleButton();
            FvnConsoleScreen.StyleButton(board, "PHIẾU YÊU CẦU TỪ SX", 190, (s, e) => OpenRequestBoard(),
                UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "VIEW"));
            var filter = FvnConsoleScreen.CreateFilterCard(
                FvnConsoleScreen.Caption("Site"), _site, reload, reconcile, board);

            ConfigureGrid(_plans, _planView);
            ConfigureGrid(_demands, _demandView);
            _planView.SelectionChanged += (s, e) => LoadDemand();
            _demandView.SelectionChanged += (s, e) => LoadIssueOptions();

            var issue = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = true, BackColor = Color.White };
            issue.Controls.Add(FvnConsoleScreen.Caption("Quét QR thùng"));
            _scan.Width = 300;
            _scan.Properties.NullValuePrompt = "Quét liên tục từng tem (máy quét tự Enter)";
            _scan.Properties.NullValuePromptShowForEmptyValue = true;
            _scan.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.SuppressKeyPress = true;
                ScanLot();
            };
            issue.Controls.Add(_scan);
            issue.Controls.Add(FvnConsoleScreen.Caption("LOT / Slot nguồn"));
            ConfigureLookup(_lots, 330);
            issue.Controls.Add(_lots);
            issue.Controls.Add(FvnConsoleScreen.Caption("Slot đích WIP"));
            ConfigureLookup(_wipSlots, 260);
            issue.Controls.Add(_wipSlots);
            issue.Controls.Add(FvnConsoleScreen.Caption("Số lượng"));
            _qty.Width = 110;
            _qty.Properties.IsFloatValue = true;
            _qty.Properties.Mask.EditMask = "n3";
            _qty.Properties.Mask.UseMaskAsDisplayFormat = true;
            _qty.Properties.MinValue = 0.001M;
            _qty.Properties.MaxValue = 1000000000M;
            _qty.Properties.Increment = 1M;
            _qty.EditValue = 1M;
            issue.Controls.Add(_qty);
            issue.Controls.Add(FvnConsoleScreen.Caption("Số phiếu"));
            _issueNo.Width = 180;
            _issueNo.Text = "WIP-" + DateTime.Now.ToString("yyyyMMddHHmmss");
            issue.Controls.Add(_issueNo);

            _postButton.Text = "XUẤT PART → WIP";
            _postButton.Width = 175;
            _postButton.Height = 32;
            _postButton.Enabled = UserSession.Current != null &&
                UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            _postButton.Click += PostClick;
            issue.Controls.Add(_postButton);

            bool canIssue = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            ConfigureGrid(_queueGrid, _queueView);
            _queueGrid.DataSource = _queue;
            _queueView.PopulateColumns();
            FormatQueueColumns();
            _queueView.OptionsBehavior.Editable = false;
            _queueView.RowStyle += QueueRowStyle;
            _postAllButton.Text = "XUẤT TẤT CẢ HÀNG CHỜ";
            _postAllButton.Width = 190;
            _postAllButton.Height = 32;
            _postAllButton.Enabled = canIssue;
            _postAllButton.Click += PostAllClick;
            _removeButton.Text = "BỎ DÒNG CHỌN";
            _removeButton.Width = 130;
            _removeButton.Height = 32;
            _removeButton.Click += (s, e) => RemoveSelectedQueueRow();
            _clearButton.Text = "XÓA HÀNG CHỜ";
            _clearButton.Width = 130;
            _clearButton.Height = 32;
            _clearButton.Click += (s, e) => ClearQueue();
            _queueInfo.AutoSizeMode = LabelAutoSizeMode.None;
            _queueInfo.Width = 520;
            _queueInfo.Height = 32;
            issue.Controls.Add(_postAllButton);
            issue.Controls.Add(_removeButton);
            issue.Controls.Add(_clearButton);
            issue.Controls.Add(_queueInfo);
            RefreshQueueInfo();

            var issueCard = new FvnCardPanel { Dock = DockStyle.Fill };
            issueCard.Controls.Add(issue);

            var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 4, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 26));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 26));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 48));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 120));
            body.Controls.Add(Card(_plans), 0, 0);
            body.Controls.Add(Card(_demands), 0, 1);
            body.Controls.Add(Card(_queueGrid), 0, 2);
            body.Controls.Add(issueCard, 0, 3);

            _frame = FvnConsoleScreen.Compose(this,
                "YÊU CẦU LINH KIỆN & XUẤT PART → WIP",
                "Sản xuất gửi yêu cầu (BOM − tồn WIP) → kho PART xuất LOT sang slot WIP theo phiếu | Site theo phạm vi tài khoản",
                filter, FvnConsoleScreen.FilterCardHeight, body);
        }

        private static Control Card(Control grid)
        {
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1), Margin = new Padding(0, 0, 0, 8) };
            card.Controls.Add(grid);
            return card;
        }

        private void SetStatus(string text, bool warning)
        {
            if (_frame != null) _frame.SetStatus(text, warning);
        }

        private static void ConfigureGrid(GridControl grid, GridView view)
        {
            FvnConsoleScreen.StyleGrid(grid, view);
        }

        private static void ConfigureLookup(LookUpEdit editor, int width)
        {
            editor.Width = width;
            editor.Properties.NullText = "";
            editor.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.Standard;
            editor.Properties.PopupFilterMode = DevExpress.XtraEditors.PopupFilterMode.Contains;
            editor.Properties.BestFitMode = DevExpress.XtraEditors.Controls.BestFitMode.BestFitResizePopup;
        }

        private static long CellLong(DataRow row, string name)
        {
            return row == null || row[name] == DBNull.Value ? 0 : Convert.ToInt64(row[name]);
        }

        private static decimal CellDecimal(DataRow row, string name)
        {
            return row == null || row[name] == DBNull.Value ? 0 : Convert.ToDecimal(row[name]);
        }

        private static string CellText(DataRow row, string name)
        {
            return row == null || row[name] == DBNull.Value ? "" : Convert.ToString(row[name]);
        }

        private DataRow SelectedPlan() => _planView.GetFocusedDataRow();
        private DataRow SelectedDemand() => _demandView.GetFocusedDataRow();

        private static DataRow SelectedLookupRow(LookUpEdit editor)
        {
            var selected = editor.GetSelectedDataRow();
            var view = selected as DataRowView;
            return view != null ? view.Row : selected as DataRow;
        }

        private void LoadPlans(long keepRequestId = 0)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(_site.SiteCode))
                    throw new InvalidOperationException("Chọn Site để tải đúng phạm vi phiếu yêu cầu được phân quyền.");
                // Chỉ phiếu SX đã gửi và còn mở (REQUESTED / PARTIAL); nhu cầu BOM chưa gửi nằm ở màn Điều hành sản xuất.
                _plans.DataSource = _requests.List(_site.SiteCode, null);
                _planView.BestFitColumns();
                if (keepRequestId > 0)
                {
                    for (int i = 0; i < _planView.RowCount; i++)
                    {
                        var row = _planView.GetDataRow(i);
                        if (CellLong(row, "ComponentRequestId") == keepRequestId) { _planView.FocusedRowHandle = i; break; }
                    }
                }
                _frame.SetRuntime("Site " + _site.SiteCode, true);
                SetStatus(_planView.RowCount == 0
                    ? "Chưa có phiếu yêu cầu linh kiện nào đang mở. Sản xuất gửi yêu cầu ở màn Điều hành sản xuất → công đoạn 02 Cấp linh kiện → YÊU CẦU LINH KIỆN."
                    : "Phiếu yêu cầu linh kiện do sản xuất gửi (đã trừ tồn WIP). Chọn phiếu → chọn dòng → quét/chọn LOT PART → Slot đích WIP → XUẤT PART → WIP.", false);
                LoadDemand();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void GenerateClick(object sender, EventArgs e)
        {
            try
            {
                var row = SelectedPlan();
                var id = CellLong(row, "ProductionPlanLineId");
                if (id <= 0) throw new InvalidOperationException("Chọn một phiếu yêu cầu.");
                var demandId = _service.GenerateDemand(id, CellText(row, "SiteCode"), Environment.UserName);
                SetStatus("✔  Đã kiểm tra/đồng bộ yêu cầu BOM #" + demandId + ". Thao tác có tính idempotent.", false);
                LoadDemand();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void LoadDemand()
        {
            try
            {
                var plan = SelectedPlan();
                long requestId = CellLong(plan, "ComponentRequestId");
                DataTable lines = requestId > 0
                    ? _requests.GetLines(CellText(plan, "SiteCode"), requestId)
                    : new DataTable();
                // Dòng phiếu luôn là linh kiện BUY lấy từ kho PART; OutstandingQty = số còn phải cấp của phiếu.
                if (lines.Columns.Count > 0)
                {
                    if (!lines.Columns.Contains("SupplyMode")) lines.Columns.Add("SupplyMode", typeof(string), "'BUY'");
                    if (!lines.Columns.Contains("SourceAreaCode")) lines.Columns.Add("SourceAreaCode", typeof(string), "'PART'");
                    if (!lines.Columns.Contains("OutstandingQty")) lines.Columns.Add("OutstandingQty", typeof(decimal), "OpenQty");
                }
                _demands.DataSource = lines;
                _demandView.BestFitColumns();
                LoadIssueOptions();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void LoadIssueOptions()
        {
            try
            {
                var plan = SelectedPlan();
                var demand = SelectedDemand();
                var site = CellText(plan, "SiteCode");
                var part = CellText(demand, "ComponentPartNo");
                var supplyMode = CellText(demand, "SupplyMode");
                var areaCode = CellText(demand, "SourceAreaCode");
                if (string.IsNullOrWhiteSpace(areaCode)) areaCode = supplyMode == "MAKE" ? "WIP" : "PART";

                var lots = !string.IsNullOrWhiteSpace(site) && !string.IsNullOrWhiteSpace(part)
                    ? _service.GetPartLots(site, part, areaCode)
                    : new DataTable();
                _lots.Properties.DataSource = lots;
                _lots.Properties.DisplayMember = "LotSlotDisplay";
                _lots.Properties.ValueMember = "MaterialLotId";
                _lots.Properties.PopulateColumns();
                if (_lots.Properties.Columns["MaterialLotId"] != null)
                    _lots.Properties.Columns["MaterialLotId"].Visible = false;

                _postButton.Enabled = supplyMode != "MAKE" && UserSession.Current != null &&
                    UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
                _postButton.Text = supplyMode == "MAKE"
                    ? "MAKE: GHI NHẬN TẠI MES"
                    : "XUẤT PART → WIP";
                _wipSlots.Enabled = supplyMode != "MAKE";

                if (supplyMode == "MAKE")
                    SetStatus("Linh kiện MAKE: không xuất từ PART; ghi nhận LOT và tiêu hao tại Điều hành sản xuất MES.", true);

                var slots = !string.IsNullOrWhiteSpace(site) ? _service.GetWipSlots(site) : new DataTable();
                _wipSlots.Properties.DataSource = slots;
                _wipSlots.Properties.DisplayMember = "SlotDisplay";
                _wipSlots.Properties.ValueMember = "SlotId";
                _wipSlots.Properties.PopulateColumns();
                if (_wipSlots.Properties.Columns["SlotId"] != null)
                    _wipSlots.Properties.Columns["SlotId"].Visible = false;

                var outstanding = CellDecimal(demand, "OutstandingQty");
                var lot = SelectedLookupRow(_lots);
                var available = lot == null ? 0M : Convert.ToDecimal(lot["AvailableQty"]);
                var suggested = Math.Min(outstanding, available);
                if (suggested >= _qty.Properties.MinValue)
                    _qty.Value = Math.Min(_qty.Properties.MaxValue, suggested);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private void PostClick(object sender, EventArgs e)
        {
            try
            {
                var plan = SelectedPlan();
                var demand = SelectedDemand();
                if (demand == null) throw new InvalidOperationException("Chọn dòng yêu cầu linh kiện.");
                var lot = SelectedLookupRow(_lots);
                if (lot == null) throw new InvalidOperationException("Không có LOT khả dụng trong khu vực nguồn đã cấu hình.");
                if (CellText(demand, "SupplyMode") == "MAKE")
                    throw new InvalidOperationException("LOT sản xuất MAKE không xuất từ PART; hãy ghi nhận tiêu hao trong Điều hành sản xuất MES.");
                if (_wipSlots.EditValue == null || _wipSlots.EditValue == DBNull.Value)
                    throw new InvalidOperationException("Chọn Slot đích WIP.");
                if (_qty.Value > CellDecimal(demand, "OutstandingQty"))
                    throw new InvalidOperationException("Số lượng xuất " + _qty.Value.ToString("N3") + " vượt số còn phải cấp của dòng (" +
                        CellDecimal(demand, "OutstandingQty").ToString("N3") + ").");
                if (_qty.Value > Convert.ToDecimal(lot["AvailableQty"]))
                    throw new InvalidOperationException("Số lượng xuất " + _qty.Value.ToString("N3") + " vượt tồn khả dụng của LOT (" +
                        Convert.ToDecimal(lot["AvailableQty"]).ToString("N3") + ").");

                long requestId = CellLong(plan, "ComponentRequestId");
                var result = _service.PostIssue(
                    CellText(plan, "SiteCode"),
                    _issueNo.Text,
                    CellLong(demand, "ComponentDemandLineId"),
                    Convert.ToInt64(lot["MaterialLotId"]),
                    Convert.ToInt32(lot["SlotId"]),
                    Convert.ToInt32(_wipSlots.EditValue),
                    _qty.Value,
                    Environment.UserName);

                SetStatus("✔  Đã chuyển " + _qty.Value.ToString("N3") +
                    " từ PART sang WIP. Giao dịch MES #" + result.Rows[0]["InventoryTransactionId"] + ".", false);
                LoadPlans(requestId); // trigger 183 vừa trừ phiếu: tải lại trạng thái REQUESTED/PARTIAL/ISSUED
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void OpenRequestBoard()
        {
            try
            {
                string site = _site.SiteCode;
                if (string.IsNullOrWhiteSpace(site)) throw new InvalidOperationException("Chọn Site.");
                new FormComponentRequestBoard(site).Show(this);
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void ShowScan(string text, bool error)
        {
            _scanInfo.Text = text;
            _scanInfo.Appearance.ForeColor = error ? Color.FromArgb(176, 0, 32) : Color.FromArgb(0, 110, 60);
            _scanInfo.Appearance.Options.UseForeColor = true;
        }

        // ---------------------------------------------------------------------------------------------
        // Quét nhiều tem: mỗi lần quét = một lần kiểm tra, KHÔNG hộp thoại (không làm gián đoạn người quét).
        // Tem hợp lệ vào hàng chờ; tem lỗi vẫn hiện trong lưới (đỏ) kèm lý do nhưng không bao giờ được xuất.
        // Kiểm tra theo thứ tự: định dạng → phiếu đã chọn/đúng phiếu của hàng chờ → tem trùng → LOT có trong MES →
        // mã linh kiện thuộc phiếu → LOT còn tồn khả dụng ở PART → dòng phiếu còn phải cấp (đã trừ các tem trong hàng chờ).
        // ---------------------------------------------------------------------------------------------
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

        private void FormatQueueColumns()
        {
            string[,] captions =
            {
                { "Seq", "#" }, { "Status", "KQ" }, { "LotNo", "LOT" }, { "PartNo", "Mã linh kiện" },
                { "PartDescription", "Mô tả" }, { "LabelQty", "SL trên tem" }, { "AvailableQty", "Tồn PART" },
                { "PlanQty", "SL sẽ xuất" }, { "Message", "Kết quả kiểm tra" }
            };
            for (int i = 0; i < captions.GetLength(0); i++)
                if (_queueView.Columns[captions[i, 0]] != null) _queueView.Columns[captions[i, 0]].Caption = captions[i, 1];
            foreach (string hidden in new[] { "DemandLineId", "MaterialLotId", "FromSlotId", "IdempotencyKey" })
                if (_queueView.Columns[hidden] != null) _queueView.Columns[hidden].Visible = false;
            foreach (string qty in new[] { "LabelQty", "AvailableQty", "PlanQty" })
                if (_queueView.Columns[qty] != null)
                {
                    _queueView.Columns[qty].DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                    _queueView.Columns[qty].DisplayFormat.FormatString = "N3";
                }
            _queueView.OptionsView.ColumnAutoWidth = false;
        }

        private void QueueRowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            string status = CellText(_queueView.GetDataRow(e.RowHandle), "Status");
            Color? back = null;
            if (status == "ERR" || status == "FAILED") back = Color.FromArgb(255, 222, 226);
            else if (status == "WARN") back = Color.FromArgb(255, 243, 205);
            else if (status == "DONE") back = Color.FromArgb(222, 245, 230);
            if (back.HasValue)
            {
                e.Appearance.BackColor = back.Value;
                e.Appearance.Options.UseBackColor = true;
            }
        }

        private static bool IsPending(string status) { return status == "OK" || status == "WARN" || status == "FAILED"; }

        private bool HasPending()
        {
            foreach (DataRow r in _queue.Rows) if (IsPending(CellText(r, "Status"))) return true;
            return false;
        }

        private void RefreshQueueInfo()
        {
            int ok = 0, warn = 0, err = 0, done = 0;
            decimal total = 0M;
            foreach (DataRow r in _queue.Rows)
            {
                string st = CellText(r, "Status");
                if (st == "OK") { ok++; total += CellDecimal(r, "PlanQty"); }
                else if (st == "WARN") { warn++; total += CellDecimal(r, "PlanQty"); }
                else if (st == "FAILED") { err++; total += CellDecimal(r, "PlanQty"); }
                else if (st == "ERR") err++;
                else if (st == "DONE") done++;
            }
            _queueInfo.Text = "Hàng chờ: " + (ok + warn) + " tem hợp lệ (" + warn + " xuất một phần), tổng " + total.ToString("N3") +
                " | lỗi " + err + " | đã xuất " + done;
        }

        private DataRow FindQueueRow(string lotNo, params string[] statuses)
        {
            foreach (DataRow r in _queue.Rows)
            {
                if (!string.Equals(CellText(r, "LotNo"), lotNo, StringComparison.OrdinalIgnoreCase)) continue;
                if (Array.IndexOf(statuses, CellText(r, "Status")) >= 0) return r;
            }
            return null;
        }

        private decimal QueuedQty(long demandLineId)
        {
            decimal sum = 0M;
            foreach (DataRow r in _queue.Rows)
                if (CellLong(r, "DemandLineId") == demandLineId && IsPending(CellText(r, "Status"))) sum += CellDecimal(r, "PlanQty");
            return sum;
        }

        private DataRow AddQueueRow(string status, string lotNo, string partNo, string desc, decimal labelQty, decimal available,
            decimal planQty, long demandLineId, long lotId, int fromSlot, string message)
        {
            int seq = 0;
            foreach (DataRow r in _queue.Rows) seq = Math.Max(seq, Convert.ToInt32(r["Seq"]));
            DataRow row = _queue.NewRow();
            row["Seq"] = seq + 1;
            row["Status"] = status;
            row["LotNo"] = lotNo;
            row["PartNo"] = partNo ?? string.Empty;
            row["PartDescription"] = desc ?? string.Empty;
            row["LabelQty"] = labelQty;
            row["AvailableQty"] = available;
            row["PlanQty"] = planQty;
            row["Message"] = message ?? string.Empty;
            row["DemandLineId"] = demandLineId;
            row["MaterialLotId"] = lotId;
            row["FromSlotId"] = fromSlot;
            row["IdempotencyKey"] = Guid.NewGuid().ToString("N");   // giữ ổn định cho tem này: xuất lại sau lỗi mạng không xuất đôi
            _queue.Rows.Add(row);
            _queueView.FocusedRowHandle = _queueView.RowCount - 1;
            RefreshQueueInfo();
            return row;
        }

        private void ScanFail(string message)
        {
            ShowScan("✖ " + message, true);
            SetStatus(message, true);
            System.Media.SystemSounds.Exclamation.Play();
        }

        private void RejectScan(string lotNo, string partNo, string desc, decimal labelQty, string message)
        {
            DataRow old = FindQueueRow(lotNo, "ERR");
            if (old != null) _queue.Rows.Remove(old);   // quét lại tem lỗi cũ: chỉ giữ kết quả mới nhất
            AddQueueRow("ERR", lotNo, partNo, desc, labelQty, 0M, 0M, 0, 0, 0, message);
            ScanFail("LOT " + lotNo + ": " + message);
        }

        /// <summary>Một lần quét một tem. Ô quét được xóa ngay và luôn giữ focus để máy quét bắn liên tục.</summary>
        private void ScanLot()
        {
            string raw = (_scan.Text ?? string.Empty).Trim();
            _scan.Text = string.Empty;
            if (raw.Length == 0) return;
            try
            {
                if (_posting) { ScanFail("Đang xuất hàng chờ, chờ xong rồi quét tiếp."); return; }
                var plan = SelectedPlan();
                string site = CellText(plan, "SiteCode");
                long requestId = CellLong(plan, "ComponentRequestId");
                if (site.Length == 0 || requestId <= 0) { ScanFail("Chọn phiếu yêu cầu trước khi quét."); return; }
                if (_queueRequestId > 0 && _queueRequestId != requestId && HasPending())
                {
                    ScanFail("Hàng chờ đang là của phiếu khác. Xuất hoặc XÓA HÀNG CHỜ trước khi quét tem cho phiếu " + CellText(plan, "RequestNo") + ".");
                    return;
                }

                string lotNo = raw.StartsWith("FVN1|", StringComparison.OrdinalIgnoreCase) ? raw.Substring(5).Trim() : raw;
                if (lotNo.Length == 0 || lotNo.Length > 120)
                {
                    RejectScan(raw.Length > 40 ? raw.Substring(0, 40) + "…" : raw, null, null, 0M,
                        "QR không hợp lệ (cần dạng FVN1|LOT, LOT tối đa 120 ký tự).");
                    return;
                }

                DataRow dup = FindQueueRow(lotNo, "OK", "WARN", "FAILED");
                if (dup != null) { ScanFail("LOT " + lotNo + " đã quét ở dòng #" + dup["Seq"] + " (không quét trùng một tem)."); return; }

                DataTable info = _service.GetScannedLot(site, lotNo);
                if (info.Rows.Count == 0)
                {
                    RejectScan(lotNo, null, null, 0M, "không có trong MES (Site " + site + "). Kiểm tra tem hoặc nhập kho PART trước.");
                    return;
                }

                DataRow head = info.Rows[0];
                string partNo = CellText(head, "PartNo");
                string desc = CellText(head, "PartDescription");
                decimal labelQty = CellDecimal(head, "LabelQty");

                int handle = -1;
                for (int i = 0; i < _demandView.RowCount; i++)
                    if (string.Equals(CellText(_demandView.GetDataRow(i), "ComponentPartNo"), partNo, StringComparison.OrdinalIgnoreCase)) { handle = i; break; }
                if (handle < 0)
                {
                    RejectScan(lotNo, partNo, desc, labelQty, "linh kiện " + partNo + " KHÔNG thuộc phiếu " + CellText(plan, "RequestNo") + ".");
                    return;
                }

                DataRow partStock = null;
                foreach (DataRow r in info.Rows)
                    if (CellText(r, "AreaCode") == "PART" && CellText(r, "StockState") == "AVAILABLE"
                        && CellDecimal(r, "AvailableQty") > 0M && r["SlotId"] != DBNull.Value) { partStock = r; break; }
                if (partStock == null)
                {
                    RejectScan(lotNo, partNo, desc, labelQty, "chưa có tồn khả dụng ở kho PART (chưa nhập kho PART, đã xuất hết hoặc đang bị giữ/khóa).");
                    return;
                }

                DataRow demand = _demandView.GetDataRow(handle);
                long demandLineId = CellLong(demand, "ComponentDemandLineId");
                decimal remaining = CellDecimal(demand, "OutstandingQty") - QueuedQty(demandLineId);
                if (remaining <= 0M)
                {
                    RejectScan(lotNo, partNo, desc, labelQty, "dòng " + partNo + " của phiếu đã đủ số lượng (kể cả các tem đang trong hàng chờ).");
                    return;
                }

                decimal available = CellDecimal(partStock, "AvailableQty");
                decimal planQty = Math.Min(remaining, available);
                string status = "OK";
                string message = "Hợp lệ. Còn phải cấp sau tem này: " + (remaining - planQty).ToString("N3") + ".";
                if (planQty < available)
                {
                    status = "WARN";
                    message = "Chỉ xuất " + planQty.ToString("N3") + "/" + available.ToString("N3") + " của LOT (đủ số phiếu cần); phần còn lại ở lại PART.";
                }
                else if (labelQty > 0M && available < labelQty)
                {
                    status = "WARN";
                    message = "Tồn LOT " + available.ToString("N3") + " nhỏ hơn SL trên tem " + labelQty.ToString("N3") + " (tem đã xuất một phần trước đó). " + message;
                }

                DataRow old = FindQueueRow(lotNo, "ERR");
                if (old != null) _queue.Rows.Remove(old);
                _queueRequestId = requestId;
                AddQueueRow(status, lotNo, partNo, desc, labelQty, available, planQty, demandLineId,
                    Convert.ToInt64(partStock["MaterialLotId"]), Convert.ToInt32(partStock["SlotId"]), message);
                ShowScan("✔ " + lotNo + " | " + partNo + " | xuất " + planQty.ToString("N3") + (status == "WARN" ? "  ⚠ " + message : string.Empty), false);
                SetStatus("Đã thêm LOT " + lotNo + " vào hàng chờ.", false);
            }
            catch (Exception ex)
            {
                ScanFail(ex.Message);
            }
            finally
            {
                _scan.Focus();
            }
        }

        private void RemoveSelectedQueueRow()
        {
            if (_posting) return;
            DataRow row = _queueView.GetFocusedDataRow();
            if (row == null) return;
            _queue.Rows.Remove(row);
            RefreshQueueInfo();
            _scan.Focus();
        }

        private void ClearQueue()
        {
            if (_posting) return;
            if (HasPending() && XtraMessageBox.Show(this, "Xóa toàn bộ hàng chờ (các tem chưa xuất sẽ phải quét lại)?", Text,
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            _queue.Rows.Clear();
            _queueRequestId = 0;
            RefreshQueueInfo();
            _scan.Focus();
        }

        private void SetPosting(bool posting)
        {
            _posting = posting;
            _postAllButton.Enabled = !posting && UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            _removeButton.Enabled = !posting;
            _clearButton.Enabled = !posting;
            UseWaitCursor = posting;
        }

        /// <summary>
        /// Xuất cả hàng chờ. Mỗi tem là một giao dịch riêng (tem lỗi không làm hỏng các tem khác, không có "all-or-nothing"),
        /// mỗi tem dùng khóa idempotency cố định của nó: bấm lại sau lỗi mạng/timeout chỉ xuất những tem chưa thành công.
        /// </summary>
        private async void PostAllClick(object sender, EventArgs e)
        {
            if (_posting) return;
            try
            {
                var plan = SelectedPlan();
                string site = CellText(plan, "SiteCode");
                long requestId = CellLong(plan, "ComponentRequestId");
                if (_queueRequestId > 0 && requestId != _queueRequestId)
                    throw new InvalidOperationException("Hàng chờ thuộc phiếu khác phiếu đang chọn. Chọn lại đúng phiếu hoặc XÓA HÀNG CHỜ.");

                var pending = new List<DataRow>();
                decimal total = 0M;
                foreach (DataRow r in _queue.Rows)
                    if (IsPending(CellText(r, "Status"))) { pending.Add(r); total += CellDecimal(r, "PlanQty"); }
                if (pending.Count == 0) { SetStatus("Hàng chờ chưa có tem hợp lệ để xuất.", true); return; }

                if (_wipSlots.EditValue == null || _wipSlots.EditValue == DBNull.Value)
                    throw new InvalidOperationException("Chọn Slot đích WIP trước khi xuất hàng chờ.");
                string issueNo = (_issueNo.Text ?? string.Empty).Trim();
                if (issueNo.Length == 0) throw new InvalidOperationException("Nhập Số phiếu xuất.");
                int toSlot = Convert.ToInt32(_wipSlots.EditValue);

                if (XtraMessageBox.Show(this,
                        "Xuất " + pending.Count + " tem, tổng " + total.ToString("N3") + ", từ PART sang slot WIP \"" + _wipSlots.Text +
                        "\" (số phiếu " + issueNo + ")?", Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;

                SetPosting(true);
                string user = Environment.UserName;
                int ok = 0, failed = 0, index = 0;
                foreach (DataRow row in pending)
                {
                    index++;
                    long line = CellLong(row, "DemandLineId"), lot = CellLong(row, "MaterialLotId");
                    int from = Convert.ToInt32(row["FromSlotId"]);
                    decimal qty = CellDecimal(row, "PlanQty");
                    string key = CellText(row, "IdempotencyKey");
                    row["Message"] = "Đang xuất…";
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
                    RefreshQueueInfo();
                }
                SetStatus((failed == 0 ? "✔  " : "⚠  ") + "Đã xuất " + ok + "/" + pending.Count + " tem" +
                    (failed > 0 ? "; " + failed + " tem lỗi (xem cột Kết quả, sửa rồi bấm XUẤT TẤT CẢ để thử lại đúng các tem lỗi)." : "."), failed > 0);
                LoadPlans(requestId);   // outstanding của phiếu đã đổi
            }
            catch (Exception ex) { ShowError(ex); }
            finally
            {
                SetPosting(false);
                RefreshQueueInfo();
                _scan.Focus();
            }
        }

        private void ShowError(Exception ex)
        {
            SetStatus(ex.Message, true);
            XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
