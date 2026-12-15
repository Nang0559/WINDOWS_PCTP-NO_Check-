using DevExpress.Utils;
using DevExpress.XtraCharts;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Common;
using PCTP.Modules.NhapKho;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Modules.XuLyHangLoi.Enums;
using PCTP.Modules.XuLyHangLoi.Repository;
using PCTP.Modules.XuatKho.Interfaces;
using PCTP.Security;
using PCTP.Shared.Common;
using PCTP.Shell.UI;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using Series = DevExpress.XtraCharts.Series;
using ViewType = DevExpress.XtraCharts.ViewType;
using PCTP.Shared.MesControls;

namespace PCTP.Shell.Widgets
{
    /// <summary>
    /// MES home statistics dashboard. Each native DevExpress widget is visible and queried
    /// only when the signed-in user has the corresponding VIEW permission.
    /// All charts use live repository data; no sample/demo values are used.
    /// </summary>
    public sealed class WmsRoleInsightPanel : XtraUserControl
    {
        private readonly IPhieuXuLyBatThuongRepository _phieuXuLyRepo;
        private readonly INhapKhoDashboardRepository _nhapKhoRepo;
        private readonly IHangChoGiaoRepository _hangChoGiaoRepo;
        private readonly IProductionFlowService _productionFlowService;
        private readonly IComponentFlowService _componentFlowService;
        private readonly Action _openNhapKho;
        private readonly Action _openHangChoGiao;
        private readonly Action _openTonKho;
        private readonly TableLayoutPanel _rootLayout = new TableLayoutPanel();
        private readonly PanelControl _chartHost = new PanelControl();
        private readonly FlowLayoutPanel _layout = new FlowLayoutPanel();
        private readonly PanelControl _filterBar = new PanelControl();
        internal Control DashboardFilterBar { get { return _filterBar; } }
        private readonly DateTimePicker _fromDate = new DateTimePicker();
        private readonly DateTimePicker _toDate = new DateTimePicker();
        private readonly ComboBoxEdit _period = new ComboBoxEdit();
        private readonly ComboBoxEdit _shift = new ComboBoxEdit();
        private readonly ComboBoxEdit _department = new ComboBoxEdit();
        private readonly LabelControl _siteLabel = new LabelControl();
        private DateTime? _filterFrom;
        private DateTime? _filterTo;
        private string _selectedShift = "Tất cả";
        private string _selectedDepartment = "Tất cả bộ phận được cấp";
        private readonly LabelControl _empty = new LabelControl();
        private readonly List<Widget> _widgets = new List<Widget>();
        private string _permissionSignature = string.Empty;
        private bool _loading;
        private bool _updatingDatePreset;

        private enum ChartKind { Column, Doughnut, Area }

        // Bảng màu hiện đại (indigo / cyan / xanh lá / cam / xám) theo mẫu dashboard.
        private static readonly Color[] ModernPalette =
        {
            Color.FromArgb(105, 108, 255), Color.FromArgb(3, 195, 236), Color.FromArgb(113, 221, 55),
            Color.FromArgb(255, 171, 0), Color.FromArgb(133, 146, 163), Color.FromArgb(255, 62, 29)
        };

        private sealed class Widget
        {
            public ChartKind Kind = ChartKind.Column;
            public string Permission;
            public string Title;
            public Action Open;
            public PanelControl Root;
            public LabelControl Value;
            public LabelControl Subtitle;
            public ChartControl Chart;
            public bool Allowed;
            public DataTable DetailRows;
            public string DetailCategoryColumn;
        }

        public WmsRoleInsightPanel(
            IPhieuXuLyBatThuongRepository phieuXuLyRepo,
            INhapKhoDashboardRepository nhapKhoRepo,
            IHangChoGiaoRepository hangChoGiaoRepo,
            IComponentFlowService componentFlowService,
            IProductionFlowService productionFlowService,
            Action openNhapKho,
            Action openHangChoGiao,
            Action openTonKho)
        {
            _phieuXuLyRepo = phieuXuLyRepo ?? throw new ArgumentNullException("phieuXuLyRepo");
            _nhapKhoRepo = nhapKhoRepo ?? throw new ArgumentNullException("nhapKhoRepo");
            _hangChoGiaoRepo = hangChoGiaoRepo ?? throw new ArgumentNullException("hangChoGiaoRepo");
            _componentFlowService = componentFlowService ?? throw new ArgumentNullException("componentFlowService");
            _productionFlowService = productionFlowService ?? throw new ArgumentNullException("productionFlowService");
            _openNhapKho = openNhapKho ?? throw new ArgumentNullException("openNhapKho");
            _openHangChoGiao = openHangChoGiao ?? throw new ArgumentNullException("openHangChoGiao");
            _openTonKho = openTonKho ?? throw new ArgumentNullException("openTonKho");

            Dock = DockStyle.Fill;
            BuildUi();
            ApplyPermissions();
        }

        private void BuildUi()
        {
            BuildFilterBar();

            // Keep the filter bar as a separate sibling in Main_APP.panel2.
            // This prevents the legacy dashboard/control-center docking order from
            // covering the filter row when the main shell is composed.
            _rootLayout.Dock = DockStyle.Fill;
            _rootLayout.Margin = Padding.Empty;
            _rootLayout.Padding = Padding.Empty;
            _rootLayout.ColumnCount = 1;
            _rootLayout.RowCount = 1;
            _rootLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 100F));

            _filterBar.Dock = DockStyle.Top;
            _filterBar.Height = 58;
            _filterBar.MinimumSize = new Size(0, 58);
            _filterBar.Margin = Padding.Empty;
            _filterBar.Visible = true;

