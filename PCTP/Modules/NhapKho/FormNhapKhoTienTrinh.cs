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
    
        private readonly IWarehouseDashboardService _dashboardService;
        private TableLayoutPanel _pnlTimeline;        private TableLayoutPanel _pnlTimeline; // Dùng TableLayoutPanel thay FlowLayoutPanel để tự co giãn
        private TimelineStepButton[] _steps;
        private int _activeStep = 1; // Chỉ còn 3 mốc: 1 (Chờ nhập), 2 (Đã nhập), 3 (Lệch)
        private GridControl _grid;
        private GridView _gridView;
        private SimpleButton _btnAction;
        private SimpleButton _btnFgHandover; // Luồng nhận FG theo phiếu bàn giao và quyền Location
        private bool _warehouseScopedMode;

        // Wait form (SplashScreenManager) hiện khi chuyển bước / làm mới / mở màn hình quét nhập.
        private readonly IWaitFormService _waitForm;
        private int _waitDepth;   // chống mở lồng wait form (SplashScreenManager chỉ cho 1 form tại một thời điểm)

        public FormNhapKhoTienTrinh(MainStockSV mainStockForm, IWarehouseDashboardService dashboardService)
        {
            AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
            _dashboardService = dashboardService ?? throw new ArgumentNullException(nameof(dashboardService));

            // All users use the same production handover and Pallet/HU receiving flow.
            // The former Site-wide scan-in/worklist is no longer an available receiving path.
            _warehouseScopedMode = true;
            _waitForm = new WaitFormService(this);
            BuildWarehouseScopedUi();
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
            Text = "QUẢN LÝ TIẾN TRÌNH NHẬP FG – THEO KHO ĐƯỢC PHÂN QUYỀN";
            Size = new Size(1250, 720);
            MinimumSize = new Size(900, 520);
            StartPosition = FormStartPosition.CenterParent;

            var mainLayout = new TableLayoutPanel
            {
                Name = "receive_scopedMainLayout",
                Dock = DockStyle.Fill,
                RowCount = 3,
                ColumnCount = 1
            };
            mainLayout.RowStyles.Add(new RowStyle(SizeType.Absolute, 120));
            mainLayout.RowStyles.Add(new RowStyle(SizeType.Absolute, 45));
            mainLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            _pnlTimeline = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                RowCount = 1,
                ColumnCount = 5,
                BackColor = Color.FromArgb(240, 243, 246)
            };
            for (int i = 0; i < 5; i++)
                _pnlTimeline.ColumnStyles.Add(i % 2 == 0
                    ? new ColumnStyle(SizeType.Percent, 100 / 3f)
                    : new ColumnStyle(SizeType.AutoSize));

            _steps = new[]
            {
                new TimelineStepButton(1, "1. Phiếu SX chờ nhập", "Chờ tiếp nhận tại kho được cấp", Color.FromArgb(220, 53, 69)),
                new TimelineStepButton(2, "2. Đã nhập hôm nay", "Đã hoàn tất tại kho được cấp", Color.FromArgb(40, 167, 69)),
                new TimelineStepButton(3, "3. Đối chiếu lệch A0/Slot", "Chỉ đối chiếu Location được cấp", Color.FromArgb(253, 126, 20))
            };

            for (int i = 0; i < _steps.Length; i++)
            {
                var step = _steps[i];
                step.Dock = DockStyle.Fill;
                step.StepClicked += (s, e) => SetActiveStep(step.StepIndex);
                _pnlTimeline.Controls.Add(step, i * 2, 0);
                if (i < _steps.Length - 1)
                {
                    _pnlTimeline.Controls.Add(new LabelControl
                    {
                        Text = "▶",
                        Appearance = { ForeColor = Color.FromArgb(150, 160, 170), Font = new Font("Tahoma", 12) },
                        AutoSizeMode = LabelAutoSizeMode.Horizontal,
                        Dock = DockStyle.Fill
                    }, i * 2 + 1, 0);
                }
            }
            mainLayout.Controls.Add(_pnlTimeline, 0, 0);

            var toolbar = new Panel { Dock = DockStyle.Fill, BackColor = Color.WhiteSmoke };
            _btnFgHandover = new SimpleButton
            {
                Name = "receive_btnFgHandover",
                Text = "QUÉT TEM PALLET – NHẬN FG",
                Width = 220,
                Height = 33,
                Anchor = AnchorStyles.Top | AnchorStyles.Right
            };
            _btnFgHandover.Location = new Point(-230, 6);
            _btnFgHandover.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            _btnFgHandover.Appearance.ForeColor = Color.DarkGreen;
            _btnFgHandover.Click += (s, e) => OpenFgHandoverReceiving();

            _btnAction = new SimpleButton
            {
                Name = "receive_btnRefresh",
                Text = "Làm mới",
                Width = 115,
                Height = 33,
                Anchor = AnchorStyles.Top | AnchorStyles.Right
            };
            _btnAction.Location = new Point(-320, 6);
            _btnAction.Appearance.Font = new Font("Tahoma", 9F);
            _btnAction.Click += (s, e) => RefreshDataByActiveStep(true);

            toolbar.Controls.Add(_btnFgHandover);
            toolbar.Controls.Add(_btnAction);
            toolbar.Resize += (s, e) =>
            {
                _btnAction.Location = new Point(toolbar.ClientSize.Width - 125, 6);
                _btnFgHandover.Location = new Point(toolbar.ClientSize.Width - 345, 6);
            };
            mainLayout.Controls.Add(toolbar, 0, 1);

            _grid = new GridControl { Name = "receive_scopedGrid", Dock = DockStyle.Fill };
            _gridView = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.MainView = _gridView;
            _gridView.OptionsBehavior.Editable = false;
            _gridView.OptionsView.ShowGroupPanel = false;
            _gridView.OptionsView.ColumnAutoWidth = true;
            _gridView.DoubleClick += (s, e) =>
            {
                if (_activeStep == 1) OpenFgHandoverReceiving();
            };
            mainLayout.Controls.Add(_grid, 0, 2);
            Controls.Add(mainLayout);

            RefreshBadges();
            SetActiveStep(1);
        }

        private void RefreshBadges()
        {
            if (_warehouseScopedMode)
            {
                string siteCode = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
                using (var receiving = new PCTP.Modules.MesPlanning.ProductionOutputReceivingService(siteCode))
                    _steps[0].Count = receiving.GetPendingVouchers().Rows.Count;
                _steps[1].Count = _dashboardService.DemDaNhapHomNayTheoPhamViKho();
                _steps[2].Count = _dashboardService.DemLechDoiChieuTheoPhamViKho();
                return;
            }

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
            LoadWarehouseScopedStep();
        }

        private void LoadWarehouseScopedStep()
        {
            if (_activeStep == 1)
            {
                string siteCode = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
                using (var receiving = new PCTP.Modules.MesPlanning.ProductionOutputReceivingService(siteCode))
                    _grid.DataSource = receiving.GetPendingVouchers();
                _btnAction.Text = "Làm mới (Chờ nhập)";
            }
            else if (_activeStep == 2)
            {
                _grid.DataSource = _dashboardService.GetGridDaNhapHomNayTheoPhamViKho();
                _btnAction.Text = "Làm mới (Đã nhập)";
            }
            else
            {
                _grid.DataSource = _dashboardService.GetGridLechDoiChieuTheoPhamViKho();
                _btnAction.Text = "Làm mới (Đối chiếu)";
            }

            _gridView.PopulateColumns();
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in _gridView.Columns)
                column.Visible = true;

            if (_activeStep == 1)
            {
                SetScopedColumn("Phiếu", "Phiếu bàn giao", 0);
                SetScopedColumn("LOT", "LOT", 1);
                SetScopedColumn("Mã SP", "Mã SP", 2);
                SetScopedColumn("Kho nhận", "Location nhận", 3);
                SetScopedColumn("SL bàn giao", "SL bàn giao", 4);
                SetScopedColumn("SL đã nhập", "SL đã nhập", 5);
                SetScopedColumn("SL còn thiếu", "SL còn thiếu", 6);
                SetScopedColumn("Thời điểm bàn giao", "Thời điểm bàn giao", 7);
            }
            else if (_activeStep == 2)
            {
                ConfigureDaNhapColumns();
                SetScopedColumn("LocationNo", "Location", 12);
            }
            else
            {
                SetScopedColumn("LocationNo", "Location", 0);
                SetScopedColumn("LOT", "LOT", 1);
                SetScopedColumn("PART", "Mã SP", 2);
                SetScopedColumn("SL_LEDGER", "SL sổ cái", 3);
                SetScopedColumn("SL_A0", "SL A0", 4);
                SetScopedColumn("SL_SLOT", "SL Slot", 5);
                SetScopedColumn("SL_DA_GIU", "SL đã giữ", 6);
                SetScopedColumn("ChenhLech", "Chênh lệch", 7);
            }
            _gridView.BestFitColumns();
        }

        private void SetScopedColumn(string field, string caption, int index)
        {
            var column = _gridView.Columns[field];
            if (column == null) return;
            column.Caption = caption;
            column.Visible = true;
            column.VisibleIndex = index;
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
                string siteCode = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
                using (var form = new PCTP.Modules.MesPlanning.UI.FormProductionOutputWarehouseReceiving(siteCode))
                    form.ShowDialog(this);

                RefreshBadges();
                RefreshDataByActiveStep(true);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Không mở được màn hình nhận FG theo kho",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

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