using System;
using System.Data;
using System.Drawing;
using System.IO;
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
        private readonly TextEdit _scan = new TextEdit();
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

            var bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 92, WrapContents = true, Padding = new Padding(8, 5, 0, 0) };
            _countedQty.Properties.IsFloatValue = true;
            _countedQty.Properties.Mask.EditMask = "n3";
            _countedQty.Properties.MinValue = 0;
            _countedQty.Properties.MaxValue = 1000000000000m;
            _countedQty.Width = 130;
            _scan.Width = 190;
            _scan.Properties.NullValuePrompt = "Quét QR / LOT / PART rồi Enter";
            _scan.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; LocateScanned(); } };
            bottom.Controls.Add(_scan);
            bottom.Controls.Add(new LabelControl { Text = "SL thực đếm", Width = 85, Padding = new Padding(8, 7, 0, 0) });
            bottom.Controls.Add(_countedQty);
            _reason.Width = 220;
            _reason.Properties.NullValuePrompt = "Lý do / ghi chú";
            bottom.Controls.Add(_reason);
            AddAction(bottom, "Ghi số đếm", CountLine);
            AddAction(bottom, "Thêm dòng ngoài snapshot", AddUnexpectedLine, 170);
            AddAction(bottom, "Đồng bộ lại tồn", Rebase, 120);
            AddAction(bottom, "Nộp kiểm kê", Submit);
            AddAction(bottom, "Duyệt & ghi sổ", ApproveAndPost);
            AddAction(bottom, "Từ chối", Reject);
            AddAction(bottom, "Mở lại", Reopen);
            AddAction(bottom, "Huỷ", CancelStocktake);
            AddAction(bottom, "Lịch sử", ShowHistory);
            AddAction(bottom, "Xuất Excel", ExportLines);
            Controls.Add(bottom);
            bottom.BringToFront();

            _lineView.RowStyle += LineView_RowStyle;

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

        private static void AddAction(FlowLayoutPanel panel, string caption, Action action, int width = 112)
        {
            var button = new SimpleButton { Text = caption, Width = width };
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
                var warehouses = _repository.ListWarehouses(_siteCode, AreaCode);
                var session = UserSession.Current;
                bool hasWarehousePolicy = HasWarehousePolicy;
                var all = warehouses.Clone();
                // Người bị giới hạn theo kho không được chọn "Tất cả kho" (sẽ vượt phạm vi kho được cấp).
                if (!hasWarehousePolicy)
                {
                    var row = all.NewRow(); row["WarehouseId"] = DBNull.Value; row["WarehouseName"] = "Tất cả kho trong Area"; all.Rows.Add(row);
                }
                foreach (DataRow item in warehouses.Rows)
                {
                    string warehouseId = Convert.ToString(item["WarehouseId"]);
                    if (!hasWarehousePolicy || (session != null && session.HasDataScope("WAREHOUSE.STOCK_VIEW", "WAREHOUSE", warehouseId, _siteCode)))
                        all.ImportRow(item);
                }
                _warehouse.Properties.DataSource = all;
                _warehouse.EditValue = all.Rows.Count > 0 ? all.Rows[0]["WarehouseId"] : DBNull.Value;
                _warehouse.EditValueChanged += Warehouse_EditValueChanged;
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

        private static bool HasWarehousePolicy
        {
            get
            {
                var session = UserSession.Current;
                return session != null && session.DataScopes.Any(scope =>
                    string.Equals(scope.FunctionCode, "WAREHOUSE.STOCK_VIEW", StringComparison.OrdinalIgnoreCase) &&
                    string.Equals(scope.ScopeType, "WAREHOUSE", StringComparison.OrdinalIgnoreCase));
            }
        }

        /// <summary>
        /// Quyền thao tác trên đợt đang chọn: kiểm tra Area và, khi tài khoản bị giới hạn theo kho, cả kho của đợt.
        /// Đợt toàn Area (WarehouseId NULL) bị từ chối với tài khoản chỉ có phạm vi kho.
        /// </summary>
        private void DemandStocktakeScope(string action)
        {
            AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", action, "AREA", AreaCode, _siteCode);
            if (!HasWarehousePolicy) return;
            var header = _headerView.GetFocusedDataRow();
            object warehouse = header == null || !header.Table.Columns.Contains("WarehouseId") ? null : header["WarehouseId"];
            if (warehouse == null || warehouse == DBNull.Value)
                throw new UnauthorizedAccessException("Đợt kiểm kê toàn Area không thuộc phạm vi kho được cấp cho tài khoản này.");
            AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", action, "WAREHOUSE", Convert.ToString(warehouse), _siteCode);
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
                if (HasWarehousePolicy)
                {
                    if (!SelectedWarehouseId.HasValue) throw new UnauthorizedAccessException("Chọn một kho trong phạm vi được cấp để tạo đợt kiểm kê.");
                    AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "CREATE", "WAREHOUSE", SelectedWarehouseId.Value.ToString(), _siteCode);
                }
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
                DemandStocktakeScope("EDIT");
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
                DemandStocktakeScope("EDIT");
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
                DemandStocktakeScope("APPROVE");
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
                DemandStocktakeScope("APPROVE");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do từ chối.");
                _repository.Reject(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus("Đã từ chối đợt kiểm kê.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void CancelStocktake()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do huỷ.");
                _repository.Cancel(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus("Đã huỷ đợt kiểm kê.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void Reopen()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do mở lại.");
                _repository.Reopen(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus("Đã mở lại đợt kiểm kê để đếm lại.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void Rebase()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do đồng bộ lại tồn.");
                if (MessageBox.Show("Đọc lại tồn MES hiện tại. Các dòng đã đổi so với snapshot sẽ bị xoá số đếm và phải đếm lại. Tiếp tục?",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                int changed = _repository.Rebase(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus(changed == 0 ? "Tồn MES không thay đổi so với snapshot." : "Đã đồng bộ lại " + changed + " dòng; cần đếm lại các dòng này.");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void AddUnexpectedLine()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                var location = new TextEdit(); var part = new TextEdit(); var lot = new TextEdit();
                var state = new ComboBoxEdit(); var qty = new SpinEdit(); var note = new TextEdit();
                state.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
                state.Properties.Items.AddRange(new object[] { "AVAILABLE", "QUARANTINE", "WIP", "FG", "BLOCKED" });
                state.SelectedIndex = AreaCode == "WIP" ? 2 : AreaCode == "FG" ? 3 : 0;
                qty.Properties.IsFloatValue = true; qty.Properties.Mask.EditMask = "n3"; qty.Properties.MinValue = 0; qty.Properties.MaxValue = 1000000000000m;
                note.Text = _reason.Text;
                using (var dialog = new XtraForm { Text = "Thêm dòng ngoài snapshot (hàng thừa / sai vị trí)", Size = new Size(430, 330), StartPosition = FormStartPosition.CenterParent, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false })
                {
                    string[] captions = { "Location", "PartNo", "LotNo", "Trạng thái", "SL thực đếm", "Lý do (bắt buộc)" };
                    Control[] editors = { location, part, lot, state, qty, note };
                    for (int i = 0; i < editors.Length; i++)
                    {
                        dialog.Controls.Add(new LabelControl { Text = captions[i], Location = new Point(16, 22 + i * 38), Width = 110 });
                        editors[i].Location = new Point(130, 18 + i * 38); editors[i].Width = 260;
                        dialog.Controls.Add(editors[i]);
                    }
                    var ok = new SimpleButton { Text = "Thêm", DialogResult = DialogResult.OK, Location = new Point(214, 256), Width = 84 };
                    var cancel = new SimpleButton { Text = "Đóng", DialogResult = DialogResult.Cancel, Location = new Point(306, 256), Width = 84 };
                    dialog.Controls.Add(ok); dialog.Controls.Add(cancel);
                    dialog.AcceptButton = ok; dialog.CancelButton = cancel;
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                }
                long lineId = _repository.AddLine(_selectedId, location.Text, part.Text, lot.Text, Convert.ToString(state.EditValue), qty.Value, _actor, note.Text);
                LoadLines();
                SetStatus("Đã thêm dòng ngoài snapshot #" + lineId + " (đánh dấu IsUnexpected).");
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void ShowHistory()
        {
            try
            {
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                var grid = new GridControl { Dock = DockStyle.Fill };
                var view = new GridView();
                ConfigureGrid(grid, view);
                grid.DataSource = _repository.ListEvents(_selectedId);
                using (var dialog = new XtraForm { Text = "Lịch sử đợt kiểm kê #" + _selectedId, Size = new Size(1100, 520), StartPosition = FormStartPosition.CenterParent })
                {
                    dialog.Controls.Add(grid);
                    dialog.ShowDialog(this);
                }
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        private void ExportLines()
        {
            try
            {
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                using (var dialog = new SaveFileDialog { Filter = "Excel (*.xlsx)|*.xlsx", FileName = "KiemKe_" + AreaCode + "_" + _selectedId + ".xlsx" })
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    _lineView.ExportToXlsx(dialog.FileName);
                    SetStatus("Đã xuất " + Path.GetFileName(dialog.FileName));
                }
            }
            catch (Exception ex) { SetStatus(ex.Message); }
        }

        /// <summary>Tìm dòng theo chuỗi quét: khớp LotNo / PartNo / Location của một token trong mã QR.</summary>
        private void LocateScanned()
        {
            string raw = (_scan.Text ?? string.Empty).Trim();
            if (raw.Length == 0 || _lineView.DataRowCount == 0) return;
            string[] tokens = raw.Split(new[] { ':', ';', '|', ',', ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < _lineView.DataRowCount; i++)
            {
                DataRow row = _lineView.GetDataRow(i);
                if (row == null) continue;
                string lot = Convert.ToString(row["LotNo"]);
                string partNo = Convert.ToString(row["PartNo"]);
                string location = Convert.ToString(row["LocationNo"]);
                if (tokens.Any(t => string.Equals(t, lot, StringComparison.OrdinalIgnoreCase) ||
                                    string.Equals(t, partNo, StringComparison.OrdinalIgnoreCase) ||
                                    string.Equals(t, location, StringComparison.OrdinalIgnoreCase)))
                {
                    _lineView.FocusedRowHandle = i;
                    _lineView.MakeRowVisible(i);
                    _scan.SelectAll();
                    _countedQty.Focus();
                    SetStatus("Đã chọn " + partNo + " / " + lot + " @ " + location + ". Nhập SL thực đếm rồi Ghi số đếm.");
                    return;
                }
            }
            SetStatus("Không có dòng nào khớp \"" + raw + "\". Dùng \"Thêm dòng ngoài snapshot\" nếu là hàng thừa.");
        }

        private void LineView_RowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            DataRow row = _lineView.GetDataRow(e.RowHandle);
            if (row == null) return;
            decimal reserved = row["CurrentReservedQty"] == DBNull.Value ? 0m : Convert.ToDecimal(row["CurrentReservedQty"]);
            bool counted = row["CountedQty"] != DBNull.Value;
            if (row["DriftQty"] != DBNull.Value && Convert.ToDecimal(row["DriftQty"]) != 0m)
                e.Appearance.BackColor = Color.FromArgb(255, 235, 156);           // tồn MES đã đổi sau snapshot → cần đồng bộ & đếm lại
            else if (counted && Convert.ToDecimal(row["CountedQty"]) < reserved)
                e.Appearance.BackColor = Color.FromArgb(255, 199, 206);           // đếm thấp hơn lượng reserve
            else if (counted && row["VarianceQty"] != DBNull.Value && Convert.ToDecimal(row["VarianceQty"]) != 0m)
                e.Appearance.BackColor = Color.FromArgb(252, 228, 214);           // có chênh lệch
            else if (row["IsUnexpected"] != DBNull.Value && Convert.ToBoolean(row["IsUnexpected"]))
                e.Appearance.BackColor = Color.FromArgb(221, 235, 247);           // dòng ngoài snapshot
            else return;
            e.Appearance.ForeColor = Color.Black;
            e.HighPriority = true;
        }

        private void SetStatus(string message) { _status.Text = message ?? string.Empty; }
    }
}