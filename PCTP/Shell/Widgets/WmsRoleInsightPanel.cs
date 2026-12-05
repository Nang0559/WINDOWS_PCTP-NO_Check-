using DevExpress.Utils;
using DevExpress.XtraCharts;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraGrid.Views.Grid.ViewInfo;
using DevExpress.XtraTab;
using PCTP.Common;
using PCTP.Modules.NhapKho;
using PCTP.Modules.XuLyHangLoi.Enums;
using PCTP.Modules.XuLyHangLoi.Models;
using PCTP.Modules.XuLyHangLoi.Repository;
using PCTP.Modules.XuatKho.Interfaces;
using PCTP.Security;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using Series = DevExpress.XtraCharts.Series;
using ViewType = DevExpress.XtraCharts.ViewType;

namespace PCTP.Shell.Widgets
{
    /// <summary>
    /// Vùng chính của trang chủ: DANH SÁCH VIỆC CỤ THỂ theo quyền của tài khoản đang đăng nhập (thay cho biểu đồ "Giao hàng MP / SP"
    /// đọc đơn hàng từ IFS, vốn thuộc hệ thống cũ). Mỗi tab chỉ xuất hiện (và chỉ truy vấn) khi tài khoản có quyền VIEW tương ứng:
    ///   Hàng chờ giao        -> SHIPPING.DISPATCH     (FVN_HangChoGiao đang chờ, lâu nhất lên đầu)
    ///   Phiếu chờ nhập       -> WAREHOUSE.RECEIPT     (LOT sản xuất chưa nhập đủ kho)
    ///   Tồn kho &amp; đối chiếu -> WAREHOUSE.STOCK_VIEW  (tồn theo nơi chứa + các LOT lệch đối chiếu A0)
    ///   QC &amp; hàng lỗi       -> QUALITY.RETURN        (phiếu xử lý bất thường theo bước đang chờ)
    /// Bấm đúp một dòng để mở đúng màn hình xử lý. Lưới và biểu đồ dùng màu của skin DevExpress nên đổi theme là đổi theo.
    /// Panel chỉ đọc và điều hướng; kiểm tra nghiệp vụ vẫn nằm ở module service.
    /// </summary>
    public sealed class WmsRoleInsightPanel : XtraUserControl
    {
        private const int MaxRows = 500;

        private readonly IPhieuXuLyBatThuongRepository _phieuXuLyRepo;
        private readonly INhapKhoDashboardRepository _nhapKhoRepo;
        private readonly IHangChoGiaoRepository _hangChoGiaoRepo;
        private readonly Action _openNhapKho;
        private readonly Action _openHangChoGiao;
        private readonly Action _openTonKho;

        private readonly XtraTabControl _tabs = new XtraTabControl();
        private readonly LabelControl _empty = new LabelControl();
        private readonly List<Section> _sections = new List<Section>();
        private string _permissionSignature = string.Empty;
        private bool _loading;

        private sealed class Section
        {
            public string Title;
            public string Permission;
            public Action Open;
            public Func<DataTable> Load;
            public ChartControl Chart;                   // chỉ tab tồn kho có biểu đồ
            public Func<IList<KeyValuePair<string, decimal>>> LoadChart;
            public XtraTabPage Page;
            public GridControl Grid;
            public GridView View;
            public LabelControl Note;
            public bool Allowed;
        }

        public WmsRoleInsightPanel(
            IPhieuXuLyBatThuongRepository phieuXuLyRepo,
            INhapKhoDashboardRepository nhapKhoRepo,
            IHangChoGiaoRepository hangChoGiaoRepo,
            Action openNhapKho,
            Action openHangChoGiao,
            Action openTonKho)
        {
            _phieuXuLyRepo = phieuXuLyRepo ?? throw new ArgumentNullException("phieuXuLyRepo");
            _nhapKhoRepo = nhapKhoRepo ?? throw new ArgumentNullException("nhapKhoRepo");
            _hangChoGiaoRepo = hangChoGiaoRepo ?? throw new ArgumentNullException("hangChoGiaoRepo");
            _openNhapKho = openNhapKho ?? throw new ArgumentNullException("openNhapKho");
            _openHangChoGiao = openHangChoGiao ?? throw new ArgumentNullException("openHangChoGiao");
            _openTonKho = openTonKho ?? throw new ArgumentNullException("openTonKho");

            Dock = DockStyle.Fill;
            BuildUi();
            ApplyPermissions();
        }

        // ───────────────────────────── UI ─────────────────────────────

