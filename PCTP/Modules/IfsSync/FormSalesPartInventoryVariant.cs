using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Manage MES-approved additional factory Inventory Parts for a Sales Part.
    /// The IFS default is displayed but cannot be duplicated or changed here.
    /// Permission: MES.IFS_MAP_CENTER (VIEW / EDIT by Site).
    /// </summary>
    public sealed class FormSalesPartInventoryVariant : XtraForm
    {
        private readonly string _site;
        private readonly SalesPartInventoryVariantRepository _repository;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LookUpEdit _catalog = new LookUpEdit { Width = 190 };
        private readonly LookUpEdit _factoryPart = new LookUpEdit { Width = 210 };
        private readonly TextEdit _reason = new TextEdit { Width = 300 };
        private readonly CheckEdit _active = new CheckEdit { Text = "Đang cho phép giao", Checked = true, Width = 150 };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(IfsMapCenterRepository.HubFunctionCode, "EDIT"); }
        }

        public FormSalesPartInventoryVariant(string siteCode)
            : this(siteCode, new SalesPartInventoryVariantRepository()) { }

        public FormSalesPartInventoryVariant(string siteCode, SalesPartInventoryVariantRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(IfsMapCenterRepository.HubFunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Biến thể Inventory Part theo Sales Part - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1240, 650);
            BuildUi();
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.RowCellStyle += (s, e) =>
            {
                DataRow row = _view.GetDataRow(e.RowHandle);
                if (row == null) return;
                string source = Cell(row, "MappingSource");
                if (source == "IFS_DEFAULT") e.Appearance.BackColor = Color.FromArgb(232, 240, 255);
                else if (Cell(row, "IsActive") != "True" || Cell(row, "IsAvailable") != "True")
                    e.Appearance.BackColor = Color.FromArgb(255, 244, 214);
                // Mã đang cho phép giao nhưng chưa có ItemId5 (Bravo B20Item.Id) thì chưa tạo / đọc được LOT 20 ký tự.
                if (Cell(row, "ItemIdStatus") == "MISSING_ITEM_ID" && (e.Column.FieldName == "ItemId5" || e.Column.FieldName == "ItemIdStatus"))
                    e.Appearance.BackColor = Color.FromArgb(255, 222, 220);
            };
            _view.DoubleClick += (s, e) => LoadSelectedVariant();

            ConfigureLookups();
            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6, 6, 6, 0) };
            toolbar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            var save = Button("LƯU THEO TRẠNG THÁI", 150, (s, e) => SaveVariant(_active.Checked));
            var disable = Button("NGƯNG BIẾN THỂ", 145, (s, e) => DeactivateSelectedVariant());
            toolbar.Controls.Add(Button("ITEM ID LOT…", 120, (s, e) => OpenItemIdForSelected()));
            toolbar.Controls.Add(Button("XEM 3 MÃ", 90, (s, e) => OpenThreeLayer()));
            toolbar.Controls.Add(Button("XUẤT EXCEL", 100, (s, e) => ExportExcel()));
            foreach (SimpleButton button in new[] { save, disable })
            {
                button.Enabled = CanEdit;
                button.ToolTip = CanEdit ? "Ghi cấu hình MES; IFS sync không ghi đè." : "Cần quyền MES.IFS_MAP_CENTER / EDIT theo Site.";
                toolbar.Controls.Add(button);
            }

            var editor = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 82, Padding = new Padding(8, 5, 8, 0), WrapContents = true };
            editor.Controls.Add(Label("CatalogNo (Sales Part)"));
            editor.Controls.Add(_catalog);
            editor.Controls.Add(Label("InventoryPartNo (nhà máy)"));
            editor.Controls.Add(_factoryPart);
            editor.Controls.Add(Label("Lý do"));
            editor.Controls.Add(_reason);
            editor.Controls.Add(_active);
            _catalog.Enabled = CanEdit;
            _factoryPart.Enabled = CanEdit;
            _reason.Enabled = CanEdit;
            _active.Enabled = CanEdit;

            Controls.Add(_grid);
            Controls.Add(editor);
            Controls.Add(toolbar);
            Controls.Add(_status);
        }

        private void ConfigureLookups()
        {
            DataTable sales = _repository.GetSalesParts(_site);
            _catalog.Properties.DataSource = sales;
            _catalog.Properties.ValueMember = "CatalogNo";
            _catalog.Properties.DisplayMember = "CatalogNo";
            _catalog.Properties.Columns.Add(new LookUpColumnInfo("CatalogNo", "CatalogNo", 120));
            _catalog.Properties.Columns.Add(new LookUpColumnInfo("DefaultFactoryPartNo", "IFS mặc định", 160));
            _catalog.Properties.Columns.Add(new LookUpColumnInfo("CustomerPairs", "Mã khách", 260));
            _catalog.Properties.NullText = "";
            _catalog.Properties.SearchMode = SearchMode.AutoComplete;
            _catalog.Properties.TextEditStyle = TextEditStyles.Standard;

            DataTable parts = _repository.GetInventoryParts(_site);
            _factoryPart.Properties.DataSource = parts;
            _factoryPart.Properties.ValueMember = "PartNo";
            _factoryPart.Properties.DisplayMember = "PartNo";
            _factoryPart.Properties.Columns.Add(new LookUpColumnInfo("PartNo", "Inventory PartNo", 180));
            _factoryPart.Properties.NullText = "";
            _factoryPart.Properties.SearchMode = SearchMode.AutoComplete;
            _factoryPart.Properties.TextEditStyle = TextEditStyles.Standard;
        }

        private static LabelControl Label(string text)
        {
            return new LabelControl { Text = text, Padding = new Padding(0, 8, 0, 0), AutoSizeMode = LabelAutoSizeMode.Default };
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var button = new SimpleButton { Text = text, Width = width, Height = 30 };
            button.Click += click;
            return button;
        }

        private static string Cell(DataRow row, string column)
        {
            return row != null && row.Table.Columns.Contains(column) && !row.IsNull(column)
                ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private DataRow Current()
        {
            return _view.FocusedRowHandle < 0 ? null : _view.GetDataRow(_view.FocusedRowHandle);
        }

        private void LoadSelectedVariant()
        {
            DataRow row = Current();
            if (row == null || Cell(row, "MappingSource") != "MES_VARIANT") return;
            _catalog.EditValue = Cell(row, "CatalogNo");
            _factoryPart.EditValue = Cell(row, "FactoryPartNo");
            _reason.Text = Cell(row, "Reason");
            _active.Checked = string.Equals(Cell(row, "IsActive"), "True", StringComparison.OrdinalIgnoreCase);
            SetStatus("Đã nạp biến thể " + Cell(row, "CatalogNo") + " / " + Cell(row, "FactoryPartNo") + " vào vùng sửa.", false);
        }

        /// <summary>Mở màn Item ID LOT (Bravo B20Item.Id) lọc theo mã nhà máy của dòng đang chọn; đóng màn đó thì số liệu làm mới.</summary>
        private void OpenItemIdForSelected()
        {
            DataRow row = Current();
            string part = Cell(row, "FactoryPartNo");
            try
            {
                using (var form = new FormProductionLotItemId(_site, part.Length == 0 ? null : part))
                    form.ShowDialog(this);
                Reload();
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        /// <summary>Xuất đúng những gì đang hiển thị (đã lọc / sắp xếp) ra Excel; cột hiển thị theo caption tiếng Việt.</summary>
        private void ExportExcel()
        {
            if (_view.RowCount == 0) { SetStatus("Không có dữ liệu để xuất.", true); return; }
            try
            {
                string file = ExcelExportHelper.AskPath(this, "BienThe_InventoryPart_" + _site);
                if (file == null) return;
                _view.ExportToXlsx(file);
                SetStatus("Đã xuất " + _view.RowCount + " dòng: " + file, false);
            }
            catch (Exception ex) { SetStatus("Xuất Excel lỗi: " + ex.GetBaseException().Message, true); }
        }

        private void OpenThreeLayer()
        {
            try
            {
                using (var form = new FormPartCodeThreeLayer(_site, _repository))
                    form.ShowDialog(this);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void DeactivateSelectedVariant()
        {
            if (!CanEdit) return;
            DataRow row = Current();
            if (row == null || Cell(row, "MappingSource") != "MES_VARIANT")
            {
                SetStatus("Chọn một dòng MES_VARIANT trong bảng rồi ngưng.", true);
                return;
            }
            _catalog.EditValue = Cell(row, "CatalogNo");
            _factoryPart.EditValue = Cell(row, "FactoryPartNo");
            _reason.Text = Cell(row, "Reason");
            SaveVariant(false);
        }

        private void SaveVariant(bool active)
        {
            if (!CanEdit) return;
            _active.Checked = active;
            string catalogNo = Convert.ToString(_catalog.EditValue ?? string.Empty).Trim();
            string partNo = Convert.ToString(_factoryPart.EditValue ?? string.Empty).Trim();
            string reason = (_reason.Text ?? string.Empty).Trim();
            if (catalogNo.Length == 0 || partNo.Length == 0)
            {
                SetStatus("Chọn CatalogNo và InventoryPartNo.", true);
                return;
            }
            if (active && reason.Length == 0)
            {
                SetStatus("Cần ghi lý do khai báo biến thể trước khi kích hoạt.", true);
                return;
            }
            try
            {
                _repository.SaveVariant(_site, catalogNo, partNo, active, reason);
                Reload();
                SetStatus(active ? "Đã lưu / kích hoạt biến thể MES." : "Đã ngưng biến thể MES; lịch sử cấu hình được giữ lại.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Reload()
        {
            try
            {
                DataTable table = _repository.GetVariants(_site);
                _grid.DataSource = table.DefaultView;
                foreach (string pair in new[]
                {
                    "CatalogNo|CatalogNo (Sales Part)",
                    "CustomerPairs|Mã khách (CustomerNo: CustomerPartNo)",
                    "FactoryPartNo|Inventory PartNo (nhà máy)",
                    "ItemId5|Item ID LOT (Bravo)",
                    "ItemIdStatus|Trạng thái Item ID",
                    "MappingSource|Nguồn",
                    "IsAvailable|IFS còn hiệu lực",
                    "IsActive|Cho phép giao",
                    "Reason|Lý do",
                    "CreatedBy|Người tạo",
                    "ModifiedBy|Người sửa",
                    "UpdatedAtUtc|Cập nhật"
                })
                {
                    string[] parts = pair.Split('|');
                    if (_view.Columns[parts[0]] != null) _view.Columns[parts[0]].Caption = parts[1];
                }
                if (_view.Columns["SiteCode"] != null) _view.Columns["SiteCode"].Visible = false;
                if (_view.Columns["CustomerCount"] != null) _view.Columns["CustomerCount"].Visible = false;
                // Thứ tự cột = ba tầng mã: Sales Part -> Mã khách -> Inventory Part (nhà máy) -> Item ID LOT.
                string[] order = { "CatalogNo", "CustomerPairs", "FactoryPartNo", "ItemId5", "ItemIdStatus" };
                for (int i = 0; i < order.Length; i++)
                    if (_view.Columns[order[i]] != null) _view.Columns[order[i]].VisibleIndex = i;
                _view.BestFitColumns();
                SetStatus("Site " + _site + ": " + table.Rows.Count + " mã mặc định / biến thể. Dòng xanh nhạt là IFS mặc định; dòng vàng cần kiểm tra; ô đỏ nhạt: mã chưa có Item ID LOT. Mã khách lấy từ IFS Sales Part Cross Reference (một mã bán có thể có nhiều khách).", false);
            }
            catch (Exception ex) { SetStatus("Không tải được: " + ex.GetBaseException().Message + " (cần migration 122).", true); }
        }

        private void SetStatus(string message, bool error)
        {
            _status.Text = message;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }
    }
}
