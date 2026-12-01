using PCTP.Infrastructure.Security;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using PCTP.Modules.KhoVatLy.Application.Interfaces;
using System;
using System.Data;
using System.Windows.Forms;

namespace PCTP.Modules.KhoVatLy
{
    /// <summary>
    /// Đăng ký Rack cho một Warehouse ĐÃ khai báo. Warehouse không còn gõ tay ở đây: Kho được tạo ở màn khai báo hệ thống
    /// (Thiết lập master → Đăng ký Warehouse: gắn Site + Kho IFS + Location IFS), màn này chỉ chọn Kho trong danh sách của Site.
    /// </summary>
    public partial class FormRegisterRack : DevExpress.XtraEditors.XtraForm
    {
        private readonly IWarehouseService _warehouseService;
        private DataTable _warehouses;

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

        public FormRegisterRack(IWarehouseService warehouseService)
        {
            _warehouseService = warehouseService
                ?? throw new ArgumentNullException(nameof(warehouseService));

            InitializeComponent();
            Load += FormRegisterRack_Load;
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

            lookWarehouse.Properties.DataSource = _warehouses;
            lookWarehouse.Properties.ValueMember = "WarehouseId";
            lookWarehouse.Properties.DisplayMember = "Name";
            lookWarehouse.Properties.NullText = "";
            lookWarehouse.Properties.SearchMode = SearchMode.AutoComplete;
            lookWarehouse.Properties.Columns.Clear();
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("Name", "Warehouse"));
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("IfsWarehouseCode", "Kho IFS"));
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("IfsLocationNo", "Location IFS"));
            lookWarehouse.Properties.Columns.Add(new LookUpColumnInfo("RackCount", "Số Rack"));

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