        private void BuildUi()
        {
            _empty.Dock = DockStyle.Fill;
            _empty.AutoSizeMode = LabelAutoSizeMode.None;
            _empty.Appearance.TextOptions.HAlignment = HorzAlignment.Center;
            _empty.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _empty.Appearance.Options.UseTextOptions = true;
            _empty.Text = "Tài khoản chưa được cấp quyền xem việc của kho thành phẩm / giao hàng. Vui lòng liên hệ quản trị để được phân quyền.";
            _empty.Visible = false;

            _tabs.Dock = DockStyle.Fill;
            _tabs.HeaderLocation = TabHeaderLocation.Top;

            Controls.Add(_tabs);
            Controls.Add(_empty);
            _tabs.SelectedPageChanged += delegate { if (!_loading) _userPickedTab = true; };

            _sections.Add(new Section
            {
                Title = "Hàng chờ giao",
                Permission = "SHIPPING.DISPATCH",
                Open = _openHangChoGiao,
                Load = LoadHangChoGiao
            });
            _sections.Add(new Section
            {
                Title = "Phiếu chờ nhập",
                Permission = "WAREHOUSE.RECEIPT",
                Open = _openNhapKho,
                Load = LoadChoNhap
            });
            _sections.Add(new Section
            {
                Title = "Tồn FG theo vị trí MES",
                Permission = "WAREHOUSE.STOCK_VIEW",
                Open = _openTonKho,
                Load = LoadMesInventory,
                LoadChart = LoadTonTheoNoiChua
            });
            _sections.Add(new Section
            {
                Title = "QC & hàng lỗi",
                Permission = "QUALITY.RETURN",
                Open = delegate { WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this); },
                Load = LoadHangLoi
            });

            foreach (Section section in _sections)
            {
                BuildSection(section);
                _tabs.TabPages.Add(section.Page);   // tab luôn tồn tại, chỉ ẩn / hiện theo quyền (không phải huỷ và dựng lại)
                section.Page.PageVisible = false;
            }
        }

        private void BuildSection(Section section)
        {
            section.Page = new XtraTabPage { Text = section.Title };

            section.Grid = new GridControl { Dock = DockStyle.Fill };
            section.View = new GridView();
            section.Grid.MainView = section.View;
            section.Grid.ViewCollection.Add(section.View);
            section.View.OptionsBehavior.Editable = false;
            section.View.OptionsView.ShowGroupPanel = false;
            section.View.OptionsView.ColumnAutoWidth = false;
            section.View.OptionsView.EnableAppearanceEvenRow = true;
            section.View.OptionsFind.AlwaysVisible = true;
            section.View.OptionsFind.FindNullPrompt = "Tìm trong danh sách...";
            section.View.DoubleClick += delegate { OpenFromRow(section); };

            section.Note = new LabelControl
            {
                Dock = DockStyle.Top,
                AutoSizeMode = LabelAutoSizeMode.None,
                Height = 24,
                Padding = new Padding(8, 4, 0, 0),
                Text = "Bấm đúp một dòng để mở màn hình xử lý."
            };

            if (section.LoadChart != null)
            {
                section.Chart = new ChartControl { Dock = DockStyle.Top, Height = 170 };
                section.Chart.Legend.Visibility = DefaultBoolean.False;   // màu nền / chữ do skin quyết định, không gán màu cứng
                section.Page.Controls.Add(section.Grid);
                section.Page.Controls.Add(section.Chart);
            }
            else
            {
                section.Page.Controls.Add(section.Grid);
            }
            section.Page.Controls.Add(section.Note);
        }

