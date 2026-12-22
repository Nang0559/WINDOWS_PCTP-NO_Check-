using DevExpress.XtraBars;
using DevExpress.Utils.Svg;
using DevExpress.XtraBars.Navigation;
using DevExpress.XtraEditors;
using DevExpress.XtraReports.UI;
using DevExpress.XtraReports.UserDesigner;
using PCTP.Acess_Image;
using PCTP.Common;
using PCTP.Framework.Documents;
using PCTP.Shared.Common;
using PCTP.Modules.GiaoHangKhach.SubForm;
using PCTP.Modules.KhoVatLy;
using PCTP.Modules.KhoCore.UI;
using PCTP.Modules.MesBom;
using PCTP.Modules.KhoLinhKien.UI;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Shared.Helpers;
using PCTP.Shell.Composition;
using PCTP.Shell.Help;
using PCTP.Shell.Services;
using PCTP.Shell.Widgets;
using PCTP.Security;
using PCTP.VIEWSTOCK;
using System;
using System.Runtime.Versioning;
using System.Drawing.Design;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows.Forms;

namespace PCTP
{
    [SupportedOSPlatform("windows")]
    public partial class Main_APP : DevExpress.XtraBars.Ribbon.RibbonForm
    {
        public static string hostname = string.Empty;
        public static string TM_BANQR = string.Empty; // tóm tắt "khách: máy đang đọc QR" (Dashboard/Ribbon)
        public static bool QrHostOwnsAny = false;      // máy này đang giữ quyền đọc QR của ít nhất 1 khách

        private readonly IWaitFormService _waitForm;
        private readonly WmsHelpService _wmsHelp;
        private MainAppDashboardController _dashboard;
        private WmsRoleInsightPanel _insights;
        private WmsWorklistBar _worklistBar;
        private WmsFgHomePanel _fgHome;
        private MainAppDashboardFactory _dashboardFactory;
        private WmsControlCenterBar _controlCenter;
        private SplitContainer _dashboardSplit;
        private TableLayoutPanel _dashboardChartLayout;
        private ShellSystemInfoRibbon _systemInfo;
        private BarStaticItem _userIdentityStatus;
        private BarButtonItem _siteStatus;

        public Main_APP()
        {
            if (UserSession.Current == null)
                throw new UnauthorizedAccessException("PCTP yêu cầu đăng nhập trước khi mở màn hình chính.");
            InitializeComponent();
            EnsureActiveSite();
            _waitForm = new WaitFormService(this);
            _wmsHelp = new WmsHelpService();
            EnsureShellNavigation();
            accordionControl.SelectedElement = NHAccordionControlElement;
        }

        private void EnsureShellNavigation()
        {
            if (accordionControl.Elements.Count == 0)
                accordionControl.Elements.Add(mainAccordionGroup);

            accordionControl.Dock = DockStyle.Left;
            ribbonControl.Dock = DockStyle.Top;
            ribbonStatusBar.Dock = DockStyle.Bottom;

            // Main_APP is only the Shell.  Keep the HangLoi workflow entry points
            // together and let WarehouseProcessNavigator own the composition.
            NormalizeHangLoiNavigation();

            // Menu chuẩn theo module: Linh kiện → Sản xuất → Thành phẩm → Giao hàng → Thiết lập master → Cấu hình hệ thống.
            BuildStandardMenus();
            ConfigureMenuAppearance();
            AddMesBomNavigation();
            ApplyAuthorizationToNavigation();
            ApplyDocumentMenuConfiguration();
            RefreshUiScreenMenu();
            accordionControlElement24.Text = "Quản lý máy đọc QR";   // before the profile: its standard text is part of the menu snapshot
            ApplyMenuProfile();   // menu profile from the UI Menu Designer (migrations 059/060); no-op when none is saved
            ApplyFluentMenuIcons();
            AddAiAssistantNavigation();
        }

        private void AddAiAssistantNavigation()
        {
            // AI is advisory-only and does not invoke transactional services.
            var aiItem = new AccordionControlElement(ElementStyle.Item)
            {
                Name = "PCTP_AI_Assistant",
                Text = "PCTP AI Assistant",
                Style = ElementStyle.Item
            };
            // Không modal: người dùng vừa đọc hướng dẫn vừa thao tác trên phần mềm.
            aiItem.Click += (sender, args) => ToggleAiAssistant();
            var aiButton = new SimpleButton { Text = "AI", Size = new System.Drawing.Size(52, 36), Anchor = AnchorStyles.Right | AnchorStyles.Bottom };
            aiButton.Location = new System.Drawing.Point(ClientSize.Width - 64, ClientSize.Height - 48);
            aiButton.Click += (sender, args) => ToggleAiAssistant();
            Controls.Add(aiButton);
            aiButton.BringToFront();
            Shown += (sender, args) => aiButton.BringToFront();
            mainAccordionGroup.Elements.Add(aiItem);
            SetFluentIcon(aiItem, "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z M8 10h8 M8 14h5");
        }

        private PCTP.AI.FormAiAssistant _aiAssistant;

        private void ToggleAiAssistant()
        {
            if (_aiAssistant == null || _aiAssistant.IsDisposed)
                _aiAssistant = new PCTP.AI.FormAiAssistant(OpenModuleFlow, OpenMenuItemByName);
            _aiAssistant.Toggle(this);
        }

