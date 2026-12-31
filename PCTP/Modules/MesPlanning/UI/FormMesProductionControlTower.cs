using System;
using System.ComponentModel;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraLayout;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Read-only, role-scoped MES Control Tower. All commands navigate to the owning
    /// workflow forms; this screen has no transition, posting or editing operation.
    /// </summary>
    public sealed class FormMesProductionControlTower : XtraForm
    {
        private readonly IProductionFlowService _service;
        // Form theo Site: mọi lệnh gọi service truyền Site tường minh và quyền kiểm theo đúng Site đó (AuthorizationGuard.DemandScope),
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly PCTP.Shared.MesControls.FvnSiteDateRangeFilterControl _filters =
            new PCTP.Shared.MesControls.FvnSiteDateRangeFilterControl { SyncActiveSite = false };
        private readonly ComboBoxEdit _departmentFilter = new ComboBoxEdit();
        private readonly ComboBoxEdit _lineFilter = new ComboBoxEdit();
        private DataTable _filterOptions = new DataTable();
        private int _filterBindingDepth;
        private string _restoreDepartmentOnSiteChange;
        private string _restoreLineOnSiteChange;
        private readonly PCTP.Shared.MesControls.FvnDepartmentTaskGridControl _taskGrid =
            new PCTP.Shared.MesControls.FvnDepartmentTaskGridControl();
        private readonly LabelControl _details = new LabelControl();
        private readonly PCTP.Shared.MesControls.FvnFlowStageCardsControl _stageStrip = new PCTP.Shared.MesControls.FvnFlowStageCardsControl();
        private readonly PCTP.Shared.MesControls.FvnProgressSummaryControl _progressSummary = new PCTP.Shared.MesControls.FvnProgressSummaryControl();
        private readonly PCTP.Shared.MesControls.FvnScopeBadgeControl _scopeBadge = new PCTP.Shared.MesControls.FvnScopeBadgeControl();
        private readonly PCTP.Shared.MesControls.FvnHoldAlertControl _holdAlert = new PCTP.Shared.MesControls.FvnHoldAlertControl();
        private readonly PCTP.Shared.MesControls.FvnFlowStepperControl _flowStepper = new PCTP.Shared.MesControls.FvnFlowStepperControl();
        private readonly PCTP.Shared.MesControls.FvnHoldListControl _holdList = new PCTP.Shared.MesControls.FvnHoldListControl();
        private readonly LabelControl _status = new LabelControl();
        private readonly PCTP.Shared.MesControls.FvnConsoleStatusBarControl _statusBar = new PCTP.Shared.MesControls.FvnConsoleStatusBarControl();
        private readonly LabelControl _filterChip = new LabelControl();
        private readonly SimpleButton _filterMenu = new SimpleButton();
        private string _filterMode = "ALL";
        private readonly LabelControl _refreshStamp = new LabelControl();
        private readonly CheckEdit _onlyMyTasks = new CheckEdit();
        // Nhãn phạm vi bộ phận của người đang đăng nhập + mặc định "Chỉ việc của tôi" cho tài khoản bị giới hạn bộ phận.
        private readonly LabelControl _scopeLabel = new LabelControl();
        private ProductionFlowScopeSummary _scopeSummary;
        private string _scopeSite = string.Empty;
        private bool _mineDefaultApplied;
        private readonly SimpleButton _openPlan = new SimpleButton();
        private readonly SimpleButton _openPart = new SimpleButton();
        private readonly SimpleButton _openProduction = new SimpleButton();
        private readonly SimpleButton _openTask = new SimpleButton();
        private readonly SimpleButton _openTimeline = new SimpleButton();
        private readonly SimpleButton _selectFirmPlan = new SimpleButton();
        private readonly bool _selectionMode;
        private readonly BackgroundWorker _worker = new BackgroundWorker();
        private readonly Timer _refreshTimer = new Timer();
        private DataTable _data = new DataTable();
        private long _lastChangeVersion = -1;
        // Chống làm mới gây rối thao tác: chữ ký dữ liệu lần tải trước, trạng thái cấu hình cột, thời điểm thao tác cuối.
        private string _lastDataSignature = string.Empty;
        private bool _columnsReady;
        private bool _suspendFocusEvents;
        private bool _operationRunning;
        private string _bomSignature;
        private readonly SimpleButton _bomFixButton = new SimpleButton();
        // Chi tiết linh kiện (BOM) của dòng đang chọn: cần bao nhiêu, đã cấp, còn thiếu bao nhiêu.
        private readonly DevExpress.XtraGrid.GridControl _bomGrid = new DevExpress.XtraGrid.GridControl();
        private readonly GridView _bomView = FvnGridLocalizer.Attach(new GridView());
        private readonly LabelControl _bomCaption = new LabelControl();
        private long _bomLoadedLineId;
        private long _bomRequestId;
        private readonly IComponentRequestService _requests = MesComponentRequestComposition.Create();
        private readonly SimpleButton _bomRequestButton = new SimpleButton();
        private readonly System.Windows.Forms.ToolTip _bomRequestTip = new System.Windows.Forms.ToolTip();
        private string _bomRequestHint = string.Empty;
        private Control _bomTipOwner; // nút bị khóa đang hiện tooltip
        private readonly SimpleButton _bomNoTrackButton = new SimpleButton();
        private string _bomNoTrackHint = string.Empty;
        private readonly SimpleButton _bomBoardButton = new SimpleButton();
        private DataTable _bomTable;

        public long SelectedPlanLineId { get; private set; }

        public FormMesProductionControlTower()
            : this(MesProductionFlowComposition.Create(), false)
        {
        }

        public FormMesProductionControlTower(bool selectionMode)
            : this(MesProductionFlowComposition.Create(), selectionMode)
        {
        }

        public FormMesProductionControlTower(IProductionFlowService service)
            : this(service, false)
        {
        }

        public FormMesProductionControlTower(IProductionFlowService service, bool selectionMode)
        {
            AuthorizationGuard.Demand("MES.PRODUCTION_FLOW", "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _selectionMode = selectionMode;
            Text = "MES CONTROL TOWER - Dòng chảy sản xuất";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1460, 720);
            _filters.RefreshRequested += (s, e) => LoadFlow();
            _filters.SiteChanged += (s, e) =>
            {
                _restoreDepartmentOnSiteChange = SelectedDepartmentCode();
                _restoreLineOnSiteChange = SelectedLineCode();
                _filterOptions = new DataTable();
                BeginFilterBinding();
                try
                {
                    SetAllItems(_departmentFilter);
                    SetAllItems(_lineFilter);
                }
                finally { EndFilterBinding(); }
                LoadFlow();
            };
            BuildUi();
            ConfigureWorker();
            Load += (s, e) =>
            {
                // Site chuẩn: dbo.vFVN_Site (FVN_PCTPSite liên kết IFS.FVN_Site) ∩ phạm vi tài khoản của chức năng.
                _filters.LoadSites("MES.PRODUCTION_FLOW");
                // Open all available production rows by default; dates become an explicit narrowing filter.
                _filters.FromDate = null;
                _filters.ToDate = null;
                if (!string.IsNullOrEmpty(_filters.SiteLoadError)) _status.Text = "⚠  " + _filters.SiteLoadError;
                // Dựng sẵn khung 5 thẻ chặng + tiêu đề cột để màn hình luôn hiển thị đúng bố cục,
                // kể cả khi chưa có Site trong phạm vi hoặc chưa tải được dữ liệu.
                ShowEmptyState();
                LoadFlow();
            };
            FormClosed += (s, e) => { _refreshTimer.Stop(); };
        }

        private void BuildUi()
        {
            // Control Tower: bộ lọc + 5 chặng KPI + lưới dòng Firm + trạng thái.
            // Không thực hiện posting/transition tại màn hình giám sát.
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(12),
                ColumnCount = 1,
                RowCount = 4,
                BackColor = Color.FromArgb(243, 246, 250)
            };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 72));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 124));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));

            var header = new PanelControl
            {
                Dock = DockStyle.Fill,
                BorderStyle = BorderStyles.NoBorder,
                Padding = new Padding(4, 4, 4, 0)
            };
            _filters.Dock = DockStyle.Left;
            _filters.Width = 1095;
            _filters.ShowBorder = false;
            header.Controls.Add(_filters);

            ConfigureFilterCombo(_departmentFilter, 92);
            SetAllItems(_departmentFilter);
            _departmentFilter.SelectedIndexChanged += (s, e) =>
            {
                if (IsBindingFilters) return;
                FillLineFilter(SelectedDepartmentCode(), SelectedLineCode());
                LoadFlow();
            };
            ConfigureFilterCombo(_lineFilter, 112);
            SetAllItems(_lineFilter);
            _lineFilter.SelectedIndexChanged += (s, e) => { if (!IsBindingFilters) LoadFlow(); };
            _filters.InsertAfterSite(
                FilterCaption("BỘ PHẬN", 62), _departmentFilter,
                FilterCaption("LINE SX", 56), _lineFilter);

            var actionPanel = new FlowLayoutPanel
            {
                Dock = DockStyle.Right,
                Width = 250,
                WrapContents = false,
                FlowDirection = FlowDirection.RightToLeft,
                Padding = new Padding(0, 12, 0, 0)
            };
            if (_selectionMode)
            {
                ConfigureAction(_selectFirmPlan, "CHỌN DÒNG FIRM", false);
                _selectFirmPlan.Click += (s, e) => SelectCurrentFirmPlan();
                actionPanel.Controls.Add(_selectFirmPlan);
            }
            else
            {
                ConfigureAction(_selectFirmPlan, "ĐIỀU HÀNH DÒNG", false);
                _selectFirmPlan.Click += (s, e) => OpenSelectedInExecution();
                ConfigureAction(_openProduction, "ĐIỀU HÀNH SX", UserSession.Current.HasPermission("MES.PRODUCTION_EXECUTION", "VIEW"));
                _openProduction.Click += (s, e) => OpenProduction();
                ConfigureAction(_openPart, "DÒNG LINH KIỆN", UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "VIEW") && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "VIEW"));
                _openPart.Click += (s, e) => OpenPart();
                ConfigureAction(_openPlan, "KẾ HOẠCH", UserSession.Current.HasPermission("MES.PLAN_UPLOAD", "VIEW"));
                _openPlan.Click += (s, e) => OpenPlan();
                ConfigureAction(_openTask, "MỞ TÁC VỤ", false);
                _openTask.Click += (s, e) => OpenSelectedTask();
                ConfigureAction(_openTimeline, "LỊCH SỬ", false);
                _openTimeline.Click += (s, e) => OpenSelectedTimeline();
                // Màn hình chỉ giữ một nút chính CHỌN DÒNG FIRM; các lối đi còn lại nằm ở menu chuột phải trên lưới.
                actionPanel.Controls.Add(_selectFirmPlan);
                BuildNavigationMenu();
            }
            header.Controls.Add(actionPanel);

            _stageStrip.Dock = DockStyle.Fill;
            _stageStrip.CardClicked += (s, e) => ApplyStageFilter();
            _taskGrid.Dock = DockStyle.Fill;
            _taskGrid.View.RowCellStyle += View_RowCellStyle;
            _taskGrid.View.CustomUnboundColumnData += View_CustomUnboundColumnData;
            _taskGrid.View.CustomColumnDisplayText += (s, e) =>
            {
                if (e.Column.FieldName == "IsRelatedDepartment")
                    e.DisplayText = Convert.ToBoolean(e.Value) ? "Liên quan · chỉ xem" : "Phạm vi của tôi";
                else if (e.Column.FieldName == "FlowStage")
                {
                    string stage = Convert.ToString(e.Value);
                    e.DisplayText = stage == "PLAN" ? "01 Kế hoạch" :
                        stage == "COMPONENTS" ? "02 Cấp linh kiện" :
                        stage == "ORDER" ? "03 Lệnh sản xuất" :
                        stage == "PRODUCTION" ? "04 Sản xuất thực tế" :
                        stage == "DONE" ? "05 Hoàn thành" : stage;
                }
                else if (e.Column.FieldName == "WaitingAt")
                {
                    string waiting = Convert.ToString(e.Value);
                    e.DisplayText = waiting == "PLANNING" ? "Kế hoạch" :
                        waiting == "PART" ? "Kho linh kiện" :
                        waiting == "PRODUCTION" ? "Sản xuất" : waiting;
                }
                else if ((e.Column.FieldName == "DepartmentCode" || e.Column.FieldName == "ProductionLineCode") &&
                         string.IsNullOrWhiteSpace(Convert.ToString(e.Value)))
                    e.DisplayText = "Chưa ánh xạ";
            };
            _taskGrid.View.FocusedRowChanged += (s, e) =>
            {
                if (_suspendFocusEvents) return;
                ShowSelectedDetails();
                UpdateSelectionButton();
                UpdateNavigationButtons();
            };
            _taskGrid.View.DoubleClick += (s, e) =>
            {
                // Chỉ khi double-click đúng dòng dữ liệu: header / dòng lọc / mép cột / vùng trống không được chọn kế hoạch hay chuyển màn hình.
                if (!_taskGrid.IsOverDataRow()) return;
                if (_selectionMode) SelectCurrentFirmPlan();
                else OpenExecutionFromDoubleClick();
            };

            var footer = new PanelControl { Dock = DockStyle.Fill, BorderStyle = BorderStyles.NoBorder };
            _onlyMyTasks.Text = "Chỉ việc của tôi";
            _onlyMyTasks.Dock = DockStyle.Left;
            _onlyMyTasks.Width = 145;
            _onlyMyTasks.CheckedChanged += (s, e) => { ApplyStageFilter(); UpdateFlowStatusText(); };
            _status.Dock = DockStyle.Fill;
            _status.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            _refreshStamp.Dock = DockStyle.Right;
            _refreshStamp.Width = 220;
            _refreshStamp.Appearance.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Far;
            _refreshStamp.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            footer.Controls.Add(_status);
            footer.Controls.Add(_refreshStamp);
            footer.Controls.Add(_onlyMyTasks);

            root.Controls.Add(header, 0, 0);
            root.Controls.Add(_stageStrip, 0, 1);
            var gridHost = new Panel { Dock = DockStyle.Fill };
            var filterBar = new Panel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(8, 6, 8, 4) };
            _filterMenu.Text = "▼  Lọc";
            _filterMenu.Width = 84;
            _filterMenu.Height = 30;
            _filterMenu.Dock = DockStyle.Left;
            _filterMenu.Click += (s, e) => ShowFilterMenu();
            _filterChip.AutoSizeMode = LabelAutoSizeMode.None;
            _filterChip.Dock = DockStyle.Fill;
            _filterChip.Padding = new Padding(10, 0, 0, 0);
            _filterChip.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            _scopeLabel.AutoSizeMode = LabelAutoSizeMode.None;
            _scopeLabel.Dock = DockStyle.Right;
            _scopeLabel.Width = 460;
            _scopeLabel.Appearance.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Far;
            _scopeLabel.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            _scopeLabel.Appearance.TextOptions.Trimming = DevExpress.Utils.Trimming.EllipsisCharacter;
            _scopeLabel.Appearance.Font = new Font(_scopeLabel.Appearance.Font, FontStyle.Bold);
            filterBar.Controls.Add(_filterChip);
            filterBar.Controls.Add(_filterMenu);
            filterBar.Controls.Add(_scopeLabel);
            var bomPanel = BuildBomPanel();
            var bomSplitter = new SplitterControl { Dock = DockStyle.Bottom, Height = 6 };
            gridHost.Controls.Add(_taskGrid);
            gridHost.Controls.Add(bomSplitter);
            gridHost.Controls.Add(bomPanel);
            gridHost.Controls.Add(filterBar);
            _taskGrid.View.OptionsView.ShowFooter = true;
            _taskGrid.View.OptionsView.ShowGroupPanel = true;

            root.Controls.Add(header, 0, 0);
            root.Controls.Add(_stageStrip, 0, 1);
            root.Controls.Add(gridHost, 0, 2);
            root.Controls.Add(footer, 0, 3);

            _statusBar.UserName = UserSession.Current.DisplayName ?? UserSession.Current.UserName;
            Controls.Add(root);
            Controls.Add(_statusBar);
            UpdateFilterChip();
        }

        private Control BuildBomPanel()
        {
            var panel = new PanelControl { Dock = DockStyle.Bottom, Height = 230, BorderStyle = BorderStyles.NoBorder };
            var bomBar = new Panel { Dock = DockStyle.Top, Height = 34 };
            _bomBoardButton.Text = "DS PHIẾU YÊU CẦU";
            _bomBoardButton.Dock = DockStyle.Right;
            _bomBoardButton.Width = 150;
            _bomBoardButton.Enabled = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "VIEW");
            _bomBoardButton.Click += (s, e) => OpenRequestBoard();
            _bomRequestButton.Text = "YÊU CẦU LINH KIỆN";
            _bomRequestButton.Dock = DockStyle.Right;
            _bomRequestButton.Width = 170;
            _bomRequestButton.Enabled = false;
            _bomRequestButton.Appearance.BackColor = Color.FromArgb(24, 98, 200);
            _bomRequestButton.Appearance.ForeColor = Color.White;
            _bomRequestButton.Appearance.Options.UseBackColor = true;
            _bomRequestButton.Appearance.Options.UseForeColor = true;
            _bomRequestButton.Click += (s, e) => SendComponentRequest();
            _bomFixButton.Text = "CẬP NHẬT PHÂN LOẠI";
            _bomFixButton.ToolTip = "Tính lại BUY/MAKE cho linh kiện đã sinh khi FIRM: bán thành phẩm (Accounting Group = WIP) sẽ không còn vào yêu cầu kho PART.";
            _bomFixButton.Dock = DockStyle.Right;
            _bomFixButton.Width = 170;
            _bomFixButton.Enabled = false;
            _bomFixButton.Click += (s, e) => ReclassifyFocusedLine();
            _bomCaption.Dock = DockStyle.Fill;
            _bomCaption.AutoSizeMode = LabelAutoSizeMode.None;
            _bomCaption.Height = 26;
            _bomCaption.Padding = new Padding(8, 4, 0, 0);
            _bomCaption.Appearance.Font = new Font(_bomCaption.Appearance.Font, FontStyle.Bold);
            _bomCaption.Text = "Chi tiết linh kiện theo BOM: chọn một dòng để xem";
            _bomGrid.Dock = DockStyle.Fill;
            _bomGrid.MainView = _bomView;
            _bomGrid.ViewCollection.Add(_bomView);
            _bomView.GridControl = _bomGrid;
            _bomView.OptionsBehavior.Editable = false;
            _bomView.OptionsView.ShowGroupPanel = false;
            _bomView.OptionsView.ColumnAutoWidth = false;
            _bomView.OptionsView.ShowFooter = true;
            _bomView.CustomDrawEmptyForeground += (s, e) =>
            {
                string text = _bomEmptyMessage ?? string.Empty;
                if (text.Length == 0) return;
                e.Graphics.DrawString(text, e.Appearance.Font, Brushes.DimGray, new PointF(e.Bounds.Left + 10, e.Bounds.Top + 10));
            };
            _bomView.RowCellStyle += (s, e) =>
            {
                if (e.Column.FieldName != "OutstandingQty") return;
                var row = _bomView.GetDataRow(e.RowHandle);
                if (row != null && SafeDecimal(row["OutstandingQty"]) > 0m)
                {
                    e.Appearance.BackColor = Color.FromArgb(255, 226, 214);
                    e.Appearance.ForeColor = Color.FromArgb(160, 40, 20);
                    e.Appearance.Font = new Font(e.Appearance.Font, FontStyle.Bold);
                }
            };
            bomBar.Controls.Add(_bomCaption);
            bomBar.Controls.Add(_bomFixButton);
            bomBar.Controls.Add(_bomBoardButton);
            _bomNoTrackButton.Text = "CẤP NO_TRACK";
            _bomNoTrackButton.Dock = DockStyle.Right;
            _bomNoTrackButton.Width = 140;
            _bomNoTrackButton.Visible = false;
            _bomNoTrackButton.Click += (s, e) => OpenNoTrackVoucher();
            // Dock = Right: control thêm sau nằm ngoài cùng bên phải, nên thứ tự này đặt nút ngay trái YÊU CẦU LINH KIỆN.
            bomBar.Controls.Add(_bomNoTrackButton);
            bomBar.Controls.Add(_bomRequestButton);
            // Nút bị khóa không nhận chuột (tooltip của nút không hiện), nên bắt chuột ở thanh chứa nó.
            bomBar.MouseMove += (s, e) =>
            {
                Control over = !_bomRequestButton.Enabled && _bomRequestButton.Bounds.Contains(e.Location) ? _bomRequestButton
                    : _bomNoTrackButton.Visible && !_bomNoTrackButton.Enabled && _bomNoTrackButton.Bounds.Contains(e.Location) ? _bomNoTrackButton
                    : (Control)null;
                if (over == _bomTipOwner) return;
                _bomTipOwner = over;
                if (over == null) _bomRequestTip.Hide(bomBar);
                else _bomRequestTip.Show(over == _bomRequestButton ? _bomRequestHint : _bomNoTrackHint, bomBar, over.Left, bomBar.Height, 15000);
            };
            bomBar.MouseLeave += (s, e) => { _bomTipOwner = null; _bomRequestTip.Hide(bomBar); };
            panel.Controls.Add(_bomGrid);
            panel.Controls.Add(bomBar);
            return panel;
        }

        private static LabelControl FilterCaption(string text, int width)
        {
            return new LabelControl
            {
                Text = text, AutoSizeMode = LabelAutoSizeMode.None, Width = width, Height = 30,
                Padding = new Padding(2, 7, 2, 0), Appearance = { Font = new Font(SystemFonts.DefaultFont, FontStyle.Bold) }
            };
        }

        private static void ConfigureFilterCombo(ComboBoxEdit combo, int width)
        {
            combo.Width = width;
            combo.Height = 30;
            combo.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
        }

        private bool IsBindingFilters { get { return _filterBindingDepth > 0; } }

        private void BeginFilterBinding() { _filterBindingDepth++; }

        private void EndFilterBinding()
        {
            if (_filterBindingDepth > 0) _filterBindingDepth--;
        }

        private static void SetAllItems(ComboBoxEdit combo)
        {
            combo.Properties.Items.BeginUpdate();
            try
            {
                combo.Properties.Items.Clear();
                combo.Properties.Items.Add("Tất cả");
                combo.SelectedIndex = 0;
            }
            finally { combo.Properties.Items.EndUpdate(); }
        }

        private string SelectedDepartmentCode()
        {
            int index = _departmentFilter.SelectedIndex;
            return index <= 0 || index >= _departmentFilter.Properties.Items.Count
                ? null : Convert.ToString(_departmentFilter.Properties.Items[index]);
        }

        private string SelectedLineCode()
        {
            int index = _lineFilter.SelectedIndex;
            return index <= 0 || index >= _lineFilter.Properties.Items.Count
                ? null : Convert.ToString(_lineFilter.Properties.Items[index]);
        }

        private void BindFilterOptions(DataTable options)
        {
            string selectedDepartment = _restoreDepartmentOnSiteChange ?? SelectedDepartmentCode();
            string selectedLine = _restoreLineOnSiteChange ?? SelectedLineCode();
            _restoreDepartmentOnSiteChange = null;
            _restoreLineOnSiteChange = null;
            _filterOptions = options ?? new DataTable();
            BeginFilterBinding();
            try
            {
                _departmentFilter.Properties.Items.BeginUpdate();
                try
                {
                    _departmentFilter.Properties.Items.Clear();
                    _departmentFilter.Properties.Items.Add("Tất cả");
                    if (_filterOptions.Columns.Contains("DepartmentCode"))
                        foreach (string value in _filterOptions.AsEnumerable()
                            .Select(r => Convert.ToString(r["DepartmentCode"]).Trim())
                            .Where(v => v.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(v => v, StringComparer.OrdinalIgnoreCase))
                            _departmentFilter.Properties.Items.Add(value);
                    int index = selectedDepartment == null ? 0 : _departmentFilter.Properties.Items.IndexOf(selectedDepartment);
                    _departmentFilter.SelectedIndex = index >= 0 ? index : 0;
                }
                finally { _departmentFilter.Properties.Items.EndUpdate(); }
                FillLineFilter(SelectedDepartmentCode(), selectedLine);
            }
            finally { EndFilterBinding(); }
            UpdateFilterChip();
            RefreshScopeLabel();
        }

        private void FillLineFilter(string departmentCode, string preferredLine)
        {
            BeginFilterBinding();
            try
            {
                _lineFilter.Properties.Items.BeginUpdate();
                try
                {
                    _lineFilter.Properties.Items.Clear();
                    _lineFilter.Properties.Items.Add("Tất cả");
                    if (_filterOptions.Columns.Contains("ProductionLineCode"))
                        foreach (DataRow row in _filterOptions.Rows)
                        {
                            string rowDepartment = _filterOptions.Columns.Contains("DepartmentCode") ? Convert.ToString(row["DepartmentCode"]).Trim() : string.Empty;
                            string line = Convert.ToString(row["ProductionLineCode"]).Trim();
                            if (line.Length == 0 || (departmentCode != null && !string.Equals(rowDepartment, departmentCode, StringComparison.OrdinalIgnoreCase))) continue;
                            if (!_lineFilter.Properties.Items.Contains(line)) _lineFilter.Properties.Items.Add(line);
                        }
                    int index = preferredLine == null ? 0 : _lineFilter.Properties.Items.IndexOf(preferredLine);
                    _lineFilter.SelectedIndex = index >= 0 ? index : 0;
                }
                finally { _lineFilter.Properties.Items.EndUpdate(); }
            }
            finally { EndFilterBinding(); }
        }

        private string _bomEmptyMessage = "Chọn một dòng ở trên để xem linh kiện BOM.";

        private void ConfigureBomColumns()
        {
            var captions = new System.Collections.Generic.Dictionary<string, string>
            {
                { "ComponentPartNo", "Mã linh kiện" }, { "ComponentDescription", "Tên linh kiện" },
                { "OperationNo", "Công đoạn" }, { "SourceAreaCode", "Khu vực nguồn" }, { "SupplyMode", "Nguồn cấp" },
                { "RequiredQty", "Định mức BOM" }, { "WipStockQty", "Tồn WIP" }, { "PartAvailableQty", "Tồn PART (tham khảo)" },
                { "NetRequiredQty", "Cần yêu cầu (BOM − tồn WIP)" }, { "IssuedQty", "Đã cấp" }, { "OutstandingQty", "Còn thiếu" },
                { "RequestedOpenQty", "Đã yêu cầu (chờ cấp)" }, { "ToRequestQty", "Còn cần yêu cầu" },
                { "UomCode", "ĐVT" }, { "SupplyChannel", "Cách cấp / việc cần làm" }
            };
            string[] qty = { "RequiredQty", "WipStockQty", "PartAvailableQty", "NetRequiredQty", "IssuedQty", "OutstandingQty", "RequestedOpenQty", "ToRequestQty" };
            foreach (DevExpress.XtraGrid.Columns.GridColumn col in _bomView.Columns)
            {
                string caption;
                if (!captions.TryGetValue(col.FieldName, out caption))
                {
                    col.Visible = false; // ComponentDemandId, ComponentDemandLineId, DemandStatus...
                    continue;
                }
                col.Caption = caption;
                col.Visible = true;
                col.Width = col.FieldName == "ComponentDescription" ? 260 : col.FieldName == "SupplyChannel" ? 300 : col.FieldName == "ComponentPartNo" ? 150 : col.FieldName == "RequestedOpenQty" || col.FieldName == "NetRequiredQty" ? 150 : 100;
                if (Array.IndexOf(qty, col.FieldName) >= 0)
                {
                    col.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                    col.DisplayFormat.FormatString = "#,##0.####";
                    col.SummaryItem.SummaryType = DevExpress.Data.SummaryItemType.Sum;
                    col.SummaryItem.DisplayFormat = "{0:#,##0.####}";
                }
            }
            string[] order = { "ComponentPartNo", "ComponentDescription", "OperationNo", "RequiredQty", "WipStockQty", "PartAvailableQty",
                "NetRequiredQty", "IssuedQty", "OutstandingQty", "RequestedOpenQty", "ToRequestQty", "SupplyChannel", "UomCode", "SupplyMode", "SourceAreaCode" };
            int index = 0;
            foreach (var name in order)
            {
                var col = _bomView.Columns[name];
                if (col != null) col.VisibleIndex = index++;
            }
        }

        /// <summary>Chi tiết BOM + số lượng đã yêu cầu kho (nếu đã cài migration 183) + số còn cần yêu cầu thêm.</summary>
        private DataTable LoadBomWithRequests(string site, long lineId)
        {
            DataTable table = _service.GetComponentDemandLines(site, lineId);
            table.Columns.Add("RequestedOpenQty", typeof(decimal));
            table.Columns.Add("ToRequestQty", typeof(decimal));
            var requested = new System.Collections.Generic.Dictionary<long, decimal>();
            try
            {
                foreach (DataRow r in _requests.GetOpenRequestedByPlanLine(site, lineId).Rows)
                    requested[Convert.ToInt64(r["ComponentDemandLineId"])] = SafeDecimal(r["RequestedOpenQty"]);
            }
            catch (Exception)
            {
                // Chưa cài migration 183 hoặc không có quyền xem yêu cầu: bảng BOM vẫn hiển thị, chỉ thiếu cột yêu cầu.
            }
            table.Columns.Add("SupplyChannel", typeof(string));
            table.Columns.Add("RequestBlocked", typeof(bool)); // cột ẩn, dùng để giải thích nút yêu cầu
            var noTrack = new System.Collections.Generic.Dictionary<long, DataRow>();
            try
            {
                foreach (DataRow r in _requests.GetNoTrackLines(site, lineId).Rows)
                    noTrack[Convert.ToInt64(r["ComponentDemandLineId"])] = r;
            }
            catch (Exception ex)
            {
                // Chưa cài migration 450: giữ hành vi cũ.
                System.Diagnostics.Trace.TraceWarning("GetNoTrackLines: " + ex.Message);
            }
            foreach (DataRow r in table.Rows)
            {
                decimal open;
                requested.TryGetValue(Convert.ToInt64(r["ComponentDemandLineId"]), out open);
                decimal outstanding = SafeDecimal(r["OutstandingQty"]);
                bool buy = !table.Columns.Contains("SupplyMode") || Convert.ToString(r["SupplyMode"]) != "MAKE";
                r["RequestedOpenQty"] = open;
                DataRow nt;
                bool blocked = false;
                if (noTrack.TryGetValue(Convert.ToInt64(r["ComponentDemandLineId"]), out nt))
                {
                    blocked = Convert.ToBoolean(nt["BlocksRequest"]);
                    r["SupplyChannel"] = NoTrackText(Convert.ToString(nt["Action"]));
                    // Chỉ đổi chữ hiển thị: CSDL lưu MAKE/WIP, người dùng đọc là nguồn WIP.
                    if (Convert.ToString(nt["Action"]) == "BTP_NO_TRACK" && table.Columns.Contains("SupplyMode")) r["SupplyMode"] = "WIP";
                }
                r["RequestBlocked"] = blocked;
                r["ToRequestQty"] = buy && !blocked ? Math.Max(0m, outstanding - open) : 0m;
            }
            return table;
        }

        private void UpdateBomRequestButton()
        {
            bool allowed = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "CREATE");
            int ready = 0, noTrack = 0, wip = 0, requested = 0;
            if (_bomTable != null && _bomTable.Columns.Contains("ToRequestQty"))
                foreach (DataRow r in _bomTable.Rows)
                {
                    if (SafeDecimal(r["ToRequestQty"]) > 0m) ready++;
                    else if (SafeDecimal(r["OutstandingQty"]) <= 0m) continue;
                    else if (r["RequestBlocked"] != DBNull.Value && Convert.ToBoolean(r["RequestBlocked"])) noTrack++;
                    else if (_bomTable.Columns.Contains("SupplyMode") && Convert.ToString(r["SupplyMode"]) != "BUY") wip++;
                    else requested++;
                }
            _bomRequestButton.Enabled = allowed && ready > 0;
            _bomRequestHint = RequestButtonHint(allowed, _bomTable == null ? 0 : _bomTable.Rows.Count, ready, noTrack, wip, requested);
            _bomRequestButton.ToolTip = _bomRequestHint;
            _bomTipOwner = null;
            UpdateNoTrackButton(noTrack);
            _bomCaption.ToolTip = _bomCaption.Text; // cửa sổ hẹp thì chữ bị cắt, rê chuột để đọc đủ
            if (_bomRequestButton.Parent != null) _bomRequestTip.Hide(_bomRequestButton.Parent);
            // Khóa thì vẽ màu xám mặc định (vẫn hiện đúng chỗ), mở thì màu xanh.
            _bomRequestButton.Appearance.Options.UseBackColor = _bomRequestButton.Enabled;
            _bomRequestButton.Appearance.Options.UseForeColor = _bomRequestButton.Enabled;
            bool hasBuyLine = false;
            if (_bomTable != null)
                foreach (DataRow r in _bomTable.Rows)
                    if (!_bomTable.Columns.Contains("SupplyMode") || Convert.ToString(r["SupplyMode"]) == "BUY") { hasBuyLine = true; break; }
            _bomFixButton.Enabled = allowed && hasBuyLine && !_operationRunning;
        }

        /// <summary>Quyền cần để mở form lập chứng từ (VIEW) và tạo được chứng từ (CONFIRM). Rỗng = đủ quyền.</summary>
        private static string NoTrackVoucherDenial()
        {
            var user = UserSession.Current;
            var missing = new System.Collections.Generic.List<string>();
            if (user == null || !user.HasPermission("MES.COMPONENT_DEMAND", "VIEW")) missing.Add("MES.COMPONENT_DEMAND · VIEW");
            if (user == null || !user.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM")) missing.Add("MES.COMPONENT_ISSUE · CONFIRM");
            return missing.Count == 0 ? string.Empty
                : "Bạn chưa có quyền lập chứng từ kho linh kiện (" + string.Join(", ", missing) + "). Nhờ kho PART thực hiện.";
        }

        private void UpdateNoTrackButton(int noTrackLines)
        {
            string denial = NoTrackVoucherDenial();
            _bomNoTrackButton.Visible = noTrackLines > 0;
            _bomNoTrackButton.Enabled = noTrackLines > 0 && denial.Length == 0;
            _bomNoTrackHint = denial.Length > 0 ? denial
                : "Lập chứng từ kho CẤP NO_TRACK cho kế hoạch đang chọn (" + noTrackLines + " mã NO_TRACK còn thiếu).";
            _bomNoTrackButton.ToolTip = _bomNoTrackHint;
        }

        private void OpenNoTrackVoucher()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || !_data.Columns.Contains("ProductionPlanLineId") || row["ProductionPlanLineId"] == DBNull.Value) return;
            long lineId = Convert.ToInt64(row["ProductionPlanLineId"]);
            // Panel BOM phải đúng là của dòng đang chọn (tránh mở nhầm kế hoạch khi đang tải).
            if (lineId != _bomLoadedLineId) return;
            try
            {
                string denial = NoTrackVoucherDenial();
                if (denial.Length > 0) throw new InvalidOperationException(denial);
                using (var form = PCTP.Modules.MesPlanning.UI.FormLapChungTuKhoLinhKien.ForNoTrackPlanLine(
                    new PCTP.Modules.MesPlanning.WarehouseVoucherRepository(), _filters.SiteCode, lineId, Convert.ToString(row["PlanNo"])))
                    form.ShowDialog(this);
                LoadBomForFocusedRow(true, true);
                LoadFlow();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "Cấp NO_TRACK", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static string RequestButtonHint(bool allowed, int rows, int ready, int noTrack, int wip, int requested)
        {
            if (!allowed) return "Bạn chưa có quyền tạo yêu cầu linh kiện (MES.COMPONENT_DEMAND · CREATE).";
            if (rows == 0) return "Chưa có nhu cầu linh kiện cho dòng đang chọn.";
            var other = new System.Collections.Generic.List<string>();
            if (noTrack > 0) other.Add(noTrack + " mã NO_TRACK: xử lý theo cột \"Cách cấp / việc cần làm\", không lập phiếu yêu cầu");
            if (wip > 0) other.Add(wip + " mã nguồn WIP: chờ sản xuất bán thành phẩm");
            if (requested > 0) other.Add(requested + " mã đã yêu cầu đủ: chờ kho cấp (xem DS PHIẾU YÊU CẦU)");
            string rest = other.Count == 0 ? string.Empty : "\n- " + string.Join("\n- ", other);
            if (ready > 0) return "Có " + ready + " mã cần yêu cầu kho PART." + (rest.Length == 0 ? string.Empty : "\nKhông đưa vào phiếu:" + rest);
            return rest.Length == 0 ? "Không còn linh kiện thiếu." : "Không có mã nào cần lập phiếu yêu cầu:" + rest;
        }

        private static string ReclassifySkipReason(string action)
        {
            switch (action)
            {
                case "SKIPPED_ISSUED": return "đã cấp linh kiện";
                case "SKIPPED_OPEN_REQUEST": return "còn phiếu yêu cầu đang mở (hủy ở DS PHIẾU YÊU CẦU rồi làm lại)";
                case "SKIPPED_REGENERATE_NEEDED": return "chính sách VIRTUAL làm đổi cấu trúc BOM: nút này không đổi được, liên hệ quản trị MES";
                default: return action;
            }
        }

        private static string NoTrackText(string action)
        {
            switch (action)
            {
                case "READY":
                case "APPLIED": return "NO_TRACK: kho cấp ở Chứng từ kho linh kiện";
                case "APPLY_NO_TRACK": return "NO_TRACK: chưa đồng bộ, bấm CẬP NHẬT PHÂN LOẠI";
                case "BTP_NO_TRACK": return "NO_TRACK: BTP không theo dõi, kho cấp linh kiện con";
                case "SKIPPED_VOUCHER": return "NO_TRACK: đã có chứng từ kho, không đổi";
                case "SKIPPED_BOM_AMBIGUOUS": return "NO_TRACK: nhiều phương án BOM, cần kỹ thuật chọn";
                case "SKIPPED_CHILD_BOM": return "NO_TRACK: BOM con lỗi (nhiều phương án / vòng lặp / thiếu mã IFS)";
                case "SKIPPED_CHILD_IN_USE": return "NO_TRACK: linh kiện con đã có giao dịch hoặc khác nguồn cấp, không đổi";
                case "SKIPPED_HAS_NO_BOM_ROWS": return "NO_TRACK: BOM không có dòng hiệu lực";
                case "SKIPPED_LEGACY_DEMAND": return "NO_TRACK: nhu cầu cũ chưa có cây khai triển, không đổi";
                case "SKIPPED_OPEN_REQUEST": return "NO_TRACK: còn phiếu yêu cầu chưa hủy";
                case "SKIPPED_ISSUED": return "NO_TRACK: đã cấp một phần, không đổi";
                case "SKIPPED_HAS_CHILDREN": return "NO_TRACK: có BOM con, không đổi";
                case "BLOCKED_PRODUCTION_ORDER": return "NO_TRACK: đã có lệnh SX, không đổi";
                case "NOT_EFFECTIVE_AT_PLAN_DATE": return "NO_TRACK: chính sách chưa hiệu lực ngày kế hoạch";
                default: return action;
            }
        }

        /// <summary>Đồng bộ dòng NO_TRACK (migration 450). Trả về đoạn mô tả để ghép vào thông báo; rỗng nếu không có.</summary>
        private string SyncNoTrackLines(string site, long lineId, string plan, out bool applied)
        {
            applied = false;
            DataTable lines;
            try { lines = _requests.GetNoTrackLines(site, lineId); }
            catch (Exception ex)
            {
                return "\n\nKhông kiểm tra được dòng NO_TRACK: " + ex.GetBaseException().Message;
            }
            var pending = lines.Rows.Cast<DataRow>()
                .Where(r => Convert.ToString(r["Action"]) == "APPLY_NO_TRACK")
                .Select(r => Convert.ToString(r["ComponentPartNo"])).ToList();
            if (pending.Count > 0 && XtraMessageBox.Show(this,
                    "Chuyển " + pending.Count + " mã NO_TRACK của " + plan + " sang kho cấp trực tiếp?\n" + string.Join("\n", pending.Take(12)),
                    "Cập nhật phân loại", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes)
            {
                lines = _requests.ApplyNoTrack(site, lineId);
                applied = true;
            }
            if (lines.Rows.Count == 0) return string.Empty;
            return "\n\nMã NO_TRACK (không gửi yêu cầu linh kiện):\n" + string.Join("\n", lines.Rows.Cast<DataRow>().Take(10)
                .Select(r => Convert.ToString(r["ComponentPartNo"]) + " - " + NoTrackText(Convert.ToString(r["Action"]))
                    + " (còn thiếu " + SafeDecimal(r["OutstandingQty"]).ToString("#,##0.####") + ")"));
        }

        /// <summary>
        /// Linh kiện BOM được sinh MỘT LẦN khi FIRM nên không tự đổi theo cấu hình mới. Nút này xem trước, xác nhận rồi đổi
        /// BUY -> MAKE (bán thành phẩm) tại chỗ cho dòng kế hoạch đang chọn (MES.usp_FVN_ComponentDemand_Reclassify, migration 195).
        /// </summary>
        private void ReclassifyFocusedLine()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || !_data.Columns.Contains("ProductionPlanLineId") || row["ProductionPlanLineId"] == DBNull.Value) return;
            long lineId = Convert.ToInt64(row["ProductionPlanLineId"]);
            string plan = Convert.ToString(row["PlanNo"]);
            string site = _filters.SiteCode;
            _operationRunning = true;
            _bomFixButton.Enabled = false;
            UseWaitCursor = true;
            try
            {
                bool noTrackApplied;
                string noTrackText = SyncNoTrackLines(site, lineId, plan, out noTrackApplied);
                if (noTrackApplied)
                {
                    LoadBomForFocusedRow(true, true);
                    LoadFlow();
                }
                DataTable preview = _requests.ReclassifyDemand(site, lineId, false);
                var changes = new System.Collections.Generic.List<string>();
                var blocked = new System.Collections.Generic.List<string>();
                foreach (DataRow r in preview.Rows)
                {
                    string action = Convert.ToString(r["Action"]);
                    string part = Convert.ToString(r["ComponentPartNo"]);
                    if (action == "RECLASSIFY") changes.Add(part);
                    else if (action.StartsWith("SKIPPED_", StringComparison.Ordinal)) blocked.Add(part + " - " + ReclassifySkipReason(action));
                }
                string blockedText = blocked.Count == 0 ? string.Empty
                    : "\n\nKhông đổi được " + blocked.Count + " mã:\n" + string.Join("\n", blocked.Take(10)) + (blocked.Count > 10 ? "\n..." : string.Empty);
                if (changes.Count == 0)
                {
                    XtraMessageBox.Show(this,
                        "Không có linh kiện nào cần đổi BUY/MAKE cho " + plan + "." + blockedText + noTrackText,
                        "Cập nhật phân loại", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                string question = "Đổi " + changes.Count + " linh kiện từ BUY (mua/cấp từ kho PART) sang MAKE (bán thành phẩm WIP, không yêu cầu kho PART) cho " + plan + ":\n" +
                    string.Join("\n", changes.Take(12)) + (changes.Count > 12 ? "\n..." : string.Empty) + blockedText + "\n\nÁp dụng?";
                if (XtraMessageBox.Show(this, question, "Cập nhật phân loại", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                _requests.ReclassifyDemand(site, lineId, true);
                _status.Text = "Đã cập nhật phân loại " + changes.Count + " linh kiện của " + plan + " (BUY → MAKE).";
                LoadBomForFocusedRow(true, true);
                LoadFlow();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "Cập nhật phân loại", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally
            {
                UseWaitCursor = false;
                _operationRunning = false;
                UpdateBomRequestButton();
            }
        }

        private void OpenRequestBoard()
        {
            try
            {
                var form = new PCTP.Modules.MesPlanning.UI.FormComponentRequestBoard(_filters.SiteCode);
                form.Show(this);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        /// <summary>
        /// Kiến trúc: FIRM kế hoạch -> hệ thống sinh Demand -> người có quyền MES.COMPONENT_DEMAND/CREATE
        /// rà soát và chỉnh số lượng Demand (không vượt phần thiếu, giảm phải có lý do) -> xác nhận gửi kho PART.
        /// Không còn tạo ComponentRequest trực tiếp từ số thiếu.
        /// </summary>
        private void SendComponentRequest()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || row["ProductionPlanLineId"] == DBNull.Value) return;
            if (string.IsNullOrWhiteSpace(Convert.ToString(row["DemandStatus"])))
            {
                bool isFirm = row.Table.Columns.Contains("PlanStatus") &&
                    string.Equals(Convert.ToString(row["PlanStatus"]).Trim(), "FIRM", StringComparison.OrdinalIgnoreCase);
                XtraMessageBox.Show(this,
                    isFirm
                        ? "Kế hoạch đã FIRM nhưng chưa tìm thấy Demand linh kiện cho dòng này. Hãy làm mới Control Tower; nếu vẫn trống, kiểm tra ProductPartSource, BOM và Demand theo PlanLineId."
                        : "Dòng kế hoạch này chưa FIRM nên hệ thống chưa sinh Demand linh kiện. Hãy FIRM kế hoạch trước, sau đó rà soát và gửi yêu cầu.",
                    "Yêu cầu linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            long lineId = Convert.ToInt64(row["ProductionPlanLineId"]);
            string plan = Convert.ToString(row["PlanNo"]);
            string site = _filters.SiteCode;
            try
            {
                DataTable review = _requests.OpenReview(site, lineId, null,
                    "Điều hành sản xuất rà soát yêu cầu linh kiện từ Control Tower - " + plan + ".");
                if (review == null || review.Rows.Count == 0)
                    throw new InvalidOperationException("Không có dòng nhu cầu linh kiện cần rà soát.");
                using (var dialog = new FormComponentDemandReviewDialog(site, review, _requests))
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK)
                    {
                        _status.Text = "Đã đóng màn rà soát. Chưa gửi yêu cầu linh kiện sang kho PART.";
                        return;
                    }
                    _status.Text = dialog.ResultMessage + " Màn \"Yêu cầu linh kiện & xuất PART → WIP\" sẽ hiển thị phiếu này.";
                }
                _bomLoadedLineId = 0;
                LoadBomForFocusedRow();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "Yêu cầu linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void LoadBomForFocusedRow(bool force = false, bool silent = false)
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || !_data.Columns.Contains("ProductionPlanLineId") || row["ProductionPlanLineId"] == DBNull.Value)
            {
                _bomLoadedLineId = 0;
                _bomEmptyMessage = "Chọn một dòng ở trên để xem linh kiện BOM.";
                _bomCaption.Text = "Chi tiết linh kiện theo BOM: chọn một dòng để xem";
                _bomGrid.DataSource = null;
                _bomTable = null;
                UpdateBomRequestButton();
                return;
            }
            long lineId = Convert.ToInt64(row["ProductionPlanLineId"]);
            string plan = Convert.ToString(row["PlanNo"]);
            string productNo = _data.Columns.Contains("ProductPartNo") ? Convert.ToString(row["ProductPartNo"]) : string.Empty;
            string product = (string.IsNullOrWhiteSpace(productNo) ? string.Empty : productNo.Trim() + " - ") + Convert.ToString(row["ProductDescription"]);
            if (!force && lineId == _bomLoadedLineId) return;
            _bomLoadedLineId = lineId;
            long request = ++_bomRequestId;
            string site = _filters.SiteCode;
            if (!silent)
            {
                // Làm mới ngầm (silent) giữ nguyên lưới cũ cho đến khi có dữ liệu mới, không nháy trống và không mất dòng đang chọn.
                _bomCaption.Text = "Linh kiện BOM · " + plan + " · " + product + "  (đang tải...)";
                _bomEmptyMessage = "Đang tải linh kiện...";
                _bomGrid.DataSource = null;
                _bomTable = null;
                _bomSignature = null;
                UpdateBomRequestButton();
            }
            System.Threading.Tasks.Task.Run(() => LoadBomWithRequests(site, lineId)).ContinueWith(t =>
            {
                if (IsDisposed || !IsHandleCreated) return;
                BeginInvoke((Action)(() =>
                {
                    if (request != _bomRequestId) return; // người dùng đã chọn dòng khác
                    if (t.IsFaulted)
                    {
                        if (silent) return;
                        _bomLoadedLineId = 0;
                        _bomEmptyMessage = "Không tải được linh kiện: " + t.Exception.GetBaseException().Message;
                        _bomCaption.Text = "Linh kiện BOM · " + plan + " · lỗi tải dữ liệu";
                        return;
                    }
                    DataTable table = t.Result;
                    string newSignature = Signature(table);
                    if (silent && newSignature == _bomSignature && _bomGrid.DataSource != null) return; // không đổi: không đụng lưới
                    _bomSignature = newSignature;
                    var focusedBom = _bomView.GetFocusedDataRow();
                    string keepPart = focusedBom != null && focusedBom.Table.Columns.Contains("ComponentPartNo")
                        ? Convert.ToString(focusedBom["ComponentPartNo"]) : null;
                    int keepTop = _bomView.TopRowIndex;
                    _bomTable = table;
                    _bomView.BeginUpdate();
                    try
                    {
                        _bomGrid.DataSource = table;
                        ConfigureBomColumns();
                    }
                    finally { _bomView.EndUpdate(); }
                    if (keepPart != null)
                    {
                        for (int i = 0; i < _bomView.DataRowCount; i++)
                        {
                            var br = _bomView.GetDataRow(i);
                            if (br != null && string.Equals(Convert.ToString(br["ComponentPartNo"]), keepPart, StringComparison.Ordinal))
                            {
                                _bomView.FocusedRowHandle = i;
                                if (keepTop >= 0 && keepTop < _bomView.RowCount) _bomView.TopRowIndex = keepTop;
                                break;
                            }
                        }
                    }
                    int shortLines = 0;
                    decimal shortQty = 0m;
                    foreach (DataRow r in table.Rows)
                    {
                        decimal outstanding = SafeDecimal(r["OutstandingQty"]);
                        if (outstanding > 0m) { shortLines++; shortQty += outstanding; }
                    }
                    string planStatus = _data.Columns.Contains("PlanStatus")
                        ? Convert.ToString(row["PlanStatus"]).Trim()
                        : string.Empty;
                    bool isFirm = string.Equals(planStatus, "FIRM", StringComparison.OrdinalIgnoreCase);
                    _bomEmptyMessage = table.Rows.Count == 0
                        ? isFirm
                            ? "Kế hoạch đã FIRM nhưng truy vấn chưa trả về dòng Demand linh kiện. Kiểm tra ProductPartSource, BOM và Demand theo PlanLineId; nếu dữ liệu vừa FIRM, hãy làm mới Control Tower."
                            : "Dòng kế hoạch chưa FIRM nên chưa sinh Demand linh kiện. FIRM kế hoạch để hệ thống sinh Demand, sau đó rà soát và gửi yêu cầu."
                        : string.Empty;
                    decimal noTrackShort = table.Rows.Cast<DataRow>()
                        .Where(r => !string.IsNullOrEmpty(Convert.ToString(r["SupplyChannel"])))
                        .Sum(r => SafeDecimal(r["OutstandingQty"]));
                    _bomCaption.Text = table.Rows.Count == 0
                        ? isFirm
                            ? "Linh kiện BOM · " + plan + " · đã FIRM nhưng chưa thấy dòng Demand"
                            : "Linh kiện BOM · " + plan + " · chưa có Demand linh kiện (kế hoạch chưa FIRM)"
                        : "Linh kiện BOM · " + plan + " · " + product + "  |  " + table.Rows.Count + " linh kiện, " +
                          (shortLines == 0 ? "đã cấp đủ" : "thiếu " + shortLines + " mã (tổng " + shortQty.ToString("#,##0.####") + ")") +
                          (noTrackShort > 0m ? " · NO_TRACK chờ kho cấp: " + noTrackShort.ToString("#,##0.####") : string.Empty);
                    UpdateBomRequestButton();
                }));
            });
        }

        private void BuildNavigationMenu()
        {
            var menu = new ContextMenuStrip();
            var collapseGroups = new ToolStripMenuItem("Thu gọn tất cả nhóm");
            collapseGroups.Click += (s, e) => _taskGrid.View.CollapseAllGroups();
            menu.Items.Add(collapseGroups);
            var expandGroups = new ToolStripMenuItem("Mở rộng tất cả nhóm");
            expandGroups.Click += (s, e) => _taskGrid.View.ExpandAllGroups();
            menu.Items.Add(expandGroups);
            menu.Items.Add(new ToolStripSeparator());
            var items = new System.Collections.Generic.List<System.Collections.Generic.KeyValuePair<ToolStripMenuItem, SimpleButton>>();
            Action<string, Action, SimpleButton> add = (caption, open, button) =>
            {
                var item = new ToolStripMenuItem(caption);
                item.Click += (s, e) => open();
                menu.Items.Add(item);
                items.Add(new System.Collections.Generic.KeyValuePair<ToolStripMenuItem, SimpleButton>(item, button));
            };
            add("Lịch sử workflow", OpenSelectedTimeline, _openTimeline);
            add("Mở tác vụ", OpenSelectedTask, _openTask);
            add("Điều hành sản xuất", OpenProduction, _openProduction);
            add("Dòng chảy linh kiện", OpenPart, _openPart);
            add("Kế hoạch", OpenPlan, _openPlan);
            // Trạng thái bật/tắt lấy từ các nút ẩn: UpdateNavigationButtons vẫn là nơi duy nhất quyết định.
            menu.Opening += (s, e) =>
            {
                foreach (var pair in items) pair.Key.Enabled = pair.Value.Enabled;
            };
            _taskGrid.Grid.ContextMenuStrip = menu;
        }

        private void ShowFilterMenu()
        {
            var menu = new ContextMenuStrip();
            Action<string, string> add = (caption, mode) =>
            {
                var item = new ToolStripMenuItem(caption) { Checked = _filterMode == mode };
                item.Click += (s, e) => { _filterMode = mode; ApplyStageFilter(); };
                menu.Items.Add(item);
            };
            add("Tất cả dòng chảy", "ALL");
            add("Dòng chảy Đang hoạt động & Cảnh báo", "ACTIVE");
            add("Chỉ dòng có cảnh báo", "WARNING");
            add("Đã hoàn thành", "DONE");
            menu.Show(_filterMenu, new Point(0, _filterMenu.Height));
        }

        private void UpdateFilterChip()
        {
            string mode = _filterMode == "ACTIVE" ? "Dòng chảy Đang hoạt động & Cảnh báo" :
                _filterMode == "WARNING" ? "Chỉ dòng có cảnh báo" :
                _filterMode == "DONE" ? "Đã hoàn thành" : "Tất cả dòng chảy";
            string[] names = { "01 Kế hoạch", "02 Cấp linh kiện", "03 Lệnh sản xuất", "04 Sản xuất thực tế", "05 Hoàn thành" };
            int selected = _stageStrip.SelectedIndex;
            _filterChip.Text = "Bộ lọc: " + mode +
                (selected >= 0 && selected < names.Length ? "  ›  Chặng " + names[selected] : string.Empty) +
                "  ·  Bộ phận: " + (SelectedDepartmentCode() ?? "Tất cả") +
                "  ·  Line: " + (SelectedLineCode() ?? "Tất cả");
        }

        /// <summary>Khung rỗng: 5 thẻ chặng giá trị 0 và đủ cột lưới, thay bằng dữ liệu thật khi tải xong.</summary>
        private void ShowEmptyState()
        {
            var table = new DataTable();
            foreach (var name in new[] { "FlowStage", "DemandStatus", "WaitingReason", "PlanNo", "ProductPartNo", "ProductDescription",
                "ProductionLineCode", "OrderNo" })
                table.Columns.Add(name, typeof(string));
            foreach (var name in new[] { "OutstandingComponentQty", "ProducedQty", "NgQty" })
                table.Columns.Add(name, typeof(decimal));
            table.Columns.Add("PausedOperationCount", typeof(int));
            foreach (var name in new[] { "ProductionDate", "PlannedEndDate" })
                table.Columns.Add(name, typeof(DateTime));
            _data = table;
            PrepareColumns(_data);
            _taskGrid.Bind(_data);
            ConfigureColumns();
            ApplyStageFilter();
            UpdateKpis();
        }

        private void ConfigureWorker()
        {
            _worker.DoWork += (s, e) =>
            {
                var args = (LoadArgs)e.Argument;
                long version = _service.GetChangeVersion(args.Site);
                if (!args.Force && version == _lastChangeVersion)
                {
                    e.Result = new LoadResult { Version = version, Data = null };
                    return;
                }
                DataTable options = _service.GetFilterOptions(args.Site);
                DataTable fresh = _service.GetDashboard(args.Site, args.From, args.To, args.Department, args.Line);
                string signature = Signature(fresh);
                // Phiên bản đổi nhưng nội dung hiển thị y hệt (trigger bắn do đồng bộ IFS...): không bind lại lưới.
                if (!args.Force && signature == args.KnownSignature)
                {
                    e.Result = new LoadResult { Version = version, Data = null, FilterOptions = options, Signature = signature };
                    return;
                }
                e.Result = new LoadResult
                {
                    Version = version, Data = fresh, FilterOptions = options, Signature = signature,
                    Department = args.Department, Line = args.Line
                };
            };
            _worker.RunWorkerCompleted += (s, e) =>
            {
                _filters.SetBusy(false);
                _departmentFilter.Enabled = true;
                _lineFilter.Enabled = true;
                if (e.Error != null)
                {
                    // Stop automatic polling after a runtime/SQL error to avoid repeating the same failure.
                    _refreshTimer.Stop();
                    _statusBar.IsConnected = false;
                    _status.Text = "Không tải được dòng chảy: " + e.Error.GetBaseException().Message;
                    _status.Appearance.Options.UseForeColor = false;
                    return;
                }
                var result = e.Result as LoadResult;
                if (result == null) return;
                bool versionChanged = result.Version != _lastChangeVersion;
                _lastChangeVersion = result.Version;
                if (result.Data == null)
                {
                    _refreshStamp.Text = "Không đổi · " + DateTime.Now.ToString("HH:mm:ss");
                    if (versionChanged) RefreshFocusedBomSilently();
                    if (Visible && WindowState != FormWindowState.Minimized) _refreshTimer.Start();
                    return;
                }
                BindFilterOptions(result.FilterOptions);
                if (!string.Equals(result.Department, SelectedDepartmentCode(), StringComparison.OrdinalIgnoreCase) ||
                    !string.Equals(result.Line, SelectedLineCode(), StringComparison.OrdinalIgnoreCase))
                {
                    // Site option rebinding may preserve/reset a code. Fetch again with the now-valid selection.
                    LoadFlow();
                    return;
                }
                _lastDataSignature = result.Signature ?? string.Empty;
                long keepLine = FocusedPlanLineId();
                ApplyFlowData(result.Data);
                UpdateKpis();
                _refreshStamp.Text = "Cập nhật: " + DateTime.Now.ToString("HH:mm:ss");
                _statusBar.IsConnected = true;
                ApplyDefaultMineFilter();
                UpdateFlowStatusText();
                _status.Appearance.Options.UseForeColor = false;
                if (Visible && WindowState != FormWindowState.Minimized) _refreshTimer.Start();
                bool sameLine = keepLine > 0 && keepLine == FocusedPlanLineId();
                ShowSelectedDetails();
                // Số lượng đã cấp/thiếu có thể đổi: nạp lại BOM ngầm, giữ nguyên dòng đang chọn.
                if (sameLine) RefreshFocusedBomSilently();
                UpdateSelectionButton();
                UpdateNavigationButtons();
            };
            // Poll 5 giây: mỗi lần chỉ đọc 1 số phiên bản (rất nhẹ) trên luồng nền; chỉ khi phiên bản đổi mới tải lại dashboard,
            // và dữ liệu được cập nhật TẠI CHỖ vào lưới (không bind lại) nên không ảnh hưởng thao tác của người dùng.
            _refreshTimer.Interval = 5000;
            _refreshTimer.Tick += (s, e) =>
            {
                if (!Visible || WindowState == FormWindowState.Minimized) return;
                if (_operationRunning) return;
                PollFlow();
            };
        }

        /// <summary>Làm mới BOM của dòng đang chọn trên luồng nền, không xoá lưới, không mất dòng đang chọn.</summary>
        private void RefreshFocusedBomSilently()
        {
            if (FocusedPlanLineId() > 0) LoadBomForFocusedRow(true, true);
        }

        private static bool CanMergeFlow(DataTable target, DataTable fresh)
        {
            const string key = "ProductionPlanLineId";
            if (target == null || fresh == null || target.Columns.Count != fresh.Columns.Count) return false;
            if (!target.Columns.Contains(key) || !fresh.Columns.Contains(key)) return false;
            for (int i = 0; i < target.Columns.Count; i++)
                if (target.Columns[i].ColumnName != fresh.Columns[i].ColumnName || target.Columns[i].DataType != fresh.Columns[i].DataType) return false;
            foreach (DataTable t in new[] { target, fresh })
            {
                var keys = new System.Collections.Generic.HashSet<long>();
                foreach (DataRow r in t.Rows)
                {
                    if (r[key] == DBNull.Value || !keys.Add(Convert.ToInt64(r[key]))) return false;
                }
            }
            return true;
        }

        /// <summary>Cập nhật từng ô thay đổi, thêm dòng mới, xoá dòng đã mất: giữ nguyên dòng chọn, cuộn, sắp xếp, độ rộng cột.</summary>
        private static void MergeFlowRows(DataTable target, DataTable fresh)
        {
            const string key = "ProductionPlanLineId";
            var existing = new System.Collections.Generic.Dictionary<long, DataRow>();
            foreach (DataRow r in target.Rows) existing[Convert.ToInt64(r[key])] = r;
            var seen = new System.Collections.Generic.HashSet<long>();
            foreach (DataRow src in fresh.Rows)
            {
                long id = Convert.ToInt64(src[key]);
                seen.Add(id);
                DataRow dst;
                if (existing.TryGetValue(id, out dst))
                {
                    for (int i = 0; i < target.Columns.Count; i++)
                    {
                        DataColumn col = target.Columns[i];
                        if (col.ReadOnly || !string.IsNullOrEmpty(col.Expression)) continue;
                        if (!Equals(dst[i], src[i])) dst[i] = src[i];
                    }
                }
                else target.ImportRow(src);
            }
            foreach (var pair in existing)
                if (!seen.Contains(pair.Key)) target.Rows.Remove(pair.Value);
            target.AcceptChanges();
        }

        private void ApplyFlowData(DataTable fresh)
        {
            long keepLine = FocusedPlanLineId();
            var taskView = _taskGrid.View;
            int keepTop = taskView.TopRowIndex;
            PrepareColumns(fresh);
            _suspendFocusEvents = true;
            try
            {
                if (_columnsReady && CanMergeFlow(_data, fresh))
                {
                    taskView.BeginDataUpdate();
                    try { MergeFlowRows(_data, fresh); }
                    finally { taskView.EndDataUpdate(); }
                }
                else
                {
                    _data = fresh;
                    taskView.BeginUpdate();
                    try
                    {
                        _taskGrid.Bind(_data);
                        // Chỉ cấu hình cột lần đầu: cấu hình lại mỗi lần sẽ xoá độ rộng cột người dùng đã chỉnh.
                        if (!_columnsReady || taskView.VisibleColumns.Count == 0) { ConfigureColumns(); _columnsReady = true; }
                        ApplyStageFilter();
                    }
                    finally { taskView.EndUpdate(); }
                }
            }
            finally { _suspendFocusEvents = false; }
            if (keepLine > 0 && FocusedPlanLineId() != keepLine) RestoreTaskFocus(keepLine, keepTop);
        }

        private long FocusedPlanLineId()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || !row.Table.Columns.Contains("ProductionPlanLineId") || row["ProductionPlanLineId"] == DBNull.Value) return 0;
            return Convert.ToInt64(row["ProductionPlanLineId"]);
        }

        private void RestoreTaskFocus(long lineId, int topRow)
        {
            if (lineId <= 0 || !_data.Columns.Contains("ProductionPlanLineId")) return;
            var view = _taskGrid.View;
            _suspendFocusEvents = true;
            try
            {
                for (int i = 0; i < view.DataRowCount; i++)
                {
                    var row = view.GetDataRow(i);
                    if (row != null && row["ProductionPlanLineId"] != DBNull.Value && Convert.ToInt64(row["ProductionPlanLineId"]) == lineId)
                    {
                        view.FocusedRowHandle = i;
                        if (topRow >= 0 && topRow < view.RowCount) view.TopRowIndex = topRow;
                        break;
                    }
                }
            }
            finally { _suspendFocusEvents = false; }
        }

        private static string Signature(DataTable table)
        {
            if (table == null) return string.Empty;
            var sb = new System.Text.StringBuilder(Math.Max(256, table.Rows.Count * 64));
            foreach (DataColumn c in table.Columns) sb.Append(c.ColumnName).Append('|');
            foreach (DataRow r in table.Rows)
            {
                foreach (object v in r.ItemArray) sb.Append(Convert.ToString(v, System.Globalization.CultureInfo.InvariantCulture)).Append('\u001f');
                sb.Append('\u001e');
            }
            using (var sha = System.Security.Cryptography.SHA1.Create())
                return Convert.ToBase64String(sha.ComputeHash(System.Text.Encoding.UTF8.GetBytes(sb.ToString())));
        }

        private void LoadFlow()
        {
            StartLoad(true);
        }

        private void PollFlow()
        {
            StartLoad(false);
        }

        /// <summary>Hiển thị phạm vi bộ phận hiệu lực của tài khoản tại Site đang chọn (chỉ đọc từ phiên đăng nhập, không gọi SQL).</summary>
        private void RefreshScopeLabel()
        {
            _scopeSite = _filters.SiteCode ?? string.Empty;
            try
            {
                _scopeSummary = _service.GetScopeSummary(_scopeSite);
            }
            catch (Exception)
            {
                _scopeSummary = null;
            }
            if (_scopeSummary == null || !_scopeSummary.HasScope)
            {
                _scopeLabel.Text = "Phạm vi: chưa được cấp";
                _scopeLabel.ToolTip = "Tài khoản chưa được cấp phạm vi bộ phận cho chức năng MES.PRODUCTION_FLOW tại Site này.";
                return;
            }
            if (_scopeSummary.SiteWide)
            {
                _scopeLabel.Text = "Quyền: Toàn Site " + _scopeSite + " · Lọc: " + SelectedDepartmentCodeOrAll() + " / " + SelectedLineCodeOrAll();
                _scopeLabel.ToolTip = "Quyền bao trùm mọi bộ phận của Site. Lưới và KPI theo Bộ phận / Line đã chọn.";
                return;
            }
            string list = string.Join(", ", _scopeSummary.Departments);
            _scopeLabel.Text = "Quyền: " + list + " · Lọc: " + SelectedDepartmentCodeOrAll() + " / " + SelectedLineCodeOrAll();
            _scopeLabel.ToolTip = "Bộ phận được cấp tại Site " + _scopeSite + ": " + list +
                ". Các dòng bộ phận liên quan hiển thị ở chế độ chỉ xem; KPI theo Bộ phận / Line đã chọn.";
        }

        private string SelectedDepartmentCodeOrAll() { return SelectedDepartmentCode() ?? "Tất cả bộ phận được phép"; }
        private string SelectedLineCodeOrAll() { return SelectedLineCode() ?? "Tất cả line"; }

        /// <summary>
        /// Tài khoản bị giới hạn theo bộ phận: lần tải dữ liệu đầu tiên bật sẵn "Chỉ việc của tôi".
        /// Tài khoản toàn Site (giám sát) và chế độ chọn dòng FIRM vẫn xem đầy đủ. Chỉ áp dụng một lần để không ghi đè lựa chọn của người dùng.
        /// </summary>
        private void ApplyDefaultMineFilter()
        {
            if (_mineDefaultApplied) return;
            _mineDefaultApplied = true;
            if (_selectionMode || _scopeSummary == null || _scopeSummary.SiteWide || _scopeSummary.Departments.Count == 0) return;
            if (_data == null || !_data.Columns.Contains("IsActionable")) return;
            _onlyMyTasks.Checked = true;
        }

        /// <summary>Thông báo chân trang nói rõ lý do khi lưới trống: ngoài khoảng ngày, hay bị bộ lọc "việc của tôi" ẩn hết.</summary>
        private void UpdateFlowStatusText()
        {
            if (string.IsNullOrEmpty(_lastDataSignature) || _data == null) return;
            int total = _data.Rows.Count;
            int shown = _taskGrid.View.DataRowCount;
            if (total == 0)
            {
                string range = (_filters.FromDate.HasValue ? _filters.FromDate.Value.ToString("dd/MM/yyyy") : "…") + " → " +
                    (_filters.ToDate.HasValue ? _filters.ToDate.Value.ToString("dd/MM/yyyy") : "…");
                _status.Text = "Không có dòng trong quyền Site " + _filters.SiteCode + ", Bộ phận " +
                    (SelectedDepartmentCode() ?? "Tất cả") + ", Line " + (SelectedLineCode() ?? "Tất cả") +
                    " và khoảng " + range + ". Kiểm tra ngày, scope quyền và mapping line/bộ phận rồi bấm Làm mới.";
                return;
            }
            if (shown == 0 && _onlyMyTasks.Checked)
            {
                _status.Text = "Có " + total.ToString("N0") + " dòng trong phạm vi nhưng chưa có việc nào cần bạn thao tác. Bỏ chọn \"Chỉ việc của tôi\" để xem tất cả.";
                return;
            }
            _status.Text = "Đang theo dõi " + total.ToString("N0") + " dòng kế hoạch trong phạm vi được cấp" +
                (_onlyMyTasks.Checked ? " (đang hiện " + shown.ToString("N0") + " việc của bạn)" : string.Empty) + ". Màn hình chỉ đọc.";
            var focused = _taskGrid.View.GetFocusedDataRow();
            if (focused != null && !string.Equals(Convert.ToString(focused["PlanStatus"]), "FIRM", StringComparison.OrdinalIgnoreCase))
                _status.Text += " Dòng chưa FIRM: mở KẾ HOẠCH để kiểm tra/xác nhận FIRM (cần quyền MES.PLAN_UPLOAD/APPROVE); sau đó làm mới để sinh Demand trước khi cấp linh kiện.";
        }

        private void StartLoad(bool force)
        {
            if (_worker.IsBusy) return;
            if (string.IsNullOrWhiteSpace(_filters.SiteCode))
            {
                _refreshTimer.Stop();
                _status.Text = "Không tìm thấy Site trong phạm vi được cấp cho tài khoản.";
                return;
            }
            if (force || !string.Equals(_scopeSite, _filters.SiteCode, StringComparison.OrdinalIgnoreCase))
                RefreshScopeLabel();
            // Tự làm mới (poll) chạy ngầm: không khoá bộ lọc, không đổi dòng trạng thái -> không nháy giao diện khi đang thao tác.
            _filters.SetBusy(true);
            _departmentFilter.Enabled = false;
            _lineFilter.Enabled = false;
            if (force)
            {
                _status.Text = "Đang đồng bộ trạng thái kế hoạch, linh kiện, lệnh và sản xuất...";
                _status.Appearance.Options.UseForeColor = false;
            }
            _worker.RunWorkerAsync(new LoadArgs
            {
                Site = _filters.SiteCode,
                From = _filters.FromDate,
                To = _filters.ToDate,
                Department = SelectedDepartmentCode(),
                Line = SelectedLineCode(),
                Force = force,
                KnownSignature = _lastDataSignature
            });
        }

        private static string StageName(string stage)
        {
            switch (stage)
            {
                case "PLAN": return "01 Kế hoạch";
                case "COMPONENTS": return "02 Cấp linh kiện";
                case "ORDER": return "03 Lệnh sản xuất";
                case "PRODUCTION": return "04 Sản xuất thực tế";
                case "DONE": return "05 Hoàn thành";
                default: return stage;
            }
        }

        /// <summary>Thêm cột hiển thị dẫn xuất (chỉ để trình bày; không thay đổi dữ liệu nguồn).</summary>
        private void PrepareColumns(DataTable table)
        {
            ProductionFlowStageSummary.Normalize(table);
            foreach (var name in new[] { "FlowCode", "FlowName", "SiteText", "StageText", "MaterialText", "WarnText", "StatusText" })
                if (!table.Columns.Contains(name)) table.Columns.Add(name, typeof(string));
            if (!table.Columns.Contains("HasWarning")) table.Columns.Add("HasWarning", typeof(bool));
            // Mã sản phẩm của dòng kế hoạch (ProductPartNo): luôn có cột để lưới hiển thị, kể cả khi procedure cũ chưa trả về.
            if (!table.Columns.Contains("ProductPartNo")) table.Columns.Add("ProductPartNo", typeof(string));
            string site = _filters.SiteCode ?? string.Empty;
            foreach (DataRow row in table.Rows)
            {
                string stage = Convert.ToString(row["FlowStage"]);
                bool demandExists = !string.IsNullOrWhiteSpace(Convert.ToString(row["DemandStatus"]));
                decimal outstanding = SafeDecimal(row["OutstandingComponentQty"]);
                int paused = SafeInt(row["PausedOperationCount"]);
                string reason = Convert.ToString(row["WaitingReason"]);
                bool warn = paused > 0 || outstanding > 0m || !string.IsNullOrWhiteSpace(reason);
                row["FlowCode"] = Convert.ToString(row["PlanNo"]);
                row["FlowName"] = Convert.ToString(row["ProductDescription"]) +
                    (string.IsNullOrWhiteSpace(Convert.ToString(row["ProductionLineCode"])) ? string.Empty :
                        " - " + Convert.ToString(row["ProductionLineCode"]));
                row["SiteText"] = site;
                row["StageText"] = StageName(stage);
                row["MaterialText"] = !demandExists ? "Chưa có yêu cầu linh kiện" :
                    outstanding > 0m ? "Chưa cấp đủ linh kiện" : "Đã cấp đủ";
                row["HasWarning"] = warn;
                row["WarnText"] = !warn ? "—" :
                    !string.IsNullOrWhiteSpace(reason) ? reason :
                    paused > 0 ? "Công đoạn tạm dừng" : "Còn thiếu linh kiện";
                row["StatusText"] = stage == "DONE" ? "Đã hoàn thành" :
                    paused > 0 ? "Tạm dừng" :
                    stage == "PRODUCTION" ? "Đang chạy" :
                    stage == "ORDER" ? "Chờ sản xuất" :
                    stage == "COMPONENTS" ? "Chờ linh kiện" : "Chuẩn bị";
            }
        }

        private void ConfigureColumns()
        {
            var view = _taskGrid.View;
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in view.Columns) column.Visible = false;
            if (view.Columns["RowNo"] == null)
                view.Columns.AddField("RowNo").UnboundType = DevExpress.Data.UnboundColumnType.Integer;

            string[,] layout =
            {
                { "RowNo", "STT", "56" }, { "FlowCode", "Mã dòng chảy", "150" }, { "ProductPartNo", "Mã sản phẩm", "130" }, { "FlowName", "Tên dòng chảy / Tuyến", "230" },
                { "SiteText", "Site", "100" }, { "StageText", "Công đoạn", "150" }, { "MaterialText", "Trạng thái vật tư", "190" },
                { "OrderNo", "Lệnh sản xuất", "130" }, { "ProducedQty", "Số lượng OK", "100" }, { "NgQty", "Số lượng NG", "100" },
                { "ProductionDate", "Ngày bắt đầu", "110" }, { "PlannedEndDate", "Ngày hoàn thành", "120" },
                { "WarnText", "Cảnh báo / Điểm nghẽn", "230" }, { "StatusText", "Trạng thái", "120" }
            };
            for (int i = 0; i < layout.GetLength(0); i++)
            {
                var column = view.Columns[layout[i, 0]];
                if (column == null) continue;
                column.Caption = layout[i, 1];
                column.Width = int.Parse(layout[i, 2]);
                column.Visible = true;
                column.VisibleIndex = i;
            }
            foreach (var name in new[] { "ProducedQty", "NgQty" })
            {
                var q = view.Columns[name];
                if (q == null) continue;
                q.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                q.DisplayFormat.FormatString = "n0";
                if (q.Summary.Count == 0) q.Summary.Add(DevExpress.Data.SummaryItemType.Sum, name, "{0:n0}");
            }
            foreach (var name in new[] { "ProductionDate", "PlannedEndDate" })
            {
                var d = view.Columns[name];
                if (d == null) continue;
                d.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                d.DisplayFormat.FormatString = "dd/MM/yyyy";
            }
            if (view.Columns["DepartmentCode"] != null)
            {
                view.Columns["DepartmentCode"].Caption = "Bộ phận";
                view.Columns["DepartmentCode"].Visible = true;
                view.Columns["DepartmentCode"].VisibleIndex = 4;
                view.Columns["DepartmentCode"].GroupIndex = 0;
            }
            if (view.Columns["ProductionLineCode"] != null)
            {
                view.Columns["ProductionLineCode"].Caption = "Line sản xuất";
                view.Columns["ProductionLineCode"].Visible = true;
                view.Columns["ProductionLineCode"].VisibleIndex = 5;
                view.Columns["ProductionLineCode"].GroupIndex = 1;
            }
            view.OptionsView.ShowGroupPanel = true;
            view.GroupSummary.Clear();
            view.GroupSummary.Add(new DevExpress.XtraGrid.GridGroupSummaryItem
            {
                SummaryType = DevExpress.Data.SummaryItemType.Count, FieldName = "OrderNo", DisplayFormat = "Lệnh: {0:n0}"
            });
            view.GroupSummary.Add(new DevExpress.XtraGrid.GridGroupSummaryItem
            {
                SummaryType = DevExpress.Data.SummaryItemType.Sum, FieldName = "ProducedQty", DisplayFormat = "OK: {0:n0}"
            });
            view.GroupSummary.Add(new DevExpress.XtraGrid.GridGroupSummaryItem
            {
                SummaryType = DevExpress.Data.SummaryItemType.Sum, FieldName = "NgQty", DisplayFormat = "NG: {0:n0}"
            });
        }

        private void SetCaption(string field, string caption)
        {
            if (_taskGrid.View.Columns[field] != null) _taskGrid.View.Columns[field].Caption = caption;
        }

        private void UpdateKpis()
        {
            ProductionFlowStageSummary.Counts stages = ProductionFlowStageSummary.Count(_data);
            int planLate = 0, prodBlocked = 0;
            int orderNoOrder = 0, orderNoLot = 0;
            DateTime today = DateTime.Today;
            foreach (DataRow row in _data.Rows)
            {
                bool orderExists = row["ProductionOrderId"] != DBNull.Value;
                int lots = SafeInt(row["ProductionLotCount"]);
                int paused = SafeInt(row["PausedOperationCount"]);
                if (Convert.ToString(row["FlowStage"]) == "PLAN" && row["ProductionDate"] != DBNull.Value &&
                    Convert.ToDateTime(row["ProductionDate"]).Date < today) planLate++;
                if (Convert.ToString(row["FlowStage"]) == "PRODUCTION" && paused > 0) prodBlocked++;
                if (Convert.ToString(row["FlowStage"]) == "ORDER")
                {
                    if (orderExists && lots == 0) orderNoLot++;
                    else if (!orderExists) orderNoOrder++;
                }
            }
            var info = PCTP.Shared.MesControls.FvnCardBadgeKind.Info;
            var warn = PCTP.Shared.MesControls.FvnCardBadgeKind.Warning;
            var danger = PCTP.Shared.MesControls.FvnCardBadgeKind.Danger;
            var none = PCTP.Shared.MesControls.FvnCardBadgeKind.None;
            _stageStrip.SetCards(new System.Collections.Generic.List<PCTP.Shared.MesControls.FvnFlowStageCard>
            {
                new PCTP.Shared.MesControls.FvnFlowStageCard { Caption = "01  KẾ HOẠCH", Value = stages.Plan.ToString("N0"), Unit = "Lệnh",
                    Glyph = "☰", Accent = Color.FromArgb(46, 110, 190), SubText = stages.Plan + " Chờ FIRM / xác nhận",
                    BadgeText = planLate > 0 ? planLate + " Trễ hạn" : string.Empty, BadgeKind = danger },
                new PCTP.Shared.MesControls.FvnFlowStageCard { Caption = "02  CẤP LINH KIỆN", Value = stages.Components.ToString("N0"), Unit = "Lệnh",
                    Glyph = "▣", Accent = Color.FromArgb(0, 150, 160), SubText = "Cấp đủ: " + stages.ComponentsFull + " | Thiếu: " + stages.ComponentsShort + " | Chưa Demand: " + stages.ComponentsWithoutDemand,
                    BadgeText = stages.ComponentsShort > 0 ? stages.ComponentsShort + " Chưa cấp đủ linh kiện" : string.Empty, BadgeKind = warn },
                new PCTP.Shared.MesControls.FvnFlowStageCard { Caption = "03  LỆNH SẢN XUẤT", Value = stages.Order.ToString("N0"), Unit = "Lệnh",
                    Glyph = "✎", Accent = Color.FromArgb(92, 84, 200), SubText = orderNoOrder + " Chờ tạo lệnh | " + orderNoLot + " Chờ tạo LOT",
                    BadgeText = string.Empty, BadgeKind = none },
                new PCTP.Shared.MesControls.FvnFlowStageCard { Caption = "04  SẢN XUẤT THỰC TẾ", Value = stages.Production.ToString("N0"), Unit = "Lệnh",
                    Glyph = "▤", Accent = Color.FromArgb(232, 130, 20), SubText = "Đang chạy",
                    BadgeText = prodBlocked > 0 ? prodBlocked + " Tắc nghẽn / Dừng" : string.Empty, BadgeKind = warn },
                new PCTP.Shared.MesControls.FvnFlowStageCard { Caption = "05  HOÀN THÀNH", Value = stages.Done.ToString("N0"), Unit = "Lệnh",
                    Glyph = "✔", Accent = Color.FromArgb(34, 160, 84), SubText = "Đã hoàn thành",
                    BadgeText = string.Empty, BadgeKind = info }
            });
        }

        private void ApplyStageFilter()
        {
            string[] keys = { "PLAN", "COMPONENTS", "ORDER", "PRODUCTION", "DONE" };
            int selected = _stageStrip.SelectedIndex;
            string filter = _onlyMyTasks.Checked ? "[IsActionable] = true" : string.Empty;
            if (_data.Columns.Contains("StatusText") && _data.Columns.Contains("HasWarning"))
            {
                string mode = _filterMode == "ACTIVE" ? "([StatusText] <> 'Đã hoàn thành' OR [HasWarning] = True)" :
                    _filterMode == "WARNING" ? "[HasWarning] = True" :
                    _filterMode == "DONE" ? "[StatusText] = 'Đã hoàn thành'" : string.Empty;
                if (mode.Length > 0) filter = (filter.Length > 0 ? filter + " AND " : string.Empty) + mode;
            }
            if (selected >= 0 && selected < keys.Length)
                filter = (filter.Length > 0 ? filter + " AND " : string.Empty) + "[FlowStage] = '" + keys[selected] + "'";
            _taskGrid.View.ActiveFilterString = filter;
            UpdateFilterChip();
        }

        private void View_CustomUnboundColumnData(object sender, DevExpress.XtraGrid.Views.Base.CustomColumnDataEventArgs e)
        {
            if (e.Column.FieldName == "RowNo" && e.IsGetData) e.Value = e.ListSourceRowIndex + 1;
        }

        private void View_RowCellStyle(object sender, RowCellStyleEventArgs e)
        {
            var row = _taskGrid.View.GetDataRow(e.RowHandle);
            if (row != null && row.Table.Columns.Contains("HasWarning") && !(row["HasWarning"] is DBNull) &&
                Convert.ToBoolean(row["HasWarning"]) && e.RowHandle != _taskGrid.View.FocusedRowHandle)
            {
                e.Appearance.BackColor = Color.FromArgb(255, 243, 214);
                e.Appearance.Options.UseBackColor = true;
            }
            if (row == null || !row.Table.Columns.Contains("TaskCode")) return;
            if (e.Column.FieldName == "TaskLabel" &&
                row["TaskCode"] != DBNull.Value &&
                (ProductionFlowTaskCode)row["TaskCode"] != ProductionFlowTaskCode.None)
                e.Appearance.Font = new Font(e.Appearance.Font, FontStyle.Bold);
        }

        private void ShowSelectedDetails()
        {
            LoadBomForFocusedRow();
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null)
            {
                _progressSummary.SetProgress(0, 0);
                _scopeBadge.SetRelated(false);
                _holdAlert.SetDependency(string.Empty, string.Empty, false);
                _flowStepper.SetStates(
                    PCTP.Shared.MesControls.FvnFlowStepState.Pending,
                    PCTP.Shared.MesControls.FvnFlowStepState.Pending,
                    PCTP.Shared.MesControls.FvnFlowStepState.Pending,
                    PCTP.Shared.MesControls.FvnFlowStepState.Pending,
                    PCTP.Shared.MesControls.FvnFlowStepState.Pending);
                _flowStepper.SetDetails(null, null, null, null, null);
                _holdList.Bind(new DataTable());
                return;
            }
            decimal required = SafeDecimal(row["RequiredComponentQty"]);
            decimal issued = SafeDecimal(row["IssuedComponentQty"]);
            int componentPercent = required <= 0 ? 0 : (int)Math.Min(100m, Math.Max(0m, issued / required * 100m));
            int operationCount = SafeInt(row["OperationCount"]);
            int completedOperations = SafeInt(row["CompletedOperationCount"]);
            int operationPercent = operationCount <= 0 ? 0 :
                (int)Math.Min(100m, Math.Max(0m, completedOperations * 100m / operationCount));
            _progressSummary.SetProgress(componentPercent, operationPercent);
            bool isRelated = Convert.ToBoolean(row["IsRelatedDepartment"]);
            _scopeBadge.SetRelated(isRelated);
            _holdAlert.SetDependency(Convert.ToString(row["WaitingAt"]), Convert.ToString(row["WaitingReason"]), isRelated);
            UpdateFlowStepper(row, isRelated);
            _holdList.Bind(BuildHoldRows(row, isRelated));
            string related = isRelated ? "BỘ PHẬN LIÊN QUAN (chỉ xem)" : "BỘ PHẬN TRONG PHẠM VI";
            _details.Text =
                related + Environment.NewLine +
                "Kế hoạch: " + Convert.ToString(row["PlanNo"]) + Environment.NewLine +
                "Sản phẩm: " + Convert.ToString(row["ProductPartNo"]) + " - " + Convert.ToString(row["ProductDescription"]) + Environment.NewLine +
                "Bộ phận / chuyền: " + Convert.ToString(row["DepartmentCode"]) + " / " + Convert.ToString(row["ProductionLineCode"]) + Environment.NewLine +
                "Kế hoạch: " + Convert.ToString(row["PlanStatus"]) + " | SL: " + Convert.ToString(row["PlannedQty"]) + Environment.NewLine +
                "Linh kiện: " + Convert.ToString(row["DemandStatus"]) + " | Mã linh kiện: " + Convert.ToString(row["ComponentCount"]) + Environment.NewLine +
                "Linh kiện còn thiếu: " + Convert.ToString(row["OutstandingComponentQty"]) + Environment.NewLine +
                "Lệnh: " + Convert.ToString(row["OrderNo"]) + " | " + Convert.ToString(row["OrderStatus"]) + Environment.NewLine +
                "LOT: " + Convert.ToString(row["ProductionLotCount"]) + " | SL đã SX: " + Convert.ToString(row["ProducedQty"]) + Environment.NewLine +
                "Công đoạn: " + Convert.ToString(row["CompletedOperationCount"]) + "/" + Convert.ToString(row["OperationCount"]) +
                    " | Tạm dừng: " + Convert.ToString(row["PausedOperationCount"]) + Environment.NewLine +
                "Việc thuộc quyền: " + Convert.ToString(row["TaskLabel"]) + " (" + Convert.ToString(row["AccessMode"]) + ")" + Environment.NewLine +
                "Đang chờ tại: " + Convert.ToString(row["WaitingAt"]) + Environment.NewLine +
                "Lý do: " + Convert.ToString(row["WaitingReason"]) + Environment.NewLine +
                "Cập nhật gần nhất: " + Convert.ToString(row["LastEventAtUtc"]) + " | " +
                Convert.ToString(row["LastEventAction"]) + " | " + Convert.ToString(row["LastEventActor"]);
        }

        private void UpdateFlowStepper(DataRow row, bool related)
        {
            var relatedState = PCTP.Shared.MesControls.FvnFlowStepState.Related;
            var pending = PCTP.Shared.MesControls.FvnFlowStepState.Pending;
            var complete = PCTP.Shared.MesControls.FvnFlowStepState.Complete;
            var active = PCTP.Shared.MesControls.FvnFlowStepState.Active;
            var hold = PCTP.Shared.MesControls.FvnFlowStepState.Hold;
            var blocked = PCTP.Shared.MesControls.FvnFlowStepState.Blocked;
            string stage = Convert.ToString(row["FlowStage"]);
            string planStatus = Convert.ToString(row["PlanStatus"]);
            bool demandExists = !string.IsNullOrWhiteSpace(Convert.ToString(row["DemandStatus"]));
            decimal outstanding = SafeDecimal(row["OutstandingComponentQty"]);
            int lots = SafeInt(row["ProductionLotCount"]);
            int operations = SafeInt(row["OperationCount"]);
            int completed = SafeInt(row["CompletedOperationCount"]);
            int paused = SafeInt(row["PausedOperationCount"]);
            bool orderExists = row["ProductionOrderId"] != DBNull.Value;
            var plan = planStatus == "FIRM" ? complete : stage == "PLAN" ? active : pending;
            var components = !demandExists ? (stage == "COMPONENTS" ? blocked : pending) :
                outstanding > 0m ? blocked : complete;
            var order = orderExists ? (lots > 0 ? complete : blocked) :
                (stage == "ORDER" ? blocked : pending);
            var production = paused > 0 ? hold :
                operations > 0 && completed >= operations ? complete :
                lots > 0 ? active : pending;
            var done = stage == "DONE" ? complete : pending;
            if (related)
            {
                if (plan != complete) plan = relatedState;
                if (components != complete) components = relatedState;
                if (order != complete) order = relatedState;
                if (production != complete) production = relatedState;
                if (done != complete) done = relatedState;
            }
            _flowStepper.SetStates(plan, components, order, production, done);
            decimal requiredQty = SafeDecimal(row["RequiredComponentQty"]);
            decimal issuedQty = SafeDecimal(row["IssuedComponentQty"]);
            string suffix = related ? " (chỉ xem)" : string.Empty;
            _flowStepper.SetDetails(
                Convert.ToString(row["PlanNo"]) + " · " + planStatus,
                demandExists ? "Đã cấp " + issuedQty.ToString("#,##0.##") + "/" + requiredQty.ToString("#,##0.##") +
                    (outstanding > 0m ? Environment.NewLine + "Còn thiếu " + outstanding.ToString("#,##0.##") : string.Empty)
                    : "Chưa có yêu cầu linh kiện",
                orderExists ? Convert.ToString(row["OrderNo"]) + " · " + Convert.ToString(row["OrderStatus"]) +
                    Environment.NewLine + "LOT: " + lots : "Chưa tạo lệnh",
                operations > 0 ? completed + "/" + operations + " công đoạn" +
                    (paused > 0 ? Environment.NewLine + "Tạm dừng: " + paused : string.Empty) : "Chưa có công đoạn",
                "SL đã SX: " + SafeDecimal(row["ProducedQty"]).ToString("#,##0.##") + suffix);
        }

        private static DataTable BuildHoldRows(DataRow row, bool related)
        {
            var table = new DataTable("FlowHolds");
            table.Columns.Add("HoldType", typeof(string));
            table.Columns.Add("OwnerDepartment", typeof(string));
            table.Columns.Add("BlockedDepartment", typeof(string));
            table.Columns.Add("Reason", typeof(string));
            table.Columns.Add("HoldStatus", typeof(string));
            table.Columns.Add("IsRelated", typeof(string));
            string department = Convert.ToString(row["DepartmentCode"]);
            string blocked = related ? "Bộ phận của tôi" : "Dòng chảy kế tiếp";
            Action<string, string> add = (type, reason) =>
                table.Rows.Add(type, department, blocked, reason, "Đang chặn",
                    related ? "Chỉ xem" : "Trong phạm vi");
            if (Convert.ToString(row["PlanStatus"]) != "FIRM" &&
                Convert.ToString(row["FlowStage"]) == "PLAN")
                add("PLAN_NOT_FIRM", "Kế hoạch chưa được xác nhận FIRM");
            if (string.IsNullOrWhiteSpace(Convert.ToString(row["DemandStatus"])))
                add("DEMAND_NOT_CREATED", "Chưa phát sinh yêu cầu linh kiện từ BOM");
            else if (SafeDecimal(row["OutstandingComponentQty"]) > 0m)
                add("COMPONENT_SHORTAGE", "Còn thiếu " + Convert.ToString(row["OutstandingComponentQty"]) + " linh kiện");
            if (row["ProductionOrderId"] == DBNull.Value)
                add("ORDER_NOT_CREATED", "Chưa tạo lệnh sản xuất");
            if (SafeInt(row["PausedOperationCount"]) > 0)
                add("OPERATION_PAUSED", "Có " + Convert.ToString(row["PausedOperationCount"]) + " công đoạn đang tạm dừng");
            if (SafeInt(row["OperationCount"]) > SafeInt(row["CompletedOperationCount"]))
                add("OPERATION_REMAINING", "Còn công đoạn chưa hoàn thành");
            return table;
        }

        private void UpdateSelectionButton()
        {
            if (!_selectionMode) return;
            var row = _taskGrid.View.GetFocusedDataRow();
            _selectFirmPlan.Enabled = row != null &&
                !Convert.ToBoolean(row["IsRelatedDepartment"]) &&
                string.Equals(Convert.ToString(row["PlanStatus"]), "FIRM", StringComparison.OrdinalIgnoreCase) &&
                row["ProductionOrderId"] == DBNull.Value;
        }

        private void SelectCurrentFirmPlan()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || Convert.ToBoolean(row["IsRelatedDepartment"]) ||
                !string.Equals(Convert.ToString(row["PlanStatus"]), "FIRM", StringComparison.OrdinalIgnoreCase) ||
                row["ProductionOrderId"] != DBNull.Value)
            {
                XtraMessageBox.Show(this,
                    "Chỉ được chọn dòng FIRM thuộc bộ phận của bạn, chưa tạo lệnh sản xuất.",
                    "Chọn kế hoạch", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            SelectedPlanLineId = Convert.ToInt64(row["ProductionPlanLineId"]);
            DialogResult = DialogResult.OK;
            Close();
        }

        private void UpdateNavigationButtons()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            bool hasRow = row != null;
            if (!_selectionMode)
            {
                _openTimeline.Enabled = hasRow && UserSession.Current.HasPermission("MES.PRODUCTION_FLOW", "VIEW");
                _selectFirmPlan.Enabled = hasRow && !Convert.ToBoolean(row["IsRelatedDepartment"]) &&
                    UserSession.Current.HasPermission("MES.PRODUCTION_EXECUTION", "VIEW");
                _openTask.Enabled = hasRow && row["TaskCode"] != DBNull.Value &&
                    (ProductionFlowTaskCode)row["TaskCode"] != ProductionFlowTaskCode.None;
            }
        }

        /// <summary>
        /// Double-click: dòng từ chặng 03 trở đi (hoặc đã có lệnh) mở Điều hành sản xuất với đúng dòng đó.
        /// Lịch sử workflow chỉ mở khi người dùng chọn trong menu chuột phải.
        /// </summary>
        private void OpenExecutionFromDoubleClick()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || !_selectFirmPlan.Enabled) return;
            string stage = Convert.ToString(row["FlowStage"]);
            if (stage == "ORDER" || stage == "PRODUCTION" || stage == "DONE" || SafeLong(row["ProductionOrderId"]) > 0)
                OpenSelectedInExecution();
        }

        private void OpenSelectedInExecution()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || Convert.ToBoolean(row["IsRelatedDepartment"]))
            {
                XtraMessageBox.Show(this, "Chọn một dòng thuộc bộ phận của bạn để chuyển sang Điều hành sản xuất MES.",
                    "Chọn dòng FIRM", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            try
            {
                using (var form = new FormDieuHanhSanXuat())
                {
                    form.PreloadContext(SafeLong(row["ProductionPlanLineId"]), SafeLong(row["ProductionOrderId"]),
                        row.Table.Columns.Contains("LatestProductionLotId") ? SafeLong(row["LatestProductionLotId"]) : 0L,
                        _filters.SiteCode);
                    form.ShowDialog(this);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Điều hành sản xuất MES", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            LoadFlow();
        }

        private void OpenSelectedTimeline()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null) return;
            try
            {
                using (var timeline = new FormProductionWorkflowTimeline(MesWorkflowComposition.Create()))
                {
                    long planId = SafeLong(row["ProductionPlanId"]);
                    long orderId = SafeLong(row["ProductionOrderId"]);
                    long lotId = row.Table.Columns.Contains("LatestProductionLotId") ? SafeLong(row["LatestProductionLotId"]) : 0L;
                    if (lotId > 0) timeline.SetEntity("OPERATION", lotId);
                    else if (orderId > 0) timeline.SetEntity("ORDER", orderId);
                    else timeline.SetEntity("PLAN", planId);
                    timeline.ShowDialog(this);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Lịch sử workflow", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static long SafeLong(object value)
        {
            long result;
            return value != null && value != DBNull.Value && long.TryParse(Convert.ToString(value), out result) ? result : 0L;
        }

        private void OpenSelectedTask()
        {
            var row = _taskGrid.View.GetFocusedDataRow();
            if (row == null || Convert.ToBoolean(row["IsRelatedDepartment"])) return;
            var task = row["TaskCode"] == DBNull.Value
                ? ProductionFlowTaskCode.None : (ProductionFlowTaskCode)row["TaskCode"];
            switch (task)
            {
                case ProductionFlowTaskCode.ValidatePlan:
                case ProductionFlowTaskCode.FirmPlan: OpenPlan(); break;
                case ProductionFlowTaskCode.IssueComponents: OpenPart(); break;
                case ProductionFlowTaskCode.CreateOrder:
                case ProductionFlowTaskCode.ReleaseOrder:
                case ProductionFlowTaskCode.CreateLot:
                case ProductionFlowTaskCode.ResumeOrder:
                case ProductionFlowTaskCode.ResumeOperation:
                case ProductionFlowTaskCode.CompleteOrder:
                case ProductionFlowTaskCode.CloseOrder:
                case ProductionFlowTaskCode.ExecuteOperation: OpenSelectedInExecution(); break;
            }
        }

        private void OpenPlan()
        {
            using (var form = new FormProductionPlanWorkflow()) form.ShowDialog(this);
            LoadFlow();
        }
        private void OpenPart()
        {
            using (var form = new FormYeuCauVaXuatLinhKien()) form.ShowDialog(this);
            LoadFlow();
        }
        private void OpenProduction()
        {
            using (var form = new FormDieuHanhSanXuat()) form.ShowDialog(this);
            LoadFlow();
        }

        private static decimal SafeDecimal(object value)
        {
            if (value == null || value == DBNull.Value) return 0m;
            decimal result;
            return decimal.TryParse(Convert.ToString(value), out result) ? result : 0m;
        }

        private static int SafeInt(object value)
        {
            if (value == null || value == DBNull.Value) return 0;
            int result;
            return int.TryParse(Convert.ToString(value), out result) ? result : 0;
        }

        private static void ConfigureAction(SimpleButton button, string text, bool allowed)
        {
            button.Text = text;
            button.Width = 136;
            button.Height = 32;
            button.Enabled = allowed;
            button.ToolTip = allowed ? "Mở màn hình nghiệp vụ theo quyền hiện có." : "Bạn chỉ được theo dõi; không có quyền mở nghiệp vụ này.";
        }

        private sealed class LoadArgs
        {
            public string Site;
            public DateTime? From;
            public DateTime? To;
            public string Department;
            public string Line;
            public bool Force;
            public string KnownSignature;
        }

        private sealed class LoadResult
        {
            public long Version;
            public DataTable Data;
            public DataTable FilterOptions;
            public string Signature;
            public string Department;
            public string Line;
        }
    }
}
