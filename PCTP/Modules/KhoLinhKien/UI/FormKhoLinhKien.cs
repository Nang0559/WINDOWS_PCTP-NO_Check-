using System;
using DevExpress.XtraEditors;


using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Infrastructure.Security;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Modules.NhapKho.ComponentReceiving;
using PCTP.Security;
using PCTP.Shared.Helpers;
using PCTP.Shared.UiMd;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// Màn hình kho linh kiện PART (DevExpress) theo luồng:
    ///   0 Yêu cầu mua hàng (upload PO + workflow) → 1 Nhận linh kiện QR → 2 Tồn kho (PartNo/LOT/Site/Slot)
    ///   → 3 Điều chuyển LOT → 4 Xuất theo nhu cầu sản xuất → 5 Truy xuất LOT tới thành phẩm.
    /// Vào màn hình cần WAREHOUSE.COMPONENT_STOCK/VIEW; mỗi tab chỉ hiện khi tài khoản có đúng quyền của
    /// bước đó, nút thao tác kiểm tra thêm action (CREATE/CONFIRM/APPROVE/CANCEL) và dịch vụ kiểm tra lại
    /// quyền + phạm vi Site ở tầng service.
    /// </summary>
    public sealed class FormKhoLinhKien : XtraForm
    {
        private const string FnStock = "WAREHOUSE.COMPONENT_STOCK";
        private const string FnPo = ComponentPoStatus.Function;
        private const string FnReceipt = "WAREHOUSE.COMPONENT_RECEIPT";
        private const string FnTransfer = ComponentStockService.TransferFunction;
        private const string FnDemand = "MES.COMPONENT_DEMAND";
        private const string FnIssue = "MES.COMPONENT_ISSUE";
        private const string FnTrace = "REPORT.COMPONENT_TRACEABILITY";

        private readonly IComponentPurchaseOrderService _po;
        private readonly IComponentStockService _stock;
        private readonly IProductionTraceService _trace;

        private readonly XtraTabControl _tabs = new XtraTabControl();
        // Tab "Nhập xuất tồn linh kiện" chứa các bước PO / nhận / tồn / điều chuyển / xuất trong một tab con.
        private readonly XtraTabControl _opsTabs = new XtraTabControl();
        private XtraTabPage _tabOps;
        private readonly PCTP.Shared.MesControls.FvnConsoleStatusBarControl _statusBar = new PCTP.Shared.MesControls.FvnConsoleStatusBarControl();
        private readonly PCTP.Shared.MesControls.FvnConsoleHeaderControl _header = new PCTP.Shared.MesControls.FvnConsoleHeaderControl();
        // Khối "Thông tin linh kiện & thao tác nhanh (Active Context)": chỉ đọc, lấy từ dòng đang chọn ở tab Tồn kho / PO.
        private readonly TextEdit _ctxPo = new TextEdit(), _ctxLot = new TextEdit(), _ctxPart = new TextEdit(), _ctxPartName = new TextEdit();
        private readonly TextEdit _ctxTime = new TextEdit(), _ctxQty = new TextEdit(), _ctxLocation = new TextEdit(), _ctxState = new TextEdit();
        private readonly SimpleButton _ctxIssue = new SimpleButton(), _ctxPrint = new SimpleButton(), _ctxRefresh = new SimpleButton();

        // Tab 0 - PO
        private readonly ComboBoxEdit _poFilter = new ComboBoxEdit();
        private readonly GridControl _poGrid = new GridControl();
        private readonly GridView _poView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _poLinesGrid = new GridControl();
        private readonly GridView _poLinesView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _poEventsGrid = new GridControl();
        private readonly GridView _poEventsView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _poLotsGrid = new GridControl();
        private readonly GridView _poLotsView = FvnGridLocalizer.Attach(new GridView());
        private readonly SimpleButton _btnReceiveSelected = new SimpleButton();
        private readonly SimpleButton _btnOpenPoDetail = new SimpleButton();
        private readonly SimpleButton _btnUpload = new SimpleButton();
        private readonly SimpleButton _btnTemplate = new SimpleButton();
        private readonly SimpleButton _btnValidate = new SimpleButton();
        private readonly SimpleButton _btnRelease = new SimpleButton();
        private readonly SimpleButton _btnClose = new SimpleButton();
        private readonly SimpleButton _btnCancel = new SimpleButton();
        private DataTable _poTable;
        private long _poDetailFor = -1;

        // Tab 2 - Stock
        private readonly PCTP.Shared.MesControls.FvnSiteLookupEdit _site = new PCTP.Shared.MesControls.FvnSiteLookupEdit();
        private readonly TextEdit _partNo = new TextEdit();
        private readonly TextEdit _lotNo = new TextEdit();
        private readonly TextEdit _slotText = new TextEdit();
        private readonly CheckEdit _includeZero = new CheckEdit();
        private readonly GridControl _stockGrid = new GridControl();
        private readonly GridView _stockView = FvnGridLocalizer.Attach(new GridView());
        private readonly SimpleButton _btnToTransfer = new SimpleButton();
        private readonly SimpleButton _btnToTrace = new SimpleButton();
        private readonly SimpleButton _btnShowTems = new SimpleButton();

        // Tab 3 - Transfer
        private readonly LabelControl _xferSource = new LabelControl();
        private readonly LookUpEdit _toSlot = new LookUpEdit();
        private readonly SpinEdit _xferQty = new SpinEdit();
        private readonly TextEdit _xferReason = new TextEdit();
        private readonly TextEdit _xferNo = new TextEdit();
        private readonly SimpleButton _btnTransfer = new SimpleButton();
        private readonly GridControl _xferGrid = new GridControl();
        private readonly GridView _xferView = FvnGridLocalizer.Attach(new GridView());
        private DataRow _xferRow;
        private string _xferKey = Guid.NewGuid().ToString("N");
        private string _xferFingerprint = string.Empty;

        // Tab 5 - Trace
        private readonly TextEdit _traceLot = new TextEdit();
        private readonly PCTP.Shared.MesControls.FvnSiteLookupEdit _traceSite = new PCTP.Shared.MesControls.FvnSiteLookupEdit();
        private readonly ComboBoxEdit _traceDirection = new ComboBoxEdit();
        private readonly GridControl _traceGrid = new GridControl();
        private readonly GridView _traceView = FvnGridLocalizer.Attach(new GridView());

        private XtraTabPage _tabPo, _tabReceipt, _tabStock, _tabTransfer, _tabIssue, _tabTrace, _tabFlow;

        // Tab "Sơ đồ quy trình"
        private readonly MesComponentFlowMapControl _flowMap = new MesComponentFlowMapControl();
        private readonly LabelControl _mapHint = new LabelControl();

        public FormKhoLinhKien()
            : this(new ComponentPurchaseOrderService(new ComponentPurchaseOrderRepository(),
                       new WorkflowTransitionService(new ComponentPoWorkflowRepository())),
                   new ComponentStockService(new ComponentStockRepository(), new ComponentSlotLookupRepository()),
                   new ProductionTraceService(new ProductionTraceRepository()))
        {
        }

        public FormKhoLinhKien(IComponentPurchaseOrderService po, IComponentStockService stock, IProductionTraceService trace)
        {
            AuthorizationGuard.Demand(FnStock, "VIEW");
            _po = po ?? throw new ArgumentNullException(nameof(po));
            _stock = stock ?? throw new ArgumentNullException(nameof(stock));
            _trace = trace ?? throw new ArgumentNullException(nameof(trace));

            Text = "QUẢN LÝ LINH KIỆN MES - Interactive Component Console";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1380, 820);
            MinimumSize = new Size(1100, 650);
            BuildUi();
            ConfigureBadgeWorker();
            Load += (s, e) => InitialLoad();
            // Quay lại từ màn Yêu cầu / Xuất linh kiện thì đếm lại (giãn cách để không truy vấn liên tục).
            Activated += (s, e) =>
            {
                if (_tabs.SelectedTabPage == _tabFlow && (DateTime.UtcNow - _badgeLoadedAtUtc).TotalSeconds >= 15)
                    RequestBadgeReload();
            };
        }

        // ───────────────────────── Quyền ─────────────────────────

        private static bool Can(string function, string action)
        {
            var session = UserSession.Current;
            return session != null && session.HasPermission(function, action);
        }

        // ───────────────────────── Dựng giao diện ─────────────────────────

        private void BuildUi()
        {
            _tabs.Dock = DockStyle.Fill;

            _tabFlow = new XtraTabPage { Text = "QUẢN LÝ LINH KIỆN (Component Flow Console)" }; BuildFlowTab(_tabFlow); _tabs.TabPages.Add(_tabFlow);
            if (Can(FnPo, "VIEW")) { _tabPo = new XtraTabPage { Text = "0. Yêu cầu mua hàng (PO)" }; BuildPoTab(_tabPo); _opsTabs.TabPages.Add(_tabPo); }
            if (Can(FnReceipt, "VIEW")) { _tabReceipt = new XtraTabPage { Text = "1. Nhận PO (QR)" }; BuildReceiptTab(_tabReceipt); _opsTabs.TabPages.Add(_tabReceipt); }
            _tabStock = new XtraTabPage { Text = "2. Tồn kho PART / LOT / HU" }; BuildStockTab(_tabStock); _opsTabs.TabPages.Add(_tabStock);
            if (Can(FnTransfer, "VIEW")) { _tabTransfer = new XtraTabPage { Text = "3. Điều chuyển LOT" }; BuildTransferTab(_tabTransfer); _opsTabs.TabPages.Add(_tabTransfer); }
            if (Can(FnDemand, "VIEW") && Can(FnIssue, "VIEW")) { _tabIssue = new XtraTabPage { Text = "4. Xuất theo nhu cầu SX" }; BuildIssueTab(_tabIssue); _opsTabs.TabPages.Add(_tabIssue); }
            if (Can(FnTrace, "VIEW")) { _tabTrace = new XtraTabPage { Text = "Truy vết LotNo vật tư" }; BuildTraceTab(_tabTrace); _tabs.TabPages.Add(_tabTrace); }

            _opsTabs.Dock = DockStyle.Fill;
            _tabOps = new XtraTabPage { Text = "Nhập xuất tồn linh kiện" };
            _tabOps.Controls.Add(_opsTabs);
            _tabs.TabPages.Insert(1, _tabOps);   // sau tab Component Flow Console, trước tab Truy vết

            _tabs.SelectedTabPage = _tabFlow;
            _tabs.SelectedPageChanged += (s, e) => { if (_tabs.SelectedTabPage == _tabFlow) { UpdateFlowMap(); RequestBadgeReload(); } };
            UpdateFlowMap();

            _statusBar.UserName = UserSession.Current.DisplayName ?? UserSession.Current.UserName;
            _statusBar.IsWarning = true;
            _statusBar.Message = "Lệnh/LOT/công đoạn/tiêu hao đều ghi vào MES; DIRECT không tạo tồn WIP, VIA_WIP dùng ledger chung.";

            Controls.Add(_tabs);
            Controls.Add(_statusBar);
        }

        private static void ConfigureView(GridControl grid, GridView view)
        {
            grid.Dock = DockStyle.Fill;
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
            view.OptionsFind.AlwaysVisible = false;
            view.Appearance.HeaderPanel.Options.UseTextOptions = true;
            view.Appearance.HeaderPanel.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            view.ColumnPanelRowHeight = 36;
        }

        private static void Cfg(GridView v, string field, string caption = null, int width = 100,
            string format = null, int order = -1, bool visible = true)
        {
            GridColumn c = v.Columns[field];
            if (c == null) return;
            c.Visible = visible;
            if (!visible) return;
            if (caption != null) c.Caption = caption;
            c.Width = width;
            if (format != null)
            {
                c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Custom;
                c.DisplayFormat.FormatString = format;
            }
            if (order >= 0) c.VisibleIndex = order;
        }

        private static void HideAll(GridView v)
        {
            foreach (GridColumn c in v.Columns) c.Visible = false;
        }

        private static LabelControl Cap(string text)
        {
            return new LabelControl { Text = text, Padding = new Padding(8, 6, 4, 0) };
        }

        private static SimpleButton MakeButton(string text, int width, EventHandler click, bool enabled = true)
        {
            var b = new SimpleButton { Text = text, Width = width, Height = 30, Enabled = enabled };
            b.Click += click;
            return b;
        }

        private static void SetupButton(SimpleButton b, string text, int width, EventHandler click, bool enabled)
        {
            b.Text = text; b.Width = width; b.Height = 30; b.Enabled = enabled;
            b.Click += click;
        }

        private static LabelControl InfoLabel(string text, int width = 900)
        {
            var label = new LabelControl { Text = text, AutoSizeMode = LabelAutoSizeMode.Vertical, Width = width };
            label.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            label.Padding = new Padding(0, 0, 0, 8);
            return label;
        }

        private static GroupControl Group(string caption, Control content)
        {
            var group = new GroupControl { Text = caption, Dock = DockStyle.Fill };
            content.Dock = DockStyle.Fill;
            group.Controls.Add(content);
            return group;
        }

        private static void ConfigureCombo(ComboBoxEdit combo, int width)
        {
            combo.Width = width;
            combo.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
        }

        private static void ConfigureQty(SpinEdit spin)
        {
            // RepositoryItemSpinEdit không có DecimalPlaces; độ chính xác cấu hình qua numeric mask.
            spin.Properties.IsFloatValue = true;
            spin.Properties.Increment = 1;
            spin.Properties.Mask.MaskType = DevExpress.XtraEditors.Mask.MaskType.Numeric;
            spin.Properties.Mask.EditMask = "n3";
            spin.Properties.Mask.UseMaskAsDisplayFormat = true;
            spin.Properties.MinValue = 0;
            spin.Properties.MaxValue = 1000000000;
        }

        // ── Tab "Sơ đồ quy trình" (MesComponentFlowMapControl) ──

        private void BuildFlowTab(XtraTabPage page)
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 4, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 64));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 148));

            _header.Dock = DockStyle.Fill;
            _header.Title = "QUY TRÌNH & LUỒNG DỮ LIỆU QUẢN LÝ LINH KIỆN MES";
            _header.Subtitle = "Sơ đồ luồng runtime điều phối, kiểm soát LotNo và tiêu hao linh kiện | Trạng thái: Kết nối kho & sản xuất";
            _header.RuntimeText = "RUNTIME ACTIVE | Kho linh kiện | " + DateTime.Now.ToString("dd/MM/yyyy HH:mm");

            _mapHint.Dock = DockStyle.Fill;
            _mapHint.AutoSizeMode = LabelAutoSizeMode.None;
            _mapHint.Margin = new Padding(0, 0, 0, 2);
            _mapHint.Padding = new Padding(10, 0, 0, 0);
            _mapHint.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            _mapHint.Appearance.BackColor = Color.FromArgb(232, 241, 252);
            _mapHint.Appearance.ForeColor = Color.FromArgb(20, 70, 130);
            _mapHint.Appearance.Options.UseBackColor = true;
            _mapHint.Appearance.Options.UseForeColor = true;

            _flowMap.Dock = DockStyle.Fill;
            _flowMap.NodeClicked += FlowNodeClicked;

            root.Controls.Add(_header, 0, 0);
            root.Controls.Add(_mapHint, 0, 1);
            root.Controls.Add(_flowMap, 0, 2);
            root.Controls.Add(BuildContextPanel(), 0, 3);
            page.Controls.Add(root);
        }

        private Control BuildContextPanel()
        {
            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 9, RowCount = 2, Padding = new Padding(8, 4, 8, 2) };
            // 4 cặp (nhãn tự co + ô nhập chia đều phần còn lại) rồi MỘT cột nút cố định đủ rộng cho 3 nút;
            // cột nút trước đây là AutoSize nên bị 4 cột phần trăm ép hẹp, làm "IN TEM LOT" / "LÀM MỚI" bị khuất.
            for (int c = 0; c < 4; c++)
            {
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            }
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 400));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));

            Action<int, int, string, TextEdit> put = (row, col, caption, edit) =>
            {
                edit.Properties.ReadOnly = true;
                edit.Anchor = AnchorStyles.Left | AnchorStyles.Right;
                edit.Margin = new Padding(0, 3, 14, 3);
                grid.Controls.Add(new LabelControl { Text = caption, Anchor = AnchorStyles.Left, Margin = new Padding(0, 0, 8, 0) }, col * 2, row);
                grid.Controls.Add(edit, col * 2 + 1, row);
            };
            put(0, 0, "Mã PO", _ctxPo);
            put(0, 1, "Mã LotNo / Pallet", _ctxLot);
            put(0, 2, "Mã linh kiện (PartNo)", _ctxPart);
            put(0, 3, "Tên linh kiện", _ctxPartName);
            put(1, 0, "Ngày/giờ giao dịch", _ctxTime);
            put(1, 1, "Số lượng khả dụng", _ctxQty);
            put(1, 2, "Kho / Vị trí", _ctxLocation);
            put(1, 3, "Trạng thái", _ctxState);

            _ctxIssue.Text = "XUẤT LINH KIỆN"; _ctxIssue.Width = 140; _ctxIssue.Height = 30;
            _ctxIssue.Appearance.BackColor = Color.FromArgb(24, 98, 200);
            _ctxIssue.Appearance.ForeColor = Color.White;
            _ctxIssue.Appearance.Options.UseBackColor = true;
            _ctxIssue.Appearance.Options.UseForeColor = true;
            _ctxIssue.ToolTip = "Mở tab Xuất theo nhu cầu SX để xuất / chuyển WIP; số lượng và LOT nhập tại đó.";
            _ctxIssue.Click += (s, e) => GoTab(_tabIssue);
            _ctxPrint.Text = "TEM HU SAU NHẬN"; _ctxPrint.Width = 150; _ctxPrint.Height = 30;
            _ctxPrint.ToolTip = "Mở bước nhận hàng để in lại tem của mã thùng HU đã nhận; không in tem từ PO trước khi nhận.";
            _ctxPrint.Click += (s, e) => GoTab(_tabReceipt);
            _ctxRefresh.Text = "LÀM MỚI"; _ctxRefresh.Width = 110; _ctxRefresh.Height = 30;
            _ctxRefresh.Click += (s, e) => RefreshContextData();

            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, FlowDirection = FlowDirection.LeftToRight, Margin = new Padding(0), Padding = new Padding(0, 3, 0, 0) };
            _ctxIssue.Margin = new Padding(0, 0, 8, 0); _ctxPrint.Margin = new Padding(0, 0, 8, 0); _ctxRefresh.Margin = new Padding(0);
            actions.Controls.Add(_ctxIssue);
            actions.Controls.Add(_ctxPrint);
            actions.Controls.Add(_ctxRefresh);
            grid.Controls.Add(actions, 8, 1);

            return new GroupControl { Text = "THÔNG TIN LINH KIỆN && THAO TÁC NHANH (ACTIVE CONTEXT)", Dock = DockStyle.Fill, Controls = { grid } };
        }

        private void RefreshContextData()
        {
            try
            {
                if (_tabPo != null) LoadPoOrders();
                LoadStock();
            }
            catch (Exception ex) { SetStatus(ex.Message); }
            UpdateContextPanel();
            RequestBadgeReload();
        }

        /// <summary>Ngữ cảnh đang làm việc: ưu tiên dòng tồn LOT đang chọn, nếu không thì PO đang chọn. Chỉ hiển thị, không ghi dữ liệu.</summary>
        private void UpdateContextPanel()
        {
            DataRow stock = _stockView.FocusedRowHandle < 0 ? null : _stockView.GetFocusedDataRow();
            DataRow po = _tabPo == null || _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            Func<DataRow, string, string> text = (row, column) =>
                row != null && row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;

            string poNo = text(stock, "PurchaseOrderNo");
            _ctxPo.Text = poNo.Length > 0 ? poNo : text(po, "PurchaseOrderNo");
            _ctxLot.Text = text(stock, "LotNo");
            _ctxPart.Text = text(stock, "PartNo");
            _ctxPartName.Text = text(stock, "PartDescription");
            decimal avail;
            _ctxQty.Text = decimal.TryParse(text(stock, "AvailableQty"), out avail) ? avail.ToString("#,##0.###") : string.Empty;
            var place = new List<string>();
            foreach (string column in new[] { "WarehouseName", "RackName", "SlotNumber" })
            {
                string part = text(stock, column);
                if (part.Length > 0) place.Add(part);
            }
            _ctxLocation.Text = string.Join(" - ", place);
            string state = text(stock, "StockState");
            _ctxState.Text = state.Length > 0 ? state : text(po, "StatusText");
            _ctxTime.Text = DateTime.Now.ToString("dd/MM/yyyy HH:mm");
            _ctxIssue.Enabled = _tabIssue != null;
            _ctxPrint.Enabled = _tabReceipt != null && Can(FnReceipt, "CONFIRM");

            string site = ComboText(_site);
            _header.RuntimeText = "RUNTIME ACTIVE | Kho linh kiện" + (site == null ? string.Empty : " " + site) + " | " + DateTime.Now.ToString("dd/MM/yyyy HH:mm");
        }

        private int SelectedPoStatus()
        {
            if (_tabPo == null || _poView.FocusedRowHandle < 0) return -1;
            DataRow row = _poView.GetFocusedDataRow();
            if (row == null || row["StatusCode"] == DBNull.Value) return -1;
            return Convert.ToInt32(row["StatusCode"]);
        }

        private void UpdateFlowMap()
        {
            UpdateContextPanel();
            int status = SelectedPoStatus();
            bool live = status >= 0 && status < ComponentPoStatus.Cancelled;
            _flowMap.ApplyPoStatus(status);

            // Ô thuộc quy trình PO: luôn bấm được nếu có tab PO (bấm khi chưa đủ điều kiện sẽ chuyển sang tab PO để chọn PO).
            bool hasPo = _tabPo != null;
            _flowMap.SetNode("upload", _btnUpload.Enabled && hasPo ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, hasPo,
                Tip("upload", hasPo ? "Upload file Excel PO (Bravo) để tạo PO nháp." : "Bạn không có quyền xem tab Yêu cầu mua hàng."));
            _flowMap.SetNode("validate", live && status >= ComponentPoStatus.Validated ? FlowNodeVisual.Done
                : _btnValidate.Enabled ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, hasPo,
                Tip("validate", "Kiểm tra PO ở trạng thái Nháp. Chọn PO ở tab 0 trước."));
            _flowMap.SetNode("release", live && status >= ComponentPoStatus.Released ? FlowNodeVisual.Done
                : _btnRelease.Enabled ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, hasPo,
                Tip("release", "Phát hành PO, cấp sẵn tem HU (QR v3) theo quy cách đóng gói và in bộ tem 16 tem/A4 gửi nhà cung cấp. Chọn PO ở tab 0 trước."));

            bool hasReceipt = _tabReceipt != null;
            _flowMap.SetNode("receive", !hasReceipt ? FlowNodeVisual.Disabled
                : live && status >= ComponentPoStatus.Received ? FlowNodeVisual.Done
                : status == ComponentPoStatus.PartiallyReceived ? FlowNodeVisual.Current
                : FlowNodeVisual.Ready, hasReceipt,
                Tip("receive", hasReceipt ? "Mở tab Nhận linh kiện (quét QR)." : "Bạn không có quyền xem tab Nhận linh kiện."));
            _flowMap.SetNode("stock", FlowNodeVisual.Ready, true, Tip("stock", "Mở tab Tồn kho PART."));
            _flowMap.SetNode("transfer", _tabTransfer != null ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, _tabTransfer != null,
                "Mở tab Điều chuyển LOT.");
            _flowMap.SetNode("issue", _tabIssue != null ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, _tabIssue != null,
                Tip("issue", "Mở tab Xuất theo nhu cầu sản xuất (PART → WIP)."));
            _flowMap.SetNode("trace", _tabTrace != null ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, _tabTrace != null,
                "Mở tab Truy xuất LOT → thành phẩm.");
            _flowMap.SetNode("print", _tabReceipt != null && Can(FnReceipt, "CONFIRM") ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled,
                _tabReceipt != null && Can(FnReceipt, "CONFIRM"),
                Tip("print", _tabReceipt != null && Can(FnReceipt, "CONFIRM")
                    ? "In lại tem của mã thùng HU đã nhận tại bước Nhận linh kiện; giữ nguyên QR và danh tính thùng."
                    : "Cần quyền xác nhận nhận linh kiện để in lại tem HU đã nhận."));
            _flowMap.SetNode("request", _tabIssue != null ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, _tabIssue != null,
                Tip("request", "Yêu cầu linh kiện của sản xuất theo BOM (mở tab Xuất theo nhu cầu SX)."));
            _flowMap.SetNode("wipmove", _tabIssue != null ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, _tabIssue != null,
                Tip("wipmove", "Xuất kho / chuyển WIP: mở tab Xuất theo nhu cầu SX."));
            const string noData = "Chưa có dữ liệu: yêu cầu này chưa được mô hình hoá trong MES.";
            _flowMap.SetNode("qc", FlowNodeVisual.Disabled, false, noData);
            _flowMap.SetNode("pack", FlowNodeVisual.Disabled, false, noData);
            _flowMap.SetNode("other", FlowNodeVisual.Disabled, false, noData);

            _mapHint.Text = status < 0
                ? "Bấm một ô trên sơ đồ để mở bước tương ứng. Chọn PO ở tab 0 để sơ đồ hiển thị trạng thái PO."
                : "PO đang chọn: " + ComponentPoStatus.Text(status) + ".";
        }

        // ── Số đếm việc cần làm trên từng ô (cùng cách hiển thị với sơ đồ Kho thành phẩm) ──

        private static readonly Color BadgeBlue = Color.FromArgb(46, 110, 190);
        private static readonly Color BadgeRed = Color.FromArgb(190, 50, 50);
        private static readonly Color BadgeGreen = Color.FromArgb(34, 139, 84);
        private static readonly Color BadgeOrange = Color.FromArgb(214, 122, 0);
        private static readonly Color BadgeGray = Color.FromArgb(130, 140, 155);
        private static readonly string[] BadgeKeys = { "upload", "validate", "release", "print", "receive", "request", "issue", "wipmove", "stock" };

        private readonly System.ComponentModel.BackgroundWorker _badgeWorker = new System.ComponentModel.BackgroundWorker();
        private readonly Dictionary<string, string> _badgeInfo = new Dictionary<string, string>();
        private readonly List<string> _siteCodes = new List<string>();
        private bool _badgeReloadPending;
        private DateTime _badgeLoadedAtUtc = DateTime.MinValue;

        private sealed class BadgeRequest
        {
            public string Site;              // null = tất cả Site được cấp
            public List<string> Sites;
            public bool ReadOrders, ReadRequests;
        }

        private sealed class BadgeResult
        {
            public string Site;
            public readonly ComponentFlowBadgeSource Source = new ComponentFlowBadgeSource();
            public readonly List<string> Errors = new List<string>();
        }

        private void ConfigureBadgeWorker()
        {
            _site.SiteChanged += (s, e) =>
            {
                _partNo.Text = string.Empty;
                _lotNo.Text = string.Empty;
                _traceLot.Text = string.Empty;
                _traceSite.SiteCode = ComboText(_site);
                LoadStock();
                UpdateContextPanel();
                RequestBadgeReload();
            };
            _badgeWorker.DoWork += (s, e) => e.Result = LoadBadgeSource((BadgeRequest)e.Argument);
            _badgeWorker.RunWorkerCompleted += (s, e) =>
            {
                if (IsDisposed || Disposing) return;
                // Có yêu cầu mới trong lúc đang nạp (đổi Site, vừa chuyển trạng thái PO...): bỏ kết quả cũ, đếm lại.
                if (_badgeReloadPending) { _badgeReloadPending = false; RequestBadgeReload(); return; }
                if (e.Error != null) { SetStatus("Không đếm được việc trên sơ đồ: " + e.Error.GetBaseException().Message); return; }
                ApplyBadges((BadgeResult)e.Result);
            };
        }

        /// <summary>Đếm lại trên luồng nền; chỉ đọc, không đụng tới lưới và bộ lọc đang xem.</summary>
        private void RequestBadgeReload()
        {
            if (_siteCodes.Count == 0 || IsDisposed) return;
            if (_badgeWorker.IsBusy) { _badgeReloadPending = true; return; }
            string site = ComboText(_site);
            _badgeLoadedAtUtc = DateTime.UtcNow;
            _badgeWorker.RunWorkerAsync(new BadgeRequest
            {
                Site = site,
                Sites = site == null ? new List<string>(_siteCodes) : new List<string> { site },
                ReadOrders = Can(FnPo, "VIEW"),
                ReadRequests = Can(FnDemand, "VIEW")
            });
        }

        private BadgeResult LoadBadgeSource(BadgeRequest request)
        {
            var result = new BadgeResult { Site = request.Site };
            Action<string, Action> read = (what, load) =>
            {
                try { load(); }
                catch (Exception ex) { result.Errors.Add(what + ": " + ex.GetBaseException().Message); }
            };

            if (request.ReadOrders) read("PO", () => result.Source.Orders = _po.ListOrders());
            // Tồn đếm theo Site, không theo bộ lọc PartNo / LotNo / Slot ở tab Tồn kho.
            read("Tồn kho PART", () => result.Source.Stock = _stock.Search(new ComponentStockFilter { SiteCode = request.Site }));
            read("Tem LOT", () =>
            {
                IComponentFlowService flow = MesComponentFlowComposition.Create();
                DataTable all = null;
                foreach (string site in request.Sites)
                    all = Append(all, flow.GetSnapshot(site, null, null).Grid);
                result.Source.Lots = all;
            });
            if (request.ReadRequests) read("Yêu cầu linh kiện", () =>
            {
                IComponentRequestService requests = MesComponentRequestComposition.Create();
                DataTable all = null;
                foreach (string site in request.Sites)
                {
                    // "Tất cả Site": bỏ qua Site ngoài phạm vi yêu cầu linh kiện của tài khoản.
                    if (request.Site == null && !UserSession.Current.HasDataScope(FnDemand, "SITE", site, site)) continue;
                    all = Append(all, requests.List(site, null));
                }
                result.Source.Requests = all;
            });
            return result;
        }

        private static DataTable Append(DataTable all, DataTable next)
        {
            if (all == null) return next;
            all.Merge(next);
            return all;
        }

        private void ApplyBadges(BadgeResult result)
        {
            var badges = ComponentFlowBadgeCounter.Count(result.Source, result.Site, DateTime.UtcNow);
            _badgeInfo.Clear();
            foreach (string key in BadgeKeys)
            {
                ComponentFlowBadge badge;
                if (!badges.TryGetValue(key, out badge))
                {
                    _flowMap.SetNodeAlert(key, string.Empty, BadgeBlue);   // không đọc được: giữ biểu tượng "i", không hiện 0
                    _badgeInfo[key] = "Không có số đếm (thiếu quyền hoặc lỗi đọc dữ liệu).";
                    continue;
                }
                Color color = badge.Count == 0 ? BadgeGray
                    : badge.Level == ComponentFlowBadgeLevel.Alert ? BadgeRed
                    : badge.Level == ComponentFlowBadgeLevel.Warn ? BadgeOrange
                    : key == "stock" ? BadgeGreen : BadgeBlue;
                _flowMap.SetNodeAlert(key, badge.Text, color);
                _badgeInfo[key] = badge.Info;
            }
            UpdateFlowMap();   // làm mới tooltip node có kèm số đếm
            if (result.Errors.Count > 0) SetStatus("Không đếm được trên sơ đồ — " + string.Join(" | ", result.Errors));
        }

        private string Tip(string key, string text)
        {
            string info;
            return _badgeInfo.TryGetValue(key, out info) ? text + "\n" + info : text;
        }

        private void FlowNodeClicked(object sender, FlowNodeEventArgs e)
        {
            switch (e.Key)
            {
                case "upload":
                    if (_tabPo == null) return;
                    GoTab(_tabPo);
                    if (_btnUpload.Enabled) _btnUpload.PerformClick();
                    break;
                case "validate": ClickPoAction(_btnValidate); break;
                case "release": ClickPoAction(_btnRelease); break;
                case "receive": GoTab(_tabReceipt); break;
                case "stock": GoTab(_tabStock); break;
                case "transfer": GoTab(_tabTransfer); break;
                case "issue":
                case "wipmove":
                case "request": GoTab(_tabIssue); break;
                case "print": GoTab(_tabReceipt); break;
                case "trace": GoTab(_tabTrace); break;
            }
        }

        private void ClickPoAction(SimpleButton button)
        {
            if (_tabPo == null) return;
            if (button.Enabled) { button.PerformClick(); return; }
            GoTab(_tabPo);
            SetStatus("Chọn một PO ở trạng thái phù hợp trong danh sách để thực hiện bước này.");
        }

        private void GoTab(XtraTabPage page)
        {
            if (page == null) return;
            if (page.TabControl == _opsTabs)
            {
                _tabs.SelectedTabPage = _tabOps;
                _opsTabs.SelectedTabPage = page;
            }
            else _tabs.SelectedTabPage = page;
        }

        // ── Nhận ngữ cảnh từ MES CONTROL TOWER - Dòng chảy linh kiện (CHỌN DÒNG LINH KIỆN) ──

        private sealed class PendingContext
        {
            public string Site, PoNo, LotNo, PartNo, Stage;
        }

        private PendingContext _pending;

        /// <summary>
        /// Lưu ngữ cảnh dòng PO / LotNo được chọn ở Control Tower; áp dụng sau khi form nạp xong danh sách
        /// (chọn PO, điền bộ lọc tồn kho theo PartNo / LotNo, mở tab đúng chặng). Chỉ chọn và lọc, không ghi dữ liệu.
        /// </summary>
        public void PreloadContext(string siteCode, string poNo, string lotNo, string partNo, string flowStage)
        {
            _pending = new PendingContext { Site = siteCode, PoNo = poNo, LotNo = lotNo, PartNo = partNo, Stage = flowStage };
            if (IsHandleCreated) ApplyPendingContext();
        }

        private void ApplyPendingContext()
        {
            var ctx = _pending;
            _pending = null;
            if (ctx == null) return;
            try
            {
                if (!string.IsNullOrWhiteSpace(ctx.Site))
                    _site.SiteCode = ctx.Site;   // bỏ qua nếu Site không nằm trong phạm vi / vFVN_Site
                _partNo.Text = ctx.PartNo ?? string.Empty;
                _lotNo.Text = ctx.LotNo ?? string.Empty;
                LoadStock();

                if (_tabPo != null && !string.IsNullOrWhiteSpace(ctx.PoNo))
                {
                    for (int i = 0; i < _poView.RowCount; i++)
                    {
                        object value = _poView.GetRowCellValue(i, "PurchaseOrderNo");
                        if (value != null && string.Equals(Convert.ToString(value), ctx.PoNo, StringComparison.OrdinalIgnoreCase))
                        {
                            _poView.FocusedRowHandle = i;
                            break;
                        }
                    }
                }

                XtraTabPage target;
                switch (ctx.Stage)
                {
                    case "PO":
                    case "LABEL": target = _tabPo; break;
                    case "RECEIPT": target = _tabReceipt ?? _tabStock; break;
                    case "REQUEST":
                    case "ISSUE": target = _tabIssue ?? _tabStock; break;
                    case "STOCK": target = _tabStock; break;
                    default: target = _tabFlow; break;
                }
                GoTab(target ?? _tabFlow);
                UpdateFlowMap();
                SetStatus("Đã nạp ngữ cảnh từ Control Tower: PO " + ctx.PoNo +
                    (string.IsNullOrWhiteSpace(ctx.LotNo) ? string.Empty : " / LotNo " + ctx.LotNo) + ".");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        // ── Tab 0: Yêu cầu mua hàng ──

        private void BuildPoTab(XtraTabPage page)
        {
            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, WrapContents = false, Padding = new Padding(4, 6, 0, 0) };
            bar.Controls.Add(Cap("Trạng thái"));
            ConfigureCombo(_poFilter, 200);
            _poFilter.Properties.Items.Add("(Tất cả)");
            foreach (int code in new[] { 0, 10, 20, 30, 40, 50, 900 }) _poFilter.Properties.Items.Add(ComponentPoStatus.Text(code));
            _poFilter.SelectedIndex = 0;
            _poFilter.SelectedIndexChanged += (s, e) => ApplyPoFilter();
            bar.Controls.Add(_poFilter);
            bar.Controls.Add(MakeButton("Tải lại", 80, (s, e) => LoadPoOrders()));
            SetupButton(_btnUpload, "Upload Excel PO…", 130, UploadClick, Can(FnPo, "CREATE"));
            bar.Controls.Add(_btnUpload);
            SetupButton(_btnTemplate, "Tải template PO…", 130, TemplateClick, Can(FnPo, "CREATE"));
            bar.Controls.Add(_btnTemplate);
            SetupButton(_btnReceiveSelected, "Nhận hàng PO đã chọn…", 190, ReceiveSelectedPo, Can(FnReceipt, "CONFIRM"));
            bar.Controls.Add(_btnReceiveSelected);
            SetupButton(_btnOpenPoDetail, "Mở hồ sơ PO (8 khu vực)…", 190, OpenSelectedPoDetail, false);
            bar.Controls.Add(_btnOpenPoDetail);
            ConfigureAction(_btnValidate, "Kiểm tra PO", 110, ComponentPoStatus.Validated);
            ConfigureAction(_btnRelease, "Phát hành PO + tem HU", 205, ComponentPoStatus.Released);
            ConfigureAction(_btnClose, "Đóng PO", 90, ComponentPoStatus.Closed);
            ConfigureAction(_btnCancel, "Hủy PO", 90, ComponentPoStatus.Cancelled);
            bar.Controls.AddRange(new Control[] { _btnValidate, _btnRelease, _btnClose, _btnCancel });

            ConfigureView(_poGrid, _poView);
            _poView.OptionsView.ShowAutoFilterRow = true;
            _poView.FocusedRowChanged += (s, e) => OnPoSelected();
            _poView.DoubleClick += (s, e) => OpenSelectedPoDetail(null, EventArgs.Empty);
            _poView.FocusedRowChanged += (s, e) => UpdateFlowMap();
            _poView.RowStyle += PoRowStyle;

            ConfigureView(_poLinesGrid, _poLinesView);
            ConfigureView(_poEventsGrid, _poEventsView);
            ConfigureView(_poLotsGrid, _poLotsView);
            _poLotsView.OptionsView.ShowAutoFilterRow = true;

            var detailTabs = new XtraTabControl { Dock = DockStyle.Fill };
            var linesPage = new XtraTabPage { Text = "Dòng PO / kế hoạch nhận" };
            var lotsPage = new XtraTabPage { Text = "LOT nhận hàng / thùng thực nhận" };
            var historyPage = new XtraTabPage { Text = "Lịch sử PO" };
            linesPage.Controls.Add(_poLinesGrid);
            lotsPage.Controls.Add(_poLotsGrid);
            historyPage.Controls.Add(_poEventsGrid);
            detailTabs.TabPages.AddRange(new[] { linesPage, lotsPage, historyPage });

            var split = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = false, SplitterPosition = 300 };
            split.Panel1.Controls.Add(_poGrid);
            split.Panel2.Controls.Add(detailTabs);

            page.Controls.Add(split);
            page.Controls.Add(bar);
        }

        private void ConfigureAction(SimpleButton button, string text, int width, int toStatus)
        {
            SetupButton(button, text, width, TransitionClick, false);
            button.Tag = toStatus;
        }

        private void PoRowStyle(object sender, DevExpress.XtraGrid.Views.Grid.RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            object code = _poView.GetRowCellValue(e.RowHandle, "StatusCode");
            if (code == null || code == DBNull.Value) return;
            int status = Convert.ToInt32(code);
            if (status == ComponentPoStatus.Cancelled) e.Appearance.ForeColor = Color.Gray;
            else if (status == ComponentPoStatus.PartiallyReceived) e.Appearance.ForeColor = Color.DarkOrange;
            else if (status == ComponentPoStatus.Received || status == ComponentPoStatus.Closed) e.Appearance.ForeColor = Color.DarkGreen;
        }

        // ── Tab 1: Nhận linh kiện ──

        private void BuildReceiptTab(XtraTabPage page)
        {
            var panel = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, Padding = new Padding(16), WrapContents = false };
            panel.Controls.Add(InfoLabel(
                "Nhận linh kiện từ nhà cung cấp: chọn/quét mã LOT nhận hàng nội bộ (QR FVN v3) của PO đã phát hành, chọn slot PART đích. " +
                "Mã LOT này không phải tem thùng vật lý; HU và tem thùng thực nhận được phát hành tại bước xác nhận nhận hàng."));
            panel.Controls.Add(InfoLabel(Can(FnReceipt, "CONFIRM")
                ? "Quyền xác nhận nhận hàng: có."
                : "Quyền xác nhận nhận hàng: KHÔNG (chỉ xem danh sách)."));
            panel.Controls.Add(MakeButton("Mở Kiểm kê hàng về (QR)…", 240, (s, e) =>
                OpenGuarded(() => FormWindowManager.ShowSingle(this, () => new FormKiemKeHangVeList()), "Kiểm kê hàng về")));
            if (Can(FnReceipt, "CONFIRM"))
                panel.Controls.Add(MakeButton("In lại tem HU theo QR…", 220, (s, e) =>
                    OpenGuarded(() => new FormComponentHuLabelReprint(_siteCodes).ShowDialog(this), "In lại tem HU linh kiện")));
            page.Controls.Add(panel);
        }

        // ── Tab 2: Tồn kho ──

        private void BuildStockTab(XtraTabPage page)
        {
            var filters = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Padding = new Padding(4, 2, 0, 0) };
            filters.Controls.Add(Cap("Site"));
            _site.Width = 150; filters.Controls.Add(_site);
            filters.Controls.Add(Cap("PartNo"));
            _partNo.Width = 150; filters.Controls.Add(_partNo);
            filters.Controls.Add(Cap("LOT"));
            _lotNo.Width = 200; filters.Controls.Add(_lotNo);
            filters.Controls.Add(Cap("Slot / giá đỡ / vị trí"));
            _slotText.Width = 160; filters.Controls.Add(_slotText);
            _includeZero.Text = "Gồm tồn = 0"; _includeZero.Width = 110; _includeZero.Margin = new Padding(8, 4, 0, 0);
            filters.Controls.Add(_includeZero);
            filters.Controls.Add(MakeButton("Tìm", 80, (s, e) => LoadStock()));
            foreach (var box in new[] { _partNo, _lotNo, _slotText })
                box.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; LoadStock(); } };
            var filterGroup = new GroupControl { Text = "Tra cứu tồn kho theo PartNo / LOT / Site / Slot", Dock = DockStyle.Top, Height = 74 };
            filters.Dock = DockStyle.Fill;
            filterGroup.Controls.Add(filters);

            var actions = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 44, WrapContents = false, Padding = new Padding(4, 6, 0, 0) };
            SetupButton(_btnToTransfer, "Điều chuyển LOT đã chọn →", 200, (s, e) => StartTransferFromSelection(), false);
            SetupButton(_btnToTrace, "Truy xuất LOT đã chọn →", 200, (s, e) => StartTraceFromSelection(), false);
            SetupButton(_btnShowTems, "Xem tem của LOT đã chọn", 200, (s, e) => ShowTemsOfSelection(), false);
            actions.Controls.Add(_btnToTransfer);
            actions.Controls.Add(_btnToTrace);
            actions.Controls.Add(_btnShowTems);

            ConfigureView(_stockGrid, _stockView);
            _stockView.OptionsView.ShowAutoFilterRow = true;
            _stockView.OptionsView.ShowFooter = true;
            _stockView.FocusedRowChanged += (s, e) => UpdateStockButtons();
            _stockView.RowCellStyle += StockRowCellStyle;
            _stockView.DoubleClick += (s, e) => { if (_btnToTransfer.Enabled) StartTransferFromSelection(); };

            page.Controls.Add(_stockGrid);
            page.Controls.Add(actions);
            page.Controls.Add(filterGroup);
        }

        private void StockRowCellStyle(object sender, RowCellStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            object avail = _stockView.GetRowCellValue(e.RowHandle, "AvailableQty");
            object state = _stockView.GetRowCellValue(e.RowHandle, "StockState");
            if (state != null && state != DBNull.Value &&
                !string.Equals(Convert.ToString(state), "AVAILABLE", StringComparison.OrdinalIgnoreCase))
                e.Appearance.ForeColor = Color.DarkOrange;
            else if (avail != null && avail != DBNull.Value && Convert.ToDecimal(avail) <= 0)
                e.Appearance.ForeColor = Color.Gray;
        }

        // ── Tab 3: Điều chuyển LOT ──

        private void BuildTransferTab(XtraTabPage page)
        {
            _xferSource.Dock = DockStyle.Top;
            _xferSource.AutoSizeMode = LabelAutoSizeMode.None;
            _xferSource.Height = 54;
            _xferSource.Padding = new Padding(8);
            _xferSource.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _xferSource.Text = "Chưa chọn LOT nguồn. Vào tab \"2. Tồn kho PART\", chọn một dòng tồn rồi bấm \"Điều chuyển LOT đã chọn\".";

            var form = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 48, WrapContents = false, Padding = new Padding(4, 8, 0, 0) };
            form.Controls.Add(Cap("Slot đích"));
            _toSlot.Width = 340;
            _toSlot.Properties.NullText = "Chọn slot PART đích";
            _toSlot.Properties.Columns.Add(new LookUpColumnInfo("SlotDisplay", "Slot"));
            _toSlot.Properties.DisplayMember = "SlotDisplay";
            _toSlot.Properties.ValueMember = "SlotId";
            _toSlot.Properties.ShowHeader = false;
            _toSlot.Properties.SearchMode = SearchMode.AutoComplete;
            form.Controls.Add(_toSlot);
            form.Controls.Add(Cap("Số lượng"));
            _xferQty.Width = 110; ConfigureQty(_xferQty); form.Controls.Add(_xferQty);
            form.Controls.Add(Cap("Lý do"));
            _xferReason.Width = 260; _xferReason.Properties.MaxLength = 300; form.Controls.Add(_xferReason);
            form.Controls.Add(Cap("Số phiếu"));
            _xferNo.Width = 190; _xferNo.Properties.ReadOnly = true; form.Controls.Add(_xferNo);
            SetupButton(_btnTransfer, "ĐIỀU CHUYỂN", 140, TransferClick, false);
            _btnTransfer.Height = 32;
            form.Controls.Add(_btnTransfer);

            ConfigureView(_xferGrid, _xferView);

            page.Controls.Add(Group("Phiếu điều chuyển gần đây của Site", _xferGrid));
            page.Controls.Add(form);
            page.Controls.Add(_xferSource);
        }

        // ── Tab 4: Xuất theo nhu cầu ──

        private void BuildIssueTab(XtraTabPage page)
        {
            var panel = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, Padding = new Padding(16), WrapContents = false };
            panel.Controls.Add(InfoLabel(
                "Xuất linh kiện theo nhu cầu sản xuất: chọn kế hoạch theo ca, tạo yêu cầu linh kiện theo BOM, " +
                "rồi xuất PART → WIP từ LOT/slot nguồn. Màn hình này cần đồng thời quyền xem nhu cầu linh kiện " +
                "(MES.COMPONENT_DEMAND) và quyền xuất PART → WIP (MES.COMPONENT_ISSUE)."));
            panel.Controls.Add(InfoLabel(
                "Quy tắc tem thùng (HU) giai đoạn 1: mỗi lần xuất sang WIP phải xuất TOÀN BỘ số lượng còn lại của thùng, " +
                "và sản xuất phải tiêu hao toàn bộ số lượng WIP của thùng đó. Nếu chỉ cần xuất một phần, " +
                "hãy TÁCH THÙNG trước (Chi tiết PO → tab 6 \"Tách / ghép thùng\"), rồi xuất thùng con. " +
                "Hệ thống sẽ từ chối xuất lẻ (mã lỗi 60060 / 60061)."));
            panel.Controls.Add(InfoLabel("Tạo yêu cầu: " + (Can(FnDemand, "CREATE") ? "có" : "không") +
                "   |   Xác nhận xuất: " + (Can(FnIssue, "CONFIRM") ? "có" : "không")));
            panel.Controls.Add(MakeButton("Mở Yêu cầu / Xuất linh kiện PART → WIP…", 320, (s, e) =>
                OpenGuarded(() => FormWindowManager.ShowSingle(this, () => new FormYeuCauVaXuatLinhKien()), "Yêu cầu / Xuất linh kiện")));
            page.Controls.Add(panel);
        }

        // ── Tab 5: Truy xuất ──

        private void BuildTraceTab(XtraTabPage page)
        {
            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, WrapContents = false, Padding = new Padding(4, 6, 0, 0) };
            bar.Controls.Add(Cap("LOT"));
            _traceLot.Width = 260; bar.Controls.Add(_traceLot);
            bar.Controls.Add(Cap("Site"));
            _traceSite.Width = 150; bar.Controls.Add(_traceSite);
            bar.Controls.Add(Cap("Chiều"));
            ConfigureCombo(_traceDirection, 260);
            _traceDirection.Properties.Items.Add("Linh kiện → thành phẩm (DOWNSTREAM)");
            _traceDirection.Properties.Items.Add("Thành phẩm → linh kiện (UPSTREAM)");
            _traceDirection.SelectedIndex = 0;
            bar.Controls.Add(_traceDirection);
            bar.Controls.Add(MakeButton("Truy xuất", 100, (s, e) => RunTrace()));
            _traceLot.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; RunTrace(); } };

            ConfigureView(_traceGrid, _traceView);
            page.Controls.Add(_traceGrid);
            page.Controls.Add(bar);
        }

        // ───────────────────────── Nạp dữ liệu ─────────────────────────

        private void InitialLoad()
        {
            try
            {
                DataTable sites = _stock.ListSites();
                FillSiteCombo(_site, sites, true);
                FillSiteCombo(_traceSite, sites, false);
                _siteCodes.Clear();
                foreach (DataRow row in sites.Rows) _siteCodes.Add(Convert.ToString(row["SiteCode"]));
                if (_tabPo != null) LoadPoOrders();
                LoadStock();
                ApplyPendingContext();
                RequestBadgeReload();
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        /// <summary>
        /// Nạp lookup Site chuẩn (dbo.vFVN_Site) từ danh sách Site mà service tồn kho đã lọc theo quyền của tài khoản.
        /// </summary>
        private static void FillSiteCombo(PCTP.Shared.MesControls.FvnSiteLookupEdit combo, DataTable sites, bool includeAll)
        {
            var codes = new System.Collections.Generic.List<string>();
            foreach (DataRow row in sites.Rows) codes.Add(Convert.ToString(row["SiteCode"]));
            combo.LoadCodes(codes, includeAll);
            if (!string.IsNullOrEmpty(combo.LastError)) throw new InvalidOperationException(combo.LastError);
        }

        /// <summary>Site đang chọn; null khi chọn "Tất cả Site" hoặc chưa có Site.</summary>
        private static string ComboText(PCTP.Shared.MesControls.FvnSiteLookupEdit combo)
        {
            string code = combo.SiteCode;
            return string.IsNullOrWhiteSpace(code) ? null : code.Trim();
        }

        private static string ComboText(ComboBoxEdit combo)
        {
            string text = Convert.ToString(combo.EditValue);
            return string.IsNullOrWhiteSpace(text) ? null : text.Trim();
        }

        private void SetStatus(string text)
        {
            // Thanh trạng thái đáy: thông báo nghiệp vụ/lỗi hiện màu vàng như màn hình thiết kế.
            _statusBar.IsWarning = true;
            _statusBar.Message = text;
        }

        private void OpenGuarded(Action open, string title)
        {
            try { open(); }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        // ── PO ──

        private void LoadPoOrders()
        {
            try
            {
                _poTable = _po.ListOrders();
                if (!_poTable.Columns.Contains("StatusText"))
                    _poTable.Columns.Add("StatusText", typeof(string));
                foreach (DataRow row in _poTable.Rows)
                    row["StatusText"] = ComponentPoStatus.Text(Convert.ToInt32(row["StatusCode"]));
                ApplyPoFilter();
                SetStatus("Đã tải " + _poTable.Rows.Count + " yêu cầu mua hàng.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void ApplyPoFilter()
        {
            if (_poTable == null) return;
            long keep = SelectedPoId();
            var view = new DataView(_poTable);
            if (_poFilter.SelectedIndex > 0)
                view.RowFilter = "StatusText = '" + Convert.ToString(_poFilter.EditValue).Replace("'", "''") + "'";
            _poDetailFor = -1;
            _poGrid.DataSource = view;
            FormatPoColumns();
            if (keep > 0) FocusPo(keep);
            OnPoSelected();
        }

        private void FormatPoColumns()
        {
            HideAll(_poView);
            Cfg(_poView, "StatusText", "Trạng thái", 170, null, 0);
            Cfg(_poView, "SiteCode", "Site", 70, null, 1);
            Cfg(_poView, "PurchaseOrderNo", "Số PO", 120, null, 2);
            Cfg(_poView, "OrderDate", "Ngày đặt", 90, "dd/MM/yyyy", 3);
            Cfg(_poView, "SupplierCode", "Mã NCC", 90, null, 4);
            Cfg(_poView, "SupplierName", "Nhà cung cấp", 260, null, 5);
            Cfg(_poView, "LineCount", "Số dòng", 70, "#,##0", 6);
            Cfg(_poView, "OrderQty", "SL đặt", 90, "#,##0.###", 7);
            Cfg(_poView, "ReceivedQty", "SL đã nhận", 90, "#,##0.###", 8);
            Cfg(_poView, "CreatedBy", "Người tạo", 120, null, 9);
            Cfg(_poView, "CreatedAtUtc", "Tạo lúc (UTC)", 130, "dd/MM/yyyy HH:mm", 10);
            Cfg(_poView, "LastUpdateUtc", "Cập nhật (UTC)", 130, "dd/MM/yyyy HH:mm", 11);
            Cfg(_poView, "Remarks", "Ghi chú", 260, null, 12);
        }

        private long SelectedPoId()
        {
            DataRow row = _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            return row == null || row["PurchaseOrderId"] == DBNull.Value ? 0 : Convert.ToInt64(row["PurchaseOrderId"]);
        }

        private void FocusPo(long id)
        {
            for (int i = 0; i < _poView.DataRowCount; i++)
            {
                object v = _poView.GetRowCellValue(i, "PurchaseOrderId");
                if (v != null && v != DBNull.Value && Convert.ToInt64(v) == id)
                {
                    _poView.FocusedRowHandle = i;
                    return;
                }
            }
        }

        private void OnPoSelected()
        {
            DataRow row = _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            int status = row == null ? -1 : Convert.ToInt32(row["StatusCode"]);
            IReadOnlyList<WorkflowTransition> actions = new List<WorkflowTransition>();
            try
            {
                if (row != null) actions = _po.GetAvailableActions(status);
            }
            catch (Exception ex) { SetStatus(ex.Message); }

            foreach (var button in new[] { _btnValidate, _btnRelease, _btnClose, _btnCancel })
            {
                int target = (int)button.Tag;
                string need = ComponentPoStatus.RequiredAction(target);
                button.Enabled = row != null && actions.Any(a => a.ToStatus == target) && Can(FnPo, need);
            }
            _btnOpenPoDetail.Enabled = row != null;
            _btnReceiveSelected.Enabled = row != null && Can(FnReceipt, "CONFIRM")
                && (status == ComponentPoStatus.Released || status == ComponentPoStatus.PartiallyReceived);
            // Đóng PO khi chưa nhận đủ là "đóng sớm" → đổi nhãn cho rõ.
            _btnClose.Text = status == ComponentPoStatus.PartiallyReceived ? "Đóng sớm PO" : "Đóng PO";

            if (row == null)
            {
                _poDetailFor = -1;
                _poLinesGrid.DataSource = null;
                _poEventsGrid.DataSource = null;
                _poLotsGrid.DataSource = null;
                _btnReceiveSelected.Enabled = false;
                return;
            }
            long id = Convert.ToInt64(row["PurchaseOrderId"]);
            // Chỉ nạp lại chi tiết khi đổi PO; LoadPoOrders/ApplyPoFilter đặt _poDetailFor = -1 nên sau mỗi
            // lần chuyển trạng thái hoặc tải lại, dòng hàng và lịch sử workflow luôn được nạp mới.
            if (id == _poDetailFor) return;
            _poDetailFor = id;
            try
            {
                _poLinesGrid.DataSource = _po.ListLines(id);
                HideAll(_poLinesView);
                Cfg(_poLinesView, "LineNo", "Dòng", 60, null, 0);
                Cfg(_poLinesView, "PartNo", "PartNo", 150, null, 1);
                Cfg(_poLinesView, "PartDescription", "Mô tả", 220, null, 2);
                Cfg(_poLinesView, "UnitCode", "ĐVT", 55, null, 3);
                Cfg(_poLinesView, "NeedByDate", "Cần trước ngày", 100, "dd/MM/yyyy", 4);
                Cfg(_poLinesView, "OrderQty", "SL đặt", 90, "#,##0.###", 5);
                Cfg(_poLinesView, "ReceivedQty", "SL đã nhận", 90, "#,##0.###", 6);
                Cfg(_poLinesView, "RemainingQty", "SL còn lại", 90, "#,##0.###", 7);
                Cfg(_poLinesView, "LotCount", "Số LOT/tem", 80, "#,##0", 8);

                DataTable events = _po.ListEvents(id);
                events.Columns.Add("FromText", typeof(string));
                events.Columns.Add("ToText", typeof(string));
                foreach (DataRow e in events.Rows)
                {
                    e["FromText"] = e["FromStatus"] == DBNull.Value ? string.Empty : ComponentPoStatus.Text(Convert.ToInt32(e["FromStatus"]));
                    e["ToText"] = ComponentPoStatus.Text(Convert.ToInt32(e["ToStatus"]));
                }
                _poEventsGrid.DataSource = events;
                HideAll(_poEventsView);
                Cfg(_poEventsView, "OccurredAtUtc", "Lúc (UTC)", 130, "dd/MM/yyyy HH:mm", 0);
                Cfg(_poEventsView, "ActionName", "Hành động", 120, null, 1);
                Cfg(_poEventsView, "FromText", "Từ", 150, null, 2);
                Cfg(_poEventsView, "ToText", "Đến", 150, null, 3);
                Cfg(_poEventsView, "ActorCode", "Người thao tác", 120, null, 4);
                Cfg(_poEventsView, "Reason", "Lý do", 240, null, 5);

                try
                {
                    _poLotsGrid.DataSource = _po.ListLotReceipts(id);
                    HideAll(_poLotsView);
                    Cfg(_poLotsView, "InternalLotNo", "Mã LOT nội bộ", 180, null, 0);
                    Cfg(_poLotsView, "ReceiptQr", "QR nhận hàng nội bộ", 240, null, 1);
                    Cfg(_poLotsView, "IssuedQty", "SL theo PO", 90, "#,##0.###", 2);
                    Cfg(_poLotsView, "PackQty", "SL / thùng theo quy cách", 110, "#,##0.###", 3);
                    Cfg(_poLotsView, "ReceivedQty", "SL đã nhận", 90, "#,##0.###", 4);
                    Cfg(_poLotsView, "LotStatus", "Trạng thái LOT", 110, null, 5);
                    Cfg(_poLotsView, "ReceiptNo", "Phiếu nhận", 150, null, 6);
                    Cfg(_poLotsView, "ReceiptQty", "SL lần nhận", 90, "#,##0.###", 7);
                    Cfg(_poLotsView, "ReceivedAtUtc", "Nhận lúc (UTC)", 130, "dd/MM/yyyy HH:mm", 8);
                    Cfg(_poLotsView, "ContainerCode", "Mã thùng HU", 180, null, 9);
                    Cfg(_poLotsView, "ReceivedHuQr", "QR thùng HU", 260, null, 10);
                    Cfg(_poLotsView, "HandlingUnitStatus", "Trạng thái thùng", 110, null, 11);
                    Cfg(_poLotsView, "LifecycleState", "Quá trình sử dụng", 130, null, 12);
                    Cfg(_poLotsView, "PrintStatus", "Trạng thái tem", 100, null, 13);
                    Cfg(_poLotsView, "PrintedAtUtc", "In lúc (UTC)", 130, "dd/MM/yyyy HH:mm", 14);
                }
                catch (Exception lotEx)
                {
                    _poLotsGrid.DataSource = null;
                    SetStatus("Chưa tải được LOT/thùng thực nhận của PO: " + lotEx.Message);
                }
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }


        private void OpenSelectedPoDetail(object sender, EventArgs e)
        {
            DataRow row = _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            if (row == null) return;
            try
            {
                long id = Convert.ToInt64(row["PurchaseOrderId"]);
                string site = Convert.ToString(row["SiteCode"]);
                string poNo = Convert.ToString(row["PurchaseOrderNo"]);
                string supplierCode = row.Table.Columns.Contains("SupplierCode") && row["SupplierCode"] != DBNull.Value ? Convert.ToString(row["SupplierCode"]) : string.Empty;
                string supplierName = row.Table.Columns.Contains("SupplierName") && row["SupplierName"] != DBNull.Value ? Convert.ToString(row["SupplierName"]) : string.Empty;
                DateTime orderDate = Convert.ToDateTime(row["OrderDate"]);
                int status = Convert.ToInt32(row["StatusCode"]);
                string createdBy = row.Table.Columns.Contains("CreatedBy") && row["CreatedBy"] != DBNull.Value ? Convert.ToString(row["CreatedBy"]) : string.Empty;
                using (var form = new FormComponentPurchaseOrderDetail(_po, id, site, poNo, supplierCode, supplierName, orderDate, status, createdBy))
                    form.ShowDialog(this);
                LoadPoOrders();
                FocusPo(id);
            }
            catch (Exception ex)
            {
                SetStatus("Không mở được hồ sơ PO: " + ex.Message);
                XtraMessageBox.Show(this, ex.Message, "Hồ sơ PO linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void ReceiveSelectedPo(object sender, EventArgs e)
        {
            DataRow row = _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            if (row == null) return;
            int status = Convert.ToInt32(row["StatusCode"]);
            if (status != ComponentPoStatus.Released && status != ComponentPoStatus.PartiallyReceived)
            {
                XtraMessageBox.Show(this, "PO phải được phát hành và còn số lượng cần nhận.", "Nhận hàng PO",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            long id = Convert.ToInt64(row["PurchaseOrderId"]);
            string site = Convert.ToString(row["SiteCode"]);
            string poNo = Convert.ToString(row["PurchaseOrderNo"]);
            DateTime orderDate = Convert.ToDateTime(row["OrderDate"]);
            string createdBy = row["CreatedBy"] == DBNull.Value ? string.Empty : Convert.ToString(row["CreatedBy"]);
            OpenGuarded(() => FormKiemKeHangVeScan.OpenForPurchaseOrder(this, id, site, poNo, orderDate, createdBy), "Nhận linh kiện");
            LoadPoOrders();
            FocusPo(id);
        }

        private void UploadClick(object sender, EventArgs e)
        {
            try
            {
                // Shared with the "Phiếu đặt hàng linh kiện" screen so both show the same confirmation.
                string status = ComponentPoUploadFlow.Run(this, _po);
                if (status == null) return;   // cancelled
                SetStatus(status);
                LoadPoOrders();
                RequestBadgeReload();
            }
            catch (Exception ex)
            {
                SetStatus("Upload thất bại: " + ex.Message);
                XtraMessageBox.Show(this, ex.Message, ComponentPoUploadFlow.Title, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void TemplateClick(object sender, EventArgs e)
        {
            try
            {
                string status = PCTP.Shared.Helpers.ExcelTemplateFlow.Run(this, ComponentPoTemplateDefinition.Create());
                if (status != null) SetStatus(status);
            }
            catch (Exception ex)
            {
                SetStatus("Không tạo được template: " + ex.Message);
                XtraMessageBox.Show(this, ex.Message, "Tải template PO", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void TransitionClick(object sender, EventArgs e)
        {
            var button = (SimpleButton)sender;
            int toStatus = (int)button.Tag;
            DataRow row = _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            if (row == null) return;
            long id = Convert.ToInt64(row["PurchaseOrderId"]);
            int from = Convert.ToInt32(row["StatusCode"]);
            string poNo = Convert.ToString(row["PurchaseOrderNo"]);
            try
            {
                string reason = null;
                bool needReason = toStatus == ComponentPoStatus.Cancelled ||
                    (toStatus == ComponentPoStatus.Closed && from == ComponentPoStatus.PartiallyReceived);
                if (needReason)
                {
                    reason = XtraInputBox.Show("Nhập lý do (bắt buộc):", button.Text + " " + poNo, string.Empty);
                    if (string.IsNullOrWhiteSpace(reason)) return;
                    reason = reason.Trim();
                }
                else
                {
                    string ask = toStatus == ComponentPoStatus.Released
                        ? "Phát hành PO " + poNo + ", cấp sẵn tem HU theo quy cách đóng gói và chuẩn bị bộ tem 16 tem/A4 gửi nhà cung cấp?"
                        : button.Text + " cho PO " + poNo + "?";
                    if (XtraMessageBox.Show(this, ask, "Workflow PO", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                        return;
                }

                DataTable result = _po.Transition(id, from, toStatus, reason);
                string text = "PO " + poNo + " → " + ComponentPoStatus.Text(toStatus) + ".";
                if (toStatus == ComponentPoStatus.Released)
                    text += PCTP.Modules.KhoLinhKien.ComponentPoLabelFlow.AfterRelease(this, id, poNo);
                LoadPoOrders();
                FocusPo(id);
                SetStatus(text);
                RequestBadgeReload();
            }
            catch (Exception ex)
            {
                SetStatus(ex.Message);
                XtraMessageBox.Show(this, ex.Message, "Workflow PO", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                LoadPoOrders();
                FocusPo(id);
            }
        }

        // ── Tồn kho ──

        private void LoadStock()
        {
            try
            {
                var filter = new ComponentStockFilter
                {
                    SiteCode = ComboText(_site),
                    PartNo = _partNo.Text,
                    LotNo = _lotNo.Text,
                    SlotText = _slotText.Text,
                    IncludeZero = _includeZero.Checked
                };
                DataTable table = _stock.Search(filter);
                _stockGrid.DataSource = table;
                FormatStockColumns();
                decimal onHand = table.AsEnumerable().Sum(r => Convert.ToDecimal(r["OnHandQty"]));
                SetStatus(table.Rows.Count + " dòng tồn, tổng tồn " + onHand.ToString("N3", CultureInfo.CurrentCulture) +
                    (table.Rows.Count >= 5000 ? " (đã giới hạn 5000 dòng, hãy lọc thêm)" : string.Empty));
                UpdateStockButtons();
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void FormatStockColumns()
        {
            HideAll(_stockView);
            Cfg(_stockView, "SiteCode", "Site", 60, null, 0);
            Cfg(_stockView, "PartNo", "PartNo", 150, null, 1);
            Cfg(_stockView, "LotNo", "LOT", 220, null, 2);
            Cfg(_stockView, "LotStatus", "Trạng thái LOT", 100, null, 3);
            Cfg(_stockView, "SupplierCode", "Mã NCC", 80, null, 4);
            Cfg(_stockView, "PurchaseOrderNo", "Số PO", 140, null, 5);
            Cfg(_stockView, "TemCount", "Số tem còn hàng", 80, "#,##0", 6);
            Cfg(_stockView, "WarehouseName", "Kho", 120, null, 7);
            Cfg(_stockView, "RackName", "Giá đỡ", 90, null, 8);
            Cfg(_stockView, "SlotNumber", "Slot", 60, null, 9);
            Cfg(_stockView, "LocationNo", "Vị trí MES", 110, null, 10);
            Cfg(_stockView, "StockState", "Trạng thái tồn", 100, null, 11);
            Cfg(_stockView, "OnHandQty", "Tồn", 90, "#,##0.###", 12);
            Cfg(_stockView, "ReservedQty", "Giữ chỗ", 90, "#,##0.###", 13);
            Cfg(_stockView, "AvailableQty", "Khả dụng", 90, "#,##0.###", 14);
            Cfg(_stockView, "UpdatedAtUtc", "Cập nhật (UTC)", 130, "dd/MM/yyyy HH:mm", 15);

            foreach (string name in new[] { "OnHandQty", "ReservedQty", "AvailableQty" })
            {
                GridColumn col = _stockView.Columns[name];
                if (col == null) continue;
                col.Summary.Clear();
                col.Summary.Add(DevExpress.Data.SummaryItemType.Sum, name, "{0:#,##0.###}");
            }
        }

        private void UpdateStockButtons()
        {
            DataRow row = _stockView.FocusedRowHandle < 0 ? null : _stockView.GetFocusedDataRow();
            bool available = row != null &&
                string.Equals(Convert.ToString(row["StockState"]), "AVAILABLE", StringComparison.OrdinalIgnoreCase) &&
                Convert.ToDecimal(row["AvailableQty"]) > 0;
            _btnToTransfer.Enabled = available && _tabTransfer != null && Can(FnTransfer, "CONFIRM");
            _btnToTrace.Enabled = row != null && _tabTrace != null;
            _btnShowTems.Enabled = row != null;
            UpdateContextPanel();
        }

        /// <summary>221: một LOT gom nhiều tem; hộp thoại này liệt kê từng tem (số tem, PO/dòng, SL phát hành/đã nhận).</summary>
        private void ShowTemsOfSelection()
        {
            DataRow row = _stockView.FocusedRowHandle < 0 ? null : _stockView.GetFocusedDataRow();
            if (row == null) return;
            try
            {
                DataTable tems = _stock.ListTems(Convert.ToInt64(row["MaterialLotId"], CultureInfo.InvariantCulture));
                using (var dlg = new XtraForm
                {
                    Text = "Tem của LOT " + Convert.ToString(row["LotNo"]),
                    Width = 1280,
                    Height = 460,
                    StartPosition = FormStartPosition.CenterParent
                })
                {
                    var grid = new GridControl();
                    var view = FvnGridLocalizer.Attach(new GridView());
                    ConfigureView(grid, view);
                    grid.DataSource = tems;
                    HideAll(view);
                    Cfg(view, "TemNo", "Tem", 50, "#,##0", 0);
                    Cfg(view, "TemKind", "Loại tem", 110, null, 1);
                    Cfg(view, "TemStatus", "Trạng thái", 170, null, 2);
                    Cfg(view, "PartNotIssuedQty", "Còn tại PART", 90, "#,##0.###", 3);
                    Cfg(view, "WipRemainingQty", "Còn tại WIP", 90, "#,##0.###", 4);
                    Cfg(view, "IssuedQty", "SL trên tem", 90, "#,##0.###", 5);
                    Cfg(view, "ReceivedQty", "Đã nhận", 90, "#,##0.###", 6);
                    Cfg(view, "SourceTemQr", "Từ tem (QR)", 200, null, 7);
                    Cfg(view, "DerivedTemQr", "Sinh ra tem (QR)", 200, null, 8);
                    Cfg(view, "OpenCombineNo", "Tem ghép đang giữ", 120, null, 9);
                    Cfg(view, "PurchaseOrderNo", "Số PO", 120, null, 10);
                    Cfg(view, "LineNo", "Dòng", 50, null, 11);
                    Cfg(view, "LotIssueDate", "Ngày phát hành", 100, "dd/MM/yyyy", 12);
                    Cfg(view, "QrPayload", "QR", 240, null, 13);
                    dlg.Controls.Add(grid);
                    dlg.ShowDialog(this);
                }
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        // ── Điều chuyển ──

        private void StartTransferFromSelection()
        {
            DataRow row = _stockView.FocusedRowHandle < 0 ? null : _stockView.GetFocusedDataRow();
            if (row == null || _tabTransfer == null) return;
            try
            {
                string site = Convert.ToString(row["SiteCode"]);
                decimal available = Convert.ToDecimal(row["AvailableQty"]);

                DataTable slots = _stock.ListSlots(site);
                int fromSlot = Convert.ToInt32(row["SlotId"]);
                var view = new DataView(slots) { RowFilter = "SlotId <> " + fromSlot.ToString(CultureInfo.InvariantCulture) };
                _toSlot.Properties.DataSource = view;
                _toSlot.EditValue = null;

                _xferRow = row;
                _xferSource.Text = "Nguồn: Site " + site + "  |  PartNo " + row["PartNo"] + "  |  LOT " + row["LotNo"] + "\r\n" +
                    "Vị trí: " + row["WarehouseName"] + " / " + row["RackName"] + " / Slot " + row["SlotNumber"] +
                    "  |  Khả dụng: " + available.ToString("N3", CultureInfo.CurrentCulture);
                // Tồn khả dụng có thể nhỏ hơn 0.001 (decimal 19,6) nên MinValue không được lớn hơn MaxValue.
                _xferQty.Properties.MinValue = Math.Min(0.001M, available);
                _xferQty.Properties.MaxValue = available;
                _xferQty.Value = available;
                _xferReason.Text = string.Empty;
                _xferKey = Guid.NewGuid().ToString("N");
                _xferFingerprint = string.Empty;
                _xferNo.Text = "CLT-" + DateTime.Now.ToString("yyyyMMddHHmmss", CultureInfo.InvariantCulture) +
                    "-" + _xferKey.Substring(0, 4).ToUpperInvariant();
                _btnTransfer.Enabled = Can(FnTransfer, "CONFIRM");
                LoadTransferHistory(site);
                GoTab(_tabTransfer);
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void LoadTransferHistory(string site)
        {
            _xferGrid.DataSource = _stock.ListTransfers(site);
            HideAll(_xferView);
            Cfg(_xferView, "TransferredAtUtc", "Lúc (UTC)", 130, "dd/MM/yyyy HH:mm", 0);
            Cfg(_xferView, "TransferNo", "Số phiếu", 170, null, 1);
            Cfg(_xferView, "SiteCode", "Site", 60, null, 2);
            Cfg(_xferView, "PartNo", "PartNo", 140, null, 3);
            Cfg(_xferView, "LotNo", "LOT", 200, null, 4);
            Cfg(_xferView, "Quantity", "SL", 90, "#,##0.###", 5);
            Cfg(_xferView, "FromSlot", "Từ slot", 200, null, 6);
            Cfg(_xferView, "ToSlot", "Đến slot", 200, null, 7);
            Cfg(_xferView, "Reason", "Lý do", 220, null, 8);
            Cfg(_xferView, "TransferredBy", "Người thực hiện", 120, null, 9);
        }

        private void TransferClick(object sender, EventArgs e)
        {
            if (_xferRow == null) return;
            try
            {
                if (_toSlot.EditValue == null || _toSlot.EditValue == DBNull.Value)
                    throw new InvalidOperationException("Chọn slot đích.");
                string site = Convert.ToString(_xferRow["SiteCode"]);
                string lot = Convert.ToString(_xferRow["LotNo"]);
                long lotId = Convert.ToInt64(_xferRow["MaterialLotId"]);
                int fromSlot = Convert.ToInt32(_xferRow["SlotId"]);
                int toSlot = Convert.ToInt32(_toSlot.EditValue);
                decimal qty = _xferQty.Value;

                string ask = "Điều chuyển " + qty.ToString("N3", CultureInfo.CurrentCulture) + " của LOT " + lot +
                    "\r\nđến: " + _toSlot.Text + "?";
                if (XtraMessageBox.Show(this, ask, "Điều chuyển LOT", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                    return;

                // Bấm lại cùng một phiếu (mất kết nối...) giữ khóa chống trùng; đổi LOT/slot/số lượng thì cấp khóa mới
                // để không trả nhầm chứng từ cũ.
                string fingerprint = string.Join("|", lotId, fromSlot, toSlot,
                    qty.ToString(CultureInfo.InvariantCulture));
                if (fingerprint != _xferFingerprint)
                {
                    if (_xferFingerprint.Length > 0) _xferKey = Guid.NewGuid().ToString("N");
                    _xferFingerprint = fingerprint;
                }

                DataTable result = _stock.Transfer(site, _xferNo.Text, lotId, fromSlot, toSlot, qty, _xferReason.Text, _xferKey);

                SetStatus("Đã điều chuyển phiếu " + _xferNo.Text + " (giao dịch MES #" + result.Rows[0]["InventoryTransactionId"] + ").");
                _xferRow = null;
                _btnTransfer.Enabled = false;
                _xferSource.Text = "Đã điều chuyển xong. Chọn dòng tồn khác ở tab \"2. Tồn kho PART\" để tiếp tục.";
                _xferKey = Guid.NewGuid().ToString("N");
                _xferFingerprint = string.Empty;
                LoadTransferHistory(site);
                LoadStock();
                RequestBadgeReload();
            }
            catch (Exception ex)
            {
                SetStatus(ex.Message);
                XtraMessageBox.Show(this, ex.Message, "Điều chuyển LOT", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        // ── Truy xuất ──

        private void StartTraceFromSelection()
        {
            DataRow row = _stockView.FocusedRowHandle < 0 ? null : _stockView.GetFocusedDataRow();
            if (row == null || _tabTrace == null) return;
            _traceLot.Text = Convert.ToString(row["LotNo"]);
            string site = Convert.ToString(row["SiteCode"]);
            _traceSite.SiteCode = site;
            _traceDirection.SelectedIndex = 0;
            GoTab(_tabTrace);
            RunTrace();
        }

        private void RunTrace()
        {
            try
            {
                string direction = _traceDirection.SelectedIndex == 1 ? "UPSTREAM" : "DOWNSTREAM";
                DataTable table = _trace.Trace(_traceLot.Text, direction, ComboText(_traceSite));
                _traceGrid.DataSource = table;
                _traceView.BestFitColumns();
                SetStatus("Truy xuất " + (direction == "DOWNSTREAM" ? "linh kiện → thành phẩm" : "thành phẩm → linh kiện") +
                    ": " + table.Rows.Count + " dòng.");
            }
            catch (Exception ex)
            {
                _traceGrid.DataSource = null;
                SetStatus(ex.Message);
            }
        }
    }
}