            _chartHost.Dock = DockStyle.Fill;
            _chartHost.BorderStyle = DevExpress.XtraEditors.Controls.BorderStyles.NoBorder;
            _chartHost.Margin = Padding.Empty;
            _layout.Dock = DockStyle.Fill;
            _layout.Padding = new Padding(8, 8, 18, 8);
            _layout.Margin = Padding.Empty;
            _layout.AutoScroll = true;
            _layout.WrapContents = true;
            _layout.FlowDirection = FlowDirection.LeftToRight;
            _layout.HorizontalScroll.Enabled = false;
            _layout.HorizontalScroll.Visible = false;
            _layout.AutoScrollPosition = Point.Empty;
            _layout.VerticalScroll.Enabled = true;
            _layout.VerticalScroll.Visible = true;
            _layout.Resize += (s, e) => ResizeWidgets();

            _empty.Dock = DockStyle.Fill;
            _empty.AutoSizeMode = LabelAutoSizeMode.None;
            _empty.Appearance.TextOptions.HAlignment = HorzAlignment.Center;
            _empty.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _empty.Appearance.Options.UseTextOptions = true;
            _empty.Text = "Chưa có widget thống kê phù hợp với quyền được cấp.";
            _empty.Visible = false;

            _widgets.Add(CreateWidget("SHIPPING.DISPATCH", "GIAO HÀNG", _openHangChoGiao));
            _widgets.Add(CreateWidget("WAREHOUSE.RECEIPT", "NHẬP KHO", _openNhapKho));
            _widgets.Add(CreateWidget("WAREHOUSE.STOCK_VIEW", "TỒN KHO THÀNH PHẨM", _openTonKho, ChartKind.Doughnut));
            _widgets.Add(CreateWidget("QUALITY.RETURN", "QC & HÀNG LỖI",
                delegate { WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this); }, ChartKind.Doughnut));
            _widgets.Add(CreateWidget("WAREHOUSE.COMPONENT_STOCK", "KHO LINH KIỆN · PART",
                delegate { new FormMesComponentControlTower().ShowDialog(this); }));
            _widgets.Add(CreateWidget("MES.PRODUCTION_FLOW", "SẢN XUẤT · DÒNG CHẢY",
                delegate { new FormMesProductionControlTower().ShowDialog(this); }, ChartKind.Area));

            foreach (Widget widget in _widgets)
                BuildWidget(widget);

            _chartHost.Controls.Add(_layout);
            _chartHost.Controls.Add(_empty);
            _rootLayout.Controls.Add(_chartHost, 0, 0);
            Controls.Add(_rootLayout);
        }

        private void BuildFilterBar()
        {
            _filterBar.Dock = DockStyle.Top;
            _filterBar.Height = 58;
            _filterBar.MinimumSize = new Size(0, 58);
            _filterBar.Visible = true;
            _filterBar.Padding = new Padding(8, 5, 8, 5);
            _siteLabel.AutoSizeMode = LabelAutoSizeMode.None;
            UpdateSiteLabel();
            _siteLabel.Location = new Point(12, 14);
            _siteLabel.Size = new Size(110, 22);
            _period.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _period.Properties.Items.AddRange(new object[] { "Hôm nay", "7 ngày", "30 ngày", "90 ngày", "Tùy chọn", "Tất cả" });
            _period.SelectedIndex = 1;
            _period.Location = new Point(126, 10);
            _period.Size = new Size(100, 26);
            _period.SelectedIndexChanged += (s, e) => ApplyPeriodPreset();
            _fromDate.Format = DateTimePickerFormat.Short;
            _fromDate.Location = new Point(234, 10);
            _fromDate.Size = new Size(108, 26);
            _toDate.Format = DateTimePickerFormat.Short;
            _toDate.Location = new Point(350, 10);
            _toDate.Size = new Size(108, 26);
            _fromDate.Value = DateTime.Today.AddDays(-6);
            _toDate.Value = DateTime.Today;
            _fromDate.ValueChanged += DashboardDate_ValueChanged;
            _toDate.ValueChanged += DashboardDate_ValueChanged;
            _shift.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _shift.Properties.Items.Add("Tất cả");
            _shift.SelectedIndex = 0;
            _shift.Location = new Point(466, 10);
            _shift.Size = new Size(86, 26);
            _shift.SelectedIndexChanged += (s, e) => { _selectedShift = Convert.ToString(_shift.EditValue); RefreshData(); };
            _department.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _department.Properties.Items.Add("Tất cả bộ phận được cấp");
            _department.SelectedIndex = 0;
            _department.Location = new Point(674, 10);
            _department.Size = new Size(170, 26);
            _department.SelectedIndexChanged += (s, e) => { _selectedDepartment = Convert.ToString(_department.EditValue); RefreshData(); };
            SimpleButton refresh = new SimpleButton { Text = "Lọc / Làm mới", Location = new Point(560, 9), Size = new Size(104, 28) };
            refresh.Click += (s, e) => { ApplyCustomRange(); RefreshData(); };
            _filterBar.Controls.AddRange(new Control[] { _siteLabel, _period, _fromDate, _toDate, _shift, _department, refresh });
            ApplyPeriodPreset();
        }

        private void DashboardDate_ValueChanged(object sender, EventArgs e)
        {
            if (_updatingDatePreset) return;

            // Cho phép chọn ngày trực tiếp ngay cả khi đang ở preset 7/30/90 ngày.
            // Khi người dùng tự đổi một trong hai ngày, chuyển bộ lọc sang Tùy chọn.
            if (_period.SelectedIndex != 4)
                _period.SelectedIndex = 4; // SelectedIndexChanged sẽ áp dụng khoảng ngày mới.
            else
            {
                ApplyCustomRange();
                RefreshData();
            }
        }

        private void ApplyPeriodPreset()
        {
            bool custom = _period.SelectedIndex == 4;
            _fromDate.Enabled = _toDate.Enabled = true;

            if (custom)
            {
                ApplyCustomRange();
                RefreshData();
                return;
            }

            int days = _period.SelectedIndex == 0 ? 1 : _period.SelectedIndex == 1 ? 7 :
                _period.SelectedIndex == 2 ? 30 : _period.SelectedIndex == 3 ? 90 : 0;
            DateTime? from = days == 0 ? (DateTime?)null : DateTime.Today.AddDays(-(days - 1));
            DateTime? to = days == 0 ? (DateTime?)null : DateTime.Today;

            _updatingDatePreset = true;
            try
            {
                if (from.HasValue) _fromDate.Value = from.Value;
                if (to.HasValue) _toDate.Value = to.Value;
            }
            finally { _updatingDatePreset = false; }

            _filterFrom = from;
            _filterTo = to;
            RefreshData();
        }

        private void ApplyCustomRange()
        {
            if (_fromDate.Value.Date > _toDate.Value.Date)
            {
                XtraMessageBox.Show(this, "Từ ngày không được lớn hơn đến ngày.", "MES Dashboard", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            _filterFrom = _fromDate.Value.Date;
            _filterTo = _toDate.Value.Date;
        }

        private static Widget CreateWidget(string permission, string title, Action open, ChartKind kind = ChartKind.Column)
        {
            return new Widget { Permission = permission, Title = title, Open = open, Kind = kind };
        }

        private void BuildWidget(Widget widget)
        {
            widget.Root = new PanelControl
            {
                Dock = DockStyle.None,
                Margin = new Padding(6),
                Padding = new Padding(10),
                BorderStyle = DevExpress.XtraEditors.Controls.BorderStyles.NoBorder,
                Cursor = Cursors.Hand
            };
            // Thẻ phẳng, nền surface theo skin, không viền (kiểu card dashboard hiện đại).
            widget.Root.Appearance.BackColor = ShellTheme.Surface();
            widget.Root.Appearance.Options.UseBackColor = true;
            widget.Root.LookAndFeel.UseDefaultLookAndFeel = true;

            TableLayoutPanel content = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                ColumnCount = 1,
                RowCount = 4,
                Margin = Padding.Empty,
                Padding = Padding.Empty
            };
            content.RowStyles.Add(new RowStyle(SizeType.Absolute, 24F));
            content.RowStyles.Add(new RowStyle(SizeType.Absolute, 54F));
            content.RowStyles.Add(new RowStyle(SizeType.Absolute, 22F));
            content.RowStyles.Add(new RowStyle(SizeType.Percent, 100F));

            LabelControl title = new LabelControl
            {
                Text = widget.Title,
                Dock = DockStyle.Fill,
                AutoSizeMode = LabelAutoSizeMode.None,
                Appearance = { Font = new Font("Segoe UI", 10F, FontStyle.Bold) }
            };
            widget.Value = new LabelControl
            {
                Text = "…",
                Dock = DockStyle.Fill,
                AutoSizeMode = LabelAutoSizeMode.None,
                Appearance = { Font = new Font("Segoe UI Semibold", 24F) }
            };
            widget.Subtitle = new LabelControl
            {
                Text = "Đang tải dữ liệu...",
                Dock = DockStyle.Fill,
                AutoSizeMode = LabelAutoSizeMode.None,
                Appearance = { Font = new Font("Segoe UI", 9F) }
            };
            widget.Chart = new ChartControl { Dock = DockStyle.Fill, BackColor = Color.Transparent };
            widget.Chart.Legend.Visibility = DefaultBoolean.False;
            widget.Chart.BorderOptions.Visibility = DefaultBoolean.False;
            ApplyModernPalette(widget.Chart);
            widget.Chart.ToolTipEnabled = DefaultBoolean.True;
            // Keep the complete plot area visible inside the widget. The chart's own
            // horizontal scrollbar was shrinking the plot and hiding the first categories.

            // KPI phía trên, biểu đồ bên dưới. Nhấn widget mở màn hình nghiệp vụ tương ứng.
            content.Controls.Add(title, 0, 0);
            content.Controls.Add(widget.Value, 0, 1);
            content.Controls.Add(widget.Subtitle, 0, 2);
            content.Controls.Add(widget.Chart, 0, 3);
            widget.Root.Controls.Add(content);
            widget.Root.MinimumSize = new Size(340, 360);
            widget.Root.Size = new Size(560, 390);

            foreach (Control control in new Control[] { widget.Root, content, title, widget.Value, widget.Subtitle, widget.Chart })
            {
                control.Cursor = Cursors.Hand;
                control.Click += delegate { OpenWidget(widget); };
            }
            widget.Chart.MouseClick += (s, e) =>
            {
                ChartHitInfo hit = widget.Chart.CalcHitInfo(e.Location);
                if (hit != null && hit.SeriesPoint != null)
                    ShowChartDetail(widget, Convert.ToString(hit.SeriesPoint.Argument));
            };
            widget.Chart.MouseDoubleClick += delegate { OpenWidget(widget); };
        }

        private static bool Has(string permission)
        {
            var session = UserSession.Current;
            return session != null && session.HasPermission(permission, "VIEW");
        }

        public bool ApplyPermissions()
        {
            var session = UserSession.Current;
            string signature = string.Join("|", _widgets.Select(x => Has(x.Permission) ? "1" : "0")) +
                               "|" + (session == null ? string.Empty : session.UserName);
            if (signature == _permissionSignature) return false;
            _permissionSignature = signature;

            _layout.SuspendLayout();
            _layout.Controls.Clear();

            foreach (Widget widget in _widgets)
                widget.Allowed = Has(widget.Permission);
            Widget[] visibleWidgets = _widgets.Where(x => x.Allowed).ToArray();

            foreach (Widget widget in visibleWidgets)
                _layout.Controls.Add(widget.Root);

            _layout.ResumeLayout(true);
            _layout.AutoScrollPosition = Point.Empty;
            _layout.Visible = visibleWidgets.Length > 0;
            _empty.Visible = visibleWidgets.Length == 0;
            ResizeWidgets();
            return true;
        }

        /// <summary>
        /// Keeps cards readable at all window sizes. The FlowLayoutPanel owns a vertical
        /// scrollbar when all cards cannot fit in the available main area.
        /// </summary>
        private void ResizeWidgets()
        {
            if (_layout == null || _layout.IsDisposed) return;
            // Reserve room for the FlowLayoutPanel vertical scrollbar and card margins.
            // Never force a 420px minimum when the window is narrower: that caused
            // the first widget/plot to be clipped horizontally on smaller work areas.
            int available = Math.Max(340, _layout.ClientSize.Width - _layout.Padding.Horizontal
                - SystemInformation.VerticalScrollBarWidth - 24);
            int columns = available >= 900 ? 2 : 1;
            int width = columns == 2 ? (available - 24) / 2 : Math.Max(340, available - 12);
            width = Math.Max(340, width);
            foreach (Widget widget in _widgets)
            {
                if (widget.Root == null || widget.Root.IsDisposed) continue;
                widget.Root.Width = width;
                widget.Root.Height = 390;
            }
            _layout.PerformLayout();
        }

        private void OpenWidget(Widget widget)
        {
            if (!Has(widget.Permission))
            {
                XtraMessageBox.Show(this, "Bạn không có quyền xem chức năng này.",
                    "MES - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                ApplyPermissions();
                return;
            }
            widget.Open();
        }

        /// <summary>
        /// Chỉ ĐỌC Site làm việc hiện có (ActiveSiteStore.Current), không đi qua AppSettingsSiteContext.SiteCode:
        /// property đó ném SiteNotSelectedException khi tài khoản nhiều Site chưa chọn Site, mà panel này được dựng ngay khi mở phần mềm.
        /// </summary>
        private void UpdateSiteLabel()
        {
            string site = ActiveSiteStore.Current;
            _siteLabel.Text = "Site: " + (string.IsNullOrWhiteSpace(site) ? "Chưa chọn" : site);
        }

        public void RefreshData()
        {
            if (IsDisposed || _loading) return;
            UpdateSiteLabel();
            ApplyPermissions();
            _loading = true;
            if (IsHandleCreated) BeginInvoke(new Action(LoadData)); else LoadData();
        }

        private void LoadData()
        {
            using (ActiveSiteStore.NoPrompt())
            {
                try
                {
                    if (IsDisposed || UserSession.Current == null) return;
                    foreach (Widget widget in _widgets.Where(x => x.Allowed))
                    {
                        try
                        {
                            switch (widget.Permission)
                            {
                                case "SHIPPING.DISPATCH":
                                    LoadShipping(widget);
                                    break;
                                case "WAREHOUSE.RECEIPT":
                                    LoadReceiving(widget);
                                    break;
                                case "WAREHOUSE.STOCK_VIEW":
                                    LoadStock(widget);
                                    break;
                                case "QUALITY.RETURN":
                                    LoadQuality(widget);
                                    break;
                                case "WAREHOUSE.COMPONENT_STOCK":
                                    LoadComponentStock(widget);
                                    break;
                                case "MES.PRODUCTION_FLOW":
                                    LoadProduction(widget);
                                    break;
                            }
                        }
                        catch (SiteNotSelectedException)
                        {
                            SetUnavailable(widget, "Chọn Site ở thanh trạng thái để xem số liệu.");
                        }
                        catch (Exception ex)
                        {
                            SetUnavailable(widget, "Không tải được dữ liệu: " + ex.Message);
                            System.Diagnostics.Debug.WriteLine("[WmsRoleInsightPanel] " + widget.Title + ": " + ex);
                        }
                    }
                }
                finally
                {
                    _loading = false;
                }
            }
        }

        private void LoadShipping(Widget widget)
        {
            var rows = _hangChoGiaoRepo.GetPending()
                .Where(x => InDateRange(x.NgayXuatKho))
                .OrderBy(x => x.NgayXuatKho).ToList();
            int[] buckets = new int[4];
            decimal quantity = 0;
            DateTime today = DateTime.Today;
            foreach (var row in rows)
            {
                quantity += row.SoLuong;
                int age = Math.Max(0, (int)(today - row.NgayXuatKho.Date).TotalDays);
                buckets[AgeBucket(age)]++;
            }
            DataTable shippingDetails = new DataTable("PendingShipping");
            shippingDetails.Columns.Add("Id", typeof(int));
            shippingDetails.Columns.Add("MaHang", typeof(string));
            shippingDetails.Columns.Add("LotGoc", typeof(string));
            shippingDetails.Columns.Add("SoLuong", typeof(int));
            shippingDetails.Columns.Add("NgayXuatKho", typeof(DateTime));
            shippingDetails.Columns.Add("TrangThai", typeof(string));
            foreach (var item in rows)
                shippingDetails.Rows.Add(item.Id, item.MaHang ?? string.Empty, item.LotGoc ?? string.Empty,
                    item.SoLuong, item.NgayXuatKho, item.TrangThai.ToString());
            widget.DetailRows = shippingDetails;
            widget.DetailCategoryColumn = "NgayXuatKho";
            widget.Value.Text = rows.Count.ToString("N0");
            widget.Subtitle.Text = "Lệnh chờ giao · Tổng số lượng: " + quantity.ToString("N0");
            BindChart(widget, "Thời gian chờ", new[]
            {
                new KeyValuePair<string, decimal>("0–1 ngày", buckets[0]),
                new KeyValuePair<string, decimal>("2–3 ngày", buckets[1]),
                new KeyValuePair<string, decimal>("4–7 ngày", buckets[2]),
                new KeyValuePair<string, decimal>("Trên 7 ngày", buckets[3])
            });
        }

        private void LoadReceiving(Widget widget)
        {
            DataTable rows = FilterTableByDate(_nhapKhoRepo.GetGridChoNhap(), "NGAY_SAN_XUAT");
            widget.DetailRows = rows == null ? null : rows.Copy();
            widget.DetailCategoryColumn = "NGAY_SAN_XUAT";
            decimal shortage = 0;
            int[] buckets = new int[4];
            DateTime today = DateTime.Today;
            foreach (DataRow row in rows.Rows)
            {
                if (rows.Columns.Contains("SL_CON_THIEU") && row["SL_CON_THIEU"] != DBNull.Value)
                    shortage += Convert.ToDecimal(row["SL_CON_THIEU"]);
                if (rows.Columns.Contains("NGAY_SAN_XUAT") && row["NGAY_SAN_XUAT"] != DBNull.Value)
                {
                    int age = Math.Max(0, (int)(today - Convert.ToDateTime(row["NGAY_SAN_XUAT"]).Date).TotalDays);
                    buckets[AgeBucket(age)]++;
                }
            }
            widget.Value.Text = rows.Rows.Count.ToString("N0");
            widget.Subtitle.Text = "LOT chờ nhập · Số lượng còn thiếu: " + shortage.ToString("N0");
            BindChart(widget, "Tuổi LOT từ ngày sản xuất", new[]
            {
                new KeyValuePair<string, decimal>("0–1 ngày", buckets[0]),
                new KeyValuePair<string, decimal>("2–3 ngày", buckets[1]),
                new KeyValuePair<string, decimal>("4–7 ngày", buckets[2]),
                new KeyValuePair<string, decimal>("Trên 7 ngày", buckets[3])
            });
        }

        private void LoadStock(Widget widget)
        {
            decimal available = _nhapKhoRepo.GetMesAvailableQuantity();
            decimal reserved = _nhapKhoRepo.GetMesReservedQuantity();
            DataTable rows = _nhapKhoRepo.GetMesInventoryByLocation();
            widget.DetailRows = _nhapKhoRepo.GetGridMesInventory();
            widget.DetailCategoryColumn = "Vị trí MES";
            var points = new List<KeyValuePair<string, decimal>>();
            if (rows != null)
                foreach (DataRow row in rows.Rows)
                    points.Add(new KeyValuePair<string, decimal>(
                        Convert.ToString(row["LocationNo"]), Convert.ToDecimal(row["AvailableQty"])));
            widget.Value.Text = available.ToString("N0");
            widget.Subtitle.Text = "Tồn FG khả dụng · Đang giữ: " + reserved.ToString("N0");
            BindChart(widget, "Khả dụng theo vị trí MES", points);
        }

        private void LoadQuality(Widget widget)
        {
            int direction = _phieuXuLyRepo.CountByStatus(QTChungStatus.DaTaoPhieuBatThuong);
            int afterDirection = _phieuXuLyRepo.CountByStatus(QTChungStatus.DaDinhHuong);
            int finalQc = _phieuXuLyRepo.CountByStatus(QTChungStatus.DaGiaoSanXuat);
            int receiveAgain = _phieuXuLyRepo.CountByStatus(QTChungStatus.DaQCXacNhanCuoi);
            int reDelivery = _phieuXuLyRepo.CountByStatus(QTChungStatus.ChoGiaoBu);
            int total = direction + afterDirection + finalQc + receiveAgain + reDelivery;
            widget.Value.Text = total.ToString("N0");
            widget.Subtitle.Text = "Phiếu theo bước xử lý · bấm để mở tiến trình hàng lỗi";
            BindChart(widget, "Trạng thái xử lý", new[]
            {
                new KeyValuePair<string, decimal>("Chờ định hướng", direction),
                new KeyValuePair<string, decimal>("Sau định hướng", afterDirection),
                new KeyValuePair<string, decimal>("Chờ QC cuối", finalQc),
                new KeyValuePair<string, decimal>("Chờ nhập lại", receiveAgain),
                new KeyValuePair<string, decimal>("Chờ giao bù", reDelivery)
            });
        }

        private void LoadComponentStock(Widget widget)
        {
            string siteCode = AppSettingsSiteContext.Default.SiteCode;
            ComponentFlowSnapshot snapshot = _componentFlowService.GetSnapshot(siteCode, _filterFrom, _filterTo);
            widget.DetailRows = snapshot == null || snapshot.Grid == null ? null : snapshot.Grid.Copy();
            widget.DetailCategoryColumn = null;
            DataRow summary = snapshot == null ? null : snapshot.Summary;
            if (summary == null)
            {
                widget.Value.Text = "0";
                widget.Subtitle.Text = "Chưa có số liệu tổng hợp kho linh kiện tại Site này.";
                BindChart(widget, "Tồn PART / WIP", Enumerable.Empty<KeyValuePair<string, decimal>>());
                return;
            }
            decimal partQty = Convert.ToDecimal(summary["PartOnHandQty"]);
            decimal wipQty = Convert.ToDecimal(summary["WipOnHandQty"]);
            int openDemands = Convert.ToInt32(summary["OpenDemandCount"]);
            int shortDemands = Convert.ToInt32(summary["ShortDemandCount"]);
            widget.Value.Text = partQty.ToString("N0");
            widget.Subtitle.Text = "Tồn PART · WIP: " + wipQty.ToString("N0") +
                " · Yêu cầu mở: " + openDemands.ToString("N0") +
                " · Thiếu: " + shortDemands.ToString("N0");
            BindChart(widget, "Tồn theo khu vực PART / WIP", new[]
            {
                new KeyValuePair<string, decimal>("Kho PART", partQty),
                new KeyValuePair<string, decimal>("Kho WIP", wipQty)
            });
        }

        private void LoadProduction(Widget widget)
        {
            string siteCode = AppSettingsSiteContext.Default.SiteCode;
            DataTable rows = _productionFlowService.GetDashboard(siteCode, _filterFrom, _filterTo);
            ProductionFlowScopeSummary scope = _productionFlowService.GetScopeSummary(siteCode);
            UpdateDepartmentOptions(scope, rows);
            UpdateShiftOptions(rows);
            rows = FilterTableByDepartmentAndShift(rows, scope);
            int[] stages = new int[5];
            decimal planned = 0m;
            decimal produced = 0m;
            decimal outstanding = 0m;
            foreach (DataRow row in rows.Rows)
            {
                string stage = Convert.ToString(row["FlowStage"]);
                if (stage == "PLAN") stages[0]++;
                else if (stage == "COMPONENTS") stages[1]++;
                else if (stage == "ORDER") stages[2]++;
                else if (stage == "PRODUCTION") stages[3]++;
                else if (stage == "DONE") stages[4]++;
                if (rows.Columns.Contains("PlannedQty") && row["PlannedQty"] != DBNull.Value)
                    planned += Convert.ToDecimal(row["PlannedQty"]);
                if (rows.Columns.Contains("ProducedQty") && row["ProducedQty"] != DBNull.Value)
                    produced += Convert.ToDecimal(row["ProducedQty"]);
                if (rows.Columns.Contains("OutstandingComponentQty") && row["OutstandingComponentQty"] != DBNull.Value)
                    outstanding += Convert.ToDecimal(row["OutstandingComponentQty"]);
            }
            widget.DetailRows = rows.Copy();
            widget.DetailCategoryColumn = "FlowStage";
            widget.Value.Text = rows.Rows.Count.ToString("N0");
            widget.Subtitle.Text = "Dòng kế hoạch đang mở · KH: " + planned.ToString("N0") +
                " · Đã SX: " + produced.ToString("N0") + " · Thiếu linh kiện: " + outstanding.ToString("N0");
            BindChart(widget, "Điểm chờ trong dòng chảy sản xuất", new[]
            {
                new KeyValuePair<string, decimal>("Kế hoạch", stages[0]),
                new KeyValuePair<string, decimal>("Cấp linh kiện", stages[1]),
                new KeyValuePair<string, decimal>("Lệnh SX", stages[2]),
                new KeyValuePair<string, decimal>("Đang SX", stages[3]),
                new KeyValuePair<string, decimal>("Hoàn thành", stages[4])
            });
        }

        private static int AgeBucketFromLabel(string label)
        {
            if (label == "0–1 ngày") return 0;
            if (label == "2–3 ngày") return 1;
            if (label == "4–7 ngày") return 2;
            return 3;
        }

        private bool InDateRange(DateTime value)
        {
            return (!_filterFrom.HasValue || value.Date >= _filterFrom.Value.Date) &&
                   (!_filterTo.HasValue || value.Date <= _filterTo.Value.Date);
        }

        private DataTable FilterTableByDate(DataTable source, string dateColumn)
        {
            if (source == null || !source.Columns.Contains(dateColumn) || (!_filterFrom.HasValue && !_filterTo.HasValue)) return source;
            DataTable result = source.Clone();
            foreach (DataRow row in source.Rows)
            {
                if (row[dateColumn] == DBNull.Value) continue;
                if (InDateRange(Convert.ToDateTime(row[dateColumn]))) result.ImportRow(row);
            }
            return result;
        }

        private void UpdateDepartmentOptions(ProductionFlowScopeSummary scope, DataTable source)
        {
            string selected = _selectedDepartment;
            _department.Properties.Items.Clear();
            _department.Properties.Items.Add("Tất cả bộ phận được cấp");
            if (scope != null && !scope.SiteWide)
                foreach (string department in scope.Departments)
                    _department.Properties.Items.Add(department);
            if (scope != null && scope.SiteWide)
                _department.Properties.Items.Add("Toàn Site");
            _selectedDepartment = _department.Properties.Items.Contains(selected) ? selected : "Tất cả bộ phận được cấp";
            _department.EditValue = _selectedDepartment;
            bool hasDepartmentColumn = source != null && new[] { "DepartmentCode", "Department", "DeptCode", "DepartmentNo" }.Any(c => source.Columns.Contains(c));
            _department.Enabled = scope != null && !scope.SiteWide && scope.Departments.Count > 0 && hasDepartmentColumn;
        }

        private void UpdateShiftOptions(DataTable source)
        {
            string selected = _selectedShift;
            _shift.Properties.Items.Clear();
            _shift.Properties.Items.Add("Tất cả");
            if (source != null)
            {
                string column = new[] { "ShiftCode", "ShiftName", "Shift", "CaSanXuat", "CA_SAN_XUAT" }
                    .FirstOrDefault(c => source.Columns.Contains(c));
                if (!string.IsNullOrEmpty(column))
                {
                    var values = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    foreach (DataRow row in source.Rows)
                        if (row[column] != DBNull.Value)
                        {
                            string value = Convert.ToString(row[column]).Trim();
                            if (value.Length > 0) values.Add(value);
                        }
                    foreach (string value in values.OrderBy(v => v, StringComparer.OrdinalIgnoreCase))
                        _shift.Properties.Items.Add(value);
                }
            }
            _selectedShift = _shift.Properties.Items.Contains(selected) ? selected : "Tất cả";
            _shift.EditValue = _selectedShift;
            _shift.Enabled = _shift.Properties.Items.Count > 1;
        }

        private DataTable FilterTableByDepartmentAndShift(DataTable source, ProductionFlowScopeSummary scope)
        {
            if (source == null) return source;
            string deptColumn = new[] { "DepartmentCode", "Department", "DeptCode", "DepartmentNo" }
                .FirstOrDefault(c => source.Columns.Contains(c));
            string shiftColumn = new[] { "ShiftCode", "ShiftName", "Shift", "CaSanXuat", "CA_SAN_XUAT" }
                .FirstOrDefault(c => source.Columns.Contains(c));
            bool filterDept = scope != null && !scope.SiteWide && scope.Departments.Count > 0 && !string.IsNullOrEmpty(deptColumn);
            bool selectedDept = filterDept && !string.IsNullOrWhiteSpace(_selectedDepartment) && _selectedDepartment != "Tất cả bộ phận được cấp";
            bool filterShift = !string.IsNullOrWhiteSpace(_selectedShift) && _selectedShift != "Tất cả" && !string.IsNullOrEmpty(shiftColumn);
            if (!filterDept && !filterShift) return source;
            DataTable result = source.Clone();
            foreach (DataRow row in source.Rows)
            {
                if (filterDept && !scope.Departments.Contains(Convert.ToString(row[deptColumn]), StringComparer.OrdinalIgnoreCase)) continue;
                if (selectedDept && !Convert.ToString(row[deptColumn]).Equals(_selectedDepartment, StringComparison.OrdinalIgnoreCase)) continue;
                if (filterShift && !Convert.ToString(row[shiftColumn]).Equals(_selectedShift, StringComparison.OrdinalIgnoreCase)) continue;
                result.ImportRow(row);
            }
            return result;
        }

        private static int AgeBucket(int age)
        {
            if (age <= 1) return 0;
            if (age <= 3) return 1;
            if (age <= 7) return 2;
            return 3;
        }

        private static void BindChart(Widget widget, string title, IEnumerable<KeyValuePair<string, decimal>> values)
        {
            widget.Chart.Series.Clear();
            widget.Chart.Titles.Clear();
            List<KeyValuePair<string, decimal>> data = (values ?? Enumerable.Empty<KeyValuePair<string, decimal>>()).ToList();

            // A zero-only dataset should be presented as an explicit empty state, not as
            // a misleading 0..1 axis with blank bars (the old dashboard appearance).
            if (data.Count == 0 || data.All(x => x.Value == 0m))
            {
                widget.Chart.Titles.Add(new ChartTitle
                {
                    Text = "Chưa phát sinh dữ liệu",
                    Font = new Font("Tahoma", 9F, FontStyle.Italic)
                });
                return;
            }

            switch (widget.Kind)
            {
                case ChartKind.Doughnut: BindDoughnut(widget, title, data); break;
                case ChartKind.Area: BindArea(widget, title, data); break;
                default: BindColumn(widget, title, data); break;
            }
        }

        private static void ApplyModernPalette(ChartControl chart)
        {
            Palette palette = new Palette("MesModern");
            foreach (Color c in ModernPalette) palette.Add(c);
            chart.PaletteRepository.Add("MesModern", palette);
            chart.PaletteName = "MesModern";
        }

        private static void StyleXyDiagram(XYDiagram diagram)
        {
            // Plot phải vừa khít widget, không scrollbar nội bộ (scrollbar từng che các nhóm đầu).
            diagram.EnableAxisXZooming = false;
            diagram.EnableAxisYZooming = false;
            diagram.EnableAxisXScrolling = false;
            diagram.EnableAxisYScrolling = false;
            diagram.ScrollingOptions.UseScrollBars = false;
            diagram.AxisX.VisualRange.Auto = true;
            diagram.AxisX.WholeRange.Auto = true;
            diagram.AxisY.VisualRange.Auto = true;
            diagram.AxisY.WholeRange.Auto = true;
            diagram.DefaultPane.BackColor = Color.Transparent;
            diagram.DefaultPane.BorderVisible = false;

            Color muted = ShellTheme.Muted();
            diagram.AxisX.GridLines.Visible = false;
            diagram.AxisX.Color = Color.Transparent;
            diagram.AxisX.Tickmarks.Visible = false;
            diagram.AxisX.Tickmarks.MinorVisible = false;
            diagram.AxisX.Label.TextColor = muted;
            diagram.AxisX.Label.Font = new Font("Segoe UI", 8.5F);

            diagram.AxisY.GridLines.Visible = true;
            diagram.AxisY.GridLines.LineStyle.DashStyle = DevExpress.XtraCharts.DashStyle.Dash;
            diagram.AxisY.GridLines.Color = Color.FromArgb(60, muted);
            diagram.AxisY.Color = Color.Transparent;
            diagram.AxisY.Tickmarks.Visible = false;
            diagram.AxisY.Tickmarks.MinorVisible = false;
            diagram.AxisY.Label.TextColor = muted;
            diagram.AxisY.Label.Font = new Font("Segoe UI", 8.5F);
            diagram.AxisY.Label.NumericOptions.Format = NumericFormat.Number;
            diagram.AxisY.Label.NumericOptions.Precision = 0;
        }

        // Cột mảnh, màu indigo, nhãn giá trị nhỏ phía trên.
        private static void BindColumn(Widget widget, string title, List<KeyValuePair<string, decimal>> data)
        {
            Series series = new Series(title, ViewType.Bar);
            foreach (var value in data)
                series.Points.Add(new SeriesPoint(value.Key, Convert.ToDouble(value.Value)));
            series.LabelsVisibility = DefaultBoolean.True;
            series.Label.TextPattern = "{V:n0}";
            series.Label.Font = new Font("Segoe UI", 8.5F, FontStyle.Bold);
            series.ToolTipPointPattern = "{A}: {V:n0}";
            BarSeriesView view = (BarSeriesView)series.View;
            view.BarWidth = 0.38;
            view.Color = ModernPalette[0];
            widget.Chart.Series.Add(series);
            widget.Chart.Legend.Visibility = DefaultBoolean.False;
            XYDiagram diagram = widget.Chart.Diagram as XYDiagram;
            if (diagram != null)
            {
                diagram.Rotated = false;
                StyleXyDiagram(diagram);
            }
        }

        // Vành khuyên (donut) cho cơ cấu theo trạng thái / vị trí, chú giải ở dưới.
        private static void BindDoughnut(Widget widget, string title, List<KeyValuePair<string, decimal>> data)
        {
            Series series = new Series(title, ViewType.Doughnut);
            foreach (var value in data.Where(x => x.Value > 0m))
                series.Points.Add(new SeriesPoint(value.Key, Convert.ToDouble(value.Value)));
            series.LabelsVisibility = DefaultBoolean.True;
            series.Label.TextPattern = "{VP:P0}";
            series.Label.Font = new Font("Segoe UI", 8.5F, FontStyle.Bold);
            series.ToolTipPointPattern = "{A}: {V:n0} ({VP:P0})";
            DoughnutSeriesView view = (DoughnutSeriesView)series.View;
            view.HoleRadiusPercent = 68;
            widget.Chart.Series.Add(series);
            widget.Chart.Legend.Visibility = DefaultBoolean.True;
            widget.Chart.Legend.AlignmentHorizontal = LegendAlignmentHorizontal.Center;
            widget.Chart.Legend.AlignmentVertical = LegendAlignmentVertical.BottomOutside;
            widget.Chart.Legend.Direction = LegendDirection.LeftToRight;
            widget.Chart.Legend.BackColor = Color.Transparent;
            widget.Chart.Legend.Border.Visibility = DefaultBoolean.False;
            widget.Chart.Legend.TextColor = ShellTheme.Muted();
            widget.Chart.Legend.Font = new Font("Segoe UI", 8.5F);
        }

        // Spline area có gradient mờ cho chuỗi theo thứ tự (dòng chảy sản xuất).
        private static void BindArea(Widget widget, string title, List<KeyValuePair<string, decimal>> data)
        {
            Series series = new Series(title, ViewType.SplineArea);
            foreach (var value in data)
                series.Points.Add(new SeriesPoint(value.Key, Convert.ToDouble(value.Value)));
            series.LabelsVisibility = DefaultBoolean.True;
            series.Label.TextPattern = "{V:n0}";
            series.Label.Font = new Font("Segoe UI", 8.5F, FontStyle.Bold);
            series.ToolTipPointPattern = "{A}: {V:n0}";
            SplineAreaSeriesView view = (SplineAreaSeriesView)series.View;
            view.Color = ModernPalette[0];
            view.Transparency = 200;
            view.Border.Color = ModernPalette[0];
            view.Border.Thickness = 2;
            widget.Chart.Series.Add(series);
            widget.Chart.Legend.Visibility = DefaultBoolean.False;
            XYDiagram diagram = widget.Chart.Diagram as XYDiagram;
            if (diagram != null)
            {
                diagram.Rotated = false;
                StyleXyDiagram(diagram);
            }
        }

        private void ShowChartDetail(Widget widget, string category)
        {
            // Current detail navigation is intentionally limited to rows already loaded
            // through the permission-scoped production service. Other modules retain their
            // existing workflow navigation until they expose a scoped detail query.
            if (widget.DetailRows == null || widget.DetailRows.Rows.Count == 0)
            {
                OpenWidget(widget);
                return;
            }
            DataTable detail = widget.DetailRows.Clone();
            string stageColumn = widget.DetailCategoryColumn;
            string expectedStage = category;
            if (stageColumn == "FlowStage")
            {
                if (category == "Kế hoạch") expectedStage = "PLAN";
                else if (category == "Cấp linh kiện") expectedStage = "COMPONENTS";
                else if (category == "Lệnh SX") expectedStage = "ORDER";
                else if (category == "Đang SX") expectedStage = "PRODUCTION";
                else if (category == "Hoàn thành") expectedStage = "DONE";
            }
            foreach (DataRow row in widget.DetailRows.Rows)
            {
                bool include = string.IsNullOrEmpty(stageColumn) || !widget.DetailRows.Columns.Contains(stageColumn) ||
                    Convert.ToString(row[stageColumn]).Equals(expectedStage, StringComparison.OrdinalIgnoreCase);
                if (include && (stageColumn == "NGAY_SAN_XUAT" || stageColumn == "NgayXuatKho"))
                {
                    if (row[stageColumn] == DBNull.Value) include = false;
                    else include = AgeBucket(Math.Max(0, (int)(DateTime.Today - Convert.ToDateTime(row[stageColumn]).Date).TotalDays)) == AgeBucketFromLabel(category);
                }
                if (include && widget.Permission == "WAREHOUSE.STOCK_VIEW" && stageColumn == "Vị trí MES")
                    include = Convert.ToString(row[stageColumn]).Equals(category, StringComparison.OrdinalIgnoreCase);
                if (include) detail.ImportRow(row);
            }
            using (XtraForm form = new XtraForm())
            {
                form.Text = widget.Title + " · " + category;
                form.StartPosition = FormStartPosition.CenterParent;
                form.Size = new Size(1000, 620);
                GridControl grid = new GridControl { Dock = DockStyle.Fill, DataSource = detail };
                GridView view = FvnGridLocalizer.Attach(new GridView(grid));
                grid.MainView = view;
                grid.ViewCollection.Add(view);
                view.OptionsBehavior.Editable = false;
                view.OptionsView.ShowGroupPanel = false;
                view.BestFitColumns();
                form.Controls.Add(grid);
                form.ShowDialog(this);
            }
        }

        private static void SetUnavailable(Widget widget, string message)
        {
            widget.Value.Text = "—";
            widget.Subtitle.Text = message;
            widget.Chart.Series.Clear();
        }
    }
}
