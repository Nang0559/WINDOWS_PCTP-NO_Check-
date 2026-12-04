using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using System;
using System.Data;
using System.Drawing;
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
            _scan.Width = 260;
            _scan.Properties.NullValuePrompt = "Quét QR/mã vạch thùng linh kiện rồi Enter";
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

            var issueCard = new FvnCardPanel { Dock = DockStyle.Fill };
            issueCard.Controls.Add(issue);

            var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 54));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 46));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 96));
            body.Controls.Add(Card(_plans), 0, 0);
            body.Controls.Add(Card(_demands), 0, 1);
            body.Controls.Add(issueCard, 0, 2);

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

        /// <summary>
        /// Quét QR thùng linh kiện: QR chỉ chứa "FVN1|LotNo", các dữ liệu khác tra từ MES theo LotNo. Hiển thị kết quả đọc rồi kiểm tra:
        /// LOT tồn tại → mã linh kiện thuộc phiếu đang chọn → LOT còn tồn khả dụng ở kho PART → dòng phiếu còn phải cấp.
        /// Đạt: chọn dòng + LOT, gợi ý số lượng = min(còn phải cấp, tồn LOT).
        /// </summary>
        private void ScanLot()
        {
            try
            {
                string raw = (_scan.Text ?? string.Empty).Trim();
                if (raw.Length == 0) return;
                var plan = SelectedPlan();
                string site = CellText(plan, "SiteCode");
                if (site.Length == 0) throw new InvalidOperationException("Chọn phiếu yêu cầu trước khi quét.");

                string lotNo = raw.StartsWith("FVN1|", StringComparison.OrdinalIgnoreCase) ? raw.Substring(5).Trim() : raw;
                if (lotNo.Length == 0) { ShowScan("QR không hợp lệ: thiếu LotNo sau \"FVN1|\".", true); _scan.SelectAll(); return; }

                DataTable info = _service.GetScannedLot(site, lotNo);
                if (info.Rows.Count == 0)
                {
                    ShowScan("QR: " + raw + "\nKhông tìm thấy LOT \"" + lotNo + "\" trong MES (Site " + site + "). Kiểm tra tem hoặc nhập kho PART trước.", true);
                    SetStatus("Không tìm thấy LOT " + lotNo + ".", true);
                    _scan.SelectAll();
                    return;
                }

                DataRow head = info.Rows[0];
                string partNo = CellText(head, "PartNo");
                string desc = CellText(head, "PartDescription");
                decimal labelQty = CellDecimal(head, "LabelQty");
                var stockText = new System.Text.StringBuilder();
                DataRow partStock = null;
                foreach (DataRow r in info.Rows)
                {
                    if (CellText(r, "AreaCode").Length == 0) continue;
                    if (stockText.Length > 0) stockText.Append("; ");
                    stockText.Append(CellText(r, "AreaCode")).Append(" / ").Append(CellText(r, "LocationNo"))
                        .Append(" = ").Append(CellDecimal(r, "AvailableQty").ToString("N3"));
                    if (partStock == null && CellText(r, "AreaCode") == "PART" && CellText(r, "StockState") == "AVAILABLE"
                        && CellDecimal(r, "AvailableQty") > 0M && r["SlotId"] != DBNull.Value)
                        partStock = r;
                }
                string header = "LOT " + lotNo + " | Mã linh kiện: " + partNo + (desc.Length > 0 ? " - " + desc : "") +
                    " | SL trên tem: " + labelQty.ToString("N3") + " | Trạng thái: " + CellText(head, "LotStatus") +
                    "\nTồn: " + (stockText.Length == 0 ? "không có tồn" : stockText.ToString());

                int handle = -1;
                for (int i = 0; i < _demandView.RowCount; i++)
                    if (string.Equals(CellText(_demandView.GetDataRow(i), "ComponentPartNo"), partNo, StringComparison.OrdinalIgnoreCase)) { handle = i; break; }
                if (handle < 0)
                {
                    ShowScan(header + "\n✖ Thùng này là linh kiện " + partNo + ", KHÔNG thuộc phiếu " + CellText(plan, "RequestNo") + ".", true);
                    SetStatus("Linh kiện " + partNo + " không có trong phiếu đang chọn.", true);
                    _scan.SelectAll();
                    return;
                }
                if (partStock == null)
                {
                    ShowScan(header + "\n✖ LOT chưa có tồn khả dụng ở kho PART (chưa nhập kho PART hoặc đã xuất hết).", true);
                    SetStatus("LOT " + lotNo + " không có tồn khả dụng ở PART.", true);
                    _scan.SelectAll();
                    return;
                }
                decimal outstanding = CellDecimal(_demandView.GetDataRow(handle), "OutstandingQty");
                if (outstanding <= 0M)
                {
                    ShowScan(header + "\n✖ Dòng " + partNo + " của phiếu đã cấp đủ.", true);
                    _scan.SelectAll();
                    return;
                }

                if (handle != _demandView.FocusedRowHandle) _demandView.FocusedRowHandle = handle; // LoadIssueOptions nạp lại danh sách LOT
                else LoadIssueOptions();
                _lots.EditValue = Convert.ToInt64(partStock["MaterialLotId"]);
                decimal suggested = Math.Min(outstanding, CellDecimal(partStock, "AvailableQty"));
                if (suggested >= _qty.Properties.MinValue)
                    _qty.Value = Math.Min(_qty.Properties.MaxValue, suggested);
                ShowScan(header + "\n✔ Hợp lệ: thuộc phiếu " + CellText(plan, "RequestNo") + ", còn phải cấp " + outstanding.ToString("N3") +
                    ". Gợi ý xuất " + _qty.Value.ToString("N3") + " — chọn Slot đích WIP rồi bấm XUẤT PART → WIP.", false);
                SetStatus("Đã chọn LOT " + lotNo + " cho linh kiện " + partNo + ".", false);
                _scan.Text = string.Empty;
                _wipSlots.Focus();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void ShowError(Exception ex)
        {
            SetStatus(ex.Message, true);
            XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