        /// <summary>
        /// Giao diện menu: ô tìm menu nhanh của AccordionControl (gõ một phần tên chức năng để lọc, kể cả mục trong nhóm con),
        /// chữ nhóm đậm hơn chữ mục và thanh menu rộng đủ cho tên đầy đủ.
        /// </summary>
        private void ConfigureMenuAppearance()
        {
            accordionControl.ShowFilterControl = ShowFilterControl.Always;
            accordionControl.Width = 300;
            accordionControl.Appearance.Group.Normal.Font = new System.Drawing.Font("Segoe UI Semibold", 10.5F);
            accordionControl.Appearance.Item.Normal.Font = new System.Drawing.Font("Segoe UI", 9.75F);
        }

        // Icon menu: SVG nét (Fluent-style) tô theo màu chữ của SKIN đang chọn (xem PCTP.Shell.UI.ShellTheme).
        // Mỗi mục nhớ "path" của nó để dựng lại khi đổi theme: không còn màu cố định, không còn mục lẻ loi không icon.
        private readonly System.Collections.Generic.Dictionary<AccordionControlElement, string> _menuIconPaths =
            new System.Collections.Generic.Dictionary<AccordionControlElement, string>();
        private readonly System.Collections.Generic.Dictionary<BarItem, string> _ribbonIconPaths =
            new System.Collections.Generic.Dictionary<BarItem, string>();

        private void SetFluentIcon(AccordionControlElement element, string pathData)
        {
            if (element == null) return;
            _menuIconPaths[element] = pathData;
            element.ImageOptions.Image = null;
            element.ImageOptions.SvgImage = PCTP.Shell.UI.ShellTheme.Create(pathData);
        }

        /// <summary>Gán icon cho nút ribbon (theo màu skin) và nhớ để tô lại khi đổi theme.</summary>
        private void SetRibbonIcon(BarItem item, string pathData)
        {
            if (item == null) return;
            _ribbonIconPaths[item] = pathData;
            item.ImageOptions.SvgImage = PCTP.Shell.UI.ShellTheme.Create(pathData);
        }

        /// <summary>Mục menu nào chưa có icon riêng (đa số mục tạo bằng CreateMenuItem) thì chọn icon theo nội dung tên mục.</summary>
        private void AssignDefaultMenuIcons(System.Collections.Generic.IEnumerable<AccordionControlElement> elements)
        {
            if (elements == null) return;
            foreach (AccordionControlElement element in elements)
            {
                if (element == null) continue;
                if (!_menuIconPaths.ContainsKey(element))
                    SetFluentIcon(element, PCTP.Shell.UI.ShellTheme.ForMenuText(
                        element.Name, element.Text, element.Style == ElementStyle.Group));
                AssignDefaultMenuIcons(element.Elements.Cast<AccordionControlElement>());
            }
        }

        /// <summary>Tô lại toàn bộ icon (menu + ribbon + thanh hệ thống) theo skin hiện tại. Gọi khi đổi theme.</summary>
        private void RefreshThemedIcons()
        {
            if (IsDisposed) return;
            AssignDefaultMenuIcons(accordionControl.Elements.Cast<AccordionControlElement>());
            foreach (var pair in _menuIconPaths.ToList())
                pair.Key.ImageOptions.SvgImage = PCTP.Shell.UI.ShellTheme.Create(pair.Value);
            foreach (var pair in _ribbonIconPaths.ToList())
                pair.Key.ImageOptions.SvgImage = PCTP.Shell.UI.ShellTheme.Create(pair.Value);
            foreach (var pair in _groupIconPaths.ToList())
                pair.Key.ImageOptions.SvgImage = PCTP.Shell.UI.ShellTheme.Create(pair.Value);
            if (_systemInfo != null) _systemInfo.ApplyIcons();
            if (_fgHome != null) _fgHome.ApplyTheme();
        }

