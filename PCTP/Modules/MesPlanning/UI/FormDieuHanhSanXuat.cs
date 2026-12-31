using PCTP.Infrastructure.Security;
using PCTP.Security;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Drawing.Printing;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;
using DevExpress.Utils;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraPrinting.BarCode;
using DevExpress.XtraTab;
using DevExpress.XtraEditors.Mask;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Màn hình điều hành sản xuất MES. Luồng: chọn dòng kế hoạch FIRM → tạo lệnh → release → start → tạo LOT →
    /// ghi nhận công đoạn / tem / tiêu hao → complete → close.
    /// Form chỉ là lớp trình bày: nút được bật/tắt theo QUYỀN và theo TRẠNG THÁI workflow hiện tại để người dùng
    /// luôn thấy đúng bước tiếp theo; Service và SQL vẫn là nơi kiểm soát cuối cùng.
    /// </summary>
    public sealed class FormDieuHanhSanXuat : XtraForm
    {
        private enum StatusKind { Info, Success, Error }

        private sealed class Cmd
        {
            public EventHandler Handler;
            public SimpleButton Button;
            public bool Permitted;
            public string Caption;
        }

        private readonly IProductionExecutionService _service;
        private readonly IProductionWorkflowService _workflow;
        private IProductionFlowService _flow;

        // --- Tab "Lệnh và LOT"
        private readonly ButtonEdit _planLineId = new ButtonEdit();
        private readonly TextEdit _orderNo = new TextEdit();
        private readonly CheckEdit _manualOrderNo = new CheckEdit();
        private readonly TextEdit _orderId = new TextEdit();
        private readonly TextEdit _productText = new TextEdit();
        private readonly TextEdit _lotId = new TextEdit();
        private readonly DateEdit _productionDate = new DateEdit();
        private readonly TextEdit _goodQty = new TextEdit();
        private readonly TextEdit _ngQty = new TextEdit();
        private readonly ComboBoxEdit _lotPurpose = new ComboBoxEdit { Width = 180 };
        private readonly CheckEdit _finished = new CheckEdit();
        private readonly LabelControl _badge = new LabelControl();
        private readonly LabelControl _hint = new LabelControl();
        private readonly LabelControl[] _steps = new LabelControl[5];
        private readonly GridControl _work = new GridControl();
        private readonly GridView _workView = FvnGridLocalizer.Attach(new GridView());
        private readonly SimpleButton _refreshWork = new SimpleButton();
        // Form theo Site: mọi lệnh gọi service truyền Site tường minh và quyền kiểm theo đúng Site đó (AuthorizationGuard.DemandScope),
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly PCTP.Shared.MesControls.FvnSiteLookupEdit _siteLookup = new PCTP.Shared.MesControls.FvnSiteLookupEdit { SyncActiveSite = false };
        private readonly ComboBoxEdit _departmentFilter = new ComboBoxEdit { Width = 120 };
        private readonly ComboBoxEdit _lineFilter = new ComboBoxEdit { Width = 150 };
        private DataTable _filterOptions = new DataTable();
        private DataTable _workRows = new DataTable();
        private string _restoreDepartment;
        private string _restoreLine;
        private int _filterBindingDepth;
        private bool _siteLoaded;
        private string _preloadSiteCode;
        private long _preloadPlanLineId;
        private readonly List<Cmd> _orderCmds = new List<Cmd>();
        private Cmd _cmdSelectPlan, _cmdCreateOrder, _cmdRelease, _cmdCreateLot, _cmdStart,
            _cmdPause, _cmdResume, _cmdComplete, _cmdClose, _cmdCancel, _cmdHistory;

        // --- Tab "Sơ đồ quy trình" (MesProductionFlowMapControl)
        private readonly MesProductionFlowMapControl _flowMap = new MesProductionFlowMapControl();
        private readonly LabelControl _mapBadge = new LabelControl();
        private readonly LabelControl _mapHint = new LabelControl();
        private XtraTabControl _tabs;
        private XtraTabPage _tabFlow, _tabOrder, _tabOperation, _tabConsume;
        private readonly Panel _distributionHost = new Panel { Dock = DockStyle.Fill };
        private const int ConsumePanelHeight = 260;
        private OperationConsumptionPanel _consumePanel;
        private long _policyOrderId;
        private string _policyLotType;
        private TableLayoutPanel _operationRoot;
        private Cmd _cmdDistribution;
        private readonly LabelControl _distributionBlocked = new LabelControl();

        // --- Tab "Công đoạn"
        private readonly TextEdit _operationLotId = new TextEdit();
        private readonly TextEdit _operationNo = new TextEdit();
        private readonly TextEdit _routingStepId = new TextEdit();
        private readonly TextEdit _inputQty = new TextEdit();
        private readonly TextEdit _opGoodQty = new TextEdit();
        private readonly TextEdit _opNgQty = new TextEdit();
        private readonly LookUpEdit _storeSlot = new LookUpEdit();
        private Cmd _cmdCompleteOp;
        private readonly LabelControl _completeBlocked = new LabelControl();
        private readonly LabelControl _stepInfo = new LabelControl();
        private string _qtyStepKey = string.Empty;
        private long _storeSlotLotId = -1;
        private readonly GridControl _routingSteps = new GridControl();
        private readonly GridView _routingView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _labels = new GridControl();
        private readonly GridView _labelView = FvnGridLocalizer.Attach(new GridView());
        private readonly TextEdit _labelQty = new TextEdit();
        private readonly TextEdit _labelScan = new TextEdit();
        private readonly TextEdit _labelVoidReason = new TextEdit();
        private readonly LabelControl _opBadge = new LabelControl();
        private readonly LabelControl _labelStrip = new LabelControl();
        private readonly LabelControl _printBlocked = new LabelControl();
        private Cmd _cmdPrintLabels;
        private string _labelKey = string.Empty;
        private string _labelReadError;
        /// <summary>Nút đang tắt không nhận chuột nên phải hiện tooltip từ panel cha.</summary>
        private readonly System.Windows.Forms.ToolTip _blockedTip = new System.Windows.Forms.ToolTip();
        private bool _blockedTipShown;
        private string _appliedLabelCode;
        private bool _labelsFromDb;
        private readonly List<Cmd> _opCmds = new List<Cmd>();
        private Cmd _opPrepare, _opReady, _opStart, _opPause, _opResume;

        // --- Tab "Tiêu hao thùng linh kiện"
        private readonly TextEdit _materialLineId = new TextEdit();
        private readonly TextEdit _materialVirtualInfo = new TextEdit();
        private readonly TextEdit _consumeProductionLotId = new TextEdit();
        private readonly TextEdit _componentLotId = new TextEdit();
        private readonly TextEdit _consumeSlot = new TextEdit();
        private readonly TextEdit _consumeQty = new TextEdit();
        private string _consumeIdempotencyKey = Guid.NewGuid().ToString("N");
        private readonly GridControl _materials = new GridControl();
        private readonly GridView _materialView = FvnGridLocalizer.Attach(new GridView());

        // --- Chung
        private readonly PCTP.Shared.MesControls.FvnConsoleStatusBarControl _statusBar = new PCTP.Shared.MesControls.FvnConsoleStatusBarControl();
        private readonly PCTP.Shared.MesControls.FvnConsoleHeaderControl _header = new PCTP.Shared.MesControls.FvnConsoleHeaderControl();
        private readonly SimpleButton _recordOutput = new SimpleButton();
        // Dòng hướng dẫn trong panel Active Context: nói rõ đang ở bước nào và ô nào cần điền (ô khác bị khoá).
        private readonly LabelControl _contextGuide = new LabelControl();
        private readonly SimpleButton _contextRefresh = new SimpleButton();
        private DataTable _printRows;
        private int _printIndex;
        private int _orderStatus = -1;
        private int _operationStatus = -1;
        private bool _syncing;
        // Ngữ cảnh chung của 4 tab; chỉ SetContext được ghi.
        private string _contextLineId = string.Empty, _contextOrderId = string.Empty, _contextLotId = string.Empty;
        private bool _reloadPending;
        private bool _loadingWork;

        // Panel "THÔNG TIN ĐIỀU HÀNH & GHI NHẬN SẢN LƯỢNG": dòng hướng dẫn 30 + 3 hàng x 36 + padding lưới 6 + tiêu đề group
        // (font 10.5 đậm) ~ 32 + lề group 8 + viền / đệm ~ 12 = ~ 196; 206 chừa dư cho DPI / font lớn.
        // 132 trước đây làm cắt hàng "Loại LOT" và các nút.
        private const int ContextPanelHeight = 206;
        private const int FlowMapMinHeight = 300;

        private IComponentNgReturnService _ngService;
        private ComponentNgBadge _ngBadge = new ComponentNgBadge();
        private string _ngBadgeKey = string.Empty;
        // Số đếm việc cần làm trên từng node, tính lại mỗi khi danh sách lệnh được nạp (rỗng = chưa có dữ liệu).
        private IDictionary<string, ComponentFlowBadge> _taskBadges = new Dictionary<string, ComponentFlowBadge>();
        private IComponentNgReturnService NgService { get { return _ngService ?? (_ngService = new ComponentNgReturnService()); } }
        private static readonly Color Green = Color.FromArgb(34, 139, 84);
        private static readonly Color Red = Color.FromArgb(192, 57, 43);
        private static readonly Color Blue = Color.FromArgb(0, 102, 204);
        private static readonly Color Orange = Color.FromArgb(214, 122, 0);
        private static readonly Color Gray = Color.FromArgb(120, 120, 120);

        public FormDieuHanhSanXuat()
            : this(new ProductionExecutionService(new ProductionExecutionRepository()), MesWorkflowComposition.Create(), null)
        {
        }

        public FormDieuHanhSanXuat(IProductionExecutionService service)
            : this(service, MesWorkflowComposition.Create(), null)
        {
        }

        public FormDieuHanhSanXuat(IProductionExecutionService service, IProductionWorkflowService workflow)
            : this(service, workflow, null)
        {
        }

        public FormDieuHanhSanXuat(IProductionExecutionService service, IProductionWorkflowService workflow,
            IProductionFlowService flow)
        {
            AuthorizationGuard.Demand("MES.PRODUCTION_EXECUTION", "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _workflow = workflow ?? throw new ArgumentNullException(nameof(workflow));
            _flow = flow;
            Text = "Điều hành sản xuất MES - Interactive Execution Console";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1380, 900);
            MinimumSize = new Size(1100, 760);
            KeyPreview = true;
            Font = new Font("Segoe UI", 9.5F);
            BuildUi();
            ApplyOrderState();
            ApplyOperationState();
            Load += (s, e) => LoadWorklist();
            KeyDown += (s, e) => { if (e.KeyCode == Keys.F5) { LoadWorklist(); e.Handled = true; } };
        }

        // =====================================================================================================
        //  BUILD UI
        // =====================================================================================================

        private void BuildUi()
        {
            var tabs = new XtraTabControl { Dock = DockStyle.Fill };
            _tabs = tabs;
            _tabFlow = BuildFlowTab();
            _tabOrder = BuildOrderTab();
            _tabConsume = BuildConsumeTab();
            tabs.TabPages.Add(_tabFlow);
            tabs.TabPages.Add(_tabOrder);
            _tabOperation = BuildOperationTab();
            tabs.TabPages.Add(_tabOperation);
            tabs.TabPages.Add(_tabConsume);
            tabs.SelectedPageChanged += (s, e) => SyncSelectedTab();

            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 1, Padding = new Padding(10, 10, 10, 4) };
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            _statusBar.UserName = UserSession.Current.DisplayName ?? UserSession.Current.UserName;
            SetStatus("Bắt đầu bằng CHỌN KẾ HOẠCH FIRM, hoặc chọn một dòng trong danh sách bên dưới. " +
                "Lệnh/LOT/công đoạn/tiêu hao đều ghi vào MES; DIRECT không tạo tồn WIP, VIA_WIP dùng ledger chung.",
                StatusKind.Info);

            root.Controls.Add(tabs, 0, 0);
            Controls.Add(root);
            Controls.Add(_statusBar);
        }

        // ---------------------------------------------------------------- Tab 0: Sơ đồ quy trình
        private XtraTabPage BuildFlowTab()
        {
            var page = new XtraTabPage { Text = "BẢNG ĐIỀU HÀNH RUNTIME (Live Flow Console)" };
            // Cửa sổ thấp: cuộn dọc thay vì cắt panel thông tin điều hành ở dưới (sơ đồ + panel cần tối thiểu ~ 64 + 36 + 300 + 176 + lề).
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 4, Padding = new Padding(8),
                AutoScroll = true, AutoScrollMinSize = new Size(0, 64 + 36 + FlowMapMinHeight + ContextPanelHeight + 16)
            };
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 190));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 64));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, ContextPanelHeight));

            _header.Dock = DockStyle.Fill;
            _header.Title = "QUY TRÌNH & LUỒNG DỮ LIỆU ĐIỀU HÀNH SẢN XUẤT MES (LIVE WORKFLOW)";
            _header.Subtitle = "Sơ đồ luồng runtime sequence trực quan — Hướng dẫn thao tác lệnh tiếp theo | Trạng thái: Kết nối trực tiếp";
            _header.RuntimeText = "RUNTIME READY | Chưa chọn lệnh | " + DateTime.Now.ToString("dd/MM/yyyy HH:mm");

            _mapHint.Dock = DockStyle.Fill;
            _mapHint.AutoSizeMode = LabelAutoSizeMode.None;
            _mapHint.Margin = new Padding(0, 0, 6, 6);
            _mapHint.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _mapHint.Appearance.BackColor = Color.FromArgb(232, 241, 252);
            _mapHint.Appearance.ForeColor = Color.FromArgb(20, 70, 130);
            _mapHint.Appearance.Options.UseBackColor = true;
            _mapHint.Appearance.Options.UseForeColor = true;
            _mapHint.Padding = new Padding(10, 0, 0, 0);

            _mapBadge.Dock = DockStyle.Fill;
            _mapBadge.AutoSizeMode = LabelAutoSizeMode.None;
            _mapBadge.Margin = new Padding(0, 0, 0, 6);
            _mapBadge.Appearance.TextOptions.HAlignment = HorzAlignment.Center;
            _mapBadge.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _mapBadge.Appearance.Font = new Font(Font, FontStyle.Bold);

            _flowMap.Dock = DockStyle.Fill;
            _flowMap.NodeClicked += FlowNodeClicked;
            _lotId.TextChanged += (s, e) => ApplyOrderState();

            root.Controls.Add(_header, 0, 0);
            root.SetColumnSpan(_header, 2);
            root.Controls.Add(_mapHint, 0, 1);
            root.Controls.Add(_mapBadge, 1, 1);
            root.Controls.Add(_flowMap, 0, 2);
            root.SetColumnSpan(_flowMap, 2);
            var context = BuildContextPanel();
            root.Controls.Add(context, 0, 3);
            root.SetColumnSpan(context, 2);
            page.Controls.Add(root);
            return page;
        }

        /// <summary>
        /// Khối "Thông tin điều hành &amp; ghi nhận sản lượng (Active Context)" dưới sơ đồ: đúng các ô nhập cũ của tab lệnh
        /// (cùng control, cùng nghiệp vụ), GHI SẢN LƯỢNG = TẠO LOT SẢN XUẤT, LÀM MỚI = tải lại danh sách (F5).
        /// </summary>
        private Control BuildContextPanel()
        {
            _planLineId.Properties.Buttons[0].Kind = ButtonPredefines.Search;
            _planLineId.Properties.NullValuePrompt = "Chọn dòng kế hoạch FIRM...";
            _planLineId.Properties.NullValuePromptShowForEmptyValue = true;
            _planLineId.ButtonClick += (s, e) => SelectPlanLineClick(s, e);
            // Không cho gõ tay ID: gõ một số bất kỳ trước đây không được kiểm tra và không báo gì.
            // Chỉ chọn qua kính lúp (hoặc nhấp đúp dòng trong tab LỆNH && DANH SÁCH FIRM).
            _planLineId.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _planLineId.DoubleClick += (s, e) => SelectPlanLineClick(s, e);
            _planLineId.ToolTip = "Bấm kính lúp để chọn dòng kế hoạch FIRM (không gõ tay).";
            _orderNo.Properties.NullValuePrompt = "Tự sinh khi tạo lệnh";
            _orderNo.Properties.ReadOnly = true;
            _orderNo.EditValueChanged += (s, e) => _orderNo.ErrorText = string.Empty;
            _orderNo.Properties.NullValuePromptShowForEmptyValue = true;
            ReadOnly(_orderId, "Tự điền sau khi tạo lệnh");
            ReadOnly(_lotId, "Tự điền sau khi tạo LOT");
            ReadOnly(_productText, "Mã sản phẩm của dòng kế hoạch đang chọn");


            _productionDate.Properties.DisplayFormat.FormatType = FormatType.DateTime;
            _productionDate.Properties.DisplayFormat.FormatString = "dd/MM/yyyy HH:mm";
            _productionDate.Properties.EditFormat.FormatType = FormatType.DateTime;
            _productionDate.Properties.EditFormat.FormatString = "dd/MM/yyyy HH:mm";
            _productionDate.Properties.Mask.EditMask = "dd/MM/yyyy HH:mm";
            _productionDate.Properties.Mask.UseMaskAsDisplayFormat = true;
            _productionDate.DateTime = DateTime.Now;
            Numeric(_goodQty, "Số lượng đạt (OK) của LOT");
            Numeric(_ngQty, "Số lượng lỗi (NG) - để 0 nếu không có");
            _goodQty.EditValueChanged += (s, e) => _goodQty.ErrorText = string.Empty;
            _ngQty.EditValueChanged += (s, e) => _ngQty.ErrorText = string.Empty;
            _productionDate.EditValueChanged += (s, e) => _productionDate.ErrorText = string.Empty;
            _lotPurpose.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _lotPurpose.Properties.Items.AddRange(new object[] { "1 - Bình thường", "2 - Hàng sửa", "3 - Hàng áp dụng đặc biệt" });
            _lotPurpose.SelectedIndex = 0;
            _lotPurpose.ToolTip = "1: LOT bình thường / đầu điểm thay đổi; 2: hàng sửa; 3: hàng áp dụng đặc biệt.";
            _finished.Text = "LOT thành phẩm (FG)";
            _finished.ToolTip = "Chọn nếu là LOT thành phẩm cuối (FG). Bỏ chọn = bán thành phẩm (WIP).";
            _finished.Dock = DockStyle.Fill;


            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 8, RowCount = 4, Padding = new Padding(8, 4, 8, 2) };
            for (int c = 0; c < 4; c++)
            {
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            }
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));

            Action<int, int, string, Control> put = (row, col, caption, editor) =>
            {
                grid.Controls.Add(new LabelControl { Text = caption, Anchor = AnchorStyles.Left, Margin = new Padding(0, 0, 8, 0) }, col * 2, row);
                editor.Dock = DockStyle.None;
                editor.Anchor = AnchorStyles.Left | AnchorStyles.Right;
                editor.Margin = new Padding(0, 3, 14, 3);
                grid.Controls.Add(editor, col * 2 + 1, row);
            };
            // Hàng 0: hướng dẫn bước hiện tại. Số ①②③ = thứ tự điền; ô "(tự điền)" chỉ để xem.
            _contextGuide.AutoSizeMode = LabelAutoSizeMode.None;
            _contextGuide.Dock = DockStyle.Fill;
            _contextGuide.Padding = new Padding(8, 0, 8, 0);
            _contextGuide.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _contextGuide.Appearance.TextOptions.WordWrap = WordWrap.Wrap;
            grid.Controls.Add(_contextGuide, 0, 0);
            grid.SetColumnSpan(_contextGuide, 8);

            put(1, 0, "① Dòng kế hoạch FIRM", _planLineId);
            put(1, 1, "② Số lệnh SX (OrderNo)", _orderNo);
            put(1, 2, "ID lệnh MES (tự điền)", _orderId);
            put(1, 3, "ID LOT MES (tự điền)", _lotId);
            put(2, 0, "Mã sản phẩm", _productText);
            put(2, 1, "③ Ngày/giờ sản xuất", _productionDate);
            put(3, 0, "③ Loại LOT", _lotPurpose);

            _recordOutput.Text = "TẠO LOT SẢN XUẤT";
            _recordOutput.Width = 180;
            _recordOutput.Height = 30;
            // Luôn bấm được: khi chưa đủ điều kiện, nút xám và bấm vào sẽ báo lý do (trước đây nút tắt nhưng vẫn tô xanh, bấm không có phản hồi).
            _recordOutput.Appearance.BackColor = Color.FromArgb(24, 98, 200);
            _recordOutput.Appearance.ForeColor = Color.White;
            _recordOutput.Appearance.Options.UseBackColor = true;
            _recordOutput.Appearance.Options.UseForeColor = true;
            _recordOutput.ToolTip = "Ghi nhận sản lượng OK/NG và tạo LOT sản xuất cho lệnh (cùng lệnh TẠO LOT SẢN XUẤT).";
            _recordOutput.Click += (s, e) => RecordOutputClick();
            _contextRefresh.Text = "LÀM MỚI";
            _contextRefresh.Width = 110;
            _contextRefresh.Height = 30;
            _contextRefresh.Click += (s, e) => LoadWorklist();
            _finished.Dock = DockStyle.None;
            _finished.Width = 150;
            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, FlowDirection = FlowDirection.LeftToRight, Margin = new Padding(0) };
            actions.Controls.Add(_finished);
            actions.Controls.Add(_recordOutput);
            _manualOrderNo.Text = "Số lệnh thủ công (ngoại lệ)";
            _manualOrderNo.Width = 210;
            _manualOrderNo.Visible = Can("APPROVE");
            actions.Controls.Add(_manualOrderNo);
            actions.Controls.Add(_contextRefresh);
            grid.Controls.Add(actions, 2, 3);
            grid.SetColumnSpan(actions, 6);

            return Group("THÔNG TIN ĐIỀU HÀNH && TẠO LOT (ACTIVE CONTEXT)", grid);
        }

        /// <summary>Bấm ô trên sơ đồ = bấm đúng nút lệnh tương ứng (cùng quyền, cùng điều kiện trạng thái, cùng hộp xác nhận).</summary>
        private void FlowNodeClicked(object sender, FlowNodeEventArgs e)
        {
            // Cùng cách làm với sơ đồ linh kiện: bấm node luôn đi tới đúng nơi thao tác; node chưa đủ điều kiện
            // thì dẫn người dùng tới bước cần làm trước (chọn dòng ở danh sách) kèm lý do, không bỏ qua im lặng.
            switch (e.Key)
            {
                case "select": SelectFromFlow(); break;
                case "create":
                    if (CanRunNode(e, _cmdCreateOrder)) ClickCmd(_cmdCreateOrder);
                    break;
                case "release": if (CanRunNode(e, _cmdRelease)) ClickCmd(_cmdRelease); break;
                case "start": if (CanRunNode(e, _cmdStart)) ClickCmd(_cmdStart); break;
                case "pause": if (CanRunNode(e, _cmdPause)) ClickCmd(_cmdPause); break;
                case "resume": if (CanRunNode(e, _cmdResume)) ClickCmd(_cmdResume); break;
                case "complete": if (CanRunNode(e, _cmdComplete)) ClickCmd(_cmdComplete); break;
                case "close": if (CanRunNode(e, _cmdClose)) ClickCmd(_cmdClose); break;
                case "history": if (CanRunNode(e, _cmdHistory)) ClickCmd(_cmdHistory); break;
                case "output":
                case "ok":
                    // OK / NG chỉ ghi ở công đoạn, sau START và khi đã có LOT.
                    if (!HasActiveContext(e)) return;
                    if (!HasLot()) { ExplainBlocked("Chưa có LOT: START LỆNH, rồi TẠO LOT SẢN XUẤT trước khi ghi OK / NG."); break; }
                    if (_orderStatus != 20) { ExplainBlocked("Chỉ ghi OK / NG khi lệnh đang sản xuất (đã START)."); break; }
                    GoToFinalOutputStep();
                    break;
                case "lot":
                    if (CanRunNode(e, _cmdCreateLot)) ClickCmd(_cmdCreateLot);
                    break;
                case "consume":
                    if (!HasActiveContext(e)) return;
                    GoToFinalOutputStep();
                    _operationRoot.ScrollControlIntoView(_consumePanel.Parent);
                    break;
                case "ngreturn":
                    if (!CanRunNode(e, null)) return;
                    OpenComponentNgReturnClick(this, EventArgs.Empty);
                    break;
            }
        }

        /// <summary>Chưa chọn dòng kế hoạch / lệnh thì mọi bước sau đều chưa làm được: đưa người dùng tới danh sách để chọn.</summary>
        private bool HasActiveContext(FlowNodeEventArgs e)
        {
            long id;
            bool hasPlan = long.TryParse(_planLineId.Text.Trim(), out id) && id > 0;
            bool hasOrder = long.TryParse(_orderId.Text.Trim(), out id) && id > 0;
            if (hasPlan || hasOrder)
            {
                if (e.Enabled) return true;
                ExplainBlocked(e.Tooltip);
                return false;
            }
            GoToWorklist("Chưa chọn kế hoạch / lệnh. Chọn một dòng trong danh sách (nhấp đúp để quay lại sơ đồ), rồi bấm lại bước này.");
            return false;
        }

        private bool CanRunNode(FlowNodeEventArgs e, Cmd cmd)
        {
            if (!HasActiveContext(e)) return false;
            if (cmd == null || cmd.Button.Enabled) return true;
            ExplainBlocked(cmd.Button.ToolTip);
            return false;
        }

        /// <summary>Nói rõ vì sao bước này chưa làm được (hộp thông báo + thanh trạng thái), không chỉ tô xám nút.</summary>
        private void ExplainBlocked(string reason)
        {
            string text = string.IsNullOrWhiteSpace(reason) ? "Bước này chưa đủ điều kiện thao tác." : reason.Trim();
            SetStatus(text, StatusKind.Info);
            XtraMessageBox.Show(this, text, "Chưa thực hiện được", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }

        private void GoToWorklist(string message)
        {
            _tabs.SelectedTabPage = _tabOrder;
            _work.Focus();
            SetStatus(message, StatusKind.Info);
        }

        /// <summary>
        /// CHỌN KẾ HOẠCH FIRM: mở Control Tower (chỉ chọn được dòng đã đủ linh kiện, chưa có lệnh) khi có dòng như vậy;
        /// nếu không (badge "TẠO LỆNH" = 0) thì mở danh sách trong form để người dùng chọn dòng và xem còn thiếu gì.
        /// </summary>
        private void SelectFromFlow()
        {
            ComponentFlowBadge ready;
            bool noneReady = _taskBadges.TryGetValue("create", out ready) && ready.Count == 0;
            if (_cmdSelectPlan != null && _cmdSelectPlan.Button.Enabled && !noneReady) { ClickCmd(_cmdSelectPlan); return; }
            ComponentFlowBadge all;
            string total = _taskBadges.TryGetValue("select", out all) ? all.Count + " dòng FIRM chưa có lệnh, " : string.Empty;
            GoToWorklist(total + "chưa dòng nào đủ linh kiện để tạo lệnh. Chọn một dòng trong danh sách để xem, " +
                "cấp đủ linh kiện rồi quay lại (nhấp đúp dòng để về sơ đồ).");
        }

        private static void ClickCmd(Cmd cmd)
        {
            // Nút lệnh nằm ở tab khác: PerformClick() bị bỏ qua khi nút đang ẩn, nên gọi thẳng handler.
            if (cmd != null && cmd.Button.Enabled) cmd.Handler(cmd.Button, EventArgs.Empty);
        }

        private void MapNode(string key, Cmd cmd, bool done, bool current)
        {
            bool enabled = cmd != null && cmd.Button.Enabled;
            FlowNodeVisual visual = done ? FlowNodeVisual.Done : current ? FlowNodeVisual.Current
                : enabled ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled;
            _flowMap.SetNode(key, visual, enabled, TaskTip(key, cmd == null ? null : cmd.Button.ToolTip));
            // Node có hàng việc thì badge là số đếm (trạng thái của lệnh đang chọn vẫn thể hiện bằng màu node và nhãn).
            ComponentFlowBadge task;
            if (_taskBadges.TryGetValue(key, out task)) _flowMap.SetNodeAlert(key, task.Text, TaskBadgeColor(task));
            // Node còn lại giữ badge theo trạng thái thật: ✓ = bước đã xong, II = đang tạm dừng, ngoài ra biểu tượng "i".
            else if (done) _flowMap.SetNodeAlert(key, "\u2713", Green);
            else if (current) _flowMap.SetNodeAlert(key, "II", Orange);
            else _flowMap.SetNodeAlert(key, string.Empty, Blue);
        }

        private static Color TaskBadgeColor(ComponentFlowBadge badge)
        {
            if (badge.Count == 0) return Gray;
            if (badge.Level == ComponentFlowBadgeLevel.Alert) return Red;
            return badge.Level == ComponentFlowBadgeLevel.Warn ? Orange : Blue;
        }

        private string TaskTip(string key, string text)
        {
            ComponentFlowBadge task;
            if (!_taskBadges.TryGetValue(key, out task)) return text;
            return string.IsNullOrEmpty(text) ? task.Info : text + "\nHàng việc: " + task.Info;
        }

        private static Color NgBadgeColor(ComponentNgBadgeLevel level)
        {
            switch (level)
            {
                case ComponentNgBadgeLevel.Alert: return Red;
                case ComponentNgBadgeLevel.Warn: return Orange;
                default: return Blue;
            }
        }

        /// <summary>Tải số phiếu NG đang mở của dòng kế hoạch / lệnh ở luồng nền rồi cập nhật badge node NG. Không gọi từ ApplyOrderState để tránh vòng lặp.</summary>
        private void RefreshNgBadge()
        {
            long planLine, orderId;
            long.TryParse(_planLineId.Text.Trim(), out planLine);
            long.TryParse(_orderId.Text.Trim(), out orderId);
            bool allowed = UserSession.Current != null &&
                (UserSession.Current.HasPermission("MES.COMPONENT_NG_RECEIVE", "VIEW") ||
                 UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "VIEW"));
            string site = allowed && (planLine > 0 || orderId > 0) ? ResolveSite() : null;
            string key = site == null ? string.Empty : site + "|" + planLine + "|" + orderId;
            _ngBadgeKey = key;
            if (key.Length == 0)
            {
                _ngBadge = new ComponentNgBadge();
                ApplyOrderState();
                return;
            }
            long? plan = planLine > 0 ? (long?)planLine : null;
            long? order = orderId > 0 ? (long?)orderId : null;
            Task.Run(() =>
            {
                try { return Tuple.Create(NgService.ListByContext(site, plan, order, true), (Exception)null); }
                catch (Exception ex) { return Tuple.Create((DataTable)null, ex); }
            }).ContinueWith(task =>
            {
                if (IsDisposed || !IsHandleCreated) return;
                BeginInvoke((Action)(() =>
                {
                    if (!string.Equals(key, _ngBadgeKey, StringComparison.Ordinal)) return;   // đã chuyển sang dòng khác
                    if (task.Result.Item2 != null)
                        _ngBadge = new ComponentNgBadge { Level = ComponentNgBadgeLevel.Warn, Text = "?",
                            Tooltip = "Không tải được NG linh kiện: " + task.Result.Item2.GetBaseException().Message };
                    else
                    {
                        var states = new List<ComponentNgTicketState>();
                        foreach (DataRow r in task.Result.Item1.Rows)
                            states.Add(new ComponentNgTicketState
                            {
                                LineCount = r["LineCount"] == DBNull.Value ? 0 : Convert.ToInt32(r["LineCount"]),
                                PendingLineCount = r["PendingLineCount"] == DBNull.Value ? 0 : Convert.ToInt32(r["PendingLineCount"]),
                                ReplacementStatus = r["ReplacementStatus"] == DBNull.Value ? null : Convert.ToString(r["ReplacementStatus"])
                            });
                        _ngBadge = ComponentNgFlowBadge.Evaluate(states);
                    }
                    ApplyOrderState();
                }));
            });
        }

        /// <summary>Tự đóng yêu cầu giao bù đã dùng hết (best-effort; thiếu quyền hoặc chưa có migration 193 thì bỏ qua, không làm hỏng thao tác tiêu hao).</summary>
        private void TryAutoCloseReplacements()
        {
            try
            {
                string site = ResolveSite();
                if (!string.IsNullOrWhiteSpace(site)) NgService.AutoCloseDepletedReplacements(site);
            }
            catch (Exception) { }
        }

        private void UpdateFlowMap(bool hasPlan, bool hasOrder, int s)
        {
            long lot;
            bool hasLot = hasOrder && long.TryParse(_lotId.Text.Trim(), out lot) && lot > 0;
            bool live = hasOrder && s < 900;

            MapNode("select", _cmdSelectPlan, hasPlan || hasOrder, false);
            MapNode("create", _cmdCreateOrder, hasOrder, false);
            MapNode("release", _cmdRelease, live && s >= 10, false);
            MapNode("lot", _cmdCreateLot, hasLot, false);
            MapNode("output", _cmdCreateLot, false, false);
            if (hasLot && s == 20)
                _flowMap.SetNode("output", FlowNodeVisual.Ready, true,
                    TaskTip("output", "Mở tab Công đoạn sản xuất tại công đoạn cuối để ghi OK / NG và in tem thùng / palet."));
            bool canConsume = hasLot && (s == 10 || s == 20 || s == 30);
            _flowMap.SetNode("consume", canConsume ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, canConsume,
                TaskTip("consume", canConsume ? "Mở khung tiêu hao linh kiện tại công đoạn (tab Công đoạn sản xuất)." : "Cần có LOT sản xuất và lệnh đang hoạt động."));
            ComponentFlowBadge consumeTask;
            if (_taskBadges.TryGetValue("consume", out consumeTask))
                _flowMap.SetNodeAlert("consume", consumeTask.Text, TaskBadgeColor(consumeTask));
            else _flowMap.SetNodeAlert("consume", string.Empty, Blue);
            bool canHandleNg = hasOrder && UserSession.Current != null &&
                (UserSession.Current.HasPermission("MES.COMPONENT_NG_RECEIVE", "VIEW") ||
                 UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "VIEW"));
            string ngTip = canHandleNg ? "Mở hồ sơ NG linh kiện: cách ly PART, scrap genealogy và giao bù riêng." :
                "Cần lệnh sản xuất và quyền xem xử lý NG linh kiện.";
            if (canHandleNg && _ngBadge.Tooltip.Length > 0) ngTip += "\n" + _ngBadge.Tooltip;
            _flowMap.SetNode("ngreturn", canHandleNg ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, canHandleNg, ngTip);
            _flowMap.SetNodeAlert("ngreturn", canHandleNg ? _ngBadge.Text : string.Empty, NgBadgeColor(_ngBadge.Level));
            MapNode("start", _cmdStart, live && s >= 20, false);
            MapNode("pause", _cmdPause, false, s == 30);
            MapNode("resume", _cmdResume, false, false);
            MapNode("complete", _cmdComplete, live && s >= 40, false);
            MapNode("close", _cmdClose, s == 50, false);
            MapNode("history", _cmdHistory, false, false);
            _flowMap.ApplyOrderStatus(hasOrder ? s : -1, hasLot);

            _mapHint.Text = _hint.Text;
            StyleHint(_mapHint, _hint.Appearance.BackColor == HintWarnBack);
            string orderText = _orderNo.Text.Trim();
            _header.RuntimeText = (hasOrder ? "RUNTIME ACTIVE" : "RUNTIME READY") + " | " +
                (orderText.Length > 0 ? orderText : "Chưa chọn lệnh") + " | " + DateTime.Now.ToString("dd/MM/yyyy HH:mm");
            ApplyContextPanelState(hasPlan, hasOrder, s);
            StyleBadge(_mapBadge, _badge.Text, _badge.Appearance.BackColor);
        }

        // ---------------------------------------------------------------- Tab 1: Lệnh và LOT
        private XtraTabPage BuildOrderTab()
        {
            var page = new XtraTabPage { Text = "LỆNH && DANH SÁCH FIRM" };
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 4, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            // 1) Thanh lệnh
            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true, Margin = new Padding(0, 0, 0, 6) };
            bool canFlow = UserSession.Current.HasPermission("MES.PRODUCTION_FLOW", "VIEW");
            _cmdSelectPlan = NewCmd(_orderCmds, bar, "CHỌN KẾ HOẠCH FIRM", "images/find/find_16x16.png", SelectPlanLineClick, canFlow, null,
                "Mở Control Tower để chọn dòng kế hoạch đã FIRM, chưa có lệnh.");
            _cmdCreateOrder = NewCmd(_orderCmds, bar, "TẠO LỆNH TỪ KẾ HOẠCH", "images/actions/addfile_16x16.png", CreateOrderClick, Can("CREATE"), null,
                "Tạo lệnh sản xuất từ dòng kế hoạch đang chọn.");
            AddSeparator(bar);
            _cmdRelease = NewCmd(_orderCmds, bar, "RELEASE LỆNH", null, (s, e) => TransitionOrder(10, null), Can("APPROVE"), null,
                "Phát hành lệnh (Mới tạo → Đã phát hành).");
            _cmdCreateLot = NewCmd(_orderCmds, bar, "TẠO LOT SẢN XUẤT", null, CreateLotClick, Can("CREATE"), null,
                "Tạo LOT sản xuất theo số lượng dự kiến (sau START). OK/NG ghi ở công đoạn.");
            _cmdStart = NewCmd(_orderCmds, bar, "START LỆNH", null, (s, e) => TransitionOrder(20, null), Can("CONFIRM"), Color.FromArgb(214, 240, 222),
                "Bắt đầu sản xuất (Đã phát hành → Đang sản xuất).");
            _cmdPause = NewCmd(_orderCmds, bar, "PAUSE LỆNH", null, (s, e) => TransitionOrder(30, "Tạm dừng lệnh sản xuất?"), Can("CONFIRM"), Color.FromArgb(255, 236, 200),
                "Tạm dừng lệnh đang chạy.");
            _cmdResume = NewCmd(_orderCmds, bar, "RESUME LỆNH", null, (s, e) => TransitionOrder(20, null), Can("CONFIRM"), null,
                "Chạy tiếp lệnh đang tạm dừng.");
            _cmdComplete = NewCmd(_orderCmds, bar, "COMPLETE LỆNH", "images/actions/apply_16x16.png",
                (s, e) => TransitionOrder(40, "Hoàn thành lệnh? Hệ thống sẽ đối soát công đoạn và sản lượng. Thao tác không thể hoàn tác."),
                Can("APPROVE"), Color.FromArgb(214, 230, 250), "Hoàn thành lệnh khi các công đoạn và sản lượng đã khớp.");
            _cmdClose = NewCmd(_orderCmds, bar, "CLOSE LỆNH", "images/actions/cancel_16x16.png",
                (s, e) => TransitionOrder(50, "Đóng lệnh? Sau khi đóng chỉ còn xem lịch sử và in lại tem."),
                Can("APPROVE"), null, "Đóng lệnh sau khi đối soát vật tư, tem, NG và nhập kho.");
            _cmdCancel = NewCmd(_orderCmds, bar, "HỦY LỆNH", "images/actions/cancel_16x16.png",
                (s, e) => TransitionOrder(900, null, true), Can("CANCEL"), Color.FromArgb(250, 228, 224),
                "Hủy lệnh chưa chạy (Mới tạo / Đã phát hành). Bắt buộc nhập lý do.");
            AddSeparator(bar);
            _cmdHistory = NewCmd(_orderCmds, bar, "LỊCH SỬ LỆNH", "images/history/history_16x16.png",
                (s, e) => OpenTimeline("ORDER", _orderId), true, null, "Xem lịch sử workflow của lệnh.");

            _badge.AutoSizeMode = LabelAutoSizeMode.None;
            _badge.Size = new Size(170, 30);
            _badge.Margin = new Padding(14, 2, 0, 0);
            _badge.Appearance.TextOptions.HAlignment = HorzAlignment.Center;
            _badge.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _badge.Appearance.Font = new Font(Font, FontStyle.Bold);
            bar.Controls.Add(_badge);

            // 2) Gợi ý bước tiếp theo
            _hint.Dock = DockStyle.Fill;
            _hint.AutoSizeMode = LabelAutoSizeMode.None;
            _hint.Height = 30;
            _hint.Margin = new Padding(0, 0, 0, 6);
            _hint.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _hint.Appearance.BackColor = Color.FromArgb(232, 241, 252);
            _hint.Appearance.ForeColor = Color.FromArgb(20, 70, 130);
            _hint.Appearance.Options.UseBackColor = true;
            _hint.Appearance.Options.UseForeColor = true;
            _hint.Padding = new Padding(10, 0, 0, 0);

            // 3) Thanh tiến trình lệnh
            var stepper = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = false, Margin = new Padding(0, 0, 0, 8) };
            string[] names = { "Mới tạo", "Đã phát hành", "Đang sản xuất", "Hoàn thành", "Đã đóng" };
            for (int i = 0; i < _steps.Length; i++)
            {
                _steps[i] = new LabelControl
                {
                    AutoSizeMode = LabelAutoSizeMode.None, Size = new Size(150, 26), Text = (i + 1) + ". " + names[i],
                    Margin = new Padding(0, 0, 4, 0)
                };
                _steps[i].Appearance.TextOptions.HAlignment = HorzAlignment.Center;
                _steps[i].Appearance.TextOptions.VAlignment = VertAlignment.Center;
                stepper.Controls.Add(_steps[i]);
            }


            // 5) Danh sách lệnh / kế hoạch FIRM
            var workPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2 };
            workPanel.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));
            workPanel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            var workBar = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false };
            _refreshWork.Text = "TẢI LẠI DANH SÁCH (F5)";
            _refreshWork.Size = new Size(190, 28);
            _refreshWork.ImageOptions.Image = Icon("images/actions/refresh_16x16.png");
            _refreshWork.Click += (s, e) => LoadWorklist();
            workBar.Controls.Add(new LabelControl { Text = "SITE", AutoSizeMode = LabelAutoSizeMode.Default, Padding = new Padding(0, 6, 4, 0) });
            _siteLookup.Width = 140;
            _siteLookup.SiteChanged += (s, e) => LoadWorklist();
            workBar.Controls.Add(_siteLookup);
            workBar.Controls.Add(new LabelControl { Text = "BỘ PHẬN", AutoSizeMode = LabelAutoSizeMode.Default, Padding = new Padding(8, 6, 4, 0) });
            _departmentFilter.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _departmentFilter.SelectedIndexChanged += (s, e) =>
            {
                if (_filterBindingDepth > 0) return;
                string line = SelectedLineFilter();
                FillLineFilter(SelectedDepartmentFilter(), line);
                ApplyWorkFilters();
            };
            workBar.Controls.Add(_departmentFilter);
            workBar.Controls.Add(new LabelControl { Text = "LINE SX", AutoSizeMode = LabelAutoSizeMode.Default, Padding = new Padding(8, 6, 4, 0) });
            _lineFilter.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _lineFilter.SelectedIndexChanged += (s, e) => { if (_filterBindingDepth == 0) ApplyWorkFilters(); };
            workBar.Controls.Add(_lineFilter);
            workBar.Controls.Add(_refreshWork);
            workBar.Controls.Add(new LabelControl
            {
                AutoSizeMode = LabelAutoSizeMode.None, Size = new Size(380, 28),
                Text = "Chọn một dòng để nạp thông tin vào form phía trên. Chỉ hiển thị dòng FIRM thuộc phạm vi của bạn.",
                Appearance = { TextOptions = { VAlignment = VertAlignment.Center } }
            });
            _work.Dock = DockStyle.Fill;
            _work.MainView = _workView;
            _work.ViewCollection.Add(_workView);
            ConfigureGrid(_workView);
            _workView.OptionsView.ShowFooter = true;
            _workView.CustomColumnDisplayText += WorkView_CustomColumnDisplayText;
            _workView.FocusedRowChanged += (s, e) => { if (_work.ContainsFocus) WorkRowChanged(); };
            _workView.RowClick += (s, e) => WorkRowChanged();
            _workView.DoubleClick += (s, e) =>
            {
                var hit = _workView.CalcHitInfo(_work.PointToClient(Control.MousePosition));
                if (hit == null || !hit.InRow) return;
                WorkRowChanged();
                _tabs.SelectedTabPage = _tabFlow;
            };
            workPanel.Controls.Add(workBar, 0, 0);
            workPanel.Controls.Add(_work, 0, 1);

            root.Controls.Add(bar, 0, 0);
            root.Controls.Add(_hint, 0, 1);
            root.Controls.Add(stepper, 0, 2);
            root.Controls.Add(workPanel, 0, 3);
            page.Controls.Add(root);
            return page;
        }

        // ---------------------------------------------------------------- Tab 2: Công đoạn
        private XtraTabPage BuildOperationTab()
        {
            var page = new XtraTabPage { Text = "Công đoạn sản xuất" };
            // Khung công đoạn không chia 50/50 theo chiều cao: 2 panel trên cần đủ chỗ cho
            // 3 dòng routing / 5 trường sản lượng; khu tem bên dưới cần riêng vùng lưới.
            // Khi màn hình thấp hơn tổng chiều cao tối thiểu, bật scroll thay vì che các trường.
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2, Padding = new Padding(8),
                AutoScroll = true, AutoScrollMinSize = new Size(0, 700 + ConsumePanelHeight)
            };
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 48));
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 52));
            root.RowCount = 4;
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 350));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, ConsumePanelHeight));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 0));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 320));
            _operationRoot = root;

            // --- Nhóm A: chọn LOT + công đoạn
            _operationLotId.Properties.NullValuePrompt = "ProductionLotId";
            _operationLotId.Properties.NullValuePromptShowForEmptyValue = true;
            ReadOnly(_routingStepId, "Chọn trong danh sách routing");
            ReadOnly(_operationNo, "Chọn trong danh sách routing");

            var aFields = FormRows(
                Row("ProductionLotId", _operationLotId),
                Row("OperationNo", _operationNo),
                Row("RoutingStepId (workflow)", _routingStepId));
            // 3 dòng x 38px + padding: đặt chiều cao tối thiểu để dòng RoutingStepId không bị nút bên dưới che.
            aFields.Dock = DockStyle.Top;
            aFields.AutoSize = true;
            aFields.MinimumSize = new Size(0, 3 * 38 + 8);
            var aBar = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
            NewCmd(null, aBar, "TẢI ROUTING THEO LOT", "images/actions/refresh_16x16.png", LoadRoutingClick, true, null,
                "Tải danh sách công đoạn của LOT, sau đó chọn công đoạn cần thao tác.");
            NewCmd(null, aBar, "LỊCH SỬ LOT", "images/history/history_16x16.png",
                (s, e) => OpenTimeline("OPERATION", _operationLotId), true, null, "Xem lịch sử workflow của công đoạn LOT.");
            _routingSteps.Dock = DockStyle.Fill;
            _routingSteps.MainView = _routingView;
            _routingSteps.ViewCollection.Add(_routingView);
            ConfigureGrid(_routingView);
            _routingView.FocusedRowChanged += (s, e) =>
            {
                var row = _routingView.GetFocusedDataRow();
                if (row == null) return;
                _routingStepId.Text = Convert.ToString(row["RoutingStepId"]);
                _operationNo.Text = Convert.ToString(row["OperationNo"]);
                RefreshOperationState();
                SetStatus(OperationHint(), StatusKind.Info);
            };
            var aPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3 };
            aPanel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            aPanel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            aPanel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            aPanel.Controls.Add(aFields, 0, 0);
            aPanel.Controls.Add(aBar, 0, 1);
            aPanel.Controls.Add(_routingSteps, 0, 2);

            // --- Nhóm B: điều khiển công đoạn + sản lượng
            var bBar = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
            _opPrepare = NewCmd(_opCmds, bBar, "PREPARE", null, (s, e) => TransitionOperation(10), Can("CONFIRM"), null, "Bắt đầu chuẩn bị công đoạn.");
            _opReady = NewCmd(_opCmds, bBar, "READY", null, (s, e) => TransitionOperation(20), Can("CONFIRM"), null, "Vật tư và tem đã sẵn sàng.");
            _opStart = NewCmd(_opCmds, bBar, "START", null, (s, e) => TransitionOperation(30), Can("CONFIRM"), Color.FromArgb(214, 240, 222), "Bắt đầu công đoạn.");
            _opPause = NewCmd(_opCmds, bBar, "PAUSE", null, (s, e) => TransitionOperation(40), Can("CONFIRM"), Color.FromArgb(255, 236, 200), "Tạm dừng công đoạn.");
            _opResume = NewCmd(_opCmds, bBar, "RESUME", null, (s, e) => TransitionOperation(30), Can("CONFIRM"), null, "Chạy tiếp công đoạn.");
            _opBadge.AutoSizeMode = LabelAutoSizeMode.None;
            _opBadge.Size = new Size(150, 28);
            _opBadge.Margin = new Padding(12, 2, 0, 0);
            _opBadge.Appearance.TextOptions.HAlignment = HorzAlignment.Center;
            _opBadge.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _opBadge.Appearance.Font = new Font(Font, FontStyle.Bold);
            bBar.Controls.Add(_opBadge);
            _stepInfo.Margin = new Padding(8, 8, 0, 0);
            bBar.Controls.Add(_stepInfo);

            Numeric(_inputQty, "Số lượng đầu vào (InputQty)");
            Numeric(_opGoodQty, "Số lượng đạt (GoodQty)");
            Numeric(_opNgQty, "Số lượng lỗi (NgQty)");
            _storeSlot.Properties.DisplayMember = "Text";
            _storeSlot.Properties.ValueMember = "SlotId";
            _storeSlot.Properties.Columns.Add(new LookUpColumnInfo("Text", "Slot khu 30-WIP"));
            _storeSlot.Properties.ShowHeader = false;
            _storeSlot.Properties.NullText = "";
            _storeSlot.Properties.NullValuePromptShowForEmptyValue = true;
            _storeSlot.Properties.AllowNullInput = DevExpress.Utils.DefaultBoolean.True;
            _storeSlot.ToolTip = "Chỉ chọn ở công đoạn cuối. Để trống = Location sản xuất mặc định của part trên IFS, không có thì A0. Ctrl+Del để bỏ chọn.";
            var bFields = FormRows(
                Row("InputQty", _inputQty),
                Row("GoodQty", _opGoodQty),
                Row("NgQty", _opNgQty),
                Row("Slot lưu (30-WIP)", _storeSlot));
            var bComplete = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
            _cmdCompleteOp = NewCmd(null, bComplete, "XÁC NHẬN HOÀN THÀNH CÔNG ĐOẠN", "images/actions/apply_16x16.png", CompleteOperationClick,
                Can("CONFIRM"), Color.FromArgb(214, 230, 250), "Ghi nhận sản lượng và bàn giao theo cấu hình DIRECT/VIA_WIP.");
            _completeBlocked.Margin = new Padding(6, 9, 12, 0);
            _completeBlocked.Appearance.ForeColor = Color.Firebrick;
            bComplete.Controls.Add(_completeBlocked);
            _inputQty.TextChanged += (s, e) => ApplyCompleteState();
            _opGoodQty.TextChanged += (s, e) => ApplyCompleteState();
            _opNgQty.TextChanged += (s, e) => ApplyCompleteState();
            _cmdDistribution = NewCmd(null, bComplete, "LỊCH SỬ / BÀN GIAO / TẠO THÙNG", "images/print/print_16x16.png",
                (s, e) => OpenOutputDistributionHistory(), Can("VIEW"), null,
                "Mở lịch sử các lần hoàn thành cuối của LOT; chọn một lần để xem/phân chia, xác nhận bàn giao và tạo thùng HU. Mỗi lần hoàn thành có phân chia và mã thùng riêng.");
            // Nút tắt thì tooltip khó thấy: ghi lý do ngay cạnh nút.
            _distributionBlocked.Margin = new Padding(6, 9, 0, 0);
            _distributionBlocked.Appearance.ForeColor = Color.Firebrick;
            bComplete.Controls.Add(_distributionBlocked);
            _operationLotId.TextChanged += (s, e) => ApplyDistributionState();
            ApplyDistributionState();
            var bPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3 };
            bPanel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            bPanel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            bPanel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            bPanel.Controls.Add(bBar, 0, 0);
            bPanel.Controls.Add(bFields, 0, 1);
            bPanel.Controls.Add(bComplete, 0, 2);

            // --- Nhóm C: tem công đoạn
            Numeric(_labelQty, "Số sản phẩm cần chuẩn bị tem");
            _labelScan.Properties.NullValuePrompt = "Quét QR tem MES hoặc LabelCode";
            _labelScan.Properties.NullValuePromptShowForEmptyValue = true;
            _labelVoidReason.Properties.NullValuePrompt = "Lý do hủy tem chưa sử dụng";
            _labelVoidReason.Properties.NullValuePromptShowForEmptyValue = true;
            var cTop = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
            cTop.Controls.Add(new LabelControl { Text = "Số tem:", Margin = new Padding(4, 10, 2, 0) });
            _labelQty.Width = 110; _labelQty.Margin = new Padding(2, 6, 10, 0);
            cTop.Controls.Add(_labelQty);
            NewCmd(null, cTop, "Lấy theo SL đạt", null, (s, e) => FillLabelQty(), Can("CREATE"), null,
                "Điền Số tem = GoodQty; GoodQty bằng 0 thì lấy InputQty.");
            NewCmd(null, cTop, "1. CHUẨN BỊ / CẤP TEM", null, PrepareLabelsClick, Can("CREATE"), null, "Cấp tem duy nhất cho công đoạn.");
            _cmdPrintLabels = NewCmd(null, cTop, "2. IN TEM CÔNG ĐOẠN", "images/print/print_16x16.png", PrintLabelsClick, Can("PRINT"), null, "In tem QR của công đoạn.");
            _printBlocked.Margin = new Padding(6, 9, 0, 0);
            _printBlocked.Appearance.ForeColor = Color.Firebrick;
            cTop.Controls.Add(_printBlocked);
            cTop.MouseMove += (s, e) =>
            {
                Control button = _cmdPrintLabels.Button;
                bool over = !button.Enabled && button.Bounds.Contains(e.Location);
                if (over == _blockedTipShown) return;
                _blockedTipShown = over;
                if (over) _blockedTip.Show(_cmdPrintLabels.Button.ToolTip, cTop, e.X, e.Y + 20, 5000);
                else _blockedTip.Hide(cTop);
            };
            cTop.MouseLeave += (s, e) => { _blockedTipShown = false; _blockedTip.Hide(cTop); };
            Disposed += (s, e) => _blockedTip.Dispose();
            _labels.Dock = DockStyle.Fill;
            _labels.MainView = _labelView;
            _labels.ViewCollection.Add(_labelView);
            ConfigureGrid(_labelView);
            _labelView.RowStyle += (s, e) =>
            {
                DataRow row = _labelView.GetDataRow(e.RowHandle);
                if (row == null || _appliedLabelCode == null || Str(row, "LabelCode") != _appliedLabelCode) return;
                e.Appearance.BackColor = Color.FromArgb(198, 239, 206);
                e.HighPriority = true;
            };
            _labelScan.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true;
                e.SuppressKeyPress = true;
                if (Can("CONFIRM") && _labelScan.Text.Trim().Length > 0) ApplyLabelClick(s, EventArgs.Empty);
            };
            _inputQty.TextChanged += (s, e) => RenderLabelStrip();
            _opGoodQty.TextChanged += (s, e) => RenderLabelStrip();
            var cBottom = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
            _labelScan.Width = 300; _labelScan.Margin = new Padding(4, 6, 6, 0);
            cBottom.Controls.Add(_labelScan);
            NewCmd(null, cBottom, "XÁC NHẬN ĐÃ DÁN TEM", null, ApplyLabelClick, Can("CONFIRM"), null, "Xác nhận tem đã được dán lên sản phẩm.");
            _labelVoidReason.Width = 260; _labelVoidReason.Margin = new Padding(14, 6, 6, 0);
            cBottom.Controls.Add(_labelVoidReason);
            NewCmd(null, cBottom, "HỦY TEM CHƯA DÙNG", "images/actions/cancel_16x16.png", VoidLabelClick, Can("CANCEL"), null,
                "Chỉ hủy được tem chưa dán.");
            var cPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 4 };
            cPanel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            cPanel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            cPanel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            cPanel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            _labelStrip.Margin = new Padding(4, 4, 4, 2);
            _labelStrip.Appearance.Font = new Font(Font, FontStyle.Bold);
            cPanel.Controls.Add(_labelStrip, 0, 0);
            cPanel.Controls.Add(cTop, 0, 1);
            cPanel.Controls.Add(_labels, 0, 2);
            cPanel.Controls.Add(cBottom, 0, 3);

            root.Controls.Add(Group("Chọn LOT && công đoạn", aPanel), 0, 0);
            root.Controls.Add(Group("Điều khiển công đoạn && sản lượng", bPanel), 1, 0);
            var labelGroup = Group("Tem công đoạn (đầu ra)", cPanel);
            _consumePanel = new OperationConsumptionPanel(_service) { Dock = DockStyle.Fill };
            _consumePanel.Consumed += (s, e) =>
            {
                _materials.DataSource = null;   // tab tiêu hao cũ nạp lại khi mở
                TryAutoCloseReplacements();
                RefreshNgBadge();
            };
            var consumeGroup = Group("Tiêu hao linh kiện của LOT tại công đoạn", _consumePanel);
            root.Controls.Add(consumeGroup, 0, 1);
            root.SetColumnSpan(consumeGroup, 2);
            root.Controls.Add(_distributionHost, 0, 2);
            root.SetColumnSpan(_distributionHost, 2);
            root.Controls.Add(labelGroup, 0, 3);
            root.SetColumnSpan(labelGroup, 2);
            page.Controls.Add(root);
            return page;
        }

        // ---------------------------------------------------------------- Tab 3: Tiêu hao linh kiện
        private XtraTabPage BuildConsumeTab()
        {
            var page = new XtraTabPage { Text = "Tiêu hao thùng linh kiện" };
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 55));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 45));

            var top = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2 };
            top.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            top.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            var topBar = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
            NewCmd(null, topBar, "TẢI LINH KIỆN THEO LỆNH", "images/actions/refresh_16x16.png", LoadMaterialsClick, true, null,
                "Tải danh sách linh kiện theo BOM của lệnh đang chọn ở tab Lệnh và LOT.");
            NewCmd(null, topBar, "YÊU CẦU / CẤP BÙ LINH KIỆN", "images/actions/add_16x16.png", CreateComponentRequestClick, Can("CREATE"),
                Color.FromArgb(255, 236, 200),
                "Sản xuất gửi yêu cầu hoặc cấp bù. Hệ thống tính thiếu hụt sau tồn WIP và các yêu cầu đang mở.");
            NewCmd(null, topBar, "XỬ LÝ LINH KIỆN NG", "images/actions/warning_16x16.png", OpenComponentNgReturnClick,
                UserSession.Current.HasPermission("MES.COMPONENT_NG_RECEIVE", "VIEW") ||
                UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "VIEW"),
                Color.FromArgb(255, 226, 214),
                "Mở phiếu xử lý NG linh kiện: quarantine WIP→PART, scrap genealogy hoặc tạo request giao bù riêng.");
            _materials.Dock = DockStyle.Fill;
            _materials.MainView = _materialView;
            _materials.ViewCollection.Add(_materialView);
            ConfigureGrid(_materialView);
            _materialView.RowStyle += MaterialView_RowStyle;
            _materialView.FocusedRowChanged += (s, e) =>
            {
                var row = _materialView.GetFocusedDataRow();
                if (row != null)
                {
                    _materialLineId.Text = Convert.ToString(row["ProductionOrderMaterialId"]);
                    _materialVirtualInfo.Text = MaterialVirtualInfo(row);
                }
            };
            top.Controls.Add(topBar, 0, 0);
            top.Controls.Add(_materials, 0, 1);

            ReadOnly(_materialLineId, "Chọn dòng linh kiện trong danh sách");
            ReadOnly(_materialVirtualInfo, "Linh kiện tiêu hao trực tiếp tại công đoạn của sản phẩm");
            _consumeProductionLotId.Properties.NullValuePrompt = "ProductionLotId";
            _consumeProductionLotId.Properties.NullValuePromptShowForEmptyValue = true;
            _componentLotId.Properties.NullValuePrompt = "Quét QR thùng linh kiện FVN v3";
            _componentLotId.Properties.NullValuePromptShowForEmptyValue = true;
            // Keep one idempotency key while retrying the same scan after a timeout.
            // Any edited input starts a new consumption attempt.
            _componentLotId.EditValueChanged += (s, e) => _consumeIdempotencyKey = Guid.NewGuid().ToString("N");
            _componentLotId.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter)
                {
                    e.Handled = true;
                    e.SuppressKeyPress = true;
                    ConsumeClick(s, e);
                }
            };
            _consumeQty.EditValueChanged += (s, e) => _consumeIdempotencyKey = Guid.NewGuid().ToString("N");
            _consumeSlot.EditValueChanged += (s, e) => _consumeIdempotencyKey = Guid.NewGuid().ToString("N");
            _materialLineId.EditValueChanged += (s, e) => _consumeIdempotencyKey = Guid.NewGuid().ToString("N");
            _consumeProductionLotId.EditValueChanged += (s, e) => _consumeIdempotencyKey = Guid.NewGuid().ToString("N");
            Slot(_consumeSlot, "Slot thực tế chứa thùng tại khu vực 30-WIP. Bắt buộc.");
            Numeric(_consumeQty, "Số lượng tiêu hao thực tế");
            var fields = FormRows(
                Row("ProductionOrderMaterialId", _materialLineId),
                Row("Công đoạn ảo (VIRTUAL)", _materialVirtualInfo),
                Row("ProductionLotId", _consumeProductionLotId),
                Row("Quét QR thùng linh kiện", _componentLotId),
                Row("Slot nguồn 30-WIP", _consumeSlot),
                Row("Số lượng tiêu hao", _consumeQty));
            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true };
            NewCmd(null, bar, "GHI NHẬN TIÊU HAO + GENEALOGY", "images/actions/apply_16x16.png", ConsumeClick, Can("CONFIRM"),
                Color.FromArgb(214, 230, 250), "Quét QR từng thùng, ghi số lượng tiêu hao thực tế và liên kết genealogy theo lệnh sản xuất.");
            var inner = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2 };
            inner.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            inner.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            inner.Controls.Add(fields, 0, 0);
            inner.Controls.Add(bar, 0, 1);

            root.Controls.Add(Group("Linh kiện theo BOM của lệnh", top), 0, 0);
            root.Controls.Add(Group("Ghi nhận tiêu hao", inner), 0, 1);
            page.Controls.Add(root);
            return page;
        }

        // =====================================================================================================
        //  UI HELPERS
        // =====================================================================================================

        private static GroupControl Group(string caption, Control content)
        {
            var group = new GroupControl { Text = caption, Dock = DockStyle.Fill, Margin = new Padding(4) };
            group.AppearanceCaption.Font = new Font("Segoe UI Semibold", 10.5F);
            content.Dock = DockStyle.Fill;
            group.Controls.Add(content);
            return group;
        }

        private static KeyValuePair<string, Control> Row(string caption, Control editor)
        {
            return new KeyValuePair<string, Control>(caption, editor);
        }

        private static TableLayoutPanel FormRows(params KeyValuePair<string, Control>[] rows)
        {
            var table = new TableLayoutPanel
            {
                Dock = DockStyle.Fill, ColumnCount = 2, RowCount = rows.Length, Padding = new Padding(6, 4, 6, 4)
            };
            table.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 190));
            table.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int i = 0; i < rows.Length; i++)
            {
                table.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
                var label = new LabelControl
                {
                    Text = rows[i].Key, Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None
                };
                label.Appearance.TextOptions.VAlignment = VertAlignment.Center;
                label.Appearance.TextOptions.WordWrap = WordWrap.Wrap;
                var editor = rows[i].Value;
                editor.Anchor = AnchorStyles.Left | AnchorStyles.Right;
                editor.Margin = new Padding(0, 3, 0, 3);
                table.Controls.Add(label, 0, i);
                table.Controls.Add(editor, 1, i);
            }
            return table;
        }

        private static void ReadOnly(TextEdit input, string prompt)
        {
            input.Properties.ReadOnly = true;
            input.Properties.NullValuePrompt = prompt;
            input.Properties.NullValuePromptShowForEmptyValue = true;
            input.Properties.Appearance.BackColor = Color.FromArgb(244, 244, 244);
            input.Properties.Appearance.Options.UseBackColor = true;
        }

        private static void Numeric(TextEdit input, string prompt)
        {
            input.Properties.Mask.MaskType = MaskType.Numeric;
            input.Properties.Mask.EditMask = "n2";
            input.Properties.Mask.UseMaskAsDisplayFormat = true;
            input.Properties.Appearance.TextOptions.HAlignment = HorzAlignment.Far;
            input.Properties.NullValuePrompt = prompt;
            input.Properties.NullValuePromptShowForEmptyValue = true;
        }

        private static void Slot(TextEdit input, string tooltip)
        {
            input.Properties.Mask.MaskType = MaskType.Numeric;
            input.Properties.Mask.EditMask = "d";
            input.Properties.Mask.UseMaskAsDisplayFormat = true;
            input.Properties.Appearance.TextOptions.HAlignment = HorzAlignment.Far;
            input.ToolTip = tooltip;
        }

        private static void AddSeparator(FlowLayoutPanel bar)
        {
            bar.Controls.Add(new Panel { Width = 1, Height = 28, BackColor = Color.Silver, Margin = new Padding(8, 3, 8, 3) });
        }

        private static new Image Icon(string name)
        {
            try { return DevExpress.Images.ImageResourceCache.Default.GetImage(name); }
            catch { return null; }
        }

        private static Cmd NewCmd(List<Cmd> registry, Control parent, string caption, string icon, EventHandler handler,
            bool permitted, Color? tint, string tooltip)
        {
            var button = new SimpleButton
            {
                Text = caption, AutoSize = true, MinimumSize = new Size(0, 30), Height = 30,
                Margin = new Padding(3, 2, 3, 2), Padding = new Padding(6, 0, 6, 0), Enabled = permitted
            };
            var image = icon == null ? null : Icon(icon);
            if (image != null) button.ImageOptions.Image = image;
            if (tint.HasValue)
            {
                button.Appearance.BackColor = tint.Value;
                button.Appearance.Options.UseBackColor = true;
            }
            var cmd = new Cmd { Button = button, Handler = handler, Permitted = permitted, Caption = tooltip ?? caption };
            button.ToolTip = permitted ? cmd.Caption : "Bạn chỉ có quyền theo dõi, không có quyền thực hiện thao tác này.";
            button.Click += handler;
            parent.Controls.Add(button);
            if (registry != null) registry.Add(cmd);
            return cmd;
        }

        /// <summary>Bật nút khi có quyền VÀ đúng trạng thái; tooltip giải thích vì sao đang tắt.</summary>
        private static void SetCmd(Cmd cmd, bool stateAllows, string blockedReason)
        {
            if (cmd == null) return;
            cmd.Button.Enabled = cmd.Permitted && stateAllows;
            cmd.Button.ToolTip = !cmd.Permitted
                ? "Bạn chỉ có quyền theo dõi, không có quyền thực hiện thao tác này."
                : stateAllows ? cmd.Caption : blockedReason;
        }

        private static void ConfigureGrid(GridView view)
        {
            view.OptionsBehavior.Editable = false;
            view.OptionsBehavior.ReadOnly = true;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ShowAutoFilterRow = true;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
            view.OptionsView.ShowIndicator = true;
            view.OptionsSelection.MultiSelect = false;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
            view.FocusRectStyle = DrawFocusRectStyle.RowFocus;
            view.RowHeight = 26;
        }

        private static bool Can(string action)
        {
            return UserSession.Current != null &&
                UserSession.Current.HasPermission("MES.PRODUCTION_EXECUTION", action);
        }

        private void SetStatus(string message, StatusKind kind)
        {
            // Thanh trạng thái đáy: thông báo nghiệp vụ/cảnh báo màu vàng, thành công màu trung tính kèm dấu ✔.
            _statusBar.IsWarning = kind != StatusKind.Success;
            _statusBar.Message = (kind == StatusKind.Success ? "✔  " : string.Empty) + message;
        }

        private static void StyleBadge(LabelControl badge, string text, Color color)
        {
            badge.Text = text;
            badge.Appearance.BackColor = color;
            badge.Appearance.ForeColor = Color.White;
            badge.Appearance.Options.UseBackColor = true;
            badge.Appearance.Options.UseForeColor = true;
        }

        // =====================================================================================================
        //  STATE (ORDER / OPERATION)
        // =====================================================================================================

        /// <summary>
        /// Khoá/mở ô của panel Active Context theo bước hiện tại và ghi rõ cần làm gì tiếp: chỉ ô của bước đang làm được sửa,
        /// nút GHI SẢN LƯỢNG xám khi chưa đủ điều kiện (bấm vẫn báo lý do).
        /// </summary>
        private void ApplyContextPanelState(bool hasPlan, bool hasOrder, int s)
        {
            long planLine;
            long.TryParse(_planLineId.Text.Trim(), out planLine);
            decimal missing = MissingComponentQty(hasPlan ? planLine : 0);
            bool canOrderNo = hasPlan && !hasOrder && _cmdCreateOrder != null && _cmdCreateOrder.Permitted;
            bool canOutput = _cmdCreateLot != null && _cmdCreateLot.Button.Enabled;

            LockInput(_orderNo, true, hasOrder ? "Lệnh đã tạo" : !hasPlan ? "Chọn ① dòng kế hoạch trước" : "Tự sinh khi tạo lệnh");
            _manualOrderNo.Enabled = canOrderNo;
            _productionDate.Properties.ReadOnly = !canOutput;
            _lotPurpose.Properties.ReadOnly = !canOutput;
            ApplyLotTypePolicy(hasOrder);

            string guide;
            bool warn = false;
            if (!hasPlan)
                guide = "① Chưa chọn dòng kế hoạch: bấm kính lúp ở ô \"Dòng kế hoạch FIRM\" (hoặc nhấp đúp một dòng ở tab LỆNH && DANH SÁCH FIRM). Các ô còn lại mở theo từng bước.";
            else if (!hasOrder && missing > 0m)
            {
                guide = "Dòng kế hoạch " + planLine + " còn thiếu " + missing.ToString("n0", CultureInfo.CurrentCulture) +
                        " linh kiện. Vẫn được tạo lệnh (quy tắc migration 185): bấm TẠO LỆNH TỪ KẾ HOẠCH, số lệnh tự sinh.";
                warn = true;
            }
            else if (canOutput)
                guide = "③ Chọn Ngày/giờ SX, Loại LOT, FG/WIP tự lấy theo chính sách mã hàng; bấm TẠO LOT SẢN XUẤT rồi xác nhận số lượng LOT dự kiến. OK/NG ghi sau ở tab Công đoạn sản xuất.";
            else if (hasOrder && s == 20 && HasLot())
                guide = "④ Đã có LOT: ghi OK/NG tại tab Công đoạn sản xuất (hoặc bấm GHI OK/NG).";
            else
                guide = HintFor(hasPlan, hasOrder, s);
            _contextGuide.Text = guide;
            StyleHint(_contextGuide, warn);

            bool recordStep = hasOrder && s == 20 && HasLot();
            _recordOutput.Text = recordStep ? "GHI OK/NG (CÔNG ĐOẠN)" : "TẠO LOT SẢN XUẤT";
            _recordOutput.Appearance.BackColor = canOutput || recordStep ? Color.FromArgb(24, 98, 200) : Color.FromArgb(190, 190, 190);
            _recordOutput.ToolTip = recordStep ? "Mở công đoạn cuối để ghi OK / NG."
                : canOutput ? "Tạo LOT sản xuất theo số lượng dự kiến."
                : "Chưa tạo được LOT: " + (_cmdCreateLot == null ? "đang tải." : _cmdCreateLot.Button.ToolTip);
        }

        /// <summary>FG / WIP lấy từ chính sách mã hàng, người dùng không chọn tay. Cache theo lệnh.</summary>
        private void ApplyLotTypePolicy(bool hasOrder)
        {
            long orderId;
            if (!hasOrder || !long.TryParse(_orderId.Text.Trim(), out orderId) || orderId <= 0)
            {
                _policyOrderId = 0;
                _policyLotType = null;
            }
            else if (orderId != _policyOrderId || _policyLotType == null)
            {
                _policyOrderId = orderId;
                try { _policyLotType = ProductionConsoleRepository.GetOutputLotType(orderId); }
                catch (Exception ex)
                {
                    _policyLotType = null;
                    SetStatus("Không đọc được chính sách FG/WIP: " + ex.Message, StatusKind.Error);
                }
            }
            _finished.Properties.ReadOnly = true;
            _finished.Checked = _policyLotType == "FG";
        }

        private static string LotBlockedReason(int s)
        {
            if (s == 0) return "Chưa tạo được LOT: bấm RELEASE LỆNH, rồi START LỆNH.";
            if (s == 10) return "Bấm START LỆNH trước, sau đó TẠO LOT SẢN XUẤT.";
            if (s == 30) return "Lệnh đang tạm dừng: bấm RESUME LỆNH rồi tạo LOT.";
            return "Không tạo được LOT khi lệnh ở trạng thái này.";
        }

        private bool HasLot()
        {
            long id;
            return long.TryParse(_lotId.Text.Trim(), out id) && id > 0;
        }

        /// <summary>PlannedQty của dòng kế hoạch trong danh sách đã tải; null nếu không đọc được.</summary>
        private decimal? PlannedQtyFor(long planLineId)
        {
            DataRow row = FindWorkRow(planLineId);
            if (row == null || !row.Table.Columns.Contains("PlannedQty") || row["PlannedQty"] == DBNull.Value) return null;
            return Convert.ToDecimal(row["PlannedQty"], CultureInfo.InvariantCulture);
        }

        private static void LockInput(TextEdit input, bool locked, string prompt)
        {
            input.Properties.ReadOnly = locked;
            input.Properties.NullValuePrompt = prompt ?? string.Empty;
            input.Properties.NullValuePromptShowForEmptyValue = true;
            input.Properties.Appearance.BackColor = locked ? Color.FromArgb(244, 244, 244) : Color.White;
            input.Properties.Appearance.Options.UseBackColor = true;
            if (locked) input.ErrorText = string.Empty;
        }

        /// <summary>Nút chính của khối Active Context: chưa có LOT thì tạo LOT, đã có thì mở công đoạn ghi OK / NG.</summary>
        private void RecordOutputClick()
        {
            if (HasLot() && _orderStatus == 20) { GoToFinalOutputStep(); return; }
            if (_cmdCreateLot == null) return;
            if (!_cmdCreateLot.Button.Enabled) { ExplainBlocked(_cmdCreateLot.Button.ToolTip); return; }
            ClickCmd(_cmdCreateLot);
        }

        private void RejectInput(BaseEdit input, string message)
        {
            input.ErrorText = message;
            SetStatus(message, StatusKind.Error);
            XtraMessageBox.Show(this, message, "Chưa ghi sản lượng", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            input.Focus();
        }

        /// <summary>Hiện mã + tên sản phẩm của dòng kế hoạch đang chọn (lấy từ danh sách FIRM đã tải).</summary>
        private void RefreshProductText()
        {
            _productText.Text = string.Empty;
            long planLine;
            if (!long.TryParse(_planLineId.Text.Trim(), out planLine) || planLine <= 0) return;
            var table = _work.DataSource as DataTable;
            if (table == null || !table.Columns.Contains("ProductionPlanLineId") || !table.Columns.Contains("ProductPartNo")) return;
            foreach (DataRow r in table.Rows)
            {
                if (r["ProductionPlanLineId"] == DBNull.Value || Convert.ToInt64(r["ProductionPlanLineId"]) != planLine) continue;
                string no = Convert.ToString(r["ProductPartNo"]);
                string desc = table.Columns.Contains("ProductDescription") ? Convert.ToString(r["ProductDescription"]) : string.Empty;
                _productText.Text = desc.Length == 0 ? no : no + " - " + desc;
                return;
            }
        }

        private void RefreshOrderState()
        {
            RefreshProductText();
            _orderStatus = -1;
            long id;
            if (long.TryParse(_orderId.Text.Trim(), out id) && id > 0)
            {
                try { _orderStatus = _workflow.GetCurrentStatus("ORDER", id); }
                catch (Exception ex) { SetStatus("Không đọc được trạng thái lệnh: " + ex.Message, StatusKind.Error); }
            }
            ApplyOrderState();
        }

        private void ApplyOrderState()
        {
            long planLine, orderId;
            bool hasPlan = long.TryParse(_planLineId.Text.Trim(), out planLine) && planLine > 0;
            bool hasOrder = long.TryParse(_orderId.Text.Trim(), out orderId) && orderId > 0;
            int s = hasOrder ? _orderStatus : -1;

            SetCmd(_cmdSelectPlan, true, null);
            decimal missing = MissingComponentQty(hasPlan ? planLine : 0);
            // Lý do chặn cụ thể cho mọi bước cần có lệnh (tooltip nút, node sơ đồ và hộp thông báo khi bấm).
            string needOrder = !hasPlan
                ? "Chưa chọn kế hoạch FIRM. Hãy chọn một dòng kế hoạch trước."
                : "Chưa có lệnh. Bấm TẠO LỆNH TỪ KẾ HOẠCH.";
            SetCmd(_cmdCreateOrder, hasPlan && !hasOrder,
                hasOrder ? "Dòng kế hoạch này đã có lệnh."
                : "Hãy chọn dòng kế hoạch FIRM trước.");
            SetCmd(_cmdRelease, hasOrder && s == 0, hasOrder ? "Chỉ release được lệnh ở trạng thái Mới tạo." : needOrder);
            SetCmd(_cmdCreateLot, hasOrder && s == 20 && !HasLot(),
                !hasOrder ? needOrder : HasLot() ? "Lệnh đã có LOT." : LotBlockedReason(s));
            SetCmd(_cmdStart, hasOrder && s == 10, hasOrder ? "Chưa START được: lệnh đang ở trạng thái \"" + ProductionOrderStatus.Text(s) + "\"; chỉ START khi lệnh đã phát hành (cần RELEASE trước)." : needOrder);
            SetCmd(_cmdPause, hasOrder && s == 20, hasOrder ? "Chỉ pause được lệnh đang sản xuất." : needOrder);
            SetCmd(_cmdResume, hasOrder && s == 30, hasOrder ? "Chỉ resume được lệnh đang tạm dừng." : needOrder);
            SetCmd(_cmdComplete, hasOrder && s == 20, hasOrder ? "Chỉ complete được lệnh đang sản xuất." : needOrder);
            SetCmd(_cmdClose, hasOrder && s == 40, hasOrder ? "Chỉ close được lệnh đã hoàn thành." : needOrder);
            SetCmd(_cmdCancel, hasOrder && (s == 0 || s == 10), hasOrder ? "Chỉ hủy được lệnh Mới tạo hoặc Đã phát hành (chưa chạy)." : needOrder);
            SetCmd(_cmdHistory, hasOrder, needOrder);

            // Badge
            if (!hasOrder) StyleBadge(_badge, hasPlan ? "CHƯA CÓ LỆNH" : "CHƯA CHỌN", Gray);
            else if (s == 900) StyleBadge(_badge, "ĐÃ HỦY", Red);
            else if (s == 20) StyleBadge(_badge, "ĐANG CHẠY", Green);
            else if (s == 30) StyleBadge(_badge, "TẠM DỪNG", Orange);
            else if (s == 40 || s == 10) StyleBadge(_badge, ProductionOrderStatus.Text(s).Substring(3).ToUpperInvariant(), Blue);
            else if (s == 50) StyleBadge(_badge, "ĐÃ ĐÓNG", Gray);
            else StyleBadge(_badge, s == 0 ? "MỚI TẠO" : "KHÔNG RÕ", Gray);

            UpdateStepper(hasOrder ? s : -1);
            bool shortage = hasPlan && !hasOrder && missing > 0m;
            _hint.Text = shortage
                ? "⚠ Chưa đủ linh kiện (còn thiếu " + missing.ToString("n0", CultureInfo.CurrentCulture) +
                  "): vẫn tạo lệnh được (migration 185); theo dõi cấp bù linh kiện."
                : HintFor(hasPlan, hasOrder, s);
            StyleHint(_hint, shortage);
            UpdateFlowMap(hasPlan, hasOrder, s);
        }

        /// <summary>Số linh kiện còn thiếu của dòng kế hoạch đang focus ở danh sách (0 nếu không xác định được).</summary>
        private decimal MissingComponentQty(long planLineId)
        {
            if (planLineId <= 0) return 0m;
            DataRow row = FindWorkRow(planLineId);
            if (row == null || !row.Table.Columns.Contains("OutstandingComponentQty")) return 0m;
            decimal qty;
            return decimal.TryParse(Str(row, "OutstandingComponentQty"), NumberStyles.Any, CultureInfo.InvariantCulture, out qty) ? qty : 0m;
        }

        private void UpdateStepper(int status)
        {
            int current = status == 0 ? 0 : status == 10 ? 1 : status == 20 || status == 30 ? 2 : status == 40 ? 3 : status == 50 ? 4 : -1;
            _steps[2].Text = status == 30 ? "3. Tạm dừng" : "3. Đang sản xuất";
            for (int i = 0; i < _steps.Length; i++)
            {
                var label = _steps[i];
                label.Appearance.Options.UseBackColor = true;
                label.Appearance.Options.UseForeColor = true;
                label.Appearance.Options.UseFont = true;
                if (status == 900) { label.Appearance.BackColor = Color.FromArgb(248, 225, 222); label.Appearance.ForeColor = Red; label.Appearance.Font = new Font(Font, FontStyle.Regular); }
                else if (current >= 0 && i < current) { label.Appearance.BackColor = Color.FromArgb(222, 241, 230); label.Appearance.ForeColor = Green; label.Appearance.Font = new Font(Font, FontStyle.Regular); }
                else if (i == current) { label.Appearance.BackColor = status == 30 ? Orange : Blue; label.Appearance.ForeColor = Color.White; label.Appearance.Font = new Font(Font, FontStyle.Bold); }
                else { label.Appearance.BackColor = Color.FromArgb(238, 238, 238); label.Appearance.ForeColor = Gray; label.Appearance.Font = new Font(Font, FontStyle.Regular); }
            }
        }

        private static readonly Color HintWarnBack = Color.FromArgb(255, 236, 200);

        private static void StyleHint(LabelControl hint, bool warning)
        {
            hint.Appearance.BackColor = warning ? HintWarnBack : Color.FromArgb(232, 241, 252);
            hint.Appearance.ForeColor = warning ? Color.FromArgb(150, 70, 0) : Color.FromArgb(20, 70, 130);
            hint.Appearance.Font = new Font(hint.Font, warning ? FontStyle.Bold : FontStyle.Regular);
            hint.Appearance.Options.UseBackColor = true;
            hint.Appearance.Options.UseForeColor = true;
            hint.Appearance.Options.UseFont = true;
        }

        private static string HintFor(bool hasPlan, bool hasOrder, int s)
        {
            if (!hasOrder && !hasPlan) return "Bước 1: bấm CHỌN KẾ HOẠCH FIRM, hoặc chọn một dòng trong danh sách bên dưới.";
            if (!hasOrder) return "Bước 2: bấm TẠO LỆNH TỪ KẾ HOẠCH (số lệnh tự sinh).";
            switch (s)
            {
                case 0: return "Bước 3: bấm RELEASE LỆNH để phát hành lệnh.";
                case 10: return "Lệnh đã RELEASED: bấm START LỆNH. Sau đó tạo LOT và ghi OK/NG.";
                case 20: return "Đang sản xuất: TẠO LOT SẢN XUẤT (nếu chưa có), ghi OK/NG và tiêu hao ở các tab bên cạnh, xong bấm COMPLETE LỆNH.";
                case 30: return "Lệnh đang tạm dừng: bấm RESUME LỆNH để chạy tiếp.";
                case 40: return "Lệnh đã hoàn thành: kiểm tra đối soát vật tư, tem, NG rồi bấm CLOSE LỆNH.";
                case 50: return "Lệnh đã đóng: chỉ còn xem lịch sử và in lại tem.";
                case 900: return "Lệnh đã hủy.";
                default: return "Không xác định được trạng thái lệnh. Bấm TẢI LẠI DANH SÁCH để đồng bộ.";
            }
        }

        private void RefreshOperationState()
        {
            _operationStatus = -1;
            long lotId, stepId;
            if (long.TryParse(_operationLotId.Text.Trim(), out lotId) && lotId > 0 &&
                long.TryParse(_routingStepId.Text.Trim(), out stepId) && stepId > 0)
            {
                try { _operationStatus = _workflow.GetCurrentStatus("OPERATION", lotId, stepId); }
                catch (Exception ex) { SetStatus("Không đọc được trạng thái công đoạn: " + ex.Message, StatusKind.Error); }
            }
            ApplyOperationState();
        }

        private void ApplyOperationState()
        {
            int s = _operationStatus;
            const string pick = "Tải routing và chọn một công đoạn trước.";
            bool known = s >= 0;
            SetCmd(_opPrepare, known && s == 0, known ? "Chỉ PREPARE khi công đoạn chưa bắt đầu." : pick);
            SetCmd(_opReady, known && s == 10, known ? "Chỉ READY sau khi PREPARE." : pick);
            SetCmd(_opStart, known && s == 20, known ? "Chỉ START khi công đoạn đã READY." : pick);
            SetCmd(_opPause, known && s == 30, known ? "Chỉ PAUSE khi công đoạn đang chạy." : pick);
            SetCmd(_opResume, known && s == 40, known ? "Chỉ RESUME khi công đoạn đang tạm dừng." : pick);
            switch (s)
            {
                case 0: StyleBadge(_opBadge, "CHƯA BẮT ĐẦU", Gray); break;
                case 10: StyleBadge(_opBadge, "ĐANG CHUẨN BỊ", Blue); break;
                case 20: StyleBadge(_opBadge, "SẴN SÀNG", Blue); break;
                case 30: StyleBadge(_opBadge, "ĐANG CHẠY", Green); break;
                case 40: StyleBadge(_opBadge, "TẠM DỪNG", Orange); break;
                case 50: StyleBadge(_opBadge, "HOÀN THÀNH", Gray); break;
                case 900: StyleBadge(_opBadge, "ĐÃ HỦY", Red); break;
                default: StyleBadge(_opBadge, "CHƯA CHỌN CĐ", Gray); break;
            }
            ApplyDistributionState();
            ApplyStoreSlotState();
            ApplyStepInfo();
            SuggestInputQty();
            ApplyCompleteState();
            RefreshConsumePanel();
            LoadProcessLabels();
        }

        // ---------------------------------------------------------------- Tem công đoạn (đầu ra)
        private void LoadProcessLabels()
        {
            long lotId;
            string operation = _operationNo.Text.Trim();
            bool selected = long.TryParse(_operationLotId.Text.Trim(), out lotId) && lotId > 0 &&
                operation.Length > 0 && _operationStatus >= 0;
            string key = selected ? lotId.ToString(CultureInfo.InvariantCulture) + "|" + operation : string.Empty;
            if (key != _labelKey)
            {
                _labelKey = key;
                _appliedLabelCode = null;
                _labels.DataSource = null;
                _labelView.Columns.Clear();
            }
            _labelsFromDb = false;
            _labelReadError = null;
            if (selected)
            {
                try
                {
                    DataTable table = ProductionConsoleRepository.ListProcessLabels(lotId, operation);
                    if (table.Columns.Contains("Status") && table.Columns.Contains("LabelCode"))
                    {
                        // Không có tem thì để null, giữ nguyên cách PrintLabelsClick xác định in lần đầu.
                        ShowLabels(table.Rows.Count == 0 ? null : table);
                        _labelsFromDb = true;
                    }
                }
                catch (System.Data.SqlClient.SqlException ex) { _labelReadError = ex.Message; /* giữ danh sách từ Cấp tem / In tem */ }
            }
            RenderLabelStrip();
            ApplyPrintState();
        }

        private void ShowLabels(DataTable table)
        {
            _labels.DataSource = table;
            _labelView.PopulateColumns();
            _labelView.BestFitColumns();
        }

        private void RenderLabelStrip()
        {
            var table = _labels.DataSource as DataTable;
            if (table == null && !_labelsFromDb)
            {
                _labelStrip.Text = _labelKey.Length == 0 ? "Chọn công đoạn để xem trạng thái tem."
                    : "Chưa đọc được số liệu tem. " + (_labelReadError ?? "Bấm 1. CHUẨN BỊ / CẤP TEM để hiện danh sách.");
                return;
            }
            var states = table == null || !table.Columns.Contains("Status") ? new List<string>()
                : table.Rows.Cast<DataRow>().Select(r => Str(r, "Status").Trim().ToUpperInvariant()).ToList();
            int reserved = states.Count(x => x == "RESERVED"), printed = states.Count(x => x == "PRINTED");
            int applied = states.Count(x => x == "APPLIED");
            int other = states.Count(x => x != "RESERVED" && x != "PRINTED" && x != "APPLIED" && !x.StartsWith("VOID"));
            decimal good = ParseQty(_opGoodQty);
            _labelStrip.Text = "Đã cấp (chờ in): " + reserved + "  →  Đã in (chờ dán): " + printed +
                "  →  Đã dán: " + applied + "   |   Còn thiếu tem: " +
                (good > 0m ? Math.Max(0m, good - applied).ToString("#,##0.###", CultureInfo.CurrentCulture) : "— (chưa có GoodQty)") +
                (other > 0 ? "   |   Trạng thái khác: " + other : string.Empty) +
                (_labelsFromDb ? string.Empty : "   (chỉ theo danh sách đang hiện)");
        }

        private string PrintBlockedReason()
        {
            if (_operationStatus < 0) return "Tải routing và chọn một công đoạn.";
            if (_operationStatus != 30 && _operationStatus != 40 && _operationStatus != 50)
                return "Công đoạn chưa START (hoặc đã hủy), chưa được in tem.";
            DataRow step = _routingView.GetFocusedDataRow();
            if (step != null && Str(step, "OperationName").IndexOf("(DEV", StringComparison.OrdinalIgnoreCase) >= 0)
                return "Routing đang là DEV (chưa xác nhận), không in tem thật.";
            return null;
        }

        private void ApplyPrintState()
        {
            string blocked = PrintBlockedReason();
            SetCmd(_cmdPrintLabels, blocked == null, blocked);
            _printBlocked.Text = blocked ?? string.Empty;
        }

        private void FillLabelQty()
        {
            decimal quantity = ParseQty(_opGoodQty);
            string source = "GoodQty";
            if (quantity == 0m) { quantity = ParseQty(_inputQty); source = "InputQty"; }
            if (quantity < 1m || quantity > int.MaxValue)
            {
                SetStatus("Chưa có GoodQty / InputQty hợp lệ để điền Số tem.", StatusKind.Error);
                return;
            }
            _labelQty.Text = decimal.Truncate(quantity).ToString("0", CultureInfo.CurrentCulture);
            SetStatus("Đã điền Số tem theo " + source + ".", StatusKind.Success);
        }

        private void RefreshConsumePanel()
        {
            if (_consumePanel == null) return;
            DataRow step = _routingView.GetFocusedDataRow();
            long lotId;
            if (step == null || _operationStatus < 0 || !long.TryParse(_operationLotId.Text.Trim(), out lotId) || lotId <= 0)
            {
                _consumePanel.Clear();
                return;
            }
            try
            {
                bool isFinal = step.Table.Columns.Contains("IsFinalOutput") && Convert.ToBoolean(step["IsFinalOutput"]);
                _consumePanel.LoadFor(lotId, Str(step, "OperationNo"), isFinal,
                    step.Table.Rows.Cast<DataRow>().Select(r => Str(r, "OperationNo")).ToList(),
                    _operationStatus == 50 || _operationStatus == 900);
            }
            catch (Exception ex)
            {
                _consumePanel.Clear();
                SetStatus("Không tải được linh kiện của LOT: " + ex.Message, StatusKind.Error);
            }
        }

        /// <summary>Câu hướng dẫn theo trạng thái công đoạn, dùng cho thanh trạng thái đáy để khớp với nhãn trạng thái.</summary>
        private string OperationHint()
        {
            string step = "Công đoạn " + _operationNo.Text + ": ";
            switch (_operationStatus)
            {
                case 0: return step + "chưa bắt đầu. Bấm PREPARE, chuẩn bị tem, rồi READY và START.";
                case 10: return step + "đang chuẩn bị. Chuẩn bị tem xong thì bấm READY.";
                case 20: return step + "sẵn sàng. Bấm START.";
                case 30: return step + "đang chạy. Nhập InputQty, GoodQty, NgQty rồi XÁC NHẬN HOÀN THÀNH.";
                case 40: return step + "đang tạm dừng. Bấm RESUME.";
                case 50: return step + "đã hoàn thành.";
                case 900: return step + "đã hủy.";
                default: return "Tải routing và chọn một công đoạn.";
            }
        }

        private void ApplyStepInfo()
        {
            DataRow step = _routingView.GetFocusedDataRow();
            string name = step == null ? string.Empty : Str(step, "OperationName");
            bool draft = name.IndexOf("(DEV", StringComparison.OrdinalIgnoreCase) >= 0;
            _stepInfo.Text = name.Length == 0 ? string.Empty
                : draft ? "⚠ " + name + " : routing tạm, cần xác nhận trước khi dùng thật" : name;
            _stepInfo.Appearance.ForeColor = draft ? Color.FromArgb(150, 70, 0) : Gray;
        }

        /// <summary>Gợi ý InputQty = số lượng kế hoạch, chỉ cho công đoạn đầu của LOT thuộc lệnh đang chọn. Người dùng sửa được.</summary>
        private void SuggestInputQty()
        {
            DataRow step = _routingView.GetFocusedDataRow();
            string key = _operationLotId.Text.Trim() + "|" + _routingStepId.Text.Trim();
            if (key != _qtyStepKey)
            {
                _qtyStepKey = key;
                _inputQty.Text = string.Empty;
                _opGoodQty.Text = string.Empty;
                _opNgQty.Text = string.Empty;
            }
            if (step == null || _operationStatus < 0 || _operationStatus >= 50) return;
            if (ParseQty(_inputQty) > 0m || _operationLotId.Text.Trim() != _lotId.Text.Trim()) return;
            if (!step.Table.Columns.Contains("SequenceNo")) return;
            decimal sequence = Convert.ToDecimal(step["SequenceNo"]);
            if (step.Table.Rows.Cast<DataRow>().Any(r => Convert.ToDecimal(r["SequenceNo"]) < sequence)) return;
            long line;
            decimal? planned = long.TryParse(_planLineId.Text.Trim(), out line) ? PlannedQtyFor(line) : null;
            if (planned.HasValue) _inputQty.Text = planned.Value.ToString("0.######", CultureInfo.CurrentCulture);
        }

        /// <summary>Trống = 0; không đọc được = -1.</summary>
        private static decimal ParseQty(TextEdit input)
        {
            string text = input.Text.Trim();
            if (text.Length == 0) return 0m;
            decimal value;
            return decimal.TryParse(text, NumberStyles.Number, CultureInfo.CurrentCulture, out value) ? value : -1m;
        }

        private string CompleteBlockedReason()
        {
            if (_operationStatus < 0) return "Tải routing và chọn một công đoạn.";
            if (_operationStatus != 30) return "Chỉ hoàn thành được khi công đoạn ĐANG CHẠY (đã START).";
            if (_operationLotId.Text.Trim() == _lotId.Text.Trim() && _orderStatus != 20) return "Lệnh chưa ở trạng thái đang sản xuất.";
            decimal input = ParseQty(_inputQty), good = ParseQty(_opGoodQty), ng = ParseQty(_opNgQty);
            if (input <= 0m) return "InputQty phải lớn hơn 0.";
            if (good < 0m || ng < 0m) return "GoodQty / NgQty không hợp lệ.";
            if (good + ng <= 0m) return "Nhập GoodQty hoặc NgQty.";
            if (good + ng > input) return "GoodQty + NgQty vượt InputQty.";
            return null;
        }

        private void ApplyCompleteState()
        {
            if (_cmdCompleteOp == null) return;
            string blocked = CompleteBlockedReason();
            SetCmd(_cmdCompleteOp, blocked == null, blocked);
            _completeBlocked.Text = blocked ?? string.Empty;
        }

        /// <summary>
        /// Chỉ công đoạn cuối mới cần chỉ định chỗ lưu. Công đoạn giữa nằm trong 30-WIP: SQL tự lưu A0 và công đoạn sau tự lấy.
        /// </summary>
        private void ApplyStoreSlotState()
        {
            long lotId;
            if (!long.TryParse(_operationLotId.Text.Trim(), out lotId) || lotId <= 0) lotId = 0;
            if (lotId != _storeSlotLotId)
            {
                _storeSlotLotId = lotId;
                _storeSlot.EditValue = null;
                _storeSlot.Properties.DataSource = null;
                if (lotId > 0)
                {
                    try { _storeSlot.Properties.DataSource = ProductionOutputRepository.ListWipSlots(lotId); }
                    catch (Exception ex) { SetStatus("Không tải được danh sách Slot WIP: " + ex.Message, StatusKind.Error); }
                }
            }
            DataRow step = _routingView.GetFocusedDataRow();
            bool isFinal = step != null && step.Table.Columns.Contains("IsFinalOutput") && Convert.ToBoolean(step["IsFinalOutput"]);
            if (!isFinal) _storeSlot.EditValue = null;
            _storeSlot.Enabled = isFinal;
            _storeSlot.Properties.NullValuePrompt = isFinal ? "Mặc định (để trống)" : "Công đoạn giữa: tự chuyển trong 30-WIP";
        }

        private int? SelectedStoreSlot()
        {
            if (!_storeSlot.Enabled || _storeSlot.EditValue == null || _storeSlot.EditValue == DBNull.Value) return null;
            return Convert.ToInt32(_storeSlot.EditValue);
        }

        /// <summary>Tem thành phẩm chỉ in được sau khi LOT đã hoàn thành công đoạn cuối và có sản lượng OK.</summary>
        private void ApplyDistributionState()
        {
            if (_cmdDistribution == null) return;
            string blocked = null;
            long lotId;
            if (!long.TryParse(_operationLotId.Text.Trim(), out lotId) || lotId <= 0)
                blocked = "Chưa chọn LOT sản xuất.";
            else
            {
                try
                {
                    DataTable executions = _service.ListFinalOutputExecutions(lotId);
                    if (executions == null || executions.Rows.Count == 0)
                        blocked = "LOT chưa hoàn thành công đoạn cuối của thành phẩm.";
                    else
                    {
                        bool hasGoodOutput = false;
                        foreach (DataRow execution in executions.Rows)
                        {
                            if (Convert.ToDecimal(execution["GoodQty"]) > 0m)
                            {
                                hasGoodOutput = true;
                                break;
                            }
                        }
                        if (!hasGoodOutput)
                            blocked = "Chưa có lần hoàn thành công đoạn cuối nào có sản lượng OK.";
                    }
                }
                catch (Exception ex) { blocked = ex.Message; }
            }
            SetCmd(_cmdDistribution, blocked == null, blocked);
            _distributionBlocked.Text = blocked ?? string.Empty;
        }

        /// <summary>Từ sơ đồ: mở tab Công đoạn, nạp routing của LOT hiện tại và chọn công đoạn cuối của thành phẩm.</summary>
        private void GoToFinalOutputStep()
        {
            _operationLotId.Text = _lotId.Text.Trim();
            _tabs.SelectedTabPage = _tabOperation;
            Run(() =>
            {
                _routingSteps.DataSource = _service.GetRoutingSteps(LongValue(_operationLotId, "ProductionLotId"));
                _routingView.BestFitColumns();
                for (int i = 0; i < _routingView.DataRowCount; i++)
                {
                    DataRow step = _routingView.GetDataRow(i);
                    if (!Convert.ToBoolean(step["IsFinalOutput"]) || !Convert.ToBoolean(step["IsFinishedProduct"])) continue;
                    _routingView.FocusedRowHandle = i;
                    _routingStepId.Text = Convert.ToString(step["RoutingStepId"]);
                    _operationNo.Text = Convert.ToString(step["OperationNo"]);
                    RefreshOperationState();
                    return OperationHint();
                }
                RefreshOperationState();
                return "LOT này không có công đoạn cuối của thành phẩm trong routing. Chọn công đoạn cần thao tác.";
            });
        }

        // =====================================================================================================
        //  WORKLIST (dòng kế hoạch FIRM / lệnh trong phạm vi của người dùng)
        // =====================================================================================================

        /// <summary>
        /// Site đang chọn. Danh sách Site lấy từ dbo.vFVN_Site (FVN_PCTPSite liên kết IFS.FVN_Site) ∩ phạm vi tài khoản của
        /// MES.PRODUCTION_FLOW và MES.PRODUCTION_EXECUTION (đọc cả SiteCode lẫn ScopeValue, bung scope ALL).
        /// </summary>
        private string ResolveSite()
        {
            if (!_siteLoaded)
            {
                _siteLookup.LoadForFunctions(new[] { "MES.PRODUCTION_FLOW", "MES.PRODUCTION_EXECUTION" }, preferred: _preloadSiteCode);
                _siteLoaded = _siteLookup.SiteCount > 0;   // thử lại ở lần tải sau nếu chưa có Site
            }
            return string.IsNullOrWhiteSpace(_siteLookup.SiteCode) ? null : _siteLookup.SiteCode;
        }

        private void LoadWorklist()
        {
            if (_loadingWork) { _reloadPending = true; return; }
            if (!UserSession.Current.HasPermission("MES.PRODUCTION_FLOW", "VIEW"))
            {
                SetStatus("Tài khoản không có quyền xem dòng chảy sản xuất nên không hiển thị danh sách lệnh. Bạn vẫn có thể nhập ID thủ công.", StatusKind.Info);
                return;
            }
            string site = ResolveSite();
            if (string.IsNullOrWhiteSpace(site))
            {
                SetStatus(string.IsNullOrEmpty(_siteLookup.LastError)
                    ? "Không tìm thấy Site trong phạm vi được cấp cho tài khoản."
                    : _siteLookup.LastError, StatusKind.Error);
                return;
            }
            _loadingWork = true;
            _refreshWork.Enabled = false;
            long keepKey = 0;
            var focused = _workView.GetFocusedDataRow();
            if (focused != null) long.TryParse(Str(focused, "ProductionPlanLineId"), out keepKey);

            Task.Run(() =>
            {
                try
                {
                    if (_flow == null) _flow = MesProductionFlowComposition.Create();
                    return Tuple.Create(_flow.GetDashboard(site, null, null), _flow.GetFilterOptions(site), (Exception)null);
                }
                catch (Exception ex) { return Tuple.Create((DataTable)null, (DataTable)null, ex); }
            }).ContinueWith(task =>
            {
                if (IsDisposed || !IsHandleCreated) return;
                BeginInvoke((Action)(() => ApplyWorklist(task.Result.Item1, task.Result.Item2, task.Result.Item3, keepKey)));
            });
        }

        private void ApplyWorklist(DataTable table, DataTable options, Exception error, long keepKey)
        {
            _loadingWork = false;
            _refreshWork.Enabled = true;
            if (_reloadPending) { _reloadPending = false; LoadWorklist(); return; }
            if (error != null)
            {
                _taskBadges = new Dictionary<string, ComponentFlowBadge>();   // không giữ số đếm cũ (có thể của Site khác)
                ApplyOrderState();
                SetStatus("Không tải được danh sách lệnh: " + error.GetBaseException().Message, StatusKind.Error);
                return;
            }
            long contextLine;
            if (!long.TryParse(_planLineId.Text.Trim(), out contextLine) || contextLine <= 0) contextLine = _preloadPlanLineId;
            _syncing = true;
            try
            {
                _workRows = table ?? new DataTable();
                BindWorkFilterOptions(options);
                _work.DataSource = CreateVisibleWorkTable();
                _work.ForceInitialize();   // tab danh sách có thể chưa từng hiển thị
                ConfigureWorkColumns();
                long targetPlanLineId = contextLine > 0 ? contextLine : keepKey;
                if (targetPlanLineId > 0 && _workRows.Columns.Contains("ProductionPlanLineId"))
                {
                    int handle = _workView.LocateByValue("ProductionPlanLineId", targetPlanLineId);
                    if (handle != GridControl.InvalidRowHandle) _workView.FocusedRowHandle = handle;
                }
            }
            finally { _syncing = false; }
            _taskBadges = ProductionFlowBadgeCounter.Count(CreateVisibleWorkTable(), DateTime.Today);
            DataRow current = FindWorkRow(contextLine);
            if (current != null) ContextFromRow(current);
            ApplyOrderState();
            // Có ngữ cảnh rồi thì không ghi đè thông báo kết quả/lỗi của thao tác vừa làm.
            if (contextLine <= 0)
                SetStatus("Đã tải " + _workView.RowCount.ToString("N0") + " dòng kế hoạch FIRM trong phạm vi của bạn.", StatusKind.Info);
            else if (current == null)
                SetStatus("Dòng kế hoạch " + contextLine + " không có trong danh sách vừa tải (kiểm tra Site đang chọn).", StatusKind.Info);
            RefreshNgBadge();
        }

        private void ConfigureWorkColumns()
        {
            var cols = _workView.Columns;
            if (cols.Count == 0) return;
            string[] visible = { "ProductionPlanLineId", "PlanNo", "ProductionDate", "ShiftCode", "ProductionLineCode", "ProductPartNo", "ProductDescription",
                "PlannedQty", "OrderNo", "OrderStatus", "ProductionLotCount", "ProducedQty", "CompletedOperationCount", "OperationCount" };
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in cols)
                column.Visible = visible.Contains(column.FieldName);
            Caption("ProductionPlanLineId", "Mã dòng KH"); Caption("PlanNo", "Kế hoạch"); Caption("ProductionDate", "Ngày SX"); Caption("ShiftCode", "Ca");
            Caption("ProductionLineCode", "Chuyền"); Caption("ProductPartNo", "Mã sản phẩm"); Caption("ProductDescription", "Tên sản phẩm");
            Caption("PlannedQty", "SL kế hoạch"); Caption("OrderNo", "Lệnh SX"); Caption("OrderStatus", "Trạng thái lệnh");
            Caption("ProductionLotCount", "Số LOT"); Caption("ProducedQty", "SL đã SX");
            Caption("CompletedOperationCount", "CĐ hoàn thành"); Caption("OperationCount", "Số CĐ");
            for (int i = 0; i < visible.Length; i++)
                if (cols[visible[i]] != null) cols[visible[i]].VisibleIndex = i;
            foreach (var name in new[] { "PlannedQty", "ProducedQty" })
            {
                if (cols[name] == null) continue;
                cols[name].DisplayFormat.FormatType = FormatType.Numeric;
                cols[name].DisplayFormat.FormatString = "n0";
                cols[name].SummaryItem.SummaryType = DevExpress.Data.SummaryItemType.Sum;
                cols[name].SummaryItem.DisplayFormat = "{0:n0}";
            }
            if (cols["ProductionDate"] != null)
            {
                cols["ProductionDate"].DisplayFormat.FormatType = FormatType.DateTime;
                cols["ProductionDate"].DisplayFormat.FormatString = "dd/MM/yyyy";
            }
            if (cols["PlanStatus"] != null && cols["IsRelatedDepartment"] != null)
                _workView.ActiveFilterString = "[PlanStatus] = 'FIRM' AND [IsRelatedDepartment] = False";
            ConfigureWorkGrouping();
            _workView.BestFitColumns();
        }

        private string SelectedDepartmentFilter()
        {
            int index = _departmentFilter.SelectedIndex;
            return index <= 0 || index >= _departmentFilter.Properties.Items.Count
                ? null : Convert.ToString(_departmentFilter.Properties.Items[index]);
        }

        private string SelectedLineFilter()
        {
            int index = _lineFilter.SelectedIndex;
            return index <= 0 || index >= _lineFilter.Properties.Items.Count
                ? null : Convert.ToString(_lineFilter.Properties.Items[index]);
        }

        private void BindWorkFilterOptions(DataTable options)
        {
            string selectedDepartment = _restoreDepartment ?? SelectedDepartmentFilter();
            string selectedLine = _restoreLine ?? SelectedLineFilter();
            _restoreDepartment = null;
            _restoreLine = null;
            _filterOptions = options ?? new DataTable();
            _filterBindingDepth++;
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
                            .Where(v => v.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase)
                            .OrderBy(v => v, StringComparer.OrdinalIgnoreCase))
                            _departmentFilter.Properties.Items.Add(value);
                    int index = selectedDepartment == null ? 0 : _departmentFilter.Properties.Items.IndexOf(selectedDepartment);
                    _departmentFilter.SelectedIndex = index >= 0 ? index : 0;
                }
                finally { _departmentFilter.Properties.Items.EndUpdate(); }
                FillLineFilter(SelectedDepartmentFilter(), selectedLine);
            }
            finally { _filterBindingDepth--; }
        }

        private void FillLineFilter(string departmentCode, string preferredLine)
        {
            _filterBindingDepth++;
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
                            string department = _filterOptions.Columns.Contains("DepartmentCode") ? Convert.ToString(row["DepartmentCode"]).Trim() : string.Empty;
                            string line = Convert.ToString(row["ProductionLineCode"]).Trim();
                            if (line.Length == 0 || (departmentCode != null && !string.Equals(department, departmentCode, StringComparison.OrdinalIgnoreCase))) continue;
                            if (!_lineFilter.Properties.Items.Contains(line)) _lineFilter.Properties.Items.Add(line);
                        }
                    int index = preferredLine == null ? 0 : _lineFilter.Properties.Items.IndexOf(preferredLine);
                    _lineFilter.SelectedIndex = index >= 0 ? index : 0;
                }
                finally { _lineFilter.Properties.Items.EndUpdate(); }
            }
            finally { _filterBindingDepth--; }
        }

        private void ApplyWorkFilters()
        {
            if (_workRows == null) return;
            _work.DataSource = CreateVisibleWorkTable();
            ConfigureWorkColumns();
            _taskBadges = ProductionFlowBadgeCounter.Count(CreateVisibleWorkTable(), DateTime.Today);
            ApplyOrderState();
        }

        private DataTable CreateVisibleWorkTable()
        {
            if (_workRows == null) return new DataTable();
            var view = new DataView(_workRows);
            var filters = new List<string>();
            if (_workRows.Columns.Contains("PlanStatus")) filters.Add("[PlanStatus] = 'FIRM'");
            if (_workRows.Columns.Contains("IsRelatedDepartment")) filters.Add("[IsRelatedDepartment] = False");
            string department = SelectedDepartmentFilter();
            string line = SelectedLineFilter();
            if (department != null && _workRows.Columns.Contains("DepartmentCode"))
                filters.Add("[DepartmentCode] = '" + department.Replace("'", "''") + "'");
            if (line != null && _workRows.Columns.Contains("ProductionLineCode"))
                filters.Add("[ProductionLineCode] = '" + line.Replace("'", "''") + "'");
            view.RowFilter = string.Join(" AND ", filters);
            return view.ToTable();
        }

        private void ConfigureWorkGrouping()
        {
            var department = _workView.Columns["DepartmentCode"];
            var line = _workView.Columns["ProductionLineCode"];
            if (department == null || line == null) return;
            department.Caption = "Bộ phận";
            department.Visible = false;
            department.GroupIndex = 0;
            line.GroupIndex = 1;
            _workView.OptionsView.ShowGroupPanel = true;
            _workView.OptionsMenu.EnableGroupPanelMenu = true;
            _workView.GroupSummary.Clear();
            _workView.GroupSummary.Add(new DevExpress.XtraGrid.GridGroupSummaryItem
            {
                SummaryType = DevExpress.Data.SummaryItemType.Count,
                FieldName = "ProductionPlanLineId",
                DisplayFormat = "Dòng: {0:n0}"
            });
            _workView.GroupSummary.Add(new DevExpress.XtraGrid.GridGroupSummaryItem
            {
                SummaryType = DevExpress.Data.SummaryItemType.Sum,
                FieldName = "PlannedQty",
                DisplayFormat = "SL kế hoạch: {0:n0}"
            });
        }

        private void Caption(string field, string caption)
        {
            if (_workView.Columns[field] != null) _workView.Columns[field].Caption = caption;
        }

        private void WorkView_CustomColumnDisplayText(object sender, DevExpress.XtraGrid.Views.Base.CustomColumnDisplayTextEventArgs e)
        {
            if (e.Column.FieldName != "OrderStatus") return;
            int code;
            if (ProductionOrderStatus.TryFromName(Convert.ToString(e.Value), out code))
                e.DisplayText = ProductionOrderStatus.Text(code);
        }

        private void WorkRowChanged()
        {
            if (_syncing) return;
            var row = _workView.GetFocusedDataRow();
            if (row == null) return;
            ContextFromRow(row);
            RefreshNgBadge();
        }

        private DataRow FindWorkRow(long planLineId)
        {
            if (planLineId <= 0 || _workRows == null || !_workRows.Columns.Contains("ProductionPlanLineId")) return null;
            string key = planLineId.ToString(CultureInfo.InvariantCulture);
            return _workRows.Rows.Cast<DataRow>().FirstOrDefault(r => Str(r, "ProductionPlanLineId") == key);
        }

        private void ContextFromRow(DataRow row)
        {
            string line = Str(row, "ProductionPlanLineId");
            // Procedure cũ chưa trả LatestProductionLotId: giữ LOT đang có của cùng dòng.
            string lot = row.Table.Columns.Contains("LatestProductionLotId")
                ? Str(row, "LatestProductionLotId") : line == _contextLineId ? _contextLotId : string.Empty;
            SetContext(line, Str(row, "ProductionOrderId"), Str(row, "OrderNo"), lot);
        }

        /// <summary>Ghi ngữ cảnh cho cả 4 tab. Đổi dòng / lệnh / LOT thì xóa dữ liệu phụ thuộc của khóa cũ.</summary>
        private void SetContext(string planLineId, string orderId, string orderNo, string lotId)
        {
            if (orderId == "0") orderId = string.Empty;
            if (lotId == "0") lotId = string.Empty;
            bool lineChanged = planLineId != _contextLineId;
            bool orderChanged = lineChanged || orderId != _contextOrderId;
            bool lotChanged = lineChanged || lotId != _contextLotId;
            _contextLineId = planLineId;
            _contextOrderId = orderId;
            _contextLotId = lotId;
            _syncing = true;
            try
            {
                _planLineId.Text = planLineId;
                _orderId.Text = orderId;
                if (orderNo.Length > 0) _orderNo.Text = orderNo;
                else if (orderChanged) _orderNo.Text = string.Empty;
                _lotId.Text = lotId;
                if (lineChanged) { _goodQty.Text = string.Empty; _ngQty.Text = string.Empty; }
                if (orderChanged)
                {
                    _materials.DataSource = null;
                    _materialLineId.Text = string.Empty;
                    _materialVirtualInfo.Text = string.Empty;
                    _componentLotId.Text = string.Empty;
                    _finished.Checked = false;
                }
                if (lotChanged)
                {
                    CloseDistribution();
                    _routingSteps.DataSource = null;
                    _labels.DataSource = null;
                    _routingStepId.Text = string.Empty;
                    _operationNo.Text = string.Empty;
                    _inputQty.Text = string.Empty;
                    _opGoodQty.Text = string.Empty;
                    _opNgQty.Text = string.Empty;
                    _operationLotId.Text = lotId;
                    _consumeProductionLotId.Text = lotId;
                }
            }
            finally { _syncing = false; }
            RefreshOrderState();
            RefreshOperationState();
        }

        /// <summary>Mở tab Công đoạn / Tiêu hao thì tự nạp dữ liệu theo ngữ cảnh, hoặc nói rõ bước còn thiếu.</summary>
        private void SyncSelectedTab()
        {
            bool operation = _tabs.SelectedTabPage == _tabOperation;
            if (!operation && _tabs.SelectedTabPage != _tabConsume) return;
            long id;
            if (operation && long.TryParse(_operationLotId.Text.Trim(), out id) && id > 0)
            {
                if (_routingSteps.DataSource == null) LoadRoutingClick(this, EventArgs.Empty);
                return;
            }
            if (!operation && _contextOrderId.Length > 0)
            {
                if (_materials.DataSource == null) LoadMaterialsClick(this, EventArgs.Empty);
                return;
            }
            SetStatus(_contextLineId.Length == 0 ? "Chưa chọn dòng kế hoạch: chọn ở tab LỆNH & DANH SÁCH FIRM."
                : _contextOrderId.Length == 0 ? "Dòng " + _contextLineId + " chưa có lệnh: về BẢNG ĐIỀU HÀNH, bấm TẠO LỆNH TỪ KẾ HOẠCH."
                : "Lệnh chưa có LOT: về BẢNG ĐIỀU HÀNH, START LỆNH rồi bấm TẠO LOT SẢN XUẤT.", StatusKind.Info);
        }

        private static string Str(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && row[column] != DBNull.Value ? Convert.ToString(row[column]) : string.Empty;
        }

        // =====================================================================================================
        //  PARSING
        // =====================================================================================================

        private static long LongValue(TextEdit input, string name)
        {
            long value;
            if (!long.TryParse(input.Text.Trim(), out value) || value <= 0)
                throw new InvalidOperationException(name + " phải là số nguyên dương.");
            return value;
        }

        private static decimal DecimalValue(TextEdit input, string name, bool allowZero)
        {
            decimal value;
            if (!decimal.TryParse(input.Text.Trim(), NumberStyles.Number, CultureInfo.CurrentCulture, out value) ||
                value < 0 || (!allowZero && value == 0))
                throw new InvalidOperationException(name + " không hợp lệ.");
            return value;
        }

        /// <summary>Số lượng NG: để trống được hiểu là 0.</summary>
        private static decimal OptionalDecimal(TextEdit input, string name)
        {
            return string.IsNullOrWhiteSpace(input.Text) ? 0m : DecimalValue(input, name, true);
        }

        private bool Confirm(string message, string title)
        {
            return XtraMessageBox.Show(this, message, title, MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
        }

        // =====================================================================================================
        //  ACTIONS
        // =====================================================================================================

        private void SelectPlanLineClick(object sender, EventArgs e)
        {
            using (var picker = new FormMesProductionControlTower(true))
            {
                if (picker.ShowDialog(this) != DialogResult.OK) return;
                ApplyPlanLine(picker.SelectedPlanLineId);
            }
        }

        /// <summary>
        /// Chuyển ngữ cảnh từ MES CONTROL TOWER - Dòng chảy sản xuất (CHỌN DÒNG FIRM) sang màn điều hành:
        /// nạp ProductionPlanLineId, và nếu dòng đã có lệnh thì nạp luôn lệnh / LOT mới nhất.
        /// Chỉ nạp ngữ cảnh; mọi thao tác ghi vẫn do các nút lệnh của màn này thực hiện.
        /// </summary>
        public void PreloadContext(long planLineId, long productionOrderId, long latestLotId)
        {
            PreloadContext(planLineId, productionOrderId, latestLotId, null);
        }

        public void PreloadContext(long planLineId, long productionOrderId, long latestLotId, string siteCode)
        {
            _preloadSiteCode = (siteCode ?? string.Empty).Trim();
            ApplyPlanLine(planLineId);
            if (productionOrderId <= 0) return;
            SetContext(_contextLineId, productionOrderId.ToString(CultureInfo.InvariantCulture), string.Empty,
                latestLotId > 0 ? latestLotId.ToString(CultureInfo.InvariantCulture) : string.Empty);
            SetStatus("Đã nạp dòng kế hoạch " + _planLineId.Text + " / lệnh " + _orderId.Text + " từ Control Tower.", StatusKind.Info);
        }

        private void ApplyPlanLine(long planLineId)
        {
            _preloadPlanLineId = planLineId;
            DataRow row = FindWorkRow(planLineId);
            if (row != null) ContextFromRow(row);
            else SetContext(planLineId.ToString(CultureInfo.InvariantCulture), string.Empty, string.Empty, string.Empty);
            SetStatus(_contextOrderId.Length > 0
                ? "Đã chọn dòng kế hoạch " + _contextLineId + " (đã có lệnh)."
                : "Đã chọn dòng kế hoạch " + _contextLineId + ". Bấm TẠO LỆNH TỪ KẾ HOẠCH; SQL tự sinh số lệnh và RELEASE.", StatusKind.Info);
            _orderNo.Focus();
        }

        private void CreateOrderClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                long line = LongValue(_planLineId, "ProductionPlanLineId");
                string orderNo = string.Empty; // rỗng = SQL tự sinh (migration 441)
                if (_manualOrderNo.Checked && Can("APPROVE"))
                {
                    orderNo = (XtraInputBox.Show("Số lệnh ngoại lệ:", "Tạo lệnh cho dòng " + line, string.Empty) ?? string.Empty).Trim();
                    if (orderNo.Length == 0) return "Đã hủy tạo lệnh.";
                    if (_workRows.Columns.Contains("OrderNo") && _workRows.Rows.Cast<DataRow>()
                        .Any(r => string.Equals(Str(r, "OrderNo"), orderNo, StringComparison.OrdinalIgnoreCase)))
                        throw new InvalidOperationException("Số lệnh " + orderNo + " đã tồn tại.");
                }
                else if (!Confirm("Tạo lệnh cho dòng kế hoạch " + line + "? Số lệnh được tự sinh.", "Tạo lệnh"))
                    return "Đã hủy tạo lệnh.";
                /*ORDERNO-ACTOR*/ string actor = (AuthorizationGuard.ActorCode ?? string.Empty).Trim();
                if (actor.Length == 0) throw new InvalidOperationException("Phiên đăng nhập không có mã người dùng. Đăng nhập lại.");
                DataTable result;
                try { result = _service.CreateOrder(line, orderNo, actor); }
                catch (Exception ex)
                {
                    throw new InvalidOperationException("Không tạo được lệnh cho dòng kế hoạch " + line + ": " + ex.Message, ex);
                }
                if (result == null || result.Rows.Count == 0)
                    throw new InvalidOperationException("SQL không trả về ProductionOrderId. Tải lại danh sách để đối chiếu trước khi tạo lại.");
                orderNo = Convert.ToString(result.Rows[0]["OrderNo"]);
                SetContext(line.ToString(CultureInfo.InvariantCulture), Convert.ToString(result.Rows[0]["ProductionOrderId"]), orderNo, string.Empty);
                _manualOrderNo.Checked = false;
                LoadWorklist();
                return "Đã tạo lệnh MES " + _orderNo.Text.Trim() + ". " + HintFor(true, true, _orderStatus);
            });
        }

        private void CreateLotClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                long orderId = LongValue(_orderId, "ProductionOrderId");
                if (_orderStatus != 20) throw new InvalidOperationException("Chỉ tạo LOT sau khi START LỆNH.");
                DateTime at = _productionDate.DateTime;
                if (at == DateTime.MinValue || at > DateTime.Now.AddMinutes(10))
                    throw new InvalidOperationException("Ngày/giờ sản xuất không được ở tương lai.");
                if (_lotPurpose.SelectedIndex < 0) throw new InvalidOperationException("Chọn Loại LOT.");
                decimal? planned = PlannedQtyFor(LongValue(_planLineId, "ProductionPlanLineId"));
                string input = XtraInputBox.Show("Số lượng LOT dự kiến" +
                    (planned.HasValue ? " (tối đa " + planned.Value.ToString("n0", CultureInfo.CurrentCulture) + ")" : string.Empty) + ":",
                    "Tạo LOT cho lệnh " + _orderNo.Text.Trim(),
                    planned.HasValue ? planned.Value.ToString("0.######", CultureInfo.CurrentCulture) : string.Empty);
                if (string.IsNullOrWhiteSpace(input)) return "Đã hủy tạo LOT.";
                decimal lotQty;
                if (!decimal.TryParse(input.Trim(), NumberStyles.Number, CultureInfo.CurrentCulture, out lotQty) || lotQty <= 0m)
                    throw new InvalidOperationException("Số lượng LOT phải lớn hơn 0.");
                if (planned.HasValue && lotQty > planned.Value)
                    throw new InvalidOperationException("Số lượng LOT vượt số lượng kế hoạch " + planned.Value.ToString("n0", CultureInfo.CurrentCulture) + ".");
                _policyLotType = ProductionConsoleRepository.GetOutputLotType(orderId);
                if (_policyLotType != "FG" && _policyLotType != "WIP")
                    throw new InvalidOperationException("Mã hàng chưa có chính sách WIP/FG đang hiệu lực. Chưa tạo LOT.");
                _finished.Checked = _policyLotType == "FG";
                if (!Confirm("Tạo " + (_finished.Checked ? "LOT THÀNH PHẨM (FG)" : "LOT BÁN THÀNH PHẨM (WIP)") +
                    ", số lượng dự kiến " + lotQty.ToString("n0", CultureInfo.CurrentCulture) + "?", "Xác nhận tạo LOT"))
                    return "Đã hủy tạo LOT.";
                DataTable result = _service.CreateLot(orderId, at.ToUniversalTime(), lotQty, 0m, _policyLotType == "FG",
                    Convert.ToString(_lotPurpose.SelectedItem).Substring(0, 1), Environment.UserName);
                string message = "Đã tạo LOT sản xuất.";
                if (result.Rows.Count > 0)
                {
                    SetContext(_contextLineId, _contextOrderId, _orderNo.Text.Trim(),
                        Convert.ToString(result.Rows[0]["ProductionLotId"]));
                    _routingSteps.DataSource = _service.GetRoutingSteps(LongValue(_operationLotId, "ProductionLotId"));
                    _routingView.BestFitColumns();
                    string businessLotCode = result.Columns.Contains("ProductionLotCode")
                        ? Convert.ToString(result.Rows[0]["ProductionLotCode"]) : string.Empty;
                    message = "Đã tạo LOT nội bộ " + Convert.ToString(result.Rows[0]["LotNo"])
                        + (string.IsNullOrWhiteSpace(businessLotCode) ? " (chưa có rule phát hành mã lô)" : " | Mã LOT phát hành: " + businessLotCode)
                        + " và tải routing. Chuyển sang tab Công đoạn để thao tác.";
                }
                _goodQty.Text = string.Empty;
                _ngQty.Text = string.Empty;
                RefreshOrderState();
                LoadWorklist();
                return message;
            });
        }

        private void CloseDistribution()
        {
            while (_distributionHost.Controls.Count > 0) _distributionHost.Controls[0].Dispose();
            _operationRoot.RowStyles[2].Height = 0;
            _operationRoot.AutoScrollMinSize = new Size(0, 700 + ConsumePanelHeight);
        }

        private void ShowDistribution(long executionId, long productionLotId, decimal goodQty)
        {
            CloseDistribution();
            var view = new FormProductionOutputDistribution(_service, executionId, productionLotId, goodQty, Environment.UserName)
            {
                TopLevel = false, FormBorderStyle = FormBorderStyle.None, MinimumSize = Size.Empty, Dock = DockStyle.Fill
            };
            view.FormClosed += (s, e) => BeginInvoke((Action)CloseDistribution);
            _operationRoot.RowStyles[2].Height = 520;
            _operationRoot.AutoScrollMinSize = new Size(0, 1220 + ConsumePanelHeight);
            _distributionHost.Controls.Add(view);
            var spec = new SimpleButton { Text = "QUY CÁCH ĐÓNG GÓI...", Dock = DockStyle.Top, Height = 30, Enabled = Can("APPROVE") };
            spec.Click += (s, e) => Run(() =>
            {
                using (var dialog = new FormFgPackSpecDialog(productionLotId))
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return "Chưa thay đổi quy cách.";
                }
                // Nạp lại khung phân chia để đọc quy cách mới (dòng chưa LƯU sẽ mất).
                BeginInvoke((Action)(() => ShowDistribution(executionId, productionLotId, goodQty)));
                return "Đã lưu quy cách và tải lại khung phân chia.";
            });
            _distributionHost.Controls.Add(spec);
            view.Show();
            _operationRoot.ScrollControlIntoView(_distributionHost);
        }

        private void OpenOutputDistributionHistory()
        {
            Run(() =>
            {
                long productionLotId = LongValue(_operationLotId, "ProductionLotId");
                DataTable executions = _service.ListFinalOutputExecutions(productionLotId);
                if (executions == null || executions.Rows.Count == 0)
                    throw new InvalidOperationException("LOT này chưa có lần hoàn thành công đoạn cuối của thành phẩm.");

                DataRow row = executions.Rows[0];
                if (executions.Rows.Count > 1)
                {
                    using (var picker = new FormProductionOutputExecutionPicker(executions))
                    {
                        if (picker.ShowDialog(this) != DialogResult.OK)
                            return "Đã hủy chọn lần hoàn thành; không thay đổi phân chia hoặc tồn kho.";
                        row = picker.SelectedRow;
                    }
                }
                if (row == null) throw new InvalidOperationException("Không xác định được lần hoàn thành được chọn.");
                long executionId = Convert.ToInt64(row["OperationExecutionId"]);
                decimal goodQty = Convert.ToDecimal(row["GoodQty"]);
                ShowDistribution(executionId, productionLotId, goodQty);
                return "Đã mở lần hoàn thành #" + executionId.ToString(CultureInfo.InvariantCulture) +
                    ". Các lần bàn giao trước vẫn giữ nguyên lịch sử và mã thùng riêng.";
            });
        }

        private void CompleteOperationClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                long productionLotId = LongValue(_operationLotId, "ProductionLotId");
                DataRow selectedStep = _routingView.GetFocusedDataRow();
                bool isFinalOutput = selectedStep != null && selectedStep.Table.Columns.Contains("IsFinalOutput")
                    && selectedStep.Table.Columns.Contains("IsFinishedProduct")
                    && Convert.ToBoolean(selectedStep["IsFinalOutput"])
                    && Convert.ToBoolean(selectedStep["IsFinishedProduct"]);
                decimal goodQty = DecimalValue(_opGoodQty, "GoodQty", true);
                // Chỉ kiểm tra khi LOT công đoạn là LOT của lệnh đang chọn; SQL vẫn là nơi quyết định.
                if (_operationLotId.Text.Trim() == _lotId.Text.Trim())
                {
                    if (_orderStatus != 20) throw new InvalidOperationException("Chỉ ghi OK / NG khi lệnh đang sản xuất (đã START).");
                    long ctxLine;
                    decimal? planned = long.TryParse(_planLineId.Text.Trim(), out ctxLine) ? PlannedQtyFor(ctxLine) : null;
                    if (planned.HasValue && goodQty + OptionalDecimal(_opNgQty, "NgQty") > planned.Value)
                        throw new InvalidOperationException("OK + NG vượt số lượng kế hoạch " + planned.Value.ToString("n0", CultureInfo.CurrentCulture) + ".");
                }
                // Đọc lại trạng thái từ SQL: màn hình có thể đã cũ so với thao tác ở máy khác.
                _operationStatus = _workflow.GetCurrentStatus("OPERATION", productionLotId,
                    LongValue(_routingStepId, "RoutingStepId"));
                string blocked = CompleteBlockedReason();
                if (blocked != null) { ApplyOperationState(); throw new InvalidOperationException(blocked); }
                if (isFinalOutput && selectedStep.Table.Columns.Contains("TransferMode")
                    && Str(selectedStep, "TransferMode") == "VIA_WIP" && SelectedStoreSlot() == null)
                {
                    var slots = _storeSlot.Properties.DataSource as System.Collections.ICollection;
                    var table = _storeSlot.Properties.DataSource as DataTable;
                    bool noSlot = table != null ? table.Rows.Count == 0 : slots == null || slots.Count == 0;
                    if (!Confirm((noSlot ? "Không tải được Slot 30-WIP nào cho LOT này.\n" : "Chưa chọn Slot lưu.\n") +
                        "Hệ thống sẽ dùng Slot WIP mặc định của mã hàng, nếu không có thì A0. Tiếp tục?", "Slot lưu (30-WIP)"))
                        return "Đã hủy; chưa ghi sản lượng.";
                }
                if (!ConsumeScanGate.Allow(this, _consumePanel, productionLotId, _operationNo.Text.Trim(),
                    DecimalValue(_inputQty, "InputQty", false), Can("APPROVE")))
                    return "Đã hủy; chưa ghi sản lượng. Tiêu hao linh kiện ở khung bên dưới rồi xác nhận lại.";
                DataTable completed = _service.CompleteOperation(productionLotId, _operationNo.Text,
                    DecimalValue(_inputQty, "InputQty", false), goodQty,
                    // Slot đầu vào do SQL tự lấy từ công đoạn trước (migration 259).
                    OptionalDecimal(_opNgQty, "NgQty"), null, SelectedStoreSlot(),
                    Environment.UserName);

                string distributionMessage = string.Empty;
                if (isFinalOutput && goodQty > 0 && completed != null && completed.Rows.Count > 0
                    && completed.Columns.Contains("OperationExecutionId"))
                {
                    long executionId = Convert.ToInt64(completed.Rows[0]["OperationExecutionId"]);
                    ShowDistribution(executionId, productionLotId, goodQty);
                    distributionMessage = " Phân chia sản lượng ở khung bên dưới; phần chưa phân chia giữ ở WIP.";
                }

                _routingSteps.DataSource = _service.GetRoutingSteps(productionLotId);
                _routingView.BestFitColumns();
                RefreshOperationState();
                LoadWorklist();
                return "Đã ghi nhận hoàn thành công đoạn và bàn giao theo cấu hình DIRECT/VIA_WIP. Workflow đã được SQL đồng bộ." + distributionMessage;
            });
        }

        private void PrepareLabelsClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                int quantity;
                if (!int.TryParse(_labelQty.Text.Trim(), NumberStyles.Number, CultureInfo.CurrentCulture, out quantity) || quantity <= 0)
                    throw new InvalidOperationException("Số tem phải là số nguyên dương.");
                _labels.DataSource = _service.PrepareLabels(
                    LongValue(_operationLotId, "ProductionLotId"), _operationNo.Text,
                    quantity, Environment.UserName);
                _labelView.PopulateColumns();
                _labelView.BestFitColumns();
                string message = "Đã cấp " + _labelView.RowCount.ToString("N0") +
                    " tem duy nhất cho công đoạn " + _operationNo.Text + ". Bấm 2. IN TEM CÔNG ĐOẠN để in.";
                LoadProcessLabels();
                return message;
            });
        }

        private void PrintLabelsClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                // Đọc lại trạng thái: máy khác có thể đã dừng/hủy công đoạn.
                _operationStatus = _workflow.GetCurrentStatus("OPERATION",
                    LongValue(_operationLotId, "ProductionLotId"), LongValue(_routingStepId, "RoutingStepId"));
                string blocked = PrintBlockedReason();
                if (blocked != null) { ApplyOperationState(); throw new InvalidOperationException(blocked); }
                using (var document = new PrintDocument())
                using (var dialog = new PrintDialog { Document = document, UseEXDialog = true })
                {
                    dialog.Document.DefaultPageSettings.Landscape = false;
                    dialog.Document.DefaultPageSettings.PaperSize = new PaperSize("MES product label 75x50mm", 295, 197);
                    dialog.Document.DefaultPageSettings.Margins = new Margins(8, 8, 8, 8);
                    if (dialog.ShowDialog(this) != DialogResult.OK)
                        return "Đã hủy lệnh in; chưa gửi dữ liệu in.";
                    _printRows = _service.PrintLabels(
                        LongValue(_operationLotId, "ProductionLotId"), _operationNo.Text,
                        Environment.UserName, _labels.DataSource is DataTable &&
                            ((DataTable)_labels.DataSource).Select("Status = 'RESERVED'").Length == 0);
                    if (_printRows.Rows.Count == 0)
                        throw new InvalidOperationException("Không có tem hợp lệ để in.");
                    _printIndex = 0;
                    document.PrintPage += (s, args) =>
                    {
                        if (_printIndex >= _printRows.Rows.Count) { args.HasMorePages = false; return; }
                        var row = _printRows.Rows[_printIndex++];
                        using (var titleFont = new Font("Arial", 10, FontStyle.Bold))
                        using (var bodyFont = new Font("Arial", 9, FontStyle.Regular))
                        {
                            float y = 8;
                            args.Graphics.DrawString("FVN MES - PRODUCT LABEL", titleFont, Brushes.Black, 25, y);
                            y += 20;
                            args.Graphics.DrawString("LABEL: " + Convert.ToString(row["LabelCode"]), titleFont, Brushes.Black, 25, y);
                            y += 18;
                            args.Graphics.DrawString("LOT: " + Convert.ToString(row["LotNo"]), bodyFont, Brushes.Black, 25, y);
                            y += 17;
                            args.Graphics.DrawString("PROCESS: " + Convert.ToString(row["OperationNo"]) +
                                " - " + Convert.ToString(row["OperationName"]), bodyFont, Brushes.Black, 25, y);
                            y += 18;
                            var qrPayload = Convert.ToString(row["QrPayload"]);
                            using (var qrControl = new BarCodeControl())
                            using (var qrBitmap = new Bitmap(120, 120))
                            {
                                qrControl.Size = new Size(120, 120);
                                qrControl.AutoModule = true;
                                qrControl.Text = qrPayload;
                                var qrGenerator = new QRCodeGenerator
                                {
                                    CompactionMode = QRCodeCompactionMode.Byte,
                                    ErrorCorrectionLevel = QRCodeErrorCorrectionLevel.H,
                                    Version = QRCodeVersion.AutoVersion
                                };
                                qrControl.Symbology = qrGenerator;
                                qrControl.CreateControl();
                                qrControl.DrawToBitmap(qrBitmap, new Rectangle(0, 0, 120, 120));
                                args.Graphics.DrawImage(qrBitmap, 20, y, 95, 95);
                            }
                            args.Graphics.DrawString("SCAN QR", bodyFont, Brushes.Black, 125, y + 10);
                            args.Graphics.DrawString(qrPayload, bodyFont, Brushes.Black,
                                new RectangleF(125, y + 28, 150, 65));
                        }
                        args.HasMorePages = _printIndex < _printRows.Rows.Count;
                    };
                    document.Print();
                    ShowLabels(_printRows);
                    LoadProcessLabels();
                    return "Đã gửi " + _printRows.Rows.Count.ToString("N0") +
                        " tem tới máy in. QR Code và dữ liệu tem đã được gửi tới máy in.";
                }
            });
        }

        private void ApplyLabelClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                string scanned = _labelScan.Text.Trim();
                if (scanned.StartsWith("FVN|", StringComparison.OrdinalIgnoreCase) ||
                    scanned.StartsWith("FVN3", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Đây là tem thùng/linh kiện (FVN), không phải tem công đoạn đầu ra.");
                var result = _service.ApplyLabel(scanned, _operationNo.Text, Environment.UserName);
                string code = Convert.ToString(result.Rows[0]["LabelCode"]);
                _labelScan.Text = string.Empty;
                _appliedLabelCode = code;
                LoadProcessLabels();
                HighlightLabel(code);
                return "Đã xác nhận tem " + code + " đã được dán cho công đoạn " + _operationNo.Text + ".";
            });
            // Trả focus về ô quét (kể cả khi lỗi, bôi đen để quét đè).
            BeginInvoke((Action)(() => { _labelScan.Focus(); _labelScan.SelectAll(); }));
        }

        private void HighlightLabel(string code)
        {
            var table = _labels.DataSource as DataTable;
            if (table == null || !table.Columns.Contains("LabelCode")) return;
            DataRow row = table.Rows.Cast<DataRow>().FirstOrDefault(r => Str(r, "LabelCode") == code);
            if (row == null) return;
            if (!_labelsFromDb && table.Columns.Contains("Status"))
            {
                table.Columns["Status"].ReadOnly = false;
                row["Status"] = "APPLIED";
                RenderLabelStrip();
            }
            int handle = _labelView.GetRowHandle(table.Rows.IndexOf(row));
            _labelView.FocusedRowHandle = handle;
            _labelView.MakeRowVisible(handle);
            _labelView.RefreshData();
        }

        private void VoidLabelClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                if (string.IsNullOrWhiteSpace(_labelVoidReason.Text))
                    throw new InvalidOperationException("Nhập lý do hủy tem.");
                if (!Confirm("Hủy tem chưa sử dụng? Tem đã hủy không dùng lại được.", "Hủy tem")) return "Đã bỏ qua thao tác hủy tem.";
                var result = _service.VoidLabel(_labelScan.Text, Environment.UserName, _labelVoidReason.Text);
                _labelScan.Text = string.Empty;
                _labelVoidReason.Text = string.Empty;
                LoadProcessLabels();
                return "Đã hủy tem " + Convert.ToString(result.Rows[0]["LabelCode"]) +
                    ". Tem đã dán không thể hủy.";
            });
        }

        // Dòng vật tư của lệnh có thể thuộc một bán thành phẩm VIRTUAL (migration 190): linh kiện được bung từ BOM của
        // BTP ảo, tiêu hao ghi nhận tại công đoạn BTP ảo, không có tồn WIP của BTP. Hai cột chỉ có sau migration 190.
        private static string MaterialVirtualInfo(DataRow row)
        {
            if (row == null || !row.Table.Columns.Contains("VirtualParentPartNo")) return string.Empty;
            string parent = Convert.ToString(row["VirtualParentPartNo"]);
            if (string.IsNullOrWhiteSpace(parent)) return string.Empty;
            string op = row.Table.Columns.Contains("VirtualOperationNo") ? Convert.ToString(row["VirtualOperationNo"]) : string.Empty;
            return "Tiêu hao tại công đoạn ảo của BTP " + parent +
                (string.IsNullOrWhiteSpace(op) ? string.Empty : " (CĐ " + op + ")");
        }

        private void ConfigureMaterialColumns()
        {
            var cols = _materialView.Columns;
            if (cols.Count == 0) return;
            SetMaterialColumn("ProductionOrderMaterialId", "Mã dòng", 0);
            SetMaterialColumn("ComponentPartNo", "Mã linh kiện", 1);
            SetMaterialColumn("RequiredQty", "SL cần", 2);
            SetMaterialColumn("UomCode", "ĐVT", 3);
            SetMaterialColumn("OperationNo", "CĐ theo BOM", 4);
            SetMaterialColumn("VirtualParentPartNo", "BTP ảo (VIRTUAL)", 5);
            SetMaterialColumn("VirtualOperationNo", "CĐ của BTP ảo", 6);
            SetMaterialColumn("IsBackflush", "Backflush", 7);
            // Cơ sở dữ liệu chưa áp dụng migration 190: không có hai cột này, lưới vẫn hiển thị như cũ.
        }

        private void SetMaterialColumn(string field, string caption, int index)
        {
            var column = _materialView.Columns[field];
            if (column == null) return;
            column.Caption = caption;
            column.VisibleIndex = index;
        }

        private void MaterialView_RowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0 || _materialView.Columns["VirtualParentPartNo"] == null) return;
            string parent = Convert.ToString(_materialView.GetRowCellValue(e.RowHandle, "VirtualParentPartNo"));
            if (string.IsNullOrWhiteSpace(parent)) return;
            e.Appearance.BackColor = Color.FromArgb(232, 240, 253);
            e.Appearance.Options.UseBackColor = true;
        }

        private void LoadMaterialsClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                _materialVirtualInfo.Text = string.Empty;
                _materials.DataSource = _service.GetOrderMaterials(LongValue(_orderId, "ProductionOrderId"));
                ConfigureMaterialColumns();
                _materialView.BestFitColumns();
                return "Đã tải danh sách linh kiện theo BOM của lệnh sản xuất.";
            });
        }

        private void CreateComponentRequestClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                long orderId = LongValue(_orderId, "ProductionOrderId");
                DataTable review = _service.OpenComponentDemandReviewForOrder(orderId,
                    "Điều hành sản xuất rà soát yêu cầu/cấp bù linh kiện từ lệnh " + orderId + ".");
                if (review == null || review.Rows.Count == 0)
                    throw new InvalidOperationException("Không có dòng nhu cầu cần rà soát.");
                string siteCode = Convert.ToString(review.Rows[0]["SiteCode"]);
                using (var dialog = new FormComponentDemandReviewDialog(siteCode, review, MesComponentRequestComposition.Create()))
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK)
                        return "Đã đóng màn hình rà soát. Chưa gửi ComponentRequest sang kho.";
                    return dialog.ResultMessage;
                }
            });
        }

        private void OpenComponentNgReturnClick(object sender, EventArgs e)
        {
            try
            {
                string site = ResolveSite();
                if (string.IsNullOrWhiteSpace(site))
                    throw new InvalidOperationException("Không xác định được Site trong phạm vi tài khoản.");
                long planLine;
                long? planLineId = long.TryParse(_planLineId.Text.Trim(), out planLine) && planLine > 0
                    ? (long?)planLine : null;
                long orderId, lotId;
                long? orderCtx = long.TryParse(_orderId.Text.Trim(), out orderId) && orderId > 0 ? (long?)orderId : null;
                long? lotCtx = long.TryParse(_lotId.Text.Trim(), out lotId) && lotId > 0 ? (long?)lotId : null;
                using (var form = new FormComponentNgReturnConsole(site, planLineId, null, orderCtx, lotCtx))
                    form.ShowDialog(this);
                RefreshNgBadge();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private string _unknownConsumeKey;

        private void ConsumeClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                if (!CrossOrderConsumeGate.Allow(this, _componentLotId.Text,
                        LongValue(_consumeProductionLotId, "ProductionLotId")))
                    return "Đã bỏ qua thao tác.";
                long materialId = LongValue(_materialLineId, "ProductionOrderMaterialId");
                long consumeLotId = LongValue(_consumeProductionLotId, "ProductionLotId");
                decimal consumeQty = DecimalValue(_consumeQty, "Số lượng tiêu hao", false);
                string over = ConsumeLimit.Check(ConsumeLimit.Load(consumeLotId), materialId, consumeQty);
                // Không chặn lần gửi lại cùng key sau lỗi mất kết nối: số cũ có thể đã nằm trong "đã ghi".
                if (over != null && _unknownConsumeKey != _consumeIdempotencyKey)
                    throw new InvalidOperationException(over + " " + ConsumeLimit.OverHint);
                DataTable result;
                try
                {
                    result = _service.ConsumeMaterialByQr(materialId, consumeLotId, _componentLotId.Text,
                        Convert.ToInt32(LongValue(_consumeSlot, "FromSlotId")),
                        consumeQty, Environment.UserName, _consumeIdempotencyKey);
                }
                catch (System.Data.SqlClient.SqlException ex)
                {
                    if (ex.Number < 50000) _unknownConsumeKey = _consumeIdempotencyKey;
                    throw new InvalidOperationException(ConsumeLimit.Translate(ex), ex);
                }
                _consumeIdempotencyKey = Guid.NewGuid().ToString("N");
                _componentLotId.Text = string.Empty;
                _componentLotId.Focus();
                if (result == null || result.Rows.Count == 0)
                    throw new InvalidOperationException("Đã gửi tiêu hao nhưng không nhận được kết quả tồn thùng để đối chiếu.");
                ComponentRemnantLabel.AfterConsume(this, result,
                    LongValue(_consumeProductionLotId, "ProductionLotId"));
                TryAutoCloseReplacements();
                RefreshNgBadge();
                return "Đã ghi nhận tiêu hao theo đúng thùng QR. Còn tại Slot này: " +
                    (result.Columns.Contains("WipRemainingAtSlotQty") ? Convert.ToDecimal(result.Rows[0]["WipRemainingAtSlotQty"]).ToString("N3") : "?") +
                    " | Tổng còn tại WIP: " +
                    (result.Columns.Contains("WipRemainingQty") ? Convert.ToDecimal(result.Rows[0]["WipRemainingQty"]).ToString("N3") : "?");
            });
        }

        private void TransitionOrder(int targetStatus, string confirmMessage, bool needsReason = false)
        {
            Run(() =>
            {
                long id = LongValue(_orderId, "ProductionOrderId");
                if (confirmMessage != null && !Confirm(confirmMessage, "Điều hành sản xuất MES"))
                    return "Đã bỏ qua thao tác.";
                string reason = "Điều hành từ form MES";
                if (needsReason)
                {
                    reason = XtraInputBox.Show("Nhập lý do hủy lệnh (bắt buộc):", "Hủy lệnh " + _orderNo.Text.Trim(), string.Empty);
                    if (string.IsNullOrWhiteSpace(reason)) return "Đã bỏ qua thao tác.";
                    reason = reason.Trim();
                }
                int current = _workflow.GetCurrentStatus("ORDER", id);
                _workflow.TransitionOrder(id, current, targetStatus, AuthorizationGuard.ActorCode, reason);
                RefreshOrderState();
                LoadWorklist();
                return "Lệnh " + id + ": " + ProductionOrderStatus.Text(current) + " → " + ProductionOrderStatus.Text(targetStatus) +
                    ". " + HintFor(true, true, _orderStatus);
            });
        }

        private void LoadRoutingClick(object sender, EventArgs e)
        {
            Run(() =>
            {
                _routingSteps.DataSource = _service.GetRoutingSteps(LongValue(_operationLotId, "ProductionLotId"));
                _routingView.BestFitColumns();
                DataRow row = _routingView.GetFocusedDataRow();
                if (row != null)
                {
                    _routingStepId.Text = Convert.ToString(row["RoutingStepId"]);
                    _operationNo.Text = Convert.ToString(row["OperationNo"]);
                }
                RefreshOperationState();
                return OperationHint();
            });
        }

        private void TransitionOperation(int targetStatus)
        {
            Run(() =>
            {
                long lotId = LongValue(_operationLotId, "ProductionLotId");
                long stepId = LongValue(_routingStepId, "RoutingStepId");
                int current = _workflow.GetCurrentStatus("OPERATION", lotId, stepId);
                _workflow.TransitionOperation(lotId, stepId, current, targetStatus,
                    AuthorizationGuard.ActorCode, "Điều hành công đoạn " + _operationNo.Text);
                RefreshOperationState();
                LoadWorklist();
                return OperationHint();
            });
        }

        private void OpenTimeline(string entityType, TextEdit idInput)
        {
            Run(() =>
            {
                long id = LongValue(idInput, entityType == "ORDER" ? "ProductionOrderId" : "ProductionLotId");
                using (var form = new FormProductionWorkflowTimeline(_workflow))
                {
                    form.SetEntity(entityType, id);
                    form.ShowDialog(this);
                }
                return "Đã xem lịch sử workflow " + entityType + " #" + id + ".";
            });
        }

        private void Run(Func<string> action)
        {
            var previous = Cursor.Current;
            try
            {
                Cursor.Current = Cursors.WaitCursor;
                SetStatus(action(), StatusKind.Success);
            }
            catch (Exception ex)
            {
                SetStatus(ex.Message, StatusKind.Error);
                XtraMessageBox.Show(this, ex.Message, "Điều hành sản xuất MES",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally { Cursor.Current = previous; }
        }
    }
}