        private void OpenFromRow(Section section)
        {
            GridView view = section.View;
            GridHitInfo hit = view.CalcHitInfo(view.GridControl.PointToClient(Control.MousePosition));
            if (hit == null || !hit.InRow) return;
            if (!Has(section.Permission))
            {
                XtraMessageBox.Show(this, "Bạn không có quyền truy cập chức năng này.",
                    "MES - Phân quyền", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                ApplyPermissions();
                return;
            }
            section.Open();
        }

        // ───────────────────────────── Quyền ─────────────────────────────

        private static bool Has(string function)
        {
            var s = UserSession.Current;
            return s != null && s.HasPermission(function, "VIEW");
        }

        /// <summary>Dựng lại các tab theo quyền hiện tại; trả về true nếu bố cục thay đổi.</summary>
        public bool ApplyPermissions()
        {
            var s = UserSession.Current;
            string signature = string.Join("|", _sections.Select(x => Has(x.Permission) ? "1" : "0")) +
                               "|" + (s == null ? string.Empty : s.UserName);
            if (signature == _permissionSignature) return false;
            _permissionSignature = signature;

            int visible = 0;
            foreach (Section section in _sections)
            {
                section.Allowed = Has(section.Permission);
                section.Page.PageVisible = section.Allowed;
                if (section.Allowed) visible++;
            }

            _empty.Visible = visible == 0;
            _tabs.Visible = visible > 0;
            return true;
        }

        // ───────────────────────────── Số liệu ─────────────────────────────

        /// <summary>
        /// Làm mới danh sách. Truy vấn ở vòng message kế tiếp để UI không bị đứng hình khi mở phần mềm;
        /// chỉ truy vấn những tab mà tài khoản có quyền.
        /// </summary>
        public void RefreshData()
        {
            if (IsDisposed || _loading) return;
            ApplyPermissions();
            _loading = true;
            if (IsHandleCreated) BeginInvoke(new Action(LoadAll)); else LoadAll();
        }

        private void LoadAll()
        {
            // Tự tải khi mở phần mềm: không bao giờ hỏi Site (xem ActiveSiteStore.NoPrompt). Chưa có Site thì tab hiện hướng dẫn chọn Site.
            using (ActiveSiteStore.NoPrompt())
                LoadAllCore();
        }

        private void LoadAllCore()
        {
            try
            {
                if (IsDisposed || UserSession.Current == null) return;

                XtraTabPage firstWithWork = null;
                foreach (Section section in _sections.Where(x => x.Allowed))
                {
                    int rows = Fill(section);
                    if (rows > 0 && firstWithWork == null) firstWithWork = section.Page;
                }

                // Mở sẵn tab đang có việc để người dùng thấy ngay việc của mình; không có việc thì giữ tab đang xem.
                if (firstWithWork != null && _tabs.SelectedTabPage != firstWithWork && !_userPickedTab)
                    _tabs.SelectedTabPage = firstWithWork;
            }
            finally
            {
                _loading = false;
            }
        }

        private bool _userPickedTab;

        private int Fill(Section section)
        {
            try
            {
                DataTable table = section.Load();
                section.Grid.DataSource = table;
                section.View.PopulateColumns();
                CaptionColumns(section.View);
                section.View.BestFitColumns();

                if (section.Chart != null)
                    BindChart(section);

                section.Note.Text = table.Rows.Count == 0
                    ? "Không có việc nào đang chờ."
                    : table.Rows.Count + " dòng" + (table.Rows.Count >= MaxRows ? " (hiện " + MaxRows + " dòng đầu)" : string.Empty) +
                      "  ·  bấm đúp một dòng để mở màn hình xử lý.";
                section.Page.Text = section.Title + (table.Rows.Count > 0 ? "  (" + table.Rows.Count + ")" : string.Empty);
                return table.Rows.Count;
            }
            catch (SiteNotSelectedException)
            {
                section.Grid.DataSource = null;
                section.Note.Text = "Chọn Site ở thanh trạng thái để xem danh sách (số liệu kho theo từng Site).";
                return 0;
            }
            catch (Exception ex)
            {
                section.Grid.DataSource = null;
                section.Note.Text = "Không tải được danh sách: " + ex.Message;
                System.Diagnostics.Debug.WriteLine("[WmsRoleInsightPanel] " + section.Title + ": " + ex.Message);
                return 0;
            }
        }

        private static readonly Dictionary<string, string> ColumnCaptions =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
            {
                { "FIND", "Mã tìm" },
                { "LOT_NO", "LOT" },
                { "MODEL", "Model" },
                { "TEN_SAN_PHAM", "Tên sản phẩm" },
                { "MA_SAN_PHAM", "Mã sản phẩm" },
                { "CA_SAN_XUAT", "Ca" },
                { "NGAY_SAN_XUAT", "Ngày sản xuất" },
                { "SL_DA_SAN_XUAT", "SL sản xuất" },
                { "SL_DA_NHAP", "SL đã nhập" },
                { "SL_CON_THIEU", "SL còn thiếu" },
                { "ChenhLech", "Chênh lệch" }
            };

        private static void CaptionColumns(GridView view)
        {
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in view.Columns)
            {
                string caption;
                if (ColumnCaptions.TryGetValue(column.FieldName, out caption))
                    column.Caption = caption;
            }
        }

        // ───────────────────────────── Nguồn dữ liệu từng tab ─────────────────────────────

        private DataTable LoadHangChoGiao()
        {
            var table = new DataTable("HangChoGiao");
            table.Columns.Add("Ngày xuất kho", typeof(DateTime));
            table.Columns.Add("Chờ (ngày)", typeof(int));
            table.Columns.Add("Mã hàng", typeof(string));
            table.Columns.Add("LOT thùng", typeof(string));
            table.Columns.Add("LOT gốc", typeof(string));
            table.Columns.Add("Số lượng", typeof(int));
            table.Columns.Add("Loại yêu cầu", typeof(string));
            table.Columns.Add("Người xuất kho", typeof(string));
            table.Columns.Add("Ghi chú", typeof(string));

            DateTime today = DateTime.Now.Date;
            foreach (HangChoGiao item in (_hangChoGiaoRepo.GetPending() ?? new List<HangChoGiao>())
                         .OrderBy(x => x.NgayXuatKho).Take(MaxRows))
            {
                table.Rows.Add(item.NgayXuatKho, Math.Max(0, (int)(today - item.NgayXuatKho.Date).TotalDays),
                    item.MaHang, item.LotThung, item.LotGoc, item.SoLuong,
                    item.LoaiYeuCauGiao.ToString(), item.NguoiXuatKho, item.Note);
            }
            return table;
        }