        private void ApplyFluentMenuIcons()
        {
            // Nhóm module cấp 1 + mục "Sơ đồ chức năng"
            SetFluentIcon(_menuLinhKien, "M12 2 3 7v10l9 5 9-5V7l-9-5Z M3 7l9 5 9-5 M12 12v10");
            SetFluentIcon(_menuKiemKe, "M9 4h6v3H9z M7 5H5v16h14V5h-2 M9 14l2 2 4-4");
            SetFluentIcon(_menuNhapKhoQc, "M4 4h16v16H4z M8 8h8 M8 12h8 M8 16h4 M16 15l2 2 3-4");
            SetFluentIcon(_menuSanXuat, "M3 21V10l6 3V10l6 3V6h6v15H3Z M7 17h2 M12 17h2 M17 17h2");
            SetFluentIcon(_menuThanhPham, "M4 7.5 12 3l8 4.5v9L12 21l-8-4.5v-9Z M4 7.5l8 4.5 8-4.5 M12 12v9");
            SetFluentIcon(_menuIfsMap, "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z M3 12h18 M12 3c3 3 3 15 0 18 M12 3c-3 3-3 15 0 18");
            SetFluentIcon(_menuQuanTri, "M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8Z M12 2v3 M12 19v3 M2 12h3 M19 12h3 M5 5l2 2 M17 17l2 2 M19 5l-2 2 M7 17l-2 2");
            foreach (var module in PCTP.Shell.Navigation.ModuleFlowCatalog.All)
                SetFluentIcon(FindMenuItem(accordionControl.Elements.Cast<AccordionControlElement>(),
                    PCTP.Shell.Navigation.ModuleFlowCatalog.MenuItemName(module.Key)),
                    "M4 6h6v4H4z M14 6h6v4h-6z M9 14h6v4H9z M10 8h4 M12 10v4");
            // Nhập kho & QC
            SetFluentIcon(NHAccordionControlElement, "M3 7.5 12 3l9 4.5-9 4.5-9-4.5Z M3 12l9 4.5 9-4.5 M3 16.5 12 21l9-4.5");
            SetFluentIcon(E_NhapTP, "M4 7.5 12 3l8 4.5v9L12 21l-8-4.5v-9Z M4 7.5l8 4.5 8-4.5 M12 12v9");
            SetFluentIcon(E_NhapTP_0QR, "M4 4h16v16H4z M8 8h3v3H8z M14 8h2 M14 12h2 M8 14h8");
            SetFluentIcon(accordionControlElement_QCDinhHuong, "M12 3 20 6v5c0 5-3.4 8.2-8 10-4.6-1.8-8-5-8-10V6l8-3Z M8.5 12l2.2 2.2 4.8-5");
            SetFluentIcon(accordionControlElement_QCXacNhanCuoi, "M12 3 20 6v5c0 5-3.4 8.2-8 10-4.6-1.8-8-5-8-10V6l8-3Z M8.5 12l2.2 2.2 4.8-5");
            // Xử lý hàng lỗi
            SetFluentIcon(E_Trahang, "M12 3 21 19H3L12 3Z M12 9v4 M12 16.5h.01");
            SetFluentIcon(trahangngPD, "M7 3h8l4 4v14H7z M15 3v5h4 M10 12h6 M10 16h6");
            SetFluentIcon(trahangndHVN, "M4 5h16 M4 12h16 M4 19h16 M8 3v4 M8 10v4 M8 17v4");
            // Công cụ
            SetFluentIcon(accordionControlElement20, "M14 6a5 5 0 0 0-6.5 6.5L3 17l4 4 4.5-4.5A5 5 0 0 0 18 10l-3 3-4-4 3-3Z");
            SetFluentIcon(accordionControlElement21, "M12 7v5l3 2 M12 3a9 9 0 1 0 9 9 9 9 0 0 0-9-9Z");
            SetFluentIcon(accordionControlElement19, "M4 4h16v16H4z M8 8h8 M8 12h8 M8 16h5");
            SetFluentIcon(accordionControlElement24, "M5 5h5v5H5z M14 14h5v5h-5z M10 7h4a3 3 0 0 1 3 3v4 M14 17h-4a3 3 0 0 1-3-3v-4");
            SetFluentIcon(acrImageControl, "M4 5h16v14H4z M4 16l5-5 4 4 3-3 4 4 M9 9h.01");
            SetFluentIcon(cmdRackControl, "M3 21V8l9-5 9 5v13 M3 8h18 M8 21v-7h8v7 M8 10h.01 M16 10h.01");
            SetFluentIcon(accordionControlElement38, "M5 4h14v16H5z M8 8h8 M8 12h8 M8 16h5");
            SetFluentIcon(accordionControlElement30, "M12 3 21 19H3L12 3Z M12 9v4 M12 16.5h.01");
            // Giao hàng
            SetFluentIcon(accordionControlElement22, "M3 7h11v10H3z M14 10h4l3 3v4h-7z M7 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z M18 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z");
            SetFluentIcon(E_GHHVN_MP, "M3 7h11v10H3z M14 10h4l3 3v4h-7z M7 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z M18 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z");
            SetFluentIcon(E_GHHVN_SP, "M3 7h11v10H3z M14 10h4l3 3v4h-7z M7 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z M18 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z");
            SetFluentIcon(HTDelever, "M3 7h11v10H3z M14 10h4l3 3v4h-7z M7 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z M18 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z");
            SetFluentIcon(accordionControlElement36, "M3 21V8l9-5 9 5v13 M3 8h18 M8 21v-7h8v7");
            SetFluentIcon(accordionControlElement37, "M4 5h16 M4 12h16 M4 19h16 M8 3v4 M8 10v4 M8 17v4");
            // Tra cứu & báo cáo
            SetFluentIcon(accordionControlElement28, "M10 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14Z M15 15l6 6");
            SetFluentIcon(E_Tracuulotno, "M10 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14Z M15 15l6 6 M7 10h6");
            SetFluentIcon(E_TKTK, "M4 20V10 M10 20V4 M16 20v-7 M22 20H2");

            // Mọi mục còn lại (kể cả mục thêm lúc chạy) cũng có icon cùng bộ, cùng màu theo skin.
            AssignDefaultMenuIcons(accordionControl.Elements.Cast<AccordionControlElement>());
        }

        private void NormalizeHangLoiNavigation()
        {
            // The designer historically placed the QC entries under "Nhập Kho & QC".
            // They belong to the HangLoi workflow and must live under one business area.
            NHAccordionControlElement.Elements.Remove(accordionControlElement_QCDinhHuong);
            NHAccordionControlElement.Elements.Remove(accordionControlElement_QCXacNhanCuoi);

            if (!E_Trahang.Elements.Contains(accordionControlElement_QCDinhHuong))
                E_Trahang.Elements.Add(accordionControlElement_QCDinhHuong);
            if (!E_Trahang.Elements.Contains(accordionControlElement_QCXacNhanCuoi))
                E_Trahang.Elements.Add(accordionControlElement_QCXacNhanCuoi);

            // E_Trahang is a group, not an action. The old designer handler opened
            // the workflow when the group itself was clicked, which is ambiguous.
            E_Trahang.Click -= E_Trahang_Click;

            // Both legacy child entries now route through the single workflow screen.
            // The workflow screen itself determines the active step from the ticket state.
            trahangngPD.Click -= trahangngPD_Click;
            trahangngPD.Click += trahangngPD_Click;
            trahangndHVN.Click -= trahangndHVN_Click;
            trahangndHVN.Click += trahangndHVN_Click;

            // Remove duplicate legacy entry points.  Keep the controls in the
            // designer for backward compatibility, but do not expose them twice.
            accordionControlElement30.Visible = false;
            accordionControlElement37.Visible = false;
        }

