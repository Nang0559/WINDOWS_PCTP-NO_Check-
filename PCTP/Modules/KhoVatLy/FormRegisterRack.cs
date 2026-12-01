using PCTP.Infrastructure.Security;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using PCTP.Modules.IfsSync;
using PCTP.Modules.KhoVatLy.Application.Interfaces;
using PCTP.Shared.Common;
using PCTP.Shared.Models;
using System;
using System.Data;
using System.Windows.Forms;

namespace PCTP.Modules.KhoVatLy
{
    /// <summary>
    /// Đăng ký Rack cho một Warehouse ĐÃ khai báo. Warehouse không còn gõ tay ở đây: Kho được tạo ở màn khai báo hệ thống
    /// (Thiết lập master → Đăng ký Warehouse: gắn Site + Kho IFS + Location IFS), màn này chỉ chọn Kho trong danh sách của Site.
    /// Chọn KHU VỰC (Area: PART / WIP / FG) trước: danh sách Kho lọc theo khu vực. Bản đồ kho chỉ hiện Rack của Kho đã gán khu vực,
    /// nên Kho chưa có khu vực sẽ được gán vào khu vực đã chọn (có xác nhận, cần quyền WAREHOUSE.WAREHOUSE_IFS_MAP / EDIT) trước khi tạo Rack.
    /// </summary>
    public partial class FormRegisterRack : DevExpress.XtraEditors.XtraForm
    {
        private readonly IWarehouseService _warehouseService;
        private readonly string _preferredAreaCode;
        private readonly Action<int, string> _assignArea;
        private readonly LookUpEdit _lookArea = new LookUpEdit();
        private readonly LabelControl _lblArea = new LabelControl();
        private DataTable _warehouses;
        private DataView _warehouseView;

        /// <summary>Khu vực (PART / WIP / FG) đã chọn cho Rack.</summary>
        public string AreaCode
        {
            get { return Convert.ToString(_lookArea.EditValue ?? string.Empty).Trim().ToUpperInvariant(); }
        }

        public int WarehouseId
        {
            get
            {
                object v = lookWarehouse.EditValue;
                return v == null || v == DBNull.Value ? 0 : Convert.ToInt32(v);
            }
        }
        public string WhName
        {
            get
            {
                DataRowView row = lookWarehouse.GetSelectedDataRow() as DataRowView;
                return row == null ? string.Empty : Convert.ToString(row["Name"]);
            }
        }
        public string RackName => txtRackName.Text.Trim();
        public int RowCount => (int)spinRowCount.Value;
        public int ColumnCount => (int)spinColumnCount.Value;
        public int SlotCapacity => (int)spinCapacity.Value;

        public FormRegisterRack(IWarehouseService warehouseService) : this(warehouseService, null, null) { }

        /// <param name="preferredAreaCode">Khu vực đang xem trên bản đồ kho (chọn sẵn); null thì chọn PART.</param>
        /// <param name="assignArea">Gán Kho (WarehouseId) vào khu vực; mặc định IfsMapCenterRepository.SetWarehouseArea của Site hiện tại.</param>
        public FormRegisterRack(IWarehouseService warehouseService, string preferredAreaCode, Action<int, string> assignArea = null)
        {
            _warehouseService = warehouseService
                ?? throw new ArgumentNullException(nameof(warehouseService));
            _preferredAreaCode = WarehouseAreaCodes.Normalize(preferredAreaCode);
            _assignArea = assignArea ?? ((id, area) =>
                new IfsMapCenterRepository().SetWarehouseArea(AppSettingsSiteContext.Default.SiteCode, id, area));

            InitializeComponent();
            BuildAreaSelector();
            Load += FormRegisterRack_Load;
        }

        private void BuildAreaSelector()
        {
            _lblArea.Text = "Khu vực (Area)";
            _lblArea.Location = new System.Drawing.Point(72, 66);
            _lookArea.Location = new System.Drawing.Point(176, 69);
            _lookArea.Size = new System.Drawing.Size(332, 22);
            var areas = new DataTable();
            areas.Columns.Add("AreaCode", typeof(string));
            areas.Columns.Add("AreaName", typeof(string));
            foreach (string code in new[] { WarehouseAreaCodes.Part, WarehouseAreaCodes.Wip, WarehouseAreaCodes.Fg })
                areas.Rows.Add(code, code + " - " + WarehouseAreaCodes.DefaultName(code));
            _lookArea.Properties.DataSource = areas;
            _lookArea.Properties.ValueMember = "AreaCode";
            _lookArea.Properties.DisplayMember = "AreaName";
            _lookArea.Properties.NullText = "Chọn khu vực";
            _lookArea.Properties.ShowHeader = false;
            _lookArea.Properties.Columns.Add(new LookUpColumnInfo("AreaName", "Khu vực"));
            _lookArea.EditValueChanged += lookArea_EditValueChanged;
            Controls.Add(_lblArea);
            Controls.Add(_lookArea);
        }

