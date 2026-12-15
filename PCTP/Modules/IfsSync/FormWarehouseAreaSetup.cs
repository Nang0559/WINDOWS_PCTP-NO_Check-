using System;
using System.Data;
using System.Drawing;
using System.Linq;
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
    /// Khu vực (Area) của một Site: SITE → AREA → WAREHOUSE → RACK → SLOT. Mỗi Site có đủ ba khu vực cố định
    /// PART (Kho linh kiện) / WIP (Kho sản xuất) / FG (Kho thành phẩm) (dbo.FVN_Area, migration 127); màn này cho thấy mỗi khu vực
    /// đang có những Kho / Rack nào và gán từng Kho vào đúng một khu vực. Bản đồ kho chỉ hiện Rack của Kho ĐÃ gán khu vực,
    /// nên Kho chưa gán là nguyên nhân thường gặp khi Rack mới đăng ký không thấy trên bản đồ.
    /// Quyền WAREHOUSE.WAREHOUSE_IFS_MAP (VIEW xem, EDIT gán, theo Site) - cùng quyền với "Map Kho PCTP ↔ Kho IFS".
    /// </summary>
    public sealed class FormWarehouseAreaSetup : XtraForm
    {
        private readonly string _site;
        private readonly IIfsMapCenterRepository _repository;
        private readonly GridControl _areaGrid = new GridControl { Dock = DockStyle.Top, Height = 130 };
        private readonly GridView _areaView;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26 };
        private readonly LookUpEdit _areaToAssign = new LookUpEdit();

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(IfsMapCenterRepository.WarehouseMapFunctionCode, "EDIT"); }
        }

        public FormWarehouseAreaSetup(string siteCode) : this(siteCode, new IfsMapCenterRepository()) { }

        public FormWarehouseAreaSetup(string siteCode, IIfsMapCenterRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(IfsMapCenterRepository.WarehouseMapFunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _areaView = FvnGridLocalizer.Attach(new GridView(_areaGrid));
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Khu vực (Area) PART / WIP / FG - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 640);
            BuildUi();
            Load += (s, e) => Reload();
        }

        private static void Setup(GridControl grid, GridView view)
        {
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ColumnAutoWidth = true;
            view.OptionsView.ShowGroupPanel = false;
        }

        private void BuildUi()
        {
            Setup(_areaGrid, _areaView);
            Setup(_grid, _view);
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                var row = _view.GetDataRow(e.RowHandle);
                if (row != null && Cell(row, "AreaCode").Length == 0) e.Appearance.BackColor = Color.FromArgb(255, 244, 214);   // chưa gán khu vực
            };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0) };
            var reload = new SimpleButton { Text = "TẢI LẠI", Width = 90, Height = 30 };
            reload.Click += (s, e) => Reload();
            var assign = new SimpleButton { Text = "Gán Kho đã chọn vào khu vực →", Width = 220, Height = 30 };
            assign.Click += (s, e) => AssignSelected();

            var areaList = new DataTable();
            areaList.Columns.Add("AreaCode", typeof(string));
            areaList.Columns.Add("AreaName", typeof(string));
            foreach (string code in new[] { WarehouseAreaCodes.Part, WarehouseAreaCodes.Wip, WarehouseAreaCodes.Fg })
                areaList.Rows.Add(code, code + " - " + WarehouseAreaCodes.DefaultName(code));
            _areaToAssign.Properties.DataSource = areaList;
            _areaToAssign.Properties.ValueMember = "AreaCode";
            _areaToAssign.Properties.DisplayMember = "AreaName";
            _areaToAssign.Properties.NullText = "Chọn khu vực";
            _areaToAssign.Properties.ShowHeader = false;
            _areaToAssign.Properties.Columns.Add(new LookUpColumnInfo("AreaName", "Khu vực"));
            _areaToAssign.Width = 210;
            _areaToAssign.EditValue = WarehouseAreaCodes.Fg;

            string tip = CanEdit ? null : "Bạn chỉ có quyền xem; cần " + IfsMapCenterRepository.WarehouseMapFunctionCode + " / EDIT.";
            assign.Enabled = CanEdit; _areaToAssign.Enabled = CanEdit;
            if (tip != null) assign.ToolTip = tip;
            bar.Controls.Add(reload); bar.Controls.Add(assign); bar.Controls.Add(_areaToAssign);

            Controls.Add(_grid);
            Controls.Add(_areaGrid);
            Controls.Add(bar);
            Controls.Add(_status);
        }

        private static string Cell(DataRow row, string column)
        {
            return row != null && row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private void SetStatus(string text, bool error)
        {
            _status.Text = text;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }

        private void Reload()
        {
            try
            {
                DataTable map = _repository.GetWarehouseMap(_site);
                // Kho ảo A0 (nhập loạt) thuộc hệ thống, không gán khu vực ở đây.
                var warehouses = new DataTable();
                warehouses.Columns.Add("WarehouseId", typeof(int));
                warehouses.Columns.Add("WarehouseName", typeof(string));
                warehouses.Columns.Add("AreaCode", typeof(string));
                warehouses.Columns.Add("AreaName", typeof(string));
                warehouses.Columns.Add("IfsWarehouseCode", typeof(string));
                warehouses.Columns.Add("RackCount", typeof(int));
                warehouses.Columns.Add("SlotCount", typeof(int));
                warehouses.Columns.Add("AreaStatus", typeof(string));
                foreach (DataRow r in map.Rows)
                {
                    if (r.IsNull("WarehouseId")) continue;   // Kho IFS chưa có Kho PCTP
                    string name = Cell(r, "WarehouseName");
                    if (BulkImportConfig.IsBulkWarehouse(name)) continue;
                    string area = Cell(r, "AreaCode");
                    warehouses.Rows.Add(Convert.ToInt32(r["WarehouseId"]), name, area, Cell(r, "AreaName"), Cell(r, "IfsWarehouseCode"),
                        r.IsNull("RackCount") ? 0 : Convert.ToInt32(r["RackCount"]), r.IsNull("SlotCount") ? 0 : Convert.ToInt32(r["SlotCount"]),
                        area.Length == 0 ? "CHƯA GÁN KHU VỰC (Rack không hiện trên bản đồ)" : "Đã gán");
                }
                _grid.DataSource = warehouses;

                var areas = new DataTable();
                areas.Columns.Add("AreaCode", typeof(string));
                areas.Columns.Add("AreaName", typeof(string));
                areas.Columns.Add("WarehouseCount", typeof(int));
                areas.Columns.Add("RackCount", typeof(int));
                foreach (string code in new[] { WarehouseAreaCodes.Part, WarehouseAreaCodes.Wip, WarehouseAreaCodes.Fg })
                {
                    var inArea = warehouses.Rows.Cast<DataRow>().Where(w => string.Equals(Cell(w, "AreaCode"), code, StringComparison.OrdinalIgnoreCase)).ToList();
                    areas.Rows.Add(code, WarehouseAreaCodes.DefaultName(code), inArea.Count, inArea.Sum(w => Convert.ToInt32(w["RackCount"])));
                }
                int unassigned = warehouses.Rows.Cast<DataRow>().Count(w => Cell(w, "AreaCode").Length == 0);
                areas.Rows.Add(WarehouseAreaCodes.Unassigned, "Chưa gán khu vực", unassigned,
                    warehouses.Rows.Cast<DataRow>().Where(w => Cell(w, "AreaCode").Length == 0).Sum(w => Convert.ToInt32(w["RackCount"])));
                _areaGrid.DataSource = areas;

                Caption(_areaView, "AreaCode", "Mã"); Caption(_areaView, "AreaName", "Khu vực");
                Caption(_areaView, "WarehouseCount", "Số Kho"); Caption(_areaView, "RackCount", "Số Rack");
                Caption(_view, "WarehouseName", "Kho PCTP"); Caption(_view, "AreaCode", "Mã khu vực"); Caption(_view, "AreaName", "Khu vực");
                Caption(_view, "IfsWarehouseCode", "Kho IFS"); Caption(_view, "RackCount", "Số Rack"); Caption(_view, "SlotCount", "Số Slot");
                Caption(_view, "AreaStatus", "Trạng thái");
                if (_view.Columns["WarehouseId"] != null) _view.Columns["WarehouseId"].Visible = false;

                SetStatus(unassigned == 0
                    ? "Mọi Kho của Site " + _site + " đã gán khu vực."
                    : unassigned + " Kho chưa gán khu vực: chọn Kho, chọn khu vực rồi bấm \"Gán Kho đã chọn\".", unassigned > 0);
            }
            catch (Exception ex)
            {
                SetStatus("Không tải được khu vực: " + ex.GetBaseException().Message, true);
            }
        }

        private static void Caption(GridView view, string field, string text)
        {
            if (view.Columns[field] != null) view.Columns[field].Caption = text;
        }

        private void AssignSelected()
        {
            if (!CanEdit) return;
            DataRow row = _view.FocusedRowHandle < 0 ? null : _view.GetDataRow(_view.FocusedRowHandle);
            if (row == null) { SetStatus("Chọn một Kho trong danh sách.", true); return; }
            string area = Convert.ToString(_areaToAssign.EditValue);
            if (string.IsNullOrWhiteSpace(area)) { SetStatus("Chọn khu vực PART / WIP / FG.", true); return; }
            string name = Cell(row, "WarehouseName");
            string current = Cell(row, "AreaCode");
            if (string.Equals(current, area, StringComparison.OrdinalIgnoreCase)) { SetStatus("Kho " + name + " đã thuộc khu vực " + area + ".", false); return; }
            string question = current.Length == 0
                ? "Gán Kho " + name + " vào khu vực " + area + "?"
                : "Kho " + name + " đang thuộc khu vực " + current + ". Chuyển sang " + area + "?\nRack và Slot của Kho sẽ hiện ở bản đồ khu vực mới.";
            if (XtraMessageBox.Show(this, question, "Gán khu vực", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _repository.SetWarehouseArea(_site, Convert.ToInt32(row["WarehouseId"]), area);
                Reload();
                SetStatus("Đã gán Kho " + name + " vào khu vực " + area + ".", false);
            }
            catch (Exception ex)
            {
                SetStatus(ex.GetBaseException().Message, true);
            }
        }
    }
}
