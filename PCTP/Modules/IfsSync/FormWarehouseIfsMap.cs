using System;
using System.Data;
using System.Drawing;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.Models;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Map Kho PCTP (dbo.FVN_Warehouse) ↔ Kho IFS (MES.FVN_IfsWarehouse) + Location IFS của một Site, cùng kiểu với Site / Work Center / Chuyền:
    /// IFS là nguồn danh mục (chỉ có Kho + Location, KHÔNG có Rack / Slot), Kho PCTP là danh mục vận hành và là nơi duy nhất định nghĩa thêm Rack / Slot.
    /// Mỗi Kho chọn MỘT Location thuộc đúng Kho IFS đã map; mọi Slot của Kho kế thừa Location đó (migration 086), Slot chỉ gán vùng PART / WIP.
    /// Có thể map Kho sẵn có, hoặc tạo Kho PCTP từ Kho IFS (xem trước rồi mới tạo). Quyền WAREHOUSE.WAREHOUSE_IFS_MAP (VIEW xem, EDIT, theo Site).
    /// </summary>
    public sealed class FormWarehouseIfsMap : XtraForm
    {
        private readonly string _site;
        private readonly IIfsMapCenterRepository _repository;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26 };
        private readonly LookUpEdit _areaToAssign = new LookUpEdit();

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(IfsMapCenterRepository.WarehouseMapFunctionCode, "EDIT"); }
        }

        public FormWarehouseIfsMap(string siteCode) : this(siteCode, new IfsMapCenterRepository()) { }

        public FormWarehouseIfsMap(string siteCode, IIfsMapCenterRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(IfsMapCenterRepository.WarehouseMapFunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Map Kho PCTP ↔ Kho IFS + Location IFS - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1280, 620);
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
                var row = _view.GetDataRow(e.RowHandle);
                string state = row == null ? string.Empty : Convert.ToString(row["MapStatus"]);
                if (state == "NO_IFS_MAP" || state == "IFS_INACTIVE") e.Appearance.BackColor = Color.FromArgb(255, 244, 214);
                else if (state == "IFS_ONLY") e.Appearance.BackColor = Color.FromArgb(232, 240, 255);
            };
            _view.DoubleClick += (s, e) => MapSelected();

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0) };
            bar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            var map = Button("Map Kho ↔ Kho IFS…", 170, (s, e) => MapSelected());
            var location = Button("Chọn Location IFS…", 160, (s, e) => PickLocationForSelected());
            var sync = Button("Đồng bộ lại Slot", 140, (s, e) => SyncSlots());
            var unmap = Button("Gỡ map", 90, (s, e) => UnmapSelected());
            var create = Button("Tạo Kho từ Kho IFS…", 170, (s, e) => CreateFromIfs());
            var declare = Button("Khai báo Kho mới…", 150, (s, e) => DeclareWarehouse());
            var assignArea = Button("Gán khu vực", 110, (s, e) => SetAreaForSelected());
            var areaList = new DataTable();
            areaList.Columns.Add("AreaCode", typeof(string));
            areaList.Columns.Add("AreaName", typeof(string));
            areaList.Rows.Add("PART", "PART - Kho linh kiện");
            areaList.Rows.Add("WIP", "WIP - Kho sản xuất");
            areaList.Rows.Add("FG", "FG - Kho thành phẩm");
            _areaToAssign.Properties.DataSource = areaList;
            _areaToAssign.Properties.ValueMember = "AreaCode";
            _areaToAssign.Properties.DisplayMember = "AreaName";
            _areaToAssign.Properties.NullText = "Chọn Area";
            _areaToAssign.Properties.ShowHeader = false;
            _areaToAssign.Properties.Columns.Add(new LookUpColumnInfo("AreaName", "Khu vực"));
            _areaToAssign.Width = 150;
            _areaToAssign.Height = 30;
            _areaToAssign.EditValue = "FG";
            string tip = CanEdit ? null : "Bạn chỉ có quyền xem; cần " + IfsMapCenterRepository.WarehouseMapFunctionCode + " / EDIT.";
            foreach (SimpleButton b in new[] { declare, map, location, unmap, create, sync, assignArea })
            {
                b.Enabled = CanEdit;
                if (tip != null) b.ToolTip = tip;
                bar.Controls.Add(b);
            }
            _areaToAssign.Enabled = CanEdit;
            bar.Controls.Add(_areaToAssign);
            map.ToolTip = map.ToolTip ?? "Chọn một Kho PCTP rồi chọn Kho IFS tương ứng.";
            declare.ToolTip = declare.ToolTip ?? "Khai báo một Kho PCTP mới của Site, gắn ngay Kho IFS + Location IFS (không tạo Kho chỉ có tên).";
            create.ToolTip = create.ToolTip ?? "Tạo Kho PCTP cho Kho IFS chưa có Kho (xem trước danh sách trước khi tạo).";
            location.ToolTip = location.ToolTip ?? "Chọn Location IFS cho Kho đã map Kho IFS. Mọi Slot của Kho dùng Location này (IFS không có Rack / Slot).";
            sync.ToolTip = sync.ToolTip ?? "Ghi lại Location của Kho xuống các Slot (dùng khi Slot / Rack mới được chuyển sang Kho này).";

            Controls.Add(_grid);
            Controls.Add(bar);
            Controls.Add(_status);
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var b = new SimpleButton { Text = text, Width = width, Height = 30 };
            b.Click += click;
            return b;
        }

        private void SetStatus(string text, bool error)
        {
            _status.Text = text;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }

        private static string Cell(DataRow row, string column)
        {
            return row != null && row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private void Reload()
        {
            try
            {
                DataTable table = _repository.GetWarehouseMap(_site);
                table.Columns.Add("StatusText", typeof(string));
                table.Columns.Add("LocationStatusText", typeof(string));
                int mapped = 0;
                foreach (DataRow r in table.Rows)
                {
                    string state = Cell(r, "MapStatus");
                    if (state == "MAPPED") mapped++;
                    r["LocationStatusText"] = Cell(r, "LocationMapStatus") == "OK" ? "Đã chọn Location"
                        : Cell(r, "LocationMapStatus") == "NO_LOCATION" ? "Chưa chọn Location IFS"
                        : Cell(r, "LocationMapStatus") == "SLOT_LEVEL_LEGACY" ? "Đang gán Location riêng từng Slot - chọn Location cho Kho"
                        : Cell(r, "LocationMapStatus") == "LOCATION_INACTIVE" ? "Location đã ngừng trong IFS"
                        : Cell(r, "LocationMapStatus") == "LOCATION_MISMATCH" ? "Location khác Kho IFS"
                        : string.Empty;
                    r["StatusText"] = state == "MAPPED" ? "Đã map"
                        : state == "NO_IFS_MAP" ? "Kho PCTP chưa map IFS"
                        : state == "IFS_ONLY" ? "Kho IFS chưa có Kho PCTP"
                        : "Kho IFS đã ngừng";
                }
                _grid.DataSource = table.DefaultView;
                Caption("WarehouseName", "Kho PCTP"); Caption("AreaCode", "Khu vực"); Caption("AreaName", "Tên khu vực"); Caption("IfsWarehouseCode", "Kho IFS"); Caption("IfsDescription", "Mô tả Kho IFS");
                Caption("RackCount", "Số Rack"); Caption("SlotCount", "Số Slot"); Caption("IfsLocationCount", "Số Location IFS");
                Caption("IfsLocationNo", "Location IFS của Kho"); Caption("IfsLocationDescription", "Mô tả Location");
                Caption("StatusText", "Trạng thái Kho IFS"); Caption("LocationStatusText", "Trạng thái Location");
                foreach (string hidden in new[] { "SiteCode", "WarehouseId", "AreaName", "MapStatus", "LocationMapStatus", "SlotLocationCount" })
                    if (_view.Columns[hidden] != null) _view.Columns[hidden].Visible = false;
                _view.BestFitColumns();
                SetStatus(table.Rows.Count == 0
                    ? "Site " + _site + " chưa có Kho PCTP và chưa đồng bộ Kho IFS. Đồng bộ nhóm WAREHOUSE (và INVENTORY_LOCATION) ở Trung tâm đồng bộ IFS."
                    : table.Rows.Count + " dòng, " + mapped + " Kho đã map. Dòng vàng: Kho PCTP chưa map; dòng xanh: Kho IFS chưa có Kho PCTP. "
                      + "IFS chỉ có Kho + Location; Rack / Slot chỉ có ở MES và dùng Location của Kho.",
                    table.Rows.Count == 0);
            }
            catch (Exception ex) { SetStatus("Không tải được: " + ex.GetBaseException().Message, true); }
        }

        private void Caption(string field, string caption)
        {
            if (_view.Columns[field] != null) _view.Columns[field].Caption = caption;
        }

        private DataRow Current()
        {
            return _view.FocusedRowHandle < 0 ? null : _view.GetDataRow(_view.FocusedRowHandle);
        }

        private void MapSelected()
        {
            if (!CanEdit) return;
            DataRow row = Current();
            if (row == null) return;
            string state = Cell(row, "MapStatus");
            if (state == "IFS_ONLY") { CreateFromIfs(Cell(row, "IfsWarehouseCode")); return; }
            int warehouseId = Convert.ToInt32(row["WarehouseId"]);
            string ifsCode = PickIfsWarehouse(Cell(row, "WarehouseName"), Cell(row, "IfsWarehouseCode"));
            if (ifsCode == null) return;
            if (Cell(row, "IfsLocationNo").Length > 0 && !string.Equals(ifsCode, Cell(row, "IfsWarehouseCode"), StringComparison.OrdinalIgnoreCase)
                && XtraMessageBox.Show(this, "Kho đang dùng Location IFS " + Cell(row, "IfsLocationNo") + " của Kho IFS " + Cell(row, "IfsWarehouseCode")
                    + ".\r\nĐổi sang Kho IFS " + ifsCode + " sẽ bỏ Location này và các Slot của Kho tạm thời chưa sẵn sàng cho đến khi chọn Location mới. Tiếp tục?",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
            try
            {
                _repository.MapWarehouse(_site, warehouseId, ifsCode);
                Reload();
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void UnmapSelected()
        {
            if (!CanEdit) return;
            DataRow row = Current();
            if (row == null || Cell(row, "WarehouseId").Length == 0 || Cell(row, "IfsWarehouseCode").Length == 0) return;
            if (XtraMessageBox.Show(this, "Gỡ map Kho \"" + Cell(row, "WarehouseName") + "\" khỏi Kho IFS " + Cell(row, "IfsWarehouseCode") + "?"
                    + (Cell(row, "IfsLocationNo").Length > 0 ? "\r\nLocation IFS " + Cell(row, "IfsLocationNo") + " của Kho cũng bị bỏ; các Slot của Kho chưa sẵn sàng cho đến khi map lại." : string.Empty),
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _repository.MapWarehouse(_site, Convert.ToInt32(row["WarehouseId"]), null);
                Reload();
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void PickLocationForSelected()
        {
            if (!CanEdit) return;
            DataRow row = Current();
            if (row == null || Cell(row, "WarehouseId").Length == 0) { SetStatus("Chọn một Kho PCTP (dòng không phải Kho IFS chưa có Kho).", true); return; }
            string ifsCode = Cell(row, "IfsWarehouseCode");
            if (ifsCode.Length == 0) { SetStatus("Kho \"" + Cell(row, "WarehouseName") + "\" chưa map Kho IFS. Map Kho ↔ Kho IFS trước, rồi chọn Location.", true); return; }
            try
            {
                string pick = PickIfsLocation(Cell(row, "WarehouseName"), ifsCode, Cell(row, "IfsLocationNo"));
                if (pick == null) return;
                _repository.SetWarehouseLocation(_site, Convert.ToInt32(row["WarehouseId"]), pick);
                Reload();
                SetStatus("Đã chọn Location " + pick + " cho Kho \"" + Cell(row, "WarehouseName") + "\"; mọi Slot của Kho dùng Location này.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void SyncSlots()
        {
            if (!CanEdit) return;
            try
            {
                DataRow row = Current();
                int? warehouseId = row != null && Cell(row, "WarehouseId").Length > 0 && Cell(row, "IfsLocationNo").Length > 0
                    ? Convert.ToInt32(row["WarehouseId"]) : (int?)null;
                int slots = _repository.SyncSlotLocations(_site, warehouseId);
                Reload();
                SetStatus("Đã đồng bộ Location của " + (warehouseId.HasValue ? "Kho \"" + Cell(row, "WarehouseName") + "\"" : "mọi Kho đã có Location")
                    + " xuống " + slots + " Slot.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private string PickIfsLocation(string warehouseName, string ifsWarehouseCode, string current)
        {
            DataTable list = _repository.GetIfsLocations(_site, ifsWarehouseCode);
            if (list.Rows.Count == 0)
            {
                SetStatus("Kho IFS " + ifsWarehouseCode + " chưa có Location nào. Đồng bộ nhóm INVENTORY_LOCATION từ IFS trước.", true);
                return null;
            }
            list.Columns.Add("Display", typeof(string));
            foreach (DataRow r in list.Rows)
                r["Display"] = Cell(r, "LocationNo") + (Cell(r, "Description").Length > 0 ? " - " + Cell(r, "Description") : string.Empty);
            using (var dialog = new XtraForm())
            {
                dialog.Text = "Chọn Location IFS";
                dialog.StartPosition = FormStartPosition.CenterParent;
                dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
                dialog.MaximizeBox = false;
                dialog.MinimizeBox = false;
                dialog.ClientSize = new Size(500, 170);
                var label = new LabelControl
                {
                    Text = "Location của Kho IFS " + ifsWarehouseCode + " dùng cho Kho PCTP \"" + warehouseName + "\" (mọi Slot của Kho kế thừa):",
                    Left = 14, Top = 14, AutoSizeMode = LabelAutoSizeMode.None, Width = 472, Height = 32
                };
                var combo = new LookUpEdit { Left = 14, Top = 56, Width = 472 };
                combo.Properties.DataSource = list;
                combo.Properties.ValueMember = "LocationNo";
                combo.Properties.DisplayMember = "Display";
                combo.Properties.Columns.Add(new LookUpColumnInfo("Display", "Location IFS"));
                combo.Properties.ShowHeader = false;
                combo.Properties.NullText = "";
                combo.Properties.SearchMode = SearchMode.AutoComplete;
                if (current.Length > 0) combo.EditValue = current;
                var ok = new SimpleButton { Text = "CHỌN", Left = 298, Top = 122, Width = 90, Height = 30, DialogResult = DialogResult.OK };
                var cancel = new SimpleButton { Text = "HỦY", Left = 394, Top = 122, Width = 90, Height = 30, DialogResult = DialogResult.Cancel };
                dialog.Controls.AddRange(new Control[] { label, combo, ok, cancel });
                dialog.AcceptButton = ok;
                dialog.CancelButton = cancel;
                if (dialog.ShowDialog(this) != DialogResult.OK || combo.EditValue == null) return null;
                return Convert.ToString(combo.EditValue);
            }
        }

        private void SetAreaForSelected()
        {
            if (!CanEdit) return;
            DataRow row = Current();
            if (row == null || Cell(row, "WarehouseId").Length == 0)
            {
                SetStatus("Chọn một Kho PCTP để gán khu vực.", true);
                return;
            }
            string warehouseName = Cell(row, "WarehouseName");
            if (BulkImportConfig.IsBulkWarehouse(warehouseName))
            {
                SetStatus("A0 là kho ảo hệ thống; không đổi AreaCode.", true);
                return;
            }
            string area = Convert.ToString(_areaToAssign.EditValue);
            if (string.IsNullOrWhiteSpace(area)) { SetStatus("Chọn AreaCode PART / WIP / FG.", true); return; }
            try
            {
                _repository.SetWarehouseArea(_site, Convert.ToInt32(row["WarehouseId"]), area);
                Reload();
                SetStatus("Đã gán Kho " + warehouseName + " vào khu vực " + area + ".", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void DeclareWarehouse()
        {
            if (!CanEdit) return;
            try
            {
                using (var form = new FormWarehouseCreate(_site, _repository))
                {
                    if (form.ShowDialog(this) != DialogResult.OK) return;
                    Reload();
                    SetStatus("Đã khai báo Kho \"" + form.CreatedWarehouseName + "\" cho Site " + _site + ". Khai báo Rack / Slot ở màn Đăng ký Rack.", false);
                }
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void CreateFromIfs(string onlyIfsCode = null)
        {
            if (!CanEdit) return;
            try
            {
                DataTable preview = _repository.CreateWarehousesFromIfs(_site, onlyIfsCode, true);
                if (preview.Rows.Count == 0)
                {
                    SetStatus("Không có Kho IFS nào cần tạo Kho PCTP.", false);
                    return;
                }
                var sb = new StringBuilder();
                sb.AppendLine("Sẽ tạo " + preview.Rows.Count + " Kho PCTP cho Site " + _site + ":");
                foreach (DataRow r in preview.Rows)
                    sb.AppendLine("  " + Cell(r, "IfsWarehouseCode") + "  →  " + Cell(r, "NewWarehouseName"));
                sb.AppendLine().AppendLine("Rack / Slot không bị thay đổi. Tiếp tục?");
                if (XtraMessageBox.Show(this, sb.ToString(), Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                DataTable created = _repository.CreateWarehousesFromIfs(_site, onlyIfsCode, false);
                Reload();
                SetStatus("Đã tạo " + created.Rows.Count + " Kho PCTP từ Kho IFS.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private string PickIfsWarehouse(string warehouseName, string current)
        {
            DataTable list = _repository.GetIfsWarehouses(_site);
            if (list.Rows.Count == 0)
            {
                SetStatus("Site " + _site + " chưa có Kho IFS. Đồng bộ nhóm WAREHOUSE từ IFS trước.", true);
                return null;
            }
            list.Columns.Add("Display", typeof(string));
            foreach (DataRow r in list.Rows)
                r["Display"] = Cell(r, "WarehouseCode") + (Cell(r, "Description").Length > 0 ? " - " + Cell(r, "Description") : string.Empty);
            using (var dialog = new XtraForm())
            {
                dialog.Text = "Chọn Kho IFS";
                dialog.StartPosition = FormStartPosition.CenterParent;
                dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
                dialog.MaximizeBox = false;
                dialog.MinimizeBox = false;
                dialog.ClientSize = new Size(440, 140);
                var label = new LabelControl { Text = "Kho IFS tương ứng với Kho PCTP \"" + warehouseName + "\":", Left = 14, Top = 14 };
                var combo = new LookUpEdit { Left = 14, Top = 42, Width = 410 };
                combo.Properties.DataSource = list;
                combo.Properties.ValueMember = "WarehouseCode";
                combo.Properties.DisplayMember = "Display";
                combo.Properties.Columns.Add(new LookUpColumnInfo("Display", "Kho IFS"));
                combo.Properties.ShowHeader = false;
                combo.Properties.NullText = "";
                if (current.Length > 0) combo.EditValue = current;
                var ok = new SimpleButton { Text = "MAP", Left = 238, Top = 92, Width = 90, Height = 30, DialogResult = DialogResult.OK };
                var cancel = new SimpleButton { Text = "HỦY", Left = 334, Top = 92, Width = 90, Height = 30, DialogResult = DialogResult.Cancel };
                dialog.Controls.AddRange(new Control[] { label, combo, ok, cancel });
                dialog.AcceptButton = ok;
                dialog.CancelButton = cancel;
                if (dialog.ShowDialog(this) != DialogResult.OK || combo.EditValue == null) return null;
                return Convert.ToString(combo.EditValue);
            }
        }
    }
}
