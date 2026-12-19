using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Security;
using PCTP.Shared.Models;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Khách hàng IFS (IFS.FVN_Customer, đồng bộ nhóm CUSTOMER) ↔ khách hàng PCTP làm việc (MES.FVN_CustomerMap).
    /// IFS là master khách hàng dùng chung; CustomerMap là allow-list theo Site. Đồng bộ IFS không tự tạo mapping.
    /// ConfigKey ở màn này là legacy compatibility key; typed Delivery Profile được quản lý riêng bằng nút Delivery Profile.
    /// Quyền: MES.IFS_MAP_CENTER (VIEW xem, EDIT khai báo).
    /// </summary>
    public sealed class FormCustomerIfsMap : XtraForm
    {
        private readonly IIfsMapCenterRepository _repository;
        private readonly string _site;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26 };
        private readonly CheckEdit _onlyAttention = new CheckEdit { Text = "Chỉ khách hàng đã khai báo", Width = 200 };

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(IfsMapCenterRepository.HubFunctionCode, "EDIT"); }
        }

        public FormCustomerIfsMap(string siteCode) : this(new IfsMapCenterRepository(), siteCode) { }

        public FormCustomerIfsMap(IIfsMapCenterRepository repository, string siteCode)
        {
            _repository = repository ?? throw new ArgumentNullException("repository");
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            _site = siteCode.Trim();
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Khách hàng IFS ↔ khách hàng PCTP - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 600);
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

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0) };
            bar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            SimpleButton declare = Button("Khai báo / sửa…", 120, (s, e) => Declare());
            SimpleButton deactivate = Button("Ngưng dùng", 100, (s, e) => Deactivate());
            SimpleButton profiles = Button("Delivery Profile…", 135, (s, e) => ManageProfiles());
            string tip = CanEdit ? null : "Bạn chỉ có quyền xem; cần " + IfsMapCenterRepository.HubFunctionCode + " / EDIT.";
            foreach (SimpleButton b in new[] { declare, deactivate, profiles })
            {
                b.Enabled = CanEdit;
                if (tip != null) b.ToolTip = tip;
                bar.Controls.Add(b);
            }
            _onlyAttention.CheckedChanged += (s, e) => ApplyFilter();
            bar.Controls.Add(_onlyAttention);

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

        private void Cap(string field, string caption)
        {
            if (_view.Columns[field] != null) _view.Columns[field].Caption = caption;
        }

        private void Reload()
        {
            try
            {
                DataTable table = _repository.GetCustomerSetup(_site);
                _grid.DataSource = table.DefaultView;
                Cap("CustomerNo", "Mã KH (IFS)"); Cap("CustomerName", "Tên trong IFS"); Cap("DisplayName", "Tên hiển thị PCTP");
                Cap("Country", "Quốc gia"); Cap("CustomerCategory", "Nhóm"); Cap("ExistsInIfs", "Còn trong IFS");
                Cap("ConfigKey", "ConfigKey legacy"); Cap("IsMapped", "Đã khai báo"); Cap("MapIsActive", "Đang dùng");
                Cap("HasDeliveryProfile", "Có legacy ConfigKey"); Cap("SyncedAtUtc", "Đồng bộ IFS (UTC)");
                ApplyFilter();
                _view.BestFitColumns();
                int mapped = 0, noProfile = 0;
                foreach (DataRow r in table.Rows)
                {
                    if (!Convert.ToBoolean(r["IsMapped"])) continue;
                    mapped++;
                    if (!Convert.ToBoolean(r["HasDeliveryProfile"])) noProfile++;
                }
                SetStatus(table.Rows.Count + " khách hàng IFS, " + mapped + " đã khai báo, " + noProfile +
                          " chưa có legacy ConfigKey. Typed Delivery Profile được quản lý bằng nút riêng. Khách hàng chưa có trong danh sách: đồng bộ nhóm CUSTOMER ở \"Đồng bộ dữ liệu IFS\".", false);
            }
            catch (Exception ex) { SetStatus("Không tải được: " + ex.GetBaseException().Message, true); }
        }

        private void ApplyFilter()
        {
            var view = _grid.DataSource as DataView;
            if (view == null) return;
            view.RowFilter = _onlyAttention.Checked ? "IsMapped = true" : string.Empty;
        }

        private new DataRow Focused() { return _view.GetFocusedDataRow(); }

        private void Declare()
        {
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn khách hàng nào.", true); return; }
            string no = Convert.ToString(row["CustomerNo"]);
            string currentKey = Convert.ToString(row["ConfigKey"]);
            string currentName = Convert.ToString(row["DisplayName"]);

            using (var dialog = new XtraForm())
            {
                dialog.Text = "Khai báo khách hàng " + no;
                dialog.StartPosition = FormStartPosition.CenterParent;
                dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
                dialog.MaximizeBox = false; dialog.MinimizeBox = false;
                dialog.ClientSize = new Size(420, 190);
                var nameLabel = new LabelControl { Text = "Tên hiển thị trên PCTP:", Left = 14, Top = 14 };
                var name = new TextEdit { Left = 14, Top = 34, Width = 390, Text = currentName };
                var keyLabel = new LabelControl { Text = "ConfigKey legacy (tùy chọn, tương thích cũ):", Left = 14, Top = 68 };
                var key = new ComboBoxEdit { Left = 14, Top = 88, Width = 390 };
                key.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
                key.Properties.Items.Add(string.Empty);
                foreach (string k in CustomerTableConfig.ConfigKeys) key.Properties.Items.Add(k);
                key.EditValue = currentKey ?? string.Empty;
                var ok = new SimpleButton { Text = "LƯU", Left = 214, Top = 140, Width = 90, Height = 30, DialogResult = DialogResult.OK };
                var cancel = new SimpleButton { Text = "HỦY", Left = 314, Top = 140, Width = 90, Height = 30, DialogResult = DialogResult.Cancel };
                dialog.Controls.AddRange(new Control[] { nameLabel, name, keyLabel, key, ok, cancel });
                dialog.AcceptButton = ok; dialog.CancelButton = cancel;
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                Save(no, Convert.ToString(key.EditValue), name.Text, true);
            }
        }

        private new void Deactivate()
        {
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn khách hàng nào.", true); return; }
            if (!Convert.ToBoolean(row["IsMapped"])) { SetStatus("Khách hàng này chưa được khai báo.", true); return; }
            string no = Convert.ToString(row["CustomerNo"]);
            if (XtraMessageBox.Show(this, "Ngưng dùng khách hàng " + no + " trên PCTP?", Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _repository.DeleteCustomerMap(_site, no);
                Reload();
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void ManageProfiles()
        {
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn khách hàng nào.", true); return; }

            string customerNo = Convert.ToString(row["CustomerNo"]);
            string displayName = Convert.ToString(row["DisplayName"]);
            if (string.IsNullOrWhiteSpace(displayName))
                displayName = Convert.ToString(row["CustomerName"]);

            // Profile administration must be reachable for an IFS customer even
            // when no CustomerMap/profile has been created yet. CustomerMap is an
            // explicit Site allow-list, so ask before activating it; SQL validates
            // that the customer is still present in IFS and records the audit.
            bool existsInIfs = row.Table.Columns.Contains("ExistsInIfs")
                && row["ExistsInIfs"] != DBNull.Value
                && Convert.ToBoolean(row["ExistsInIfs"]);
            if (!existsInIfs)
            {
                SetStatus("Khách hàng chưa được đồng bộ hoặc không còn hiện diện trong IFS. Hãy đồng bộ nhóm CUSTOMER trước.", true);
                return;
            }

            bool isMapped = row["IsMapped"] != DBNull.Value && Convert.ToBoolean(row["IsMapped"]);
            bool isActive = isMapped && row["MapIsActive"] != DBNull.Value && Convert.ToBoolean(row["MapIsActive"]);
            if (!isActive)
            {
                string message = "Khách hàng " + customerNo + " chưa được khai báo hoặc đang ngưng tại Site " + _site + ".\r\n"
                    + "Đăng ký / kích hoạt khách hàng này tại Site để tiếp tục cấu hình Delivery Profile?";
                if (XtraMessageBox.Show(this, message, Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                    return;

                string configKey = row.Table.Columns.Contains("ConfigKey") && row["ConfigKey"] != DBNull.Value
                    ? Convert.ToString(row["ConfigKey"]) : string.Empty;
                _repository.SaveCustomerMap(_site, customerNo, configKey, displayName, true);
                Reload();
            }

            using (var dialog = new FormDeliveryCustomerProfile(_site, customerNo, displayName))
                dialog.ShowDialog(this);
            Reload();
        }

        private void Save(string customerNo, string configKey, string shortName, bool active)
        {
            try
            {
                _repository.SaveCustomerMap(_site, customerNo, configKey, shortName, active);
                Reload();
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }
    }
}
