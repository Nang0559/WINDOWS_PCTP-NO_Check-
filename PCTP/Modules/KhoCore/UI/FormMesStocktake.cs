using System;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Security;
using PCTP.Modules.KhoCore.Repositories;
using PCTP.Shared.Common;

namespace PCTP.Modules.KhoCore.UI
{
    /// <summary>Register and first-pass operator workspace for PART/WIP/FG stocktake.</summary>
    public sealed class FormMesStocktake : XtraForm
    {
        private readonly MesStocktakeRepository _repository;
        private readonly string _siteCode;
        private readonly string _actor;
        private readonly ComboBoxEdit _area = new ComboBoxEdit();
        private readonly LookUpEdit _warehouse = new LookUpEdit();
        private readonly GridControl _headers = new GridControl();
        private readonly GridView _headerView = new GridView();
        private readonly GridControl _lines = new GridControl();
        private readonly GridView _lineView = new GridView();
        private readonly SpinEdit _countedQty = new SpinEdit();
        private readonly TextEdit _reason = new TextEdit();
        private readonly LabelControl _status = new LabelControl();
        private long _selectedId;

        public FormMesStocktake() : this(new MesStocktakeRepository(), AppSettingsSiteContext.Default.SiteCode) { }

        public FormMesStocktake(MesStocktakeRepository repository, string siteCode)
        {
            AuthorizationGuard.Demand("WAREHOUSE.STOCK_VIEW", "VIEW");
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
            _siteCode = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            _actor = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(_siteCode)) throw new InvalidOperationException("Chưa xác định Site MES.");
            Text = "MES — Kiểm kê kho PART / WIP / FG";
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1100, 680);
            BuildUi();
            Load += (s, e) => { _area.SelectedIndex = 0; };
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 42));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 58));
            Controls.Add(root);

            var filters = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Padding = new Padding(2, 8, 2, 0) };
            filters.Controls.Add(new LabelControl { Text = "Site: " + _siteCode, AutoSizeMode = DevExpress.XtraEditors.LabelAutoSizeMode.None, Width = 130, Padding = new Padding(0, 7, 0, 0) });
            _area.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _area.Properties.Items.AddRange(new object[] { "PART — Kho linh kiện", "WIP — Kho sản xuất", "FG — Kho thành phẩm" });
            _area.Width = 190;
            _area.SelectedIndexChanged += (s, e) => LoadData();
            filters.Controls.Add(_area);

            _warehouse.Properties.NullText = "Tất cả kho trong Area";
            _warehouse.Properties.DisplayMember = "WarehouseName";
            _warehouse.Properties.ValueMember = "WarehouseId";
            _warehouse.Properties.NullText = "Tất cả kho trong Area";
            _warehouse.Width = 220;
            _warehouse.EditValueChanged += Warehouse_EditValueChanged;
            filters.Controls.Add(_warehouse);

            var create = new SimpleButton { Text = "Tạo đợt kiểm kê", Width = 130 };
            create.Click += (s, e) => CreateStocktake();
            filters.Controls.Add(create);
            var refresh = new SimpleButton { Text = "Làm mới", Width = 90 };
            refresh.Click += (s, e) => LoadData();
            filters.Controls.Add(refresh);
            root.Controls.Add(filters, 0, 0);

            ConfigureGrid(_headers, _headerView);
            _headerView.FocusedRowChanged += (s, e) => LoadLines();
            root.Controls.Add(_headers, 0, 1);

            ConfigureGrid(_lines, _lineView);
            _lineView.OptionsBehavior.Editable = false;
            root.Controls.Add(_lines, 0, 2);

            var bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 48, WrapContents = false, Padding = new Padding(8, 5, 0, 0) };
            _countedQty.Properties.IsFloatValue = true;
            _countedQty.Properties.Mask.EditMask = "n3";
            _countedQty.Properties.MinValue = 0;
            _countedQty.Properties.MaxValue = 1000000000000m;
            _countedQty.Width = 130;
            bottom.Controls.Add(new LabelControl { Text = "SL thực đếm", Width = 85, Padding = new Padding(0, 7, 0, 0) });
            bottom.Controls.Add(_countedQty);
            _reason.Width = 220;
            _reason.Properties.NullValuePrompt = "Lý do / ghi chú";
            bottom.Controls.Add(_reason);
            AddAction(bottom, "Ghi số đếm", CountLine);
            AddAction(bottom, "Nộp kiểm kê", Submit);
            AddAction(bottom, "Duyệt & ghi sổ", ApproveAndPost);
            AddAction(bottom, "Từ chối", Reject);
            AddAction(bottom, "Huỷ", CancelStocktake);
            Controls.Add(bottom);
            bottom.BringToFront();

            _status.Dock = DockStyle.Bottom;
            _status.Height = 24;
            _status.Padding = new Padding(8, 4, 0, 0);
            Controls.Add(_status);
            _status.BringToFront();
        }

        private static void ConfigureGrid(GridControl grid, GridView view)
        {
            grid.Dock = DockStyle.Fill;
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ShowAutoFilterRow = true;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsBehavior.Editable = false;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
        }

        private static void AddAction(FlowLayoutPanel panel, string caption, Action action)
        {
            var button = new SimpleButton { Text = caption, Width = 112 };
            button.Click += (s, e) => action();
            panel.Controls.Add(button);
        }

        private string AreaCode
        {
            get
            {
                if (_area.SelectedIndex < 0) return null;
                return _area.SelectedIndex == 0 ? "PART" : _area.SelectedIndex == 1 ? "WIP" : "FG";
            }
        }

        private void LoadData()
        {
            if (string.IsNullOrWhiteSpace(AreaCode)) return;
            try
            {
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                _warehouse.EditValueChanged -= Warehouse_EditValueChanged;
                _warehouse.EditValueChanged += Warehouse_EditValueChanged;
                var warehouses = _repository.ListWarehouses(_siteCode, AreaCode);
                var session = UserSession.Current;
                bool hasWarehousePolicy = session != null && session.DataScopes.Any(scope =>
                    string.Equals(scope.FunctionCode, "WAREHOUSE.STOCK_VIEW", StringComparison.OrdinalIgnoreCase) &&
                    string.Equals(scope.ScopeType, "WAREHOUSE", StringComparison.OrdinalIgnoreCase));
                var all = warehouses.Clone();
                var row = all.NewRow(); row["WarehouseId"] = DBNull.Value; row["WarehouseName"] = "Tất cả kho trong Area"; all.Rows.Add(row);
                foreach (DataRow item in warehouses.Rows)
                {
                    string warehouseId = Convert.ToString(item["WarehouseId"]);
                    if (!hasWarehousePolicy || (session != null && session.HasDataScope("WAREHOUSE.STOCK_VIEW", "WAREHOUSE", warehouseId, _siteCode)))
                        all.ImportRow(item);
                }
                _warehouse.Properties.DataSource = all;
                _warehouse.EditValue = DBNull.Value;
                LoadHeaders();
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void Warehouse_EditValueChanged(object sender, EventArgs e) { LoadHeaders(); }

        private void LoadHeaders()
        {
            if (string.IsNullOrWhiteSpace(AreaCode)) return;
            try
            {
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                if (SelectedWarehouseId.HasValue)
                    AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "WAREHOUSE", SelectedWarehouseId.Value.ToString(), _siteCode);
                _headers.DataSource = _repository.List(_siteCode, AreaCode, SelectedWarehouseId);
                LoadLines();
                SetStatus("Site " + _siteCode + " · Area " + AreaCode);
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void LoadLines()
        {
            var row = _headerView.GetFocusedDataRow();
            if (row == null) { _selectedId = 0; _lines.DataSource = null; return; }
            _selectedId = Convert.ToInt64(row["StocktakeId"]);
            try { _lines.DataSource = _repository.ListLines(_selectedId); }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private int? SelectedWarehouseId
        {
            get { return _warehouse.EditValue == null || _warehouse.EditValue == DBNull.Value ? (int?)null : Convert.ToInt32(_warehouse.EditValue); }
        }

        private void CreateStocktake()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "CREATE", "AREA", AreaCode, _siteCode);
                if (MessageBox.Show("Tạo snapshot tồn MES hiện tại cho Area " + AreaCode + "? Đợt kiểm kê phải được thực hiện trong khung thời gian kiểm soát giao dịch kho.",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                _selectedId = _repository.Create(_siteCode, AreaCode, SelectedWarehouseId, _actor);
                LoadHeaders();
                SetStatus("Đã tạo đợt kiểm kê #" + _selectedId + ". A0 ảo không nằm trong kiểm kê vật lý.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void CountLine()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "EDIT", "AREA", AreaCode, _siteCode);
                var row = _lineView.GetFocusedDataRow();
                if (_selectedId <= 0 || row == null) throw new InvalidOperationException("Chọn một dòng LOT cần kiểm đếm.");
                _repository.SetCount(_selectedId, Convert.ToInt64(row["StocktakeLineId"]), _countedQty.Value, _actor, _reason.Text);
                LoadLines();
                SetStatus("Đã ghi số đếm cho " + Convert.ToString(row["PartNo"]) + " / " + Convert.ToString(row["LotNo"]));
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void Submit()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "EDIT", "AREA", AreaCode, _siteCode);
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                _repository.Submit(_selectedId, _actor);
                LoadHeaders();
                SetStatus("Đã nộp đợt kiểm kê để duyệt.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void ApproveAndPost()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "APPROVE", "AREA", AreaCode, _siteCode);
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (MessageBox.Show("Duyệt và ghi toàn bộ chênh lệch vào MES Inventory Ledger? Thao tác không thể huỷ.",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
                _repository.ApproveAndPost(_selectedId, _actor);
                LoadHeaders();
                SetStatus("Đã duyệt và ghi sổ điều chỉnh tồn MES.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void Reject()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "APPROVE", "AREA", AreaCode, _siteCode);
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do từ chối.");
                _repository.Reject(_selectedId, _actor, _reason.Text);
                LoadHeaders();
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void CancelStocktake()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "EDIT", "AREA", AreaCode, _siteCode);
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do huỷ.");
                _repository.Cancel(_selectedId, _actor, _reason.Text);
                LoadHeaders();
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void SetStatus(string message) { _status.Text = message ?? string.Empty; }
    }
}