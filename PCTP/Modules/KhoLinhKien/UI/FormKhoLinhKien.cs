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
        private readonly SimpleButton _btnReceiveSelected = new SimpleButton();
        private readonly SimpleButton _btnOpenPoDetail = new SimpleButton();
        private readonly SimpleButton _btnUpload = new SimpleButton();
        private readonly SimpleButton _btnTemplate = new SimpleButton();
        private readonly SimpleButton _btnValidate = new SimpleButton();
        private readonly SimpleButton _btnRelease = new SimpleButton();
        private readonly SimpleButton _btnClose = new SimpleButton();
        private readonly SimpleButton _btnCancel = new SimpleButton();
        private DataTable _poTable;

        // Tab 2 - Stock
        private readonly PCTP.Shared.MesControls.FvnSiteLookupEdit _site = new PCTP.Shared.MesControls.FvnSiteLookupEdit();
        private readonly LookUpEdit _partNo = new LookUpEdit();
        private readonly TextEdit _lotNo = new TextEdit();
        private readonly TextEdit _slotText = new TextEdit();
        private readonly CheckEdit _includeZero = new CheckEdit();
        private readonly GridControl _stockGrid = new GridControl();
        private readonly GridView _stockView = FvnGridLocalizer.Attach(new GridView());
        private readonly SimpleButton _btnToTransfer = new SimpleButton();
        private readonly SimpleButton _btnToTrace = new SimpleButton();
        private readonly SimpleButton _btnShowTems = new SimpleButton();
        private readonly SimpleButton _btnHuLifecycle = new SimpleButton();
        private readonly LabelControl _stockSummary = new LabelControl();

        // Tab 3 - Transfer
        private readonly LabelControl _xferSource = new LabelControl();
        private readonly LookUpEdit _toSlot = new LookUpEdit();
        private readonly SpinEdit _xferQty = new SpinEdit();
        private readonly TextEdit _xferReason = new TextEdit();
        private readonly TextEdit _xferNo = new TextEdit();
        private readonly SimpleButton _btnTransfer = new SimpleButton();
        private readonly GridControl _xferGrid = new GridControl();
        private readonly GridView _xferView = FvnGridLocalizer.Attach(new GridView());
        private readonly PCTP.Shared.MesControls.FvnSiteLookupEdit _xferSite = new PCTP.Shared.MesControls.FvnSiteLookupEdit { SyncActiveSite = false };
        private readonly TextEdit _xferPartFilter = new TextEdit();
        private readonly TextEdit _xferLotFilter = new TextEdit();
        private readonly GridControl _xferCandidatesGrid = new GridControl();
        private readonly GridView _xferCandidatesView = FvnGridLocalizer.Attach(new GridView());
        private SimpleButton _btnXferChooseSource;
        private SimpleButton _btnXferRefreshHistory;
        private SimpleButton _btnXferHistoryDetail;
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
        private readonly LabelControl _receiptContext = new LabelControl();
        private readonly LabelControl _receiptPermission = new LabelControl();
        private readonly TextEdit _receiptPoInput = new TextEdit();
        private SimpleButton _btnReceiptOpenSelected;
        private SimpleButton _btnReceiptReprint;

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
            _opsTabs.SelectedPageChanged += (s, e) =>
            {
                if (_opsTabs.SelectedTabPage == _tabStock && !string.IsNullOrWhiteSpace(ComboText(_site)))
                {
                    LoadStockPartLookup();
                    LoadStock();
                }
            };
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
            SetupButton(_btnReceiveSelected, "Mở nhận hàng trong Hồ sơ PO", 220, ReceiveSelectedPo, Can(FnReceipt, "CONFIRM"));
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


            var queueNote = InfoLabel("Đây là danh sách PO liên PO và workflow. Mở một PO bằng nút hoặc double-click để xem dòng hàng, tem, nhận hàng, HU, đối soát và lịch sử trong Hồ sơ PO.");
            var split = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = false, SplitterPosition = 360 };
            split.Panel1.Controls.Add(_poGrid);
            split.Panel2.Controls.Add(queueNote);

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
            var panel = new TableLayoutPanel
            {
                Dock = DockStyle.Fill, AutoScroll = true, Padding = new Padding(12),
                ColumnCount = 1, RowCount = 3, AutoSize = false
            };
            panel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            var contextCard = new GroupControl { Text = "PO nhận hàng", Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(8), Margin = new Padding(0, 0, 0, 8) };
            var contextLayout = new TableLayoutPanel
            {
                Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
                ColumnCount = 2, RowCount = 2, Padding = new Padding(6, 4, 6, 4)
            };
            contextLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            contextLayout.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            contextLayout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            contextLayout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            _receiptContext.AutoSizeMode = LabelAutoSizeMode.Vertical;
            _receiptContext.Dock = DockStyle.Fill;
            _receiptContext.Appearance.Font = new Font("Tahoma", 10F, FontStyle.Bold);
            _receiptContext.Appearance.Options.UseFont = true;
            _receiptPermission.AutoSizeMode = LabelAutoSizeMode.Vertical;
            _receiptPermission.Dock = DockStyle.Fill;
            _receiptPermission.Appearance.ForeColor = Can(FnReceipt, "CONFIRM") ? Color.DarkGreen : Color.DarkOrange;
            _receiptPermission.Appearance.Options.UseForeColor = true;
            _receiptPermission.Text = Can(FnReceipt, "CONFIRM") ? "● Có quyền xác nhận nhận hàng" : "● Chỉ xem — không có quyền xác nhận";
            contextLayout.Controls.Add(_receiptContext, 0, 0);
            contextLayout.Controls.Add(_receiptPermission, 1, 0);
            var quickRow = new FlowLayoutPanel
            {
                Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
                WrapContents = true, FlowDirection = FlowDirection.LeftToRight, Margin = new Padding(0, 5, 0, 0), Padding = new Padding(0)
            };
            quickRow.Controls.Add(new LabelControl { Text = "Mở PO theo số:", AutoSizeMode = LabelAutoSizeMode.Vertical, Margin = new Padding(0, 6, 5, 0) });
            _receiptPoInput.Width = 240;
            _receiptPoInput.MinimumSize = new Size(180, 0);
            _receiptPoInput.Properties.NullValuePrompt = "Nhập / quét số PO";
            _receiptPoInput.Properties.NullValuePromptShowForEmptyValue = true;
            _receiptPoInput.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; OpenReceiptPoByNumber(); } };
            quickRow.Controls.Add(_receiptPoInput);
            var openByNumber = MakeButton("Mở PO", 90, (s, e) => OpenReceiptPoByNumber(), Can(FnReceipt, "CONFIRM"));
            openByNumber.Margin = new Padding(0, 0, 0, 2);
            quickRow.Controls.Add(openByNumber);
            contextLayout.Controls.Add(quickRow, 0, 1);
            contextLayout.SetColumnSpan(quickRow, 2);
            contextCard.Controls.Add(contextLayout);
            panel.Controls.Add(contextCard, 0, 0);

            var actionCard = new GroupControl { Text = "Hành động nhận PO", Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(8), Margin = new Padding(0, 0, 0, 8) };
            var primary = new FlowLayoutPanel
            {
                Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
                WrapContents = true, FlowDirection = FlowDirection.LeftToRight, Padding = new Padding(2), Margin = new Padding(0)
            };
            _btnReceiptOpenSelected = MakeButton("Mở PO đang chọn → Nhận hàng", 300, (s, e) => OpenSelectedPoForReceiving(), false);
            _btnReceiptOpenSelected.Appearance.Font = new Font("Tahoma", 9.5F, FontStyle.Bold);
            _btnReceiptOpenSelected.Appearance.Options.UseFont = true;
            _btnReceiptReprint = MakeButton("In lại tem HU theo QR…", 230, (s, e) =>
                OpenGuarded(() => new FormComponentHuLabelReprint(_siteCodes).ShowDialog(this), "In lại tem HU linh kiện"), Can(FnReceipt, "CONFIRM"));
            primary.Controls.Add(_btnReceiptOpenSelected);
            primary.Controls.Add(_btnReceiptReprint);
            actionCard.Controls.Add(primary);
            panel.Controls.Add(actionCard, 0, 1);

            var secondaryCard = new GroupControl { Text = "Tra cứu", Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(8), Margin = new Padding(0) };
            var secondary = new FlowLayoutPanel
            {
                Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
                WrapContents = true, FlowDirection = FlowDirection.LeftToRight, Margin = new Padding(0), Padding = new Padding(2)
            };
            var note = InfoLabel("Xác nhận nhận hàng trong tab Nhận hàng của Hồ sơ PO.");
            note.AutoSizeMode = LabelAutoSizeMode.Vertical;
            note.Margin = new Padding(0, 3, 14, 2);
            secondary.Controls.Add(note);
            var listLink = new LinkLabel { Text = "Mở danh sách Kiểm kê hàng về", AutoSize = true, Anchor = AnchorStyles.Left, Padding = new Padding(2, 6, 0, 0), Margin = new Padding(0, 2, 0, 0) };
            listLink.LinkClicked += (s, e) => OpenGuarded(() => FormWindowManager.ShowSingle(this, () => new FormKiemKeHangVeList()), "Kiểm kê hàng về");
            secondary.Controls.Add(listLink);
            secondaryCard.Controls.Add(secondary);
            panel.Controls.Add(secondaryCard, 0, 2);
            page.Controls.Add(panel);
            UpdateReceiptContext();
        }

        private void UpdateReceiptContext()
        {
            if (_receiptContext == null) return;
            DataRow row = _tabPo == null || _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            if (row == null)
            {
                _receiptContext.Text = "Chưa chọn PO trong Tab 0. Nhập số PO bên dưới để mở trực tiếp.";
                if (_btnReceiptOpenSelected != null) _btnReceiptOpenSelected.Enabled = false;
                return;
            }
            string poNo = Convert.ToString(row["PurchaseOrderNo"]);
            string supplier = row.Table.Columns.Contains("SupplierName") && row["SupplierName"] != DBNull.Value ? Convert.ToString(row["SupplierName"]) : Convert.ToString(row["SupplierCode"]);
            string site = Convert.ToString(row["SiteCode"]);
            string status = row.Table.Columns.Contains("StatusText") ? Convert.ToString(row["StatusText"]) : ComponentPoStatus.Text(Convert.ToInt32(row["StatusCode"]));
            _receiptContext.Text = "PO " + poNo + "    |    NCC: " + supplier + "    |    Site: " + site + "    |    " + status;
            if (_btnReceiptOpenSelected != null) _btnReceiptOpenSelected.Enabled = Can(FnReceipt, "CONFIRM");
        }

        private void OpenReceiptPoByNumber()
        {
            if (!Can(FnReceipt, "CONFIRM")) { XtraMessageBox.Show(this, "Tài khoản hiện không có quyền xác nhận nhận hàng."); return; }
            string poNo = (_receiptPoInput.Text ?? string.Empty).Trim();
            if (poNo.Length == 0) { XtraMessageBox.Show(this, "Nhập số PO cần mở."); return; }
            try
            {
                DataTable orders = _po.ListOrders();
                DataRow[] matches = orders.Select("PurchaseOrderNo = '" + poNo.Replace("'", "''") + "'");
                if (matches.Length == 0) { XtraMessageBox.Show(this, "Không tìm thấy PO trong phạm vi Site được cấp quyền: " + poNo, "Nhận PO", MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
                if (matches.Length > 1) { XtraMessageBox.Show(this, "Số PO trùng giữa nhiều Site. Mở PO từ Tab 0 để chọn đúng Site.", "Nhận PO", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
                OpenPoForReceiving(matches[0]);
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, "Không mở được PO", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        // ── Tab 2: Tồn kho ──

        private void BuildStockTab(XtraTabPage page)
        {
            var filters = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 48, WrapContents = true, Padding = new Padding(4, 2, 0, 0) };
            filters.Controls.Add(Cap("Site"));
            _site.Width = 125; filters.Controls.Add(_site);
            _site.SiteChanged += (s, e) => { _partNo.EditValue = null; _lotNo.Text = string.Empty; _slotText.Text = string.Empty; LoadStockPartLookup(); LoadStock(); };
            filters.Controls.Add(Cap("PartNo"));
            _partNo.Width = 220;
            _partNo.Properties.DisplayMember = "PartNo";
            _partNo.Properties.ValueMember = "PartNo";
            _partNo.Properties.TextEditStyle = TextEditStyles.Standard;
            _partNo.Properties.SearchMode = DevExpress.XtraEditors.Controls.SearchMode.AutoComplete;
            _partNo.Properties.PopupFilterMode = DevExpress.XtraEditors.PopupFilterMode.Contains;
            _partNo.Properties.NullText = "(All PART in Site)";
            filters.Controls.Add(_partNo);
            filters.Controls.Add(Cap("LOT"));
            _lotNo.Width = 150; filters.Controls.Add(_lotNo);
            filters.Controls.Add(Cap("Slot / giá đỡ / vị trí"));
            _slotText.Width = 150; filters.Controls.Add(_slotText);
            _includeZero.Text = "Gồm tồn = 0"; _includeZero.Width = 110; _includeZero.Margin = new Padding(8, 4, 0, 0);
            filters.Controls.Add(_includeZero);
            filters.Controls.Add(MakeButton("Tìm", 80, (s, e) => LoadStock()));
            filters.Controls.Add(MakeButton("Xóa lọc", 90, (s, e) => { _partNo.EditValue = null; _partNo.Text = string.Empty; _lotNo.Text = string.Empty; _slotText.Text = string.Empty; _includeZero.Checked = false; LoadStock(); }));
            foreach (Control box in new Control[] { _partNo, _lotNo, _slotText })
                box.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; LoadStock(); } };
            var filterGroup = new GroupControl { Text = "Tra cứu tồn kho theo PartNo / LOT / Site / Slot", Dock = DockStyle.Top, Height = 100 };
            _stockSummary.Dock = DockStyle.Bottom; _stockSummary.Height = 24; _stockSummary.Padding = new Padding(7, 2, 4, 2);
            filterGroup.Controls.Add(filters);
            filterGroup.Controls.Add(_stockSummary);

            var actions = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 46, WrapContents = true, Padding = new Padding(4, 6, 0, 0) };
            SetupButton(_btnToTransfer, "Điều chuyển LOT đã chọn →", 200, (s, e) => StartTransferFromSelection(), false);
            SetupButton(_btnToTrace, "Truy xuất LOT đã chọn →", 200, (s, e) => StartTraceFromSelection(), false);
            SetupButton(_btnShowTems, "Xem tem của LOT đã chọn", 200, (s, e) => ShowTemsOfSelection(), false);
            SetupButton(_btnHuLifecycle, "Mở vòng đời HU / QR…", 190, (s, e) => OpenHuLifecycleForSelection(), false);
            actions.Controls.Add(_btnHuLifecycle);
            actions.Controls.Add(_btnToTransfer);
            actions.Controls.Add(_btnToTrace);
            actions.Controls.Add(_btnShowTems);

            ConfigureView(_stockGrid, _stockView);
            _stockView.OptionsView.ShowAutoFilterRow = true;
            _stockView.OptionsView.ShowFooter = true;
            _stockView.FocusedRowChanged += (s, e) => UpdateStockButtons();
            _stockView.RowCellStyle += StockRowCellStyle;
            _stockView.DoubleClick += (s, e) => { if (_btnHuLifecycle.Enabled) OpenHuLifecycleForSelection(); else if (_btnToTransfer.Enabled) StartTransferFromSelection(); };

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
            page.AutoScroll = true;
            _xferSource.Dock = DockStyle.Top;
            _xferSource.AutoSizeMode = LabelAutoSizeMode.Vertical;
            _xferSource.MinimumSize = new Size(0, 48);
            _xferSource.Padding = new Padding(8);
            _xferSource.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _xferSource.Text = "Chọn LOT nguồn PART bên dưới hoặc chuyển LOT đã chọn từ Tab 2.";

            var editBar = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, WrapContents = true, FlowDirection = FlowDirection.LeftToRight, Padding = new Padding(4, 7, 4, 7), Margin = new Padding(0) };
            editBar.Controls.Add(Cap("Slot đích PART"));
            _toSlot.Width = 330;
            _toSlot.Properties.NullText = "Chọn slot đích PART";
            _toSlot.Properties.Columns.Clear();
            _toSlot.Properties.Columns.Add(new LookUpColumnInfo("SlotDisplay", "Kho / Kệ / Khu vực / Slot", 310));
            _toSlot.Properties.Columns.Add(new LookUpColumnInfo("LocationNo", "Vị trí MES", 120));
            _toSlot.Properties.DisplayMember = "SlotDisplay";
            _toSlot.Properties.ValueMember = "SlotId";
            _toSlot.Properties.ShowHeader = true;
            _toSlot.Properties.SearchMode = SearchMode.AutoComplete;
            _toSlot.Properties.PopupFilterMode = DevExpress.XtraEditors.PopupFilterMode.Contains;
            _toSlot.EditValueChanged += (s, e) => UpdateTransferContext();
            editBar.Controls.Add(_toSlot);
            editBar.Controls.Add(Cap("SL chuyển"));
            _xferQty.Width = 105; ConfigureQty(_xferQty); editBar.Controls.Add(_xferQty);
            _xferQty.EditValueChanged += (s, e) => UpdateTransferContext();
            editBar.Controls.Add(Cap("Lý do (tùy chọn)"));
            _xferReason.Width = 200; _xferReason.Properties.MaxLength = 300; editBar.Controls.Add(_xferReason);
            editBar.Controls.Add(Cap("Số phiếu"));
            _xferNo.Width = 170; _xferNo.Properties.ReadOnly = true; editBar.Controls.Add(_xferNo);
            SetupButton(_btnTransfer, "XÁC NHẬN ĐIỀU CHUYỂN", 190, TransferClick, false);
            _btnTransfer.MinimumSize = new Size(170, 32);
            editBar.Controls.Add(_btnTransfer);

            var sourceGroup = new GroupControl { Text = "LOT nguồn PART tại Site", Dock = DockStyle.Top, Height = 300, MinimumSize = new Size(0, 260) };
            var sourceBar = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, WrapContents = true, Padding = new Padding(4, 5, 4, 5), Margin = new Padding(0) };
            _xferSite.Width = 120;
            _xferSite.LoadForFunctions(new[] { FnTransfer, FnStock }, false);
            _xferSite.SiteChanged += (s, e) =>
            {
                _xferRow = null; _btnTransfer.Enabled = false;
                _xferPartFilter.Text = string.Empty; _xferLotFilter.Text = string.Empty;
                LoadTransferSiteData(_xferSite.SiteCode);
            };
            sourceBar.Controls.Add(Cap("Site")); sourceBar.Controls.Add(_xferSite);
            sourceBar.Controls.Add(Cap("Mã hàng")); _xferPartFilter.Width = 180; _xferPartFilter.Properties.NullValuePrompt = "Lọc mã linh kiện PART"; _xferPartFilter.Properties.NullValuePromptShowForEmptyValue = true; sourceBar.Controls.Add(_xferPartFilter);
            sourceBar.Controls.Add(Cap("LOT")); _xferLotFilter.Width = 170; _xferLotFilter.Properties.NullValuePrompt = "Lọc số LOT"; _xferLotFilter.Properties.NullValuePromptShowForEmptyValue = true; sourceBar.Controls.Add(_xferLotFilter);
            sourceBar.Controls.Add(MakeButton("Tìm LOT PART", 125, (s, e) => LoadTransferCandidates(_xferSite.SiteCode)));
            sourceBar.Controls.Add(MakeButton("Xóa lọc", 85, (s, e) => { _xferPartFilter.Text = string.Empty; _xferLotFilter.Text = string.Empty; LoadTransferCandidates(_xferSite.SiteCode); }));
            foreach (Control c in new Control[] { _xferPartFilter, _xferLotFilter })
                c.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; LoadTransferCandidates(_xferSite.SiteCode); } };

            ConfigureView(_xferCandidatesGrid, _xferCandidatesView);
            FvnGridLocalizer.Attach(_xferCandidatesView);
            _xferCandidatesView.OptionsView.ShowAutoFilterRow = true;
            _xferCandidatesView.OptionsView.ColumnAutoWidth = false;
            _xferCandidatesView.HorzScrollVisibility = DevExpress.XtraGrid.Views.Base.ScrollVisibility.Always;
            _xferCandidatesView.FocusedRowChanged += (s, e) => UpdateTransferCandidateButton();
            _xferCandidatesView.DoubleClick += (s, e) => ChooseTransferCandidate();
            _btnXferChooseSource = MakeButton("Dùng LOT nguồn đã chọn", 220, (s, e) => ChooseTransferCandidate(), false);
            _btnXferChooseSource.Dock = DockStyle.Bottom;
            sourceGroup.Controls.Add(_xferCandidatesGrid);
            sourceGroup.Controls.Add(_btnXferChooseSource);
            sourceGroup.Controls.Add(sourceBar);

            var historyGroup = new GroupControl { Text = "Phiếu điều chuyển gần đây của Site", Dock = DockStyle.Fill };
            var historyBar = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, WrapContents = true, Padding = new Padding(4), Margin = new Padding(0) };
            _btnXferRefreshHistory = MakeButton("Làm mới lịch sử", 130, (s, e) => LoadTransferHistory(_xferSite.SiteCode));
            _btnXferHistoryDetail = MakeButton("Xem dòng đã chuyển", 175, (s, e) => ShowTransferHistoryDetail(), false);
            historyBar.Controls.Add(_btnXferRefreshHistory);
            historyBar.Controls.Add(_btnXferHistoryDetail);
            ConfigureView(_xferGrid, _xferView);
            FvnGridLocalizer.Attach(_xferView);
            _xferView.OptionsView.ShowAutoFilterRow = true;
            _xferView.OptionsView.ColumnAutoWidth = false;
            _xferView.HorzScrollVisibility = DevExpress.XtraGrid.Views.Base.ScrollVisibility.Always;
            _xferView.FocusedRowChanged += (s, e) => { _btnXferHistoryDetail.Enabled = _xferView.GetFocusedDataRow() != null; };
            _xferView.DoubleClick += (s, e) => ShowTransferHistoryDetail();
            historyGroup.Controls.Add(_xferGrid);
            historyGroup.Controls.Add(historyBar);

            page.Controls.Add(historyGroup);
            page.Controls.Add(sourceGroup);
            page.Controls.Add(editBar);
            page.Controls.Add(_xferSource);
            if (!string.IsNullOrWhiteSpace(_xferSite.SiteCode)) LoadTransferSiteData(_xferSite.SiteCode);
        }

        // Tab 4: production demand issue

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
                FillSiteCombo(_site, sites, false);
                FillSiteCombo(_traceSite, sites, false);
                _siteCodes.Clear();
                foreach (DataRow row in sites.Rows) _siteCodes.Add(Convert.ToString(row["SiteCode"]));
                if (_tabPo != null) LoadPoOrders();
                LoadStockPartLookup();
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
            _btnClose.Text = status == ComponentPoStatus.PartiallyReceived ? "Đóng sớm PO" : "Đóng PO";
            UpdateReceiptContext();
        }

        private void OpenSelectedPoDetail(object sender, EventArgs e)
        {
            OpenSelectedPoDetail(false);
        }

        private void OpenSelectedPoForReceiving()
        {
            OpenSelectedPoDetail(true);
        }

        private void OpenSelectedPoDetail(bool selectReceivingTab)
        {
            DataRow row = _poView.FocusedRowHandle < 0 ? null : _poView.GetFocusedDataRow();
            OpenPoDetail(row, selectReceivingTab);
        }

        private void OpenPoForReceiving(DataRow row)
        {
            OpenPoDetail(row, true);
        }

        private void OpenPoDetail(DataRow row, bool selectReceivingTab)
        {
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
                {
                    if (selectReceivingTab) form.SelectReceivingTab();
                    form.ShowDialog(this);
                }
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

            OpenSelectedPoForReceiving();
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
                _stockSummary.Text = string.Format(CultureInfo.CurrentCulture, "{0:N0} dòng  |  Tổng tồn: {1:N3}", table.Rows.Count, onHand);
                string siteText = ComboText(_site) ?? "tất cả Site được phép";
                SetStatus(table.Rows.Count == 0
                    ? "Không có balance PART theo Site/bộ lọc hiện tại (" + siteText + "). Kiểm tra LocationArea=PART, bộ lọc tồn=0 và map Slot nếu cần điều chuyển."
                    : table.Rows.Count + " dòng tồn, tổng tồn " + onHand.ToString("N3", CultureInfo.CurrentCulture) +
                        (table.Rows.Count >= 5000 ? " (đã giới hạn 5000 dòng, hãy lọc thêm)" : string.Empty));
                UpdateStockButtons();
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void LoadStockPartLookup()
        {
            string site = ComboText(_site);
            DataTable table = string.IsNullOrWhiteSpace(site) ? new DataTable("StockPart") : _stock.ListParts(site);
            _partNo.Properties.DataSource = table;
            _partNo.Properties.Columns.Clear();
            _partNo.Properties.Columns.Add(new LookUpColumnInfo("PartNo", "PartNo", 130));
            _partNo.Properties.Columns.Add(new LookUpColumnInfo("PartDescription", "Part description", 240));
            _partNo.Properties.Columns.Add(new LookUpColumnInfo("UnitMeas", "UOM", 55));
        }

        private void FormatStockColumns()
        {
            HideAll(_stockView);
            Cfg(_stockView, "SiteCode", "Site", 60, null, 0);
            Cfg(_stockView, "PartNo", "PartNo", 150, null, 1);
            Cfg(_stockView, "PartDescription", "Part description", 220, null, 2);
            Cfg(_stockView, "PartArea", "Area", 60, null, 3);
            Cfg(_stockView, "LotNo", "LOT", 190, null, 4);
            Cfg(_stockView, "ContainerCode", "Mã thùng HU", 165, null, 5);
            Cfg(_stockView, "HuQrPayload", "HU / QR", 260, null, 6);
            Cfg(_stockView, "LabelId", "LabelId (kỹ thuật)", 120, null, 23);
            Cfg(_stockView, "WarehouseName", "Warehouse", 110, null, 7);
            Cfg(_stockView, "RackName", "Rack", 90, null, 8);
            Cfg(_stockView, "SlotNumber", "Slot", 60, null, 9);
            Cfg(_stockView, "LocationNo", "MES location", 110, null, 10);
            Cfg(_stockView, "OnHandQty", "On hand", 95, "#,##0.###", 11);
            Cfg(_stockView, "UnitMeas", "UOM", 65, null, 12);
            Cfg(_stockView, "FifoDate", "Receipt / FIFO date", 135, "dd/MM/yyyy", 13);
            Cfg(_stockView, "LotStatus", "LOT status", 105, null, 14);
            Cfg(_stockView, "HandlingUnitStatus", "HU status", 110, null, 15);
            Cfg(_stockView, "TemCount", "HU count", 70, "#,##0", 16);
            Cfg(_stockView, "SupplierCode", "Supplier", 90, null, 17);
            Cfg(_stockView, "PurchaseOrderNo", "PO no.", 150, null, 18);
            Cfg(_stockView, "ReservedQty", "Reserved", 90, "#,##0.###", 19);
            Cfg(_stockView, "AvailableQty", "Available", 95, "#,##0.###", 20);
            Cfg(_stockView, "StockState", "Stock status", 105, null, 21);
            Cfg(_stockView, "UpdatedAtUtc", "Updated (UTC)", 130, "dd/MM/yyyy HH:mm", 22);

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
            bool available = row != null && row["SlotId"] != DBNull.Value &&
                string.Equals(Convert.ToString(row["StockState"]), "AVAILABLE", StringComparison.OrdinalIgnoreCase) &&
                Convert.ToDecimal(row["AvailableQty"]) > 0;
            _btnToTransfer.Enabled = available && _tabTransfer != null && Can(FnTransfer, "CONFIRM");
            _btnToTrace.Enabled = row != null && _tabTrace != null && row["LotNo"] != DBNull.Value;
            _btnShowTems.Enabled = row != null && row["MaterialLotId"] != DBNull.Value;
            _btnHuLifecycle.Enabled = row != null && ((row.Table.Columns.Contains("HuQrPayload") && row["HuQrPayload"] != DBNull.Value && !string.IsNullOrWhiteSpace(Convert.ToString(row["HuQrPayload"]))) || (row.Table.Columns.Contains("LabelId") && row["LabelId"] != DBNull.Value));
            UpdateContextPanel();
        }

        private void OpenHuLifecycleForSelection()
        {
            DataRow row = _stockView.FocusedRowHandle < 0 ? null : _stockView.GetFocusedDataRow();
            if (row == null) return;
            string qr = row.Table.Columns.Contains("HuQrPayload") && row["HuQrPayload"] != DBNull.Value ? Convert.ToString(row["HuQrPayload"]) : string.Empty;
            if (string.IsNullOrWhiteSpace(qr) && row.Table.Columns.Contains("LabelId") && row["LabelId"] != DBNull.Value)
                qr = Convert.ToString(row["LabelId"]);
            if (string.IsNullOrWhiteSpace(qr)) { XtraMessageBox.Show(this, "Selected stock row has no HU/QR to resolve."); return; }
            OpenGuarded(() => { using (var form = new PCTP.Shared.Labels.FormFvnLabelInspector(qr)) form.ShowDialog(this); }, "HU / QR lifecycle");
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
            PrepareTransfer(row);
        }

        private void LoadTransferSiteData(string site)
        {
            if (string.IsNullOrWhiteSpace(site))
            {
                _xferCandidatesGrid.DataSource = null;
                _xferGrid.DataSource = null;
                _toSlot.Properties.DataSource = null;
                return;
            }
            try
            {
                LoadTransferCandidates(site);
                LoadTransferHistory(site);
                BindTransferDestinationSlots(site, null);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message); }
        }

        private void LoadTransferCandidates(string site)
        {
            if (string.IsNullOrWhiteSpace(site)) return;
            try
            {
                var table = _stock.Search(new ComponentStockFilter
                {
                    SiteCode = site,
                    PartNo = _xferPartFilter.Text,
                    LotNo = _xferLotFilter.Text,
                    IncludeZero = false
                });
                _xferCandidatesGrid.DataSource = table;
                FvnGridLocalizer.Apply(_xferCandidatesView);
                HideAll(_xferCandidatesView);
                Cfg(_xferCandidatesView, "SiteCode", "Mã Site", 75, null, 0);
                Cfg(_xferCandidatesView, "PartNo", "Mã hàng", 140, null, 1);
                Cfg(_xferCandidatesView, "PartDescription", "Tên hàng", 210, null, 2);
                Cfg(_xferCandidatesView, "LotNo", "Số LOT", 170, null, 3);
                Cfg(_xferCandidatesView, "ContainerCode", "Mã thùng HU", 160, null, 4);
                Cfg(_xferCandidatesView, "WarehouseName", "Kho nguồn", 105, null, 5);
                Cfg(_xferCandidatesView, "RackName", "Kệ nguồn", 100, null, 6);
                Cfg(_xferCandidatesView, "SlotNumber", "Từ slot", 75, null, 7);
                Cfg(_xferCandidatesView, "AvailableQty", "SL khả dụng", 100, "#,##0.###", 8);
                Cfg(_xferCandidatesView, "UnitMeas", "ĐVT", 60, null, 9);
                Cfg(_xferCandidatesView, "FifoDate", "Ngày nhập / FIFO", 135, "dd/MM/yyyy", 10);
                Cfg(_xferCandidatesView, "LotStatus", "Trạng thái LOT", 115, null, 11);
                Cfg(_xferCandidatesView, "StockState", "Trạng thái tồn", 110, null, 12);
                Cfg(_xferCandidatesView, "LabelId", "LabelId (kỹ thuật)", 120, null, 13);
                Cfg(_xferCandidatesView, "HuQrPayload", "QR HU (kỹ thuật)", 220, null, 14);
                Cfg(_xferCandidatesView, "MaterialLotId", "Mã LOT hệ thống", 100, null, 15, false);
                Cfg(_xferCandidatesView, "SlotId", "Mã slot", 80, null, 16, false);
                FvnGridLocalizer.Apply(_xferCandidatesView);
                _btnXferChooseSource.Enabled = false;
                _xferSource.Text = table.Rows.Count == 0 ? "Không tìm thấy LOT PART có tồn khả dụng theo Site/bộ lọc." : table.Rows.Count + " dòng tồn PART. Chọn LOT nguồn để chuẩn bị điều chuyển.";
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message); }
        }

        private void UpdateTransferCandidateButton()
        {
            DataRow row = _xferCandidatesView.GetFocusedDataRow();
            _btnXferChooseSource.Enabled = row != null && row["SlotId"] != DBNull.Value && Convert.ToDecimal(row["AvailableQty"]) > 0 && Can(FnTransfer, "CONFIRM");
        }

        private void ChooseTransferCandidate()
        {
            DataRow row = _xferCandidatesView.FocusedRowHandle < 0 ? null : _xferCandidatesView.GetFocusedDataRow();
            if (row != null) PrepareTransfer(row);
        }

        private void PrepareTransfer(DataRow row)
        {
            if (row == null || _tabTransfer == null) return;
            try
            {
                string site = Convert.ToString(row["SiteCode"]);
                bool siteChanged = !string.Equals(_xferSite.SiteCode, site, StringComparison.OrdinalIgnoreCase);
                if (!string.Equals(_xferSite.SiteCode, site, StringComparison.OrdinalIgnoreCase)) _xferSite.SiteCode = site;
                if (siteChanged) LoadTransferSiteData(site);
                if (row["SlotId"] == DBNull.Value) throw new InvalidOperationException("LOT nguồn chưa được ánh xạ tới slot PART.");
                int fromSlot = Convert.ToInt32(row["SlotId"]);
                decimal available = Convert.ToDecimal(row["AvailableQty"]);
                if (available <= 0) throw new InvalidOperationException("LOT nguồn không còn số lượng khả dụng.");
                _xferRow = row;
                BindTransferDestinationSlots(site, fromSlot);
                _xferQty.Properties.MinValue = Math.Min(0.001M, available);
                _xferQty.Properties.MaxValue = available;
                _xferQty.Value = available;
                _xferReason.Text = string.Empty;
                _xferKey = Guid.NewGuid().ToString("N");
                _xferFingerprint = string.Empty;
                _xferNo.Text = "CLT-" + DateTime.Now.ToString("yyyyMMddHHmmss", CultureInfo.InvariantCulture) + "-" + _xferKey.Substring(0, 4).ToUpperInvariant();
                _btnTransfer.Enabled = Can(FnTransfer, "CONFIRM");
                UpdateTransferContext();
                LoadTransferHistory(site);
                GoTab(_tabTransfer);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message); XtraMessageBox.Show(this, ex.GetBaseException().Message, "Điều chuyển LOT", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void BindTransferDestinationSlots(string site, int? fromSlot)
        {
            if (!Can(FnTransfer, "CONFIRM")) { _toSlot.Properties.DataSource = null; return; }
            DataTable slots = _stock.ListSlots(site);
            DataView view = slots.DefaultView;
            if (fromSlot.HasValue) view = new DataView(slots) { RowFilter = "SlotId <> " + fromSlot.Value.ToString(CultureInfo.InvariantCulture) };
            _toSlot.Properties.DataSource = view;
            _toSlot.EditValue = null;
        }

        private void UpdateTransferContext()
        {
            if (_xferRow == null) return;
            string destination = _toSlot.EditValue == null ? "(chưa chọn slot đích)" : _toSlot.Text;
            decimal available = Convert.ToDecimal(_xferRow["AvailableQty"]);
            decimal quantity = _xferQty.Value;
            string qr = _xferRow.Table.Columns.Contains("HuQrPayload") && _xferRow["HuQrPayload"] != DBNull.Value ? Convert.ToString(_xferRow["HuQrPayload"]) : Convert.ToString(_xferRow["LabelId"]);
            string warning = _toSlot.EditValue == null ? "Chưa chọn slot đích." : quantity <= 0 || quantity > available ? "SL chuyển vượt tồn khả dụng." : "Sẵn sàng điều chuyển.";
            int sourceSlot = Convert.ToInt32(_xferRow["SlotId"]);
            int destinationSlot = _toSlot.EditValue == null || _toSlot.EditValue == DBNull.Value ? 0 : Convert.ToInt32(_toSlot.EditValue);
            if (destinationSlot == sourceSlot) warning = "Slot đích phải khác slot nguồn.";
            _btnTransfer.Enabled = Can(FnTransfer, "CONFIRM") && destinationSlot > 0 && destinationSlot != sourceSlot && quantity > 0 && quantity <= available;
            string container = _xferRow.Table.Columns.Contains("ContainerCode") ? Convert.ToString(_xferRow["ContainerCode"]) : string.Empty;
            _xferSource.Text = "Site " + _xferRow["SiteCode"] + " | " + _xferRow["PartNo"] + " — " + _xferRow["PartDescription"] + " | LOT " + _xferRow["LotNo"] + " | HU " + container + "\r\nTừ slot " + _xferRow["WarehouseName"] + " / " + _xferRow["RackName"] + " / " + _xferRow["SlotNumber"] + " | Khả dụng " + available.ToString("N3", CultureInfo.CurrentCulture) + " | SL chuyển " + quantity.ToString("N3", CultureInfo.CurrentCulture) + " | Đến " + destination + " | " + warning;
        }

        private void LoadTransferHistory(string site)
        {
            if (string.IsNullOrWhiteSpace(site)) { _xferGrid.DataSource = null; return; }
            _xferGrid.DataSource = _stock.ListTransfers(site);
            FvnGridLocalizer.Apply(_xferView);
            HideAll(_xferView);
            Cfg(_xferView, "TransferredAtUtc", "Thời gian chuyển (UTC)", 145, "dd/MM/yyyy HH:mm", 0);
            Cfg(_xferView, "TransferNo", "Số phiếu", 150, null, 1);
            Cfg(_xferView, "SiteCode", "Mã Site", 75, null, 2);
            Cfg(_xferView, "PartNo", "Mã hàng", 130, null, 3);
            Cfg(_xferView, "PartDescription", "Tên hàng", 190, null, 4);
            Cfg(_xferView, "LotNo", "Số LOT", 170, null, 5);
            Cfg(_xferView, "Quantity", "Số lượng", 90, "#,##0.###", 6);
            Cfg(_xferView, "UnitMeas", "ĐVT", 55, null, 7);
            Cfg(_xferView, "FromSlot", "Từ slot", 210, null, 8);
            Cfg(_xferView, "ToSlot", "Đến slot", 210, null, 9);
            Cfg(_xferView, "Reason", "Lý do", 180, null, 10);
            Cfg(_xferView, "TransferredBy", "Người chuyển", 115, null, 11);
            Cfg(_xferView, "InventoryTransactionId", "Mã giao dịch kho", 120, null, 12, false);
            Cfg(_xferView, "ComponentLotTransferId", "Mã dòng điều chuyển", 140, null, 13, false);
            FvnGridLocalizer.Apply(_xferView);
            _btnXferHistoryDetail.Enabled = _xferView.GetFocusedDataRow() != null;
        }

        private void ShowTransferHistoryDetail()
        {
            DataRow row = _xferView.FocusedRowHandle < 0 ? null : _xferView.GetFocusedDataRow();
            if (row == null) return;
            var fields = new Dictionary<string, string>
            {
                { "TransferNo", "Số phiếu" }, { "SiteCode", "Mã Site" }, { "PartNo", "Mã hàng" },
                { "PartDescription", "Tên hàng" }, { "LotNo", "Số LOT" }, { "Quantity", "Số lượng" },
                { "UnitMeas", "ĐVT" }, { "FromSlot", "Từ slot" }, { "ToSlot", "Đến slot" },
                { "Reason", "Lý do" }, { "TransferredBy", "Người chuyển" }, { "TransferredAtUtc", "Thời gian chuyển" },
                { "InventoryTransactionId", "Mã giao dịch kho" }, { "ComponentLotTransferId", "Mã dòng điều chuyển" }
            };
            var lines = new List<string>();
            foreach (var field in fields) if (row.Table.Columns.Contains(field.Key)) lines.Add(field.Value + ": " + Convert.ToString(row[field.Key]));
            XtraMessageBox.Show(this, string.Join(Environment.NewLine, lines), "Chi tiết điều chuyển (chỉ xem)", MessageBoxButtons.OK, MessageBoxIcon.Information);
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
                decimal available = Convert.ToDecimal(_xferRow["AvailableQty"]);
                if (toSlot == fromSlot) throw new InvalidOperationException("Slot đích phải khác slot nguồn.");
                if (qty <= 0 || qty > available) throw new InvalidOperationException("SL chuyển phải lớn hơn 0 và không vượt SL khả dụng (" + available.ToString("N3", CultureInfo.CurrentCulture) + ").");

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
                _xferSource.Text = "Đã điều chuyển xong. Chọn dòng tồn khác ở tab \"2. Tồn kho PART / LOT / HU\" để tiếp tục.";
                _xferKey = Guid.NewGuid().ToString("N");
                _xferFingerprint = string.Empty;
                LoadTransferHistory(site);
                LoadTransferCandidates(site);
                BindTransferDestinationSlots(site, null);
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