        private DataTable LoadChoNhap()
        {
            return Limit(_nhapKhoRepo.GetGridChoNhap());
        }

        private DataTable LoadMesInventory()
        {
            return Limit(_nhapKhoRepo.GetGridMesInventory());
        }

        private IList<KeyValuePair<string, decimal>> LoadTonTheoNoiChua()
        {
            var result = new List<KeyValuePair<string, decimal>>();
            DataTable rows = _nhapKhoRepo.GetMesInventoryByLocation();
            if (rows == null) return result;
            foreach (DataRow row in rows.Rows)
                result.Add(new KeyValuePair<string, decimal>(
                    Convert.ToString(row["LocationNo"]),
                    Convert.ToDecimal(row["AvailableQty"])));
            return result;
        }

        private DataTable LoadHangLoi()
        {
            var table = new DataTable("HangLoi");
            table.Columns.Add("Bước đang chờ", typeof(string));
            table.Columns.Add("Số phiếu", typeof(string));
            table.Columns.Add("Model", typeof(string));
            table.Columns.Add("Mã sản phẩm", typeof(string));
            table.Columns.Add("Số lô", typeof(string));
            table.Columns.Add("SL lỗi", typeof(int));
            table.Columns.Add("Ngày tạo", typeof(DateTime));
            table.Columns.Add("Chờ (ngày)", typeof(int));
            table.Columns.Add("Người tạo", typeof(string));

            // Cùng cách đếm với dải "Việc cần xử lý" (WmsWorklistBar) để số trên thẻ và số dòng ở đây luôn khớp.
            var steps = new[]
            {
                new KeyValuePair<string, QTChungStatus>("Chờ QC định hướng", QTChungStatus.DaTaoPhieuBatThuong),
                new KeyValuePair<string, QTChungStatus>("Sau định hướng: chờ xử lý", QTChungStatus.DaDinhHuong),
                new KeyValuePair<string, QTChungStatus>("Chờ QC duyệt cuối", QTChungStatus.DaGiaoSanXuat),
                new KeyValuePair<string, QTChungStatus>("Chờ nhập lại kho", QTChungStatus.DaQCXacNhanCuoi),
                new KeyValuePair<string, QTChungStatus>("Chờ giao bù", QTChungStatus.ChoGiaoBu)
            };

            DateTime today = DateTime.Now.Date;
            foreach (var step in steps)
            {
                foreach (PhieuXuLyBatThuong p in (_phieuXuLyRepo.GetByStatus(step.Value) ?? new List<PhieuXuLyBatThuong>())
                             .OrderBy(x => x.CreatedAt))
                {
                    if (table.Rows.Count >= MaxRows) return table;
                    table.Rows.Add(step.Key, p.SoPhieu, p.Model, p.MaSanPham, p.SoLo, p.SoLuongLoi,
                        p.CreatedAt, Math.Max(0, (int)(today - p.CreatedAt.Date).TotalDays), p.CreatedBy);
                }
            }
            return table;
        }

        private static DataTable Limit(DataTable source)
        {
            if (source == null) return new DataTable();
            if (source.Rows.Count <= MaxRows) return source;
            DataTable limited = source.Clone();
            for (int i = 0; i < MaxRows; i++) limited.ImportRow(source.Rows[i]);
            return limited;
        }

        // ───────────────────────────── Biểu đồ tồn ─────────────────────────────

        private static void BindChart(Section section)
        {
            ChartControl chart = section.Chart;
            IList<KeyValuePair<string, decimal>> data = section.LoadChart();

            chart.Series.Clear();
            Series series = new Series("Tồn", ViewType.Bar);
            foreach (KeyValuePair<string, decimal> point in data)
                series.Points.Add(new SeriesPoint(point.Key, Convert.ToDouble(point.Value)));
            series.LabelsVisibility = DefaultBoolean.True;
            series.Label.TextPattern = "{V:n0}";
            series.ToolTipPointPattern = "{A}: {V:n0}";
            ((BarSeriesView)series.View).BarWidth = 0.5;
            chart.Series.Add(series);

            XYDiagram diagram = chart.Diagram as XYDiagram;
            if (diagram != null)
            {
                diagram.Rotated = true;
                diagram.AxisX.GridLines.Visible = false;
                diagram.AxisY.Label.TextPattern = "{V:n0}";
                diagram.AxisY.GridLines.Visible = true;
            }
        }
    }
}