        private void Main_APP_Load(object sender, EventArgs e)
        {
            ApplySavedTheme();   // theme DevExpress đã chọn của tài khoản (mặc định Caramel)
            PCTP.Shell.UI.GridFocusStyle.Install(); // chữ dòng focus không còn trắng trên nền nhạt
            InitializeShellComposition();
            _systemInfo = new ShellSystemInfoRibbon(ribbonControl, ribbonPage,
                () => OpenSecurityAdministration(this, EventArgs.Empty),
                () => OpenChangePassword(this, EventArgs.Empty),
                () => OpenSignOut(this, EventArgs.Empty));
            InstallThemeMenu();   // nhóm Giao diện (Theme) riêng trên ribbon
            InstallRibbonIcons(); // icon cho Điều hướng / Giao diện / Hệ thống, tô theo skin
            InitializeUserIdentityStatus();
            InitializeDashboard();
            RefreshSystemInfo();
            RefreshThemedIcons();
            // Nạp số liệu trang chủ ngay khi mở: trước đây các thẻ chỉ nạp khi bấm "Làm mới" hoặc đổi Site nên cứ hiện "…".
            if (_fgHome != null) _fgHome.RefreshData();
            if (_insights != null) _insights.RefreshData();
            InstallQcUiBridgeIfRequested(); // test-only; no-op unless PCTP_QC_UI_BRIDGE=1
        }

