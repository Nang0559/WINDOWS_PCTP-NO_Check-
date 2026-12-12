using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Common;
using PCTP.Shared.Models;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>
    /// Entry point for customer-order uploads. Reuses the existing Excel importer and uploaded-order manager;
    /// delivery forms no longer own the upload entry point.
    /// </summary>
    public enum CustomerOrderCenterMode { Upload, Manage }

    public sealed class FormCustomerOrderUploadCenter : XtraForm
    {
        private readonly CustomerOrderCenterMode _mode;
        private string ViewFunction =>
            _mode == CustomerOrderCenterMode.Manage ? "SHIPPING.ORDER_MANAGE" : "SHIPPING.ORDER_UPLOAD";

        private readonly SQLPROVIDER _sql = new SQLPROVIDER();
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly Dictionary<string, CustomerConfig> _configs =
            new Dictionary<string, CustomerConfig>(StringComparer.OrdinalIgnoreCase);

        public FormCustomerOrderUploadCenter() : this(CustomerOrderCenterMode.Upload) { }

        public FormCustomerOrderUploadCenter(CustomerOrderCenterMode mode)
        {
            _mode = mode;
            string site = AppSettingsSiteContext.Default.SiteCode;
            AuthorizationGuard.DemandScope(ViewFunction, "SITE", site, site);
            _view = new GridView(_grid);
            Text = mode == CustomerOrderCenterMode.Manage
                ? "Đơn hàng khách hàng — Quản lý đơn đã upload"
                : "Đơn hàng khách hàng — Upload";
            StartPosition = FormStartPosition.CenterParent;
            Size = new System.Drawing.Size(900, 560);
            BuildUi();
            Shown += (s, e) => Reload();
        }

        private void BuildUi()
        {
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.DoubleClick += (s, e) =>
            {
                if (_mode == CustomerOrderCenterMode.Manage) OpenManager(); else OpenUpload();
            };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6) };
            var reload = new SimpleButton { Text = "Tải lại", Width = 90, Height = 28 };
            var upload = new SimpleButton { Text = "Upload đơn hàng", Width = 150, Height = 28 };
            var manage = new SimpleButton { Text = "Quản lý đơn đã upload", Width = 180, Height = 28 };
            var giaoDb = new SimpleButton { Text = "Upload Giao DB", Width = 130, Height = 28 };
            var close = new SimpleButton { Text = "Đóng", Width = 90, Height = 28, DialogResult = DialogResult.Cancel };
            reload.Click += (s, e) => Reload();
            upload.Click += (s, e) => OpenUpload();
            manage.Click += (s, e) => OpenManager();
            giaoDb.Click += (s, e) => OpenGiaoDbUpload();
            if (_mode == CustomerOrderCenterMode.Manage)
                bar.Controls.AddRange(new Control[] { reload, manage, close });
            else
                bar.Controls.AddRange(new Control[] { reload, upload, giaoDb, close });
            Controls.Add(_grid);
            Controls.Add(bar);
            Controls.Add(_status);
            CancelButton = close;
        }

        private void Reload()
        {
            try
            {
                string site = AppSettingsSiteContext.Default.SiteCode;
                AuthorizationGuard.DemandScope(ViewFunction, "SITE", site, site);
                IList<CustomerConfig> configs = new CustomerDeliveryProfileResolver().GetAllCustomerConfigs(site);
                _configs.Clear();
                var table = new DataTable();
                table.Columns.Add("CustomerNo", typeof(string));
                table.Columns.Add("CustomerName", typeof(string));
                table.Columns.Add("OrderTable", typeof(string));
                foreach (CustomerConfig cfg in configs)
                {
                    if (cfg.Delivery == null)
                        continue;
                    string orderTable = cfg.Delivery.OrderTable;
                    if (!string.IsNullOrWhiteSpace(orderTable) &&
                        !System.Text.RegularExpressions.Regex.IsMatch(orderTable, "^[A-Za-z_][A-Za-z0-9_]{0,127}$"))
                        continue;
                    _configs[cfg.CustomerNo] = cfg;
                    table.Rows.Add(cfg.CustomerNo, cfg.DisplayName ?? cfg.CustomerNo,
                        string.IsNullOrWhiteSpace(orderTable) ? "(chưa cấu hình bảng đơn)" : orderTable);
                }
                _grid.DataSource = table;
                if (_view.Columns["CustomerNo"] != null) _view.Columns["CustomerNo"].Caption = "Mã khách hàng";
                if (_view.Columns["CustomerName"] != null) _view.Columns["CustomerName"].Caption = "Khách hàng";
                if (_view.Columns["OrderTable"] != null) _view.Columns["OrderTable"].Caption = "Bảng đơn hàng hiện hữu";
                _view.BestFitColumns();
                _status.Text = table.Rows.Count + " khách hàng có Delivery Profile. Upload Excel Milkrun cần cấu hình OrderTable.";
            }
            catch (Exception ex)
            {
                _status.Text = "Không tải được cấu hình: " + ex.GetBaseException().Message;
            }
        }

        private CustomerConfig SelectedConfig()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) return null;
            CustomerConfig cfg;
            return _configs.TryGetValue(Convert.ToString(row["CustomerNo"]), out cfg) ? cfg : null;
        }

        private void OpenUpload()
        {
            AuthorizationGuard.Demand("SHIPPING.ORDER_UPLOAD", "CREATE");
            CustomerConfig cfg = SelectedConfig();
            if (cfg == null || cfg.Delivery == null || string.IsNullOrWhiteSpace(cfg.Delivery.OrderTable))
            {
                _status.Text = "Khách hàng chưa cấu hình OrderTable cho template upload hiện tại.";
                return;
            }
            using (var form = new FRM_UploadMikrun(_sql, cfg, cfg.Delivery.OrderTable,
                "Upload đơn hàng — " + cfg.DisplayName + " [" + cfg.Delivery.OrderTable + "]"))
                form.ShowDialog(this);
        }

        private void OpenGiaoDbUpload()
        {
            AuthorizationGuard.Demand("SHIPPING.ORDER_UPLOAD", "CREATE");
            CustomerConfig cfg = SelectedConfig();
            if (cfg == null)
            {
                _status.Text = "Chọn khách hàng trước.";
                return;
            }
            GiaoHangKhachModuleFactory.Module module = null;
            try
            {
                module = GiaoHangKhachModuleFactory.Build(cfg.CustomerNo);
                using (var form = new FRM_UploadGiaoDB(module.PhieuService))
                    form.ShowDialog(this);
            }
            finally
            {
                module?.MachinePermissionService?.Dispose();
            }
        }

        private void OpenManager()
        {
            AuthorizationGuard.Demand("SHIPPING.ORDER_MANAGE", "VIEW");
            CustomerConfig cfg = SelectedConfig();
            if (cfg == null || cfg.Delivery == null || string.IsNullOrWhiteSpace(cfg.Delivery.OrderTable))
            {
                _status.Text = "Khách hàng chưa cấu hình OrderTable.";
                return;
            }
            using (var form = new FRM_QuanLyDonUpload(_sql, cfg.Delivery.OrderTable,
                "Quản lý đơn hàng — " + cfg.DisplayName))
                form.ShowDialog(this);
        }
    }
}