        /// <summary>Chọn khu vực thì chỉ còn Kho của khu vực đó và Kho chưa gán khu vực (sẽ được gán khi bấm OK).</summary>
        private void ApplyAreaFilter()
        {
            if (_warehouseView == null) return;
            string area = AreaCode;
            _warehouseView.RowFilter = area.Length == 0 ? string.Empty : "AreaCode IS NULL OR AreaCode = '" + area.Replace("'", "''") + "'";
            if (lookWarehouse.GetSelectedDataRow() == null) lookWarehouse.EditValue = null;
        }

        private void lookArea_EditValueChanged(object sender, EventArgs e)
        {
            ApplyAreaFilter();
        }

        private static string RowText(DataRowView row, string column)
        {
            return row == null || row.Row.Table.Columns.IndexOf(column) < 0 || row[column] == DBNull.Value
                ? string.Empty : Convert.ToString(row[column]).Trim();
        }

        private void FormRegisterRack_Load(object sender, EventArgs e)
        {
            try
            {
                _warehouses = _warehouseService.GetWarehouseOptions();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "Thông báo",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                btnOK.Enabled = false;
                return;
            }

            if (!_warehouses.Columns.Contains("AreaCode")) _warehouses.Columns.Add("AreaCode", typeof(string));
            if (!_warehouses.Columns.Contains("AreaName")) _warehouses.Columns.Add("AreaName", typeof(string));
            _warehouses.Columns.Add("AreaText", typeof(string));
            foreach (DataRow w in _warehouses.Rows)
                w["AreaText"] = w.IsNull("AreaCode") ? "(chưa gán khu vực)" : Convert.ToString(w["AreaName"] ?? w["AreaCode"]);
            _warehouseView = new DataView(_warehouses);
            lookWarehouse.Properties.DataSource = _warehouseView;
            lookWarehouse.Properties.ValueMember = "WarehouseId";
            lookWarehouse.Properties.DisplayMember = "Name";
            lookWarehouse.Properties.NullText = "";
            lookWarehouse.Properties.SearchMode = SearchMode.AutoComplete;
            lookWarehouse.Properties.Columns.Clear();
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("Name", "Warehouse"));
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("AreaText", "Khu vực"));
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("IfsWarehouseCode", "Kho IFS"));
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("IfsLocationNo", "Location IFS"));
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("RackCount", "Số Rack"));

            _lookArea.EditValue = _preferredAreaCode == WarehouseAreaCodes.Part || _preferredAreaCode == WarehouseAreaCodes.Wip
                                  || _preferredAreaCode == WarehouseAreaCodes.Fg ? _preferredAreaCode : WarehouseAreaCodes.Part;
            ApplyAreaFilter();

            if (_warehouses == null || _warehouses.Rows.Count == 0)
            {
                lblWarehouseInfo.Appearance.ForeColor = System.Drawing.Color.Firebrick;
                lblWarehouseInfo.Text = "Site này chưa có Warehouse nào. Khai báo Warehouse ở Thiết lập master → Đăng ký Warehouse (gắn Site + Kho IFS), rồi quay lại đăng ký Rack.";
                btnOK.Enabled = false;
            }
            else
            {
                lblWarehouseInfo.Text = "Chọn Warehouse đã khai báo. Chưa có Warehouse cần dùng: khai báo ở Thiết lập master → Đăng ký Warehouse.";
            }
        }

        private void lookWarehouse_EditValueChanged(object sender, EventArgs e)
        {
            DataRowView row = lookWarehouse.GetSelectedDataRow() as DataRowView;
            if (row == null) return;
            string whArea = RowText(row, "AreaCode");
            if (whArea.Length > 0 && !string.Equals(whArea, AreaCode, StringComparison.OrdinalIgnoreCase))
                _lookArea.EditValue = whArea;   // Kho đã thuộc một khu vực: khu vực của Rack là khu vực của Kho
            string ifs = row["IfsWarehouseCode"] == DBNull.Value ? string.Empty : Convert.ToString(row["IfsWarehouseCode"]);
            string loc = row["IfsLocationNo"] == DBNull.Value ? string.Empty : Convert.ToString(row["IfsLocationNo"]);
            if (ifs.Length == 0)
            {
                lblWarehouseInfo.Appearance.ForeColor = System.Drawing.Color.Firebrick;
                lblWarehouseInfo.Text = "Warehouse chưa gắn Kho IFS: map Kho PCTP ↔ Kho IFS ở Thiết lập master → Đăng ký Warehouse trước khi đăng ký Rack.";
            }
            else if (loc.Length == 0)
            {
                lblWarehouseInfo.Appearance.ForeColor = System.Drawing.Color.DarkOrange;
                lblWarehouseInfo.Text = "Kho IFS: " + ifs + ". Chưa chọn Location IFS cho Warehouse; Slot mới sẽ chưa sẵn sàng cho đến khi chọn Location.";
            }
            else
            {
                lblWarehouseInfo.Appearance.ForeColor = System.Drawing.Color.FromArgb(70, 85, 100);
                lblWarehouseInfo.Text = "Kho IFS: " + ifs + "  |  Location IFS: " + loc + ". Slot mới dùng Location này.";
            }
        }

        private void btnOK_Click(object sender, EventArgs e)
        {
            AuthorizationGuard.Demand("WAREHOUSE.STOCK_ADJUST", "ADMIN");
            DataRowView selected = lookWarehouse.GetSelectedDataRow() as DataRowView;
            if (WarehouseId <= 0 || selected == null)
            {
                XtraMessageBox.Show("Vui lòng chọn Warehouse đã khai báo!", "Thông báo",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                lookWarehouse.Focus();
                return;
            }
            if (selected["IfsWarehouseCode"] == DBNull.Value || string.IsNullOrWhiteSpace(Convert.ToString(selected["IfsWarehouseCode"])))
            {
                XtraMessageBox.Show("Warehouse này chưa gắn Kho IFS.\nMap Kho PCTP ↔ Kho IFS ở Thiết lập master → Đăng ký Warehouse trước.",
                    "Thông báo", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            string area = AreaCode;
            if (area.Length == 0)
            {
                XtraMessageBox.Show("Vui lòng chọn khu vực (PART / WIP / FG) cho Rack!", "Thông báo",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                _lookArea.Focus();
                return;
            }
            string warehouseArea = RowText(selected, "AreaCode");
            if (warehouseArea.Length > 0 && !string.Equals(warehouseArea, area, StringComparison.OrdinalIgnoreCase))
            {
                XtraMessageBox.Show("Warehouse này thuộc khu vực " + warehouseArea + ", không phải " + area + ".\nKhu vực của Rack là khu vực của Warehouse; đổi khu vực ở Thiết lập master → Khu vực (Area).",
                    "Thông báo", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (string.IsNullOrWhiteSpace(txtRackName.Text))
            {
                XtraMessageBox.Show("Vui lòng nhập tên Rack!", "Thông báo",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (RowCount <= 0 || ColumnCount <= 0)
            {
                XtraMessageBox.Show("Số hàng và cột phải lớn hơn 0!", "Thông báo",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (SlotCapacity <= 0)
            {
                XtraMessageBox.Show("Sức chứa mỗi Slot phải lớn hơn 0!", "Thông báo",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                spinCapacity.Focus();
                return;
            }
            if (selected["IfsLocationNo"] == DBNull.Value || string.IsNullOrWhiteSpace(Convert.ToString(selected["IfsLocationNo"])))
            {
                if (XtraMessageBox.Show("Warehouse chưa chọn Location IFS nên Slot mới chưa sẵn sàng cho PART / WIP.\nVẫn đăng ký Rack?",
                        "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                    return;
            }

            if (warehouseArea.Length == 0)
            {
                // Bản đồ kho chỉ hiện Rack của Kho đã có khu vực: gán Kho vào khu vực đã chọn trước khi đăng ký Rack.
                if (XtraMessageBox.Show("Warehouse \"" + WhName + "\" chưa thuộc khu vực nào, Rack mới sẽ không hiện trên bản đồ kho.\nGán Warehouse này vào khu vực " + area + " rồi đăng ký Rack?",
                        "Gán khu vực", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                    return;
                try
                {
                    _assignArea(WarehouseId, area);
                }
                catch (Exception ex)
                {
                    XtraMessageBox.Show("Không gán được khu vực cho Warehouse (cần quyền WAREHOUSE.WAREHOUSE_IFS_MAP / EDIT):\n" + ex.GetBaseException().Message,
                        "Thông báo", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
            }

            this.DialogResult = DialogResult.OK;
            this.Close();
        }

        private void btnCancel_Click(object sender, EventArgs e)
        {
            this.DialogResult = DialogResult.Cancel;
            this.Close();
        }
    }
}