        private void InitializeShellComposition()
        {
            _dashboardFactory = new MainAppDashboardFactory();
            Action openHangChoGiao = () => OpenHangChoGiao(this, EventArgs.Empty);
            Action openTonKho = () => OpenTonKhoThanhPham(this, EventArgs.Empty);
            // Một dải "Việc cần xử lý" + các thẻ theo quyền + danh sách việc cụ thể theo quyền.
            // Thanh KPI cũ (WarehouseDashboardBar) trùng hoàn toàn với dải này nên không dựng nữa.
            _worklistBar = _dashboardFactory.CreateWorklist(OpenNhapKhoFromDashboard, openHangChoGiao, openTonKho);
            _fgHome = _dashboardFactory.CreateFgHome(OpenNhapKhoFromDashboard, openHangChoGiao, openTonKho);
            _insights = _dashboardFactory.CreateInsights(OpenNhapKhoFromDashboard, openHangChoGiao, openTonKho);
            _controlCenter = new WmsControlCenterBar(_wmsHelp);
            _controlCenter.RefreshRequested += ControlCenter_RefreshRequested;
            _controlCenter.OverviewToggleRequested += ControlCenter_OverviewToggleRequested;
            _controlCenter.SetOverviewVisible(true);

            // Dashboard chia TRÊN / DƯỚI:
            // Panel trên: tổng quan/KPI theo quyền (4 KPI cards nằm ngang).
            // Panel dưới: bộ lọc + biểu đồ MES, nhận phần lớn chiều cao.
            _dashboardSplit = new SplitContainer
            {
                Name = "splitMesDashboard",
                Dock = DockStyle.Fill,
                Orientation = Orientation.Horizontal,
                BorderStyle = BorderStyle.FixedSingle,
                SplitterWidth = 6,
                // Min sizes are zero because the host panel can be temporarily narrow
                // during form construction and when the user resizes the window.
                Panel1MinSize = 0,
                Panel2MinSize = 0,
                FixedPanel = FixedPanel.Panel1,
                IsSplitterFixed = false
            };

            _fgHome.Dock = DockStyle.Fill;
            _fgHome.Margin = Padding.Empty;
            _dashboardSplit.Panel1.Controls.Add(_fgHome);

            _dashboardChartLayout = new TableLayoutPanel
            {
                Name = "layoutMesDashboardCharts",
                Dock = DockStyle.Fill,
                Margin = Padding.Empty,
                Padding = Padding.Empty,
                ColumnCount = 1,
                RowCount = 2
            };
            _dashboardChartLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100F));
            _dashboardChartLayout.RowStyles.Add(new RowStyle(SizeType.Absolute, 58F));
            _dashboardChartLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 100F));

            Control dashboardFilter = _insights.DashboardFilterBar;
            dashboardFilter.Dock = DockStyle.Fill;
            dashboardFilter.Height = 58;
            dashboardFilter.Visible = true;
            _insights.Dock = DockStyle.Fill;
            _insights.Margin = Padding.Empty;
            _dashboardChartLayout.Controls.Add(dashboardFilter, 0, 0);
            _dashboardChartLayout.Controls.Add(_insights, 0, 1);
            _dashboardSplit.Panel2.Controls.Add(_dashboardChartLayout);

            panel2.Controls.Add(_dashboardSplit);
            _dashboardSplit.SizeChanged += DashboardSplit_SizeChanged;
            SetDashboardSplitterDistance();
            Controls.Add(_worklistBar);
            Controls.Add(_controlCenter);
            _dashboardSplit.BringToFront();
            _controlCenter.BringToFront();
            _worklistBar.BringToFront();
        }

        private void DashboardSplit_SizeChanged(object sender, EventArgs e)
        {
            SetDashboardSplitterDistance();
        }

        private void SetDashboardSplitterDistance()
        {
            if (_dashboardSplit == null || _dashboardSplit.IsDisposed) return;

            // Horizontal SplitContainer uses Height (not Width) for SplitterDistance.
            // Keep the overview compact and reserve most vertical space for charts.
            int available = _dashboardSplit.Height - _dashboardSplit.SplitterWidth;
            if (available <= 0) return;
            int maxDistance = Math.Max(0, available);
            int target = Math.Min(220, maxDistance);
            if (_dashboardSplit.Height <= _dashboardSplit.SplitterWidth) return;
            if (_dashboardSplit.SplitterDistance != target)
                _dashboardSplit.SplitterDistance = target;
        }

        private void ControlCenter_RefreshRequested(object sender, EventArgs e)
        {
            RefreshDashboard();
        }

        private void ControlCenter_OverviewToggleRequested(object sender, EventArgs e)
        {
            if (_fgHome == null || _fgHome.IsDisposed || _controlCenter == null || _dashboardSplit == null) return;
            bool visible = _dashboardSplit.Panel1Collapsed;
            _dashboardSplit.Panel1Collapsed = !visible;
            _controlCenter.SetOverviewVisible(visible);
            _dashboardSplit.PerformLayout();
            panel2.PerformLayout();
        }

        private void InitializeUserIdentityStatus()
        {
            if (_userIdentityStatus == null)
            {
                _userIdentityStatus = new BarStaticItem
                {
                    Name = "barUserIdentityStatus",
                    Id = ribbonControl.Items.Count + 100,
                    Alignment = BarItemLinkAlignment.Right,
                    AutoSize = BarStaticItemSize.Spring
                };
                ribbonControl.Items.Add(_userIdentityStatus);
                ribbonStatusBar.ItemLinks.Add(_userIdentityStatus);
            }

            RefreshUserIdentityStatus();
            InitializeSiteStatus();
        }

        /// <summary>Nút Site trên thanh trạng thái: Site làm việc hiện tại của tài khoản; bấm để đổi trong phạm vi quyền SITE.</summary>
        private void InitializeSiteStatus()
        {
            if (_siteStatus == null)
            {
                _siteStatus = new BarButtonItem
                {
                    Name = "barSiteStatus",
                    Id = ribbonControl.Items.Count + 101,
                    Alignment = BarItemLinkAlignment.Right
                };
                _siteStatus.ItemClick += (s, e) => ChangeWorkingSite();
                ribbonControl.Items.Add(_siteStatus);
                ribbonStatusBar.ItemLinks.Add(_siteStatus);
                EventHandler onChanged = (s, e) =>
                {
                    if (IsDisposed || !IsHandleCreated) return;
                    // Nhớ Site theo tài khoản để lần mở sau không phải chọn lại; số liệu trang chủ theo Site nên nạp lại khi Site đổi.
                    SitePreferenceStore.Save(UserSession.Current == null ? null : UserSession.Current.UserName, ActiveSiteStore.Current);
                    BeginInvoke(new Action(() =>
                    {
                        RefreshSiteStatus();
                        RefreshSiteScopedWidgets();
                    }));
                };
                ActiveSiteStore.Changed += onChanged;
                FormClosed += (s, e) => ActiveSiteStore.Changed -= onChanged;
            }
            RefreshSiteStatus();
        }

        private void RefreshSiteStatus()
        {
            if (_siteStatus == null) return;
            string site = ActiveSiteStore.Current;
            _siteStatus.Caption = "Site: " + (string.IsNullOrWhiteSpace(site) ? "chưa chọn" : site);
            _siteStatus.Hint = "Site làm việc theo quyền của tài khoản. Bấm để đổi (chỉ các Site được cấp quyền).";
        }

        private void ChangeWorkingSite()
        {
            try
            {
                var session = UserSession.Current;
                if (session == null) return;
                var sites = DocumentSiteResolver.CandidatesAcrossFunctions(session, LoadActiveSites);
                if (sites.Count == 0)
                {
                    XtraMessageBox.Show(this, "Tài khoản chưa được cấp quyền Site nào.", "Site", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                string target = sites.Count == 1 ? sites[0] : PickSite(sites, "làm việc");
                if (string.IsNullOrWhiteSpace(target)) return;
                // Chốt chặn đổi Site nằm trong ActiveSiteStore.Set (GuardSiteChange): hỏi đóng các màn đang mở; từ chối thì Site giữ nguyên.
                ActiveSiteStore.Set(target);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Site", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        /// <summary>Các cửa sổ nghiệp vụ đang mở (modeless, ngoài Shell). Chúng nạp dữ liệu theo Site lúc mở nhưng thao tác tiếp theo đọc/ghi theo Site hiện hành.</summary>
        private System.Collections.Generic.List<Form> OpenBusinessForms(Form except = null)
        {
            return Application.OpenForms.Cast<Form>()
                .Where(f => f != null && !ReferenceEquals(f, this) && !ReferenceEquals(f, except) && !f.IsDisposed && f.Visible && !f.Modal)
                .ToList();
        }

        /// <summary>
        /// Đăng ký làm <see cref="ActiveSiteStore.ChangeGuard"/>. Luôn chạy trên luồng UI (Set có thể được gọi từ luồng nền).
        /// Màn hình gây ra việc đổi (ô chọn Site của chính nó) được miễn: nó tự nạp lại theo sự kiện đổi Site.
        /// </summary>
        private bool GuardSiteChange(string currentSite, string targetSite, object source)
        {
            if (IsDisposed || Disposing) return true;
            if (InvokeRequired)
                return (bool)Invoke(new Func<string, string, object, bool>(GuardSiteChange), currentSite, targetSite, source);
            Form sourceForm = (source as Control) == null ? null : ((Control)source).FindForm();
            return ConfirmCloseBusinessFormsForSiteChange(targetSite, sourceForm);
        }

        /// <summary>
        /// Đổi Site khi còn màn nghiệp vụ mở sẽ làm màn đó hiển thị dữ liệu Site cũ nhưng ghi theo Site mới.
        /// Vì vậy phải đóng chúng trước. Trả về false (giữ nguyên Site) nếu người dùng từ chối hoặc có màn không đóng được
        /// (ví dụ đang có thay đổi chưa lưu và người dùng chọn ở lại).
        /// </summary>
        private bool ConfirmCloseBusinessFormsForSiteChange(string targetSite, Form sourceForm)
        {
            string current = ActiveSiteStore.Current;
            if (string.IsNullOrWhiteSpace(current) ||
                string.Equals(current, targetSite, StringComparison.OrdinalIgnoreCase)) return true;
            var open = OpenBusinessForms(sourceForm);
            if (open.Count == 0) return true;

            string names = string.Join(Environment.NewLine,
                open.Take(8).Select(f => "  • " + (string.IsNullOrWhiteSpace(f.Text) ? f.GetType().Name : f.Text)));
            if (open.Count > 8) names += Environment.NewLine + "  … và " + (open.Count - 8) + " màn hình khác";
            var answer = XtraMessageBox.Show(this,
                "Đang mở " + open.Count + " màn hình của Site " + current + ":" + Environment.NewLine + names +
                Environment.NewLine + Environment.NewLine +
                "Đổi sang Site " + targetSite + " cần đóng các màn hình này để không ghi nhầm dữ liệu giữa hai Site." +
                Environment.NewLine + "Đóng tất cả và đổi Site?",
                "Đổi Site", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (answer != DialogResult.Yes) return false;

            foreach (var form in open)
            {
                if (!form.IsDisposed) form.Close();   // FormClosing của màn có thể hỏi lưu: người dùng chọn ở lại thì dừng
            }
            var stillOpen = OpenBusinessForms(sourceForm);
            if (stillOpen.Count > 0)
            {
                XtraMessageBox.Show(this,
                    "Chưa đổi Site vì còn màn hình chưa đóng: " + (string.IsNullOrWhiteSpace(stillOpen[0].Text) ? stillOpen[0].GetType().Name : stillOpen[0].Text) +
                    ". Hãy lưu hoặc đóng màn hình đó rồi đổi Site lại.",
                    "Đổi Site", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return false;
            }
            return true;
        }

        private void RefreshUserIdentityStatus()
        {
            var session = UserSession.Current;
            if (_userIdentityStatus == null || session == null) return;

            string displayName = string.IsNullOrWhiteSpace(session.DisplayName)
                ? session.UserName
                : session.DisplayName.Trim();
            string employee = string.IsNullOrWhiteSpace(session.EmployeeCode)
                ? "Chưa liên kết mã nhân viên"
                : "Mã NV: " + session.EmployeeCode.Trim();
            int permissionCount = session.Permissions == null
                ? 0
                : session.Permissions.Count(p => p != null && p.IsAllowed);

            _userIdentityStatus.Caption = "Đăng nhập: " + displayName +
                "  |  " + employee +
                "  |  Tài khoản: " + session.UserName +
                "  |  Quyền: " + permissionCount;
            _userIdentityStatus.Hint = "User ID: " + session.UserId +
                Environment.NewLine + "Tên hiển thị: " + displayName +
                Environment.NewLine + employee +
                Environment.NewLine + "Tài khoản: " + session.UserName +
                Environment.NewLine + "Số quyền được cấp: " + permissionCount;
        }

        private void InitializeDashboard()
        {
            // Chỉ còn đọc tên máy / máy bắn QR cho ribbon "Hệ thống"; biểu đồ giao hàng IFS (HVN / YMVN) đã bỏ.
            lblHostName.Visible = false;
            lblMayBan.Visible = false;
            _dashboard = new MainAppDashboardController(_waitForm, lblHostName, lblMayBan, tgxem);
            _dashboard.Initialize();
        }

        private void OpenNhapKhoFromDashboard()
        {
            // Mở thẳng màn hình tiến trình nhập kho — không dựng/hiện bản đồ kho (MainStockSV).
            WarehouseProcessNavigator.OpenNhapKhoTienTrinh(this);
        }

        // Máy đang chạy / máy được bắn QR / DB đang thao tác — hiển thị trên Ribbon.
        private void RefreshSystemInfo()
        {
            if (_systemInfo != null)
                _systemInfo.Update(hostname, TM_BANQR, QrHostOwnsAny);
        }

        /// <summary>
        /// Nạp lại trang chủ khi Site làm việc đổi. Các thẻ, dải việc cần xử lý và danh sách việc theo quyền đều phụ thuộc Site,
        /// nếu không sẽ còn số liệu của Site cũ (hoặc trống do lúc mở chưa chọn Site).
        /// </summary>
        private void RefreshSiteScopedWidgets()
        {
            if (IsDisposed) return;
            if (_dashboard != null)
                _dashboard.Refresh();
            RefreshSystemInfo();
            if (_worklistBar != null)
                _worklistBar.RefreshWorklist();
            if (_fgHome != null)
                _fgHome.RefreshData();
            if (_insights != null)
                _insights.RefreshData();
        }

        public void RefreshDashboard()
        {
            if (_dashboard != null)
                _dashboard.Refresh();
            RefreshSystemInfo();
            if (_worklistBar != null)
                _worklistBar.RefreshWorklist();
            if (_fgHome != null)
                _fgHome.RefreshData();
            if (_insights != null)
                _insights.RefreshData();
        }


        /// <summary>
        /// Adds MES entry points with their own permission checks. Production items (Control Tower dòng chảy sản xuất,
        /// Product Structure) go to "Sản xuất MES"; component Control Tower goes to "Linh kiện PART"
        /// (the single "Điều hành linh kiện MES" entry, menuKhoLinhKien, lives in BuildStandardMenus). The standard "Quản lý linh kiện MES" menu remains in BuildStandardMenus.
        /// </summary>
        private void AddMesBomNavigation()
        {
            if (_menuSanXuat == null) return;

            // Read-only Control Tower is the cross-department entry point; individual task forms remain action-scoped.
            AddMesMenuItem(_menuSanXuat, "menuMesProductionFlow", "MES Control Tower - Dòng chảy sản xuất",
                "MES.PRODUCTION_FLOW", () => new FormMesProductionControlTower());
            // Dòng chảy linh kiện thuộc nhóm "Linh kiện PART" (cùng nhóm với Quản lý linh kiện MES), không thuộc "Sản xuất MES".
            AccordionControlElement componentTrace = _menuLinhKien == null ? _menuSanXuat : _menuLinhKien.Elements
                .Cast<AccordionControlElement>().FirstOrDefault(x => x.Name == "menuLinhKienTrace") ?? _menuLinhKien;
            AddMesMenuItem(componentTrace, "menuMesComponentFlow", "MES Control Tower - Dòng chảy linh kiện",
                "WAREHOUSE.COMPONENT_STOCK", () => new FormMesComponentControlTower());
            // Kho thành phẩm: 2 màn hình chỉ đọc, quyền riêng SHIPPING.FG_TOWER (migration 087).
            // Thuộc module Kho thành phẩm; không gộp vào nhóm kiểm kê chung.
            AddMesMenuItem(_menuThanhPham ?? _menuSanXuat, "menuMesFgControlTower", "MES Control Tower - Dòng chảy kho thành phẩm",
                "SHIPPING.FG_TOWER", () => new FormMesFgControlTower());
            AddMesMenuItem(_menuThanhPham ?? _menuSanXuat, "menuMesFgFlowConsole", "Quản lý luồng dữ liệu kho TP",
                "SHIPPING.FG_TOWER", () => new FormMesFgFlowConsole());
            // "Điều hành linh kiện MES" (FormKhoLinhKien) chỉ có MỘT mục menu: menuKhoLinhKien trong BuildStandardMenus.
            // Chỉ giữ một mục điều hành linh kiện để tránh mở trùng cùng màn hình.
            // Kiểm kê là nghiệp vụ chung toàn nhà máy (PART / WIP / FG) nên nằm ở nhóm riêng "Kiểm kê kho", không thuộc "Linh kiện".
            // Quyền VIEW + data scope AREA được kiểm tra lại trong form.
            AddMesMenuItem(_menuKiemKe ?? _menuSanXuat, "menuMesStocktake", "Kiểm kê kho MES (PART / WIP / FG)",
                "WAREHOUSE.STOCK_VIEW", () => new FormMesStocktake());
            // Giám sát chỉ đọc luồng kiểm kê (cùng quyền xem + phạm vi Area / kho với màn Kiểm kê); không có đường ghi.
            AddMesMenuItem(_menuKiemKe ?? _menuSanXuat, "menuMesStocktakeFlow", "MES Control Tower - Dòng chảy kiểm kê kho",
                "WAREHOUSE.STOCK_VIEW", () => new FormMesStocktakeControlTower());
            AddMesMenuItem(_menuKiemKe ?? _menuSanXuat, "menuMesStocktakeFlowConsole", "Quản lý luồng dữ liệu kiểm kê",
                "WAREHOUSE.STOCK_VIEW", () => new FormMesStocktakeFlowConsole());

            var bomItem = new AccordionControlElement
            {
                Name = "menuMesBomGraphic",
                Text = "Cấu trúc sản phẩm (BOM)",
                Style = ElementStyle.Item
            };
            EventHandler bomHandler = (s, e) =>
                FormWindowManager.ShowSingle(this, () => new FormProductStructureGraphic());
            bomItem.Click += bomHandler;
            _menuActions[bomItem.Name] = bomHandler;
            _menuSanXuat.Elements.Add(bomItem);   // visibility: MenuFunctionMap → MES.BOM_VIEW
            AddMesMenuItem(_menuSanXuat, "menuMesManualBom", "Quản lý Part / BOM nội bộ (MANUAL)",
                "MES.MANUAL_BOM", () => new PCTP.Modules.MesBom.FormManualBomManagement());
        }

        private void AddMesMenuItem(AccordionControlElement group, string name, string caption,
            string permission, Func<Form> createForm, string additionalPermission = null)
        {
            var session = UserSession.Current;
            bool allowed = session != null && session.HasPermission(permission, "VIEW") &&
                (string.IsNullOrWhiteSpace(additionalPermission) ||
                 session.HasPermission(additionalPermission, "VIEW"));
            var item = new AccordionControlElement
            {
                Name = name,
                Text = caption,
                Style = ElementStyle.Item,
                Visible = allowed
            };
            EventHandler handler = (s, e) =>
            {
                if (!allowed)
                    throw new UnauthorizedAccessException("Tài khoản không có quyền mở chức năng " + caption + ".");
                FormWindowManager.ShowSingle(this, createForm, name);
            };
            item.Click += handler;
            _menuActions[name] = handler;
            group.Elements.Add(item);
        }

        private void accordionControl_SelectedElementChanged(object sender, SelectedElementChangedEventArgs e) { }

        private void barButtonNavigation_ItemClick(object sender, ItemClickEventArgs e)
        {
            accordionControl.SelectedElement = E_NhapTP;
        }

        private void E_Trahang_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this); }
        private void trahangngPD_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this); }
        private void trahangndHVN_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this); }
        private void E_NhapTP_Click(object sender, EventArgs e) { OpenNhapThanhPhamQr(); }
        private void E_NhapTP_0QR_Click(object sender, EventArgs e) { }
        private void E_GHHVN_MP_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenGiaoHangCustomerPicker(this); }
        private void E_GHHVN_SP_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenGiaoHangCustomerPicker(this); }
        private void HTDelever_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenGiaoHangCustomerPicker(this); }
        private void E_Tracuulotno_Click(object sender, EventArgs e) { OpenTraCuuLot(); }
        private void E_In_Le_Click(object sender, EventArgs e) { }
        private void E_TKTK_Click(object sender, EventArgs e) { OpenBaoCaoTongHop(); }

        private void accordionControlElement21_Click(object sender, EventArgs e)
        {
            FormWindowManager.ShowSingle(this, () => new UF_CHANGETIME());
        }

        private void accordionControlElement23_Click(object sender, EventArgs e) { }
        private void accordionControlElement27_Click(object sender, EventArgs e) { }

        // Quản lý quyền đọc QR theo từng khách hàng: xem máy nào đang đọc khách nào, chiếm quyền / nhả khoá,
        // và đăng ký máy được phép đọc. Quyền đọc được giành tự động khi mở màn hình giao hàng.
        private void accordionControlElement24_Click(object sender, EventArgs e)
        {
            FormWindowManager.ShowSingle(this, () => new PCTP.Shell.UI.FormQuanLyMayDocQR());
        }

        private void InGhepLot_Click(object sender, EventArgs e) { }

        private void btHelp_ItemClick(object sender, ItemClickEventArgs e)
        {
            _wmsHelp.Show(this, WmsHelpContext.Resolve(this));
        }

        private void acrImageControl_Click(object sender, EventArgs e)
        {
            FormWindowManager.ShowSingle(this, () => new FrmImageControl());
        }

        private void cmdRackControl_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenBanDoKho(this); }

        private void accordionControlElement19_Click(object sender, EventArgs e)
        {
            QRCODE_HVN.Report.GHEPLOT report = new QRCODE_HVN.Report.GHEPLOT();
            ReportDesignTool designTool = new ReportDesignTool(report);
            report.DesignerLoaded += report_DesignerLoaded;
            designTool.ShowRibbonDesignerDialog();
        }

        private void report_DesignerLoaded(object sender, DesignerLoadedEventArgs e)
        {
            _waitForm.Run(
                () =>
                {
                    IToolboxService toolbox = (IToolboxService)e.DesignerHost.GetService(typeof(IToolboxService));
                    if (toolbox != null) toolbox.AddToolboxItem(new ToolboxItem(typeof(XRZipCode)));
                },
                "Đang khởi tạo Report Designer...");
        }

        private int _tickerStep = 10;

        private void timer1_Tick_1(object sender, EventArgs e)
        {
            tgxem.Left += _tickerStep;
            if (tgxem.Left >= 100) timer1.Enabled = false;
        }

        private void accordionControlElement36_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenBanDoKho(this); }
        private void accordionControlElement30_Click_1(object sender, EventArgs e) { WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this); }

        private void accordionControlElement38_Click(object sender, EventArgs e)
        {
            // Không đi qua OpenFromMenu (đoán quyền theo tiêu đề): kiểm đúng chức năng, rồi chọn Site trong phạm vi được cấp.
            const string function = PCTP.Modules.GiaoHangKhach.Repositories.FifoPolicyRepository.FunctionCode;
            try
            {
                var session = PCTP.Security.UserSession.Current;
                if (session == null || !session.HasPermission(function, "VIEW"))
                {
                    XtraMessageBox.Show(this, "Bạn không có quyền xem cấu hình FIFO.",
                        "PCTP - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                string site = ResolveDocumentSite(function);
                if (site == null) return; // người dùng huỷ hộp chọn Site
                FormWindowManager.ShowSingle(this, () => new FormItemFifoConfig(site), "FifoConfig:" + site);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không thể mở cấu hình FIFO.\r\n\r\n" + ex.Message,
                    "Cấu hình FIFO", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void accordionControlElement37_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this); }
        private void accordionControlElement_QCDinhHuong_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenQCDinhHuong(this); }
        private void accordionControlElement_QCXacNhanCuoi_Click(object sender, EventArgs e) { WarehouseProcessNavigator.OpenQCXacNhanCuoi(this); }
    }

    public static class HTMLHelpClass
    {
        private static string _helpNamespace;
        public static string HelpNamespace { get { return _helpNamespace; } set { _helpNamespace = value; } }
        public static string GetLocalHelpFileName(string fileName)
        {
            string exeName = Application.ExecutablePath;
            string directory = System.IO.Path.GetDirectoryName(exeName);
            return System.IO.Path.Combine(directory ?? string.Empty, fileName);
        }
    }
}
