using DevExpress.XtraEditors;
using PCTP.Infrastructure.Security;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Base;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.ClassSQL;
using PCTP.Modules.KhoVatLy;
using PCTP.Modules.NhapKho.Interfaces;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using PCTP.UserControls;

using System;
using System.Linq;

using System.Drawing;

using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.NhapKho
{
    // PCTP/VIEWSTOCK/ViewForm/FormNhapKhoTienTrinh.cs
    public partial class FormNhapKhoTienTrinh : XtraForm
    {
    
        private readonly SQLPROVIDER _sql = new SQLPROVIDER();
        private readonly IWarehouseDashboardService _dashboardService;
        private readonly MainStockSV _mainStockForm;

        private TableLayoutPanel _pnlTimeline; // Dùng TableLayoutPanel thay FlowLayoutPanel để tự co giãn
        private TimelineStepButton[] _steps;
        private int _activeStep = 1; // Chỉ còn 3 mốc: 1 (Chờ nhập), 2 (Đã nhập), 3 (Lệch)
        private GridControl _grid;
        private GridView _gridView;
        private SimpleButton _btnAction;
        private SimpleButton _btnScanAction; // Nút mở màn hình quét nhập riêng biệt
        private SimpleButton _btnFgHandover; // Luồng nhận FG theo phiếu bàn giao và quyền Location
        private bool _warehouseScopedMode;

        // ★ Danh sách chờ nhập: nạp 1 LẦN ở đây, truyền nguyên instance sang FormEnterItemSV.
        private readonly ReceivingWorklist _worklist;

        // Wait form (SplashScreenManager) hiện khi chuyển bước / làm mới / mở màn hình quét nhập.
        private readonly IWaitFormService _waitForm;
        private int _waitDepth;   // chống mở lồng wait form (SplashScreenManager chỉ cho 1 form tại một thời điểm)

        public FormNhapKhoTienTrinh(MainStockSV mainStockForm, IWarehouseDashboardService dashboardService)
        {
            AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
            // Tuỳ chọn: null khi mở từ Main_APP (không có bản đồ kho). FormEnterItemSV đã null-safe (?.OnSlotUpdated()).
            _mainStockForm = mainStockForm;

            _dashboardService = dashboardService
       ?? throw new ArgumentNullException(nameof(dashboardService));

            string siteCode = PCTP.Modules.GiaoHangKhach.AppSettingsSiteContext.Default.SiteCode;
            var session = PCTP.Security.UserSession.Current;
            var warehouseScope = session.ResolveScopeValues("WAREHOUSE.RECEIPT", "WAREHOUSE", siteCode);
            bool hasSpecificWarehousePolicy = session.DataScopes.Any(s =>
                (string.IsNullOrWhiteSpace(s.FunctionCode) ||
                 string.Equals(s.FunctionCode, "WAREHOUSE.RECEIPT", StringComparison.OrdinalIgnoreCase)) &&
                string.Equals(s.ScopeType, "WAREHOUSE", StringComparison.OrdinalIgnoreCase) &&
                (!s.IsAllowed || (!string.IsNullOrWhiteSpace(s.ScopeValue) && s.ScopeValue != "*")) &&
                (string.IsNullOrWhiteSpace(s.SiteCode) ||
                 string.Equals(s.SiteCode, siteCode, StringComparison.OrdinalIgnoreCase)));
            _warehouseScopedMode = !warehouseScope.Unrestricted || hasSpecificWarehousePolicy;

            // Users with a warehouse allow-list/deny-list must never see the legacy Site-wide
            // worklist or reconciliation grids. They use the routed FG queue, which is filtered
            // by the same WAREHOUSE scope at service and SQL boundaries.
            if (_warehouseScopedMode)
            {
                BuildWarehouseScopedUi();
                return;
            }

            // Service nhập TP dùng riêng để nạp worklist (cùng điều kiện lọc với badge/grid bước 1).
            var nhapTpService = NhapTpModuleFactory.Build().NhapTpService;
            _worklist = new ReceivingWorklist(() => nhapTpService.GetPhieuChoNhap());

            _waitForm = new WaitFormService(this);

            // Trong constructor form CHƯA hiển thị → RunWithWait tự chạy thẳng (không bật wait form lên form chưa hiện).
            // Wait form lúc mở được bật bởi WarehouseProcessNavigator.OpenNhapKhoTienTrinh (bọc quanh việc tạo form).
            BuildUI();
            RefreshBadges();
            SetActiveStep(1);
        }

        /// <summary>
        /// Chạy <paramref name="work"/> (trên UI thread) trong lúc hiện wait form. Chạy thẳng, không bật wait form khi:
        /// đang có wait form khác (gọi lồng), form chưa hiển thị (constructor) hoặc đã đóng.
        /// </summary>
        private void RunWithWait(string caption, Action work)
        {
            if (_waitDepth > 0 || IsDisposed || !IsHandleCreated || !Visible)
            {
                work();
                return;
            }

            _waitDepth++;
            try
            {
                _waitForm.Run(work, caption);
            }
            finally
            {
                _waitDepth--;
            }
        }

        private void BuildWarehouseScopedUi()
        {
            Text = "NHẬP KHO THÀNH PHẨM – THEO PHẠM VI KHO ĐƯỢC CẤP";
            Size = new Size(900, 360);
            MinimumSize = new Size(760, 300);
            StartPosition = FormStartPosition.CenterParent;

            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(24),
                ColumnCount = 1,
                RowCount = 3
            };
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 45));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 25));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 30));

            var message = new LabelControl
            {
                Dock = DockStyle.Fill,
                Text = "Tài khoản này được giới hạn theo kho FG đã phân quyền. Danh sách LOT chờ nhập, số lượng và QR sẽ chỉ lấy từ các phiếu bàn giao có Location nằm trong phạm vi được cấp.",
                Appearance = { TextOptions = { WordWrap = DevExpress.Utils.WordWrap.Wrap, VAlignment = DevExpress.Utils.VertAlignment.Center } }
            };
            var open = new SimpleButton
            {
                Name = "receive_btnOpenScopedFgQueue",
                Text = "MỞ DANH SÁCH PHIẾU FG CHỜ NHẬP",
                Dock = DockStyle.Fill,
                Height = 48
            };
            open.Appearance.Font = new Font("Tahoma", 11F, FontStyle.Bold);
            open.Click += (s, e) => OpenFgHandoverReceiving();

            var note = new LabelControl
            {
                Dock = DockStyle.Fill,
                Text = "Không sử dụng luồng nhập kho cũ ở màn hình tổng hợp cho tài khoản bị giới hạn theo Location.",
                Appearance = { ForeColor = Color.DarkSlateGray, TextOptions = { WordWrap = DevExpress.Utils.WordWrap.Wrap, VAlignment = DevExpress.Utils.VertAlignment.Center } }
            };
            root.Controls.Add(message, 0, 0);
            root.Controls.Add(open, 0, 1);
            root.Controls.Add(note, 0, 2);
            Controls.Add(root);
        }

        private void BuildUI()
        {
            Text = "Quản lý tiến trình Nhập kho";
            Size = new Size(1250, 720);
            StartPosition = FormStartPosition.CenterParent;

            var mainLayout = new TableLayoutPanel { Name = "receive_mainLayout", Dock = DockStyle.Fill, RowCount = 3, ColumnCount = 1 };
            mainLayout.RowStyles.Add(new RowStyle(SizeType.Absolute, 120)); // Row 0: Timeline (Tăng lên 120 để chứa trọn vẹn nút, không bị cắt)
            mainLayout.RowStyles.Add(new RowStyle(SizeType.Absolute, 45));  // Row 1: Toolbar cố định chiều cao chuẩn, không bị bóp méo
            mainLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));  // Row 2: Grid chiếm phần còn lại

            // ── Row 0: Timeline tự co giãn 3 mốc ───────────────────────────
            _pnlTimeline = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                RowCount = 1,
                ColumnCount = 5, // 3 Bước + 2 Mũi tên xen kẽ
                BackColor = Color.FromArgb(240, 243, 246)
            };

            for (int i = 0; i < 5; i++)
            {
                if (i % 2 == 0) _pnlTimeline.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100 / 3f));
                else _pnlTimeline.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            }

            _steps = new[]
            {
        new TimelineStepButton(1, "1. Phiếu SX chờ nhập", "Chờ tiếp nhận", Color.FromArgb(220, 53, 69)),
        new TimelineStepButton(2, "2. Đã nhập hôm nay", "Đã hoàn tất", Color.FromArgb(40, 167, 69)),
        new TimelineStepButton(3, "3. Đối chiếu lệch A0/Slot", "Cần kiểm tra", Color.FromArgb(253, 126, 20)),
    };

            for (int i = 0; i < _steps.Length; i++)
            {
                var step = _steps[i];
                step.Dock = DockStyle.Fill;
                step.StepClicked += (s, e) => SetActiveStep(step.StepIndex);
                _pnlTimeline.Controls.Add(step, i * 2, 0);

                if (i < _steps.Length - 1)
                {
                    var arrow = new LabelControl
                    {
                        Text = "▶",
                        Appearance = { ForeColor = Color.FromArgb(150, 160, 170), Font = new Font("Tahoma", 12) },
                        AutoSizeMode = LabelAutoSizeMode.Horizontal,
                        Dock = DockStyle.Fill
                    };
                    _pnlTimeline.Controls.Add(arrow, i * 2 + 1, 0);
                }
            }
            mainLayout.Controls.Add(_pnlTimeline, 0, 0);

            // ── Row 1: Toolbar chứa nút Quét nhập và Làm mới (Dùng Panel chống bóp méo) ──
            var toolbarPanel = new Panel { Dock = DockStyle.Fill, BackColor = Color.WhiteSmoke };

            _btnAction = new SimpleButton { Name = "receive_btnRefresh", Text = "🔄 Làm mới", Width = 115, Height = 33 };
            _btnAction.Location = new Point(toolbarPanel.Width - 125, 6);
            _btnAction.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            _btnAction.Appearance.Font = new Font("Tahoma", 9F);
            _btnAction.Click += (s, e) => RefreshDataByActiveStep(true);

            _btnScanAction = new SimpleButton { Name = "receive_btnScan", Text = "📷 Quét nhập (luồng cũ)", Width = 190, Height = 33 };
            _btnScanAction.Location = new Point(toolbarPanel.Width - 325, 6);
            _btnScanAction.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            _btnScanAction.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            _btnScanAction.Appearance.ForeColor = Color.DarkBlue;
            _btnScanAction.Click += (s, e) => MoFormScanNhap();

            _btnFgHandover = new SimpleButton { Name = "receive_btnFgHandover", Text = "Nhận FG theo kho", Width = 170, Height = 33 };
            _btnFgHandover.Location = new Point(toolbarPanel.Width - 505, 6);
            _btnFgHandover.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            _btnFgHandover.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            _btnFgHandover.Appearance.ForeColor = Color.DarkGreen;
            _btnFgHandover.Click += (s, e) => OpenFgHandoverReceiving();

            // Chỉ hiện luồng nhận theo bàn giao cho tài khoản có quyền xem chức năng.
            var session = PCTP.Security.UserSession.Current;
            _btnFgHandover.Visible = session != null && session.HasPermission("WAREHOUSE.RECEIPT", "VIEW");

            toolbarPanel.Controls.Add(_btnFgHandover);
            toolbarPanel.Controls.Add(_btnScanAction);
            toolbarPanel.Controls.Add(_btnAction);
            mainLayout.Controls.Add(toolbarPanel, 0, 1);

            // ── Row 2: Grid ──────────────────────────────────────────────
            _grid = new GridControl { Name = "receive_worklistGrid", Dock = DockStyle.Fill };
            _gridView = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.MainView = _gridView;
            _gridView.OptionsBehavior.Editable = false;
            _gridView.OptionsView.ShowGroupPanel = false;
            _gridView.OptionsView.ColumnAutoWidth = true;
            _gridView.DoubleClick += (s, e) => MoFormScanNhap();
            _gridView.RowStyle += WorklistRowStyle;
            _gridView.CustomUnboundColumnData += WorklistUnboundData;
            mainLayout.Controls.Add(_grid, 0, 2);

            Controls.Add(mainLayout);
        }

        private void RefreshBadges()
        {
            _steps[0].Count = _dashboardService.DemPhieuChoNhap();
            _steps[1].Count = _dashboardService.DemDaNhapHomNay();
            _steps[2].Count = _dashboardService.DemLechDoiChieu();
        }

        private void SetActiveStep(int step)
        {
            _activeStep = step;
            foreach (var s in _steps) s.SetActive(s.StepIndex == step);

            RefreshDataByActiveStep();
        }

        private void RefreshDataByActiveStep(bool forceReload = false)
        {
            string caption =
                _activeStep == 1 ? "Đang tải phiếu SX chờ nhập..." :
                _activeStep == 2 ? "Đang tải danh sách đã nhập hôm nay..." :
                                   "Đang đối chiếu lệch A0/Slot...";

            RunWithWait(caption, () => LoadActiveStep(forceReload));
        }

        private void LoadActiveStep(bool forceReload)
        {
            switch (_activeStep)
            {
                case 1:
                    // Làm mới = nạp lại worklist (grid bind sẵn nên tự cập nhật).
                    // Chỉ nạp khi chưa có dữ liệu hoặc người dùng chủ động bấm Làm mới.
                    if (forceReload || _worklist.Items.Count == 0)
                        _worklist.Reload();
                    _grid.DataSource = _worklist.Items;
                    _btnAction.Text = "🔄 Làm mới (Chờ)";
                    break;

                case 2:
                    _grid.DataSource = _dashboardService.GetGridDaNhapHomNay();
                    _btnAction.Text = "🔄 Làm mới (Đã nhập)";
                    break;

                case 3:
                    _grid.DataSource = _dashboardService.GetGridLechDoiChieu();
                    _btnAction.Text = "🔄 Làm mới (Lệch)";
                    break;
            }

            _gridView.PopulateColumns();
            if (_activeStep == 1) ConfigureWorklistColumns();
            else if (_activeStep == 2) ConfigureDaNhapColumns();
            _gridView.BestFitColumns();
        }

        /// <summary>Grid bước 1 bind PhieuNhapInfo (không còn là DataTable) → đặt lại tiêu đề, ẩn cột kỹ thuật.</summary>
        private void ConfigureWorklistColumns()
        {
            void Cap(string field, string caption, int idx)
            {
                var c = _gridView.Columns[field];
                if (c == null) return;
                c.Caption = caption;
                c.VisibleIndex = idx;
            }

            foreach (DevExpress.XtraGrid.Columns.GridColumn c in _gridView.Columns)
                c.Visible = false;

            Cap(nameof(PhieuNhapInfo.Find), "FIND", 0);
            Cap(nameof(PhieuNhapInfo.LotNo), "LOT", 1);
            Cap(nameof(PhieuNhapInfo.Model), "Model", 2);
            Cap(nameof(PhieuNhapInfo.TenSP), "Tên sản phẩm", 3);
            Cap(nameof(PhieuNhapInfo.MaSP), "Mã SP", 4);
            Cap(nameof(PhieuNhapInfo.CaSX), "Ca SX", 5);
            Cap(nameof(PhieuNhapInfo.NgaySX), "Ngày SX", 6);
            Cap(nameof(PhieuNhapInfo.SlSanXuat), "SL sản xuất", 7);
            Cap(nameof(PhieuNhapInfo.SlDaNhap), "SL đã nhập", 8);
            Cap(nameof(PhieuNhapInfo.SlConThieu), "SL còn thiếu", 9);

            // KetThucLot là bool: DevExpress vẽ ô checkbox ở MỌI dòng (kể cả dòng chưa nhập gì) nên không hiển thị cột này.
            // Thay bằng cột chữ chỉ có giá trị khi lot đã kết thúc và đang chờ mở lại.
            var colTrangThai = _gridView.Columns[WorklistStatusField] ?? _gridView.Columns.AddField(WorklistStatusField);
            colTrangThai.Caption = "Trạng thái lot";
            colTrangThai.UnboundType = DevExpress.Data.UnboundColumnType.String;
            colTrangThai.OptionsColumn.AllowEdit = false;
            colTrangThai.Visible = true;
            colTrangThai.VisibleIndex = 10;
        }

        private const string WorklistStatusField = "TrangThaiLot";

        private void WorklistUnboundData(object sender, CustomColumnDataEventArgs e)
        {
            if (_activeStep != 1 || !e.IsGetData || e.Column.FieldName != WorklistStatusField) return;
            int i = e.ListSourceRowIndex;
            if (i < 0 || i >= _worklist.Items.Count) return;
            e.Value = _worklist.Items[i].KetThucLot ? "Cần mở lại (SLSX tăng)" : string.Empty;
        }

        /// <summary>Lot đã kết thúc nhưng SLSX tăng: tô cam để kho biết cần "Mở lại Lot" khi quét nhập tiếp.</summary>
        private void WorklistRowStyle(object sender, RowStyleEventArgs e)
        {
            if (_activeStep != 1 || e.RowHandle < 0) return;
            var row = _gridView.GetRow(e.RowHandle) as PhieuNhapInfo;
            if (row != null && row.KetThucLot)
            {
                e.Appearance.BackColor = Color.FromArgb(255, 235, 205);
                e.Appearance.ForeColor = Color.FromArgb(153, 76, 0);
            }
        }

        /// <summary>Grid bước 2 (DataTable): cùng nhóm cột Model / Ca SX / Ngày SX như bước 1 để đối chiếu.</summary>
        private void ConfigureDaNhapColumns()
        {
            void Cap(string field, string caption, int idx)
            {
                var c = _gridView.Columns[field];
                if (c == null) return;
                c.Caption = caption;
                c.VisibleIndex = idx;
            }

            Cap("LotNo", "LOT", 0);
            Cap("Model", "Model", 1);
            Cap("TenSP", "Tên sản phẩm", 2);
            Cap("ItemCode", "Mã SP", 3);
            Cap("CaSX", "Ca SX", 4);
            Cap("NgaySX", "Ngày SX", 5);
            Cap("Quantity", "Số lượng", 6);
            Cap("TemCode", "Mã tem", 7);
            Cap("CreatedDate", "Ngày nhập", 8);
            Cap("SlotNumber", "Slot", 9);
            Cap("RackName", "Rack", 10);
            Cap("WarehouseName", "Kho", 11);
        }

        private void OpenFgHandoverReceiving()
        {
            try
            {
                AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
                string siteCode = PCTP.Modules.GiaoHangKhach.AppSettingsSiteContext.Default.SiteCode;
                using (var form = new PCTP.Modules.MesPlanning.UI.FormProductionOutputWarehouseReceiving(siteCode))
                    form.ShowDialog(this);

                if (!_warehouseScopedMode)
                {
                    RefreshBadges();
                    RefreshDataByActiveStep(true);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Không mở được màn hình nhận FG theo kho",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void MoFormScanNhap()
        {
            // Truyền CHÍNH worklist đang hiển thị: form quét chỉ cho nhập các dòng có trong grid này
            // và cập nhật SL ngay trên grid này — không nạp lại dữ liệu lần 2.
            // Wait form chỉ bao quanh việc dựng form quét; phải đóng TRƯỚC khi ShowDialog (không để wait form chồng lên modal).
            FormEnterItemSV scanForm = null;
            RunWithWait("Đang mở màn hình quét nhập...", () =>
            {
                scanForm = new FormEnterItemSV(_mainStockForm, _worklist);
            });

            using (scanForm)
                scanForm.ShowDialog(this);

            // Quét xong: nạp lại từ DB để dòng đã nhập đủ biến mất khỏi danh sách chờ.
            RunWithWait("Đang cập nhật tiến trình nhập kho...", () =>
            {
                RefreshBadges();
                RefreshDataByActiveStep(true);
            });
        }
    }
}