using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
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
using PCTP.Shared.MesControls;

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
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = mode == CustomerOrderCenterMode.Manage
                ? "Đơn hàng khách hàng — Quản lý đơn đã upload"
                : "Đơn hàng khách hàng — Upload";
            StartPosition = FormStartPosition.CenterParent;
            Size = new System.Drawing.Size(1180, 560);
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
            var customerMap = new SimpleButton { Text = "Khai báo khách…", Width = 130, Height = 28 };
            var profile = new SimpleButton { Text = "Delivery Profile…", Width = 140, Height = 28 };
            var rules = new SimpleButton { Text = "Rule PART → FG…", Width = 140, Height = 28 };
            customerMap.Click += (s, e) => OpenLinked(() => new PCTP.Modules.IfsSync.FormCustomerIfsMap(AppSettingsSiteContext.Default.SiteCode));
            profile.Click += (s, e) =>
            {
                CustomerConfig cfg = SelectedConfig();
                if (cfg == null) { _status.Text = "Chọn khách hàng trước."; return; }
                OpenLinked(() => new PCTP.Modules.IfsSync.FormDeliveryCustomerProfile(
                    AppSettingsSiteContext.Default.SiteCode, cfg.CustomerNo, cfg.DisplayName ?? cfg.CustomerNo));
            };
            rules.Click += (s, e) => OpenLinked(() => new PCTP.Modules.CustomerOrderPart.FormCustomerOrderPartRules());
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                string st = Convert.ToString(_view.GetRowCellValue(e.RowHandle, "Status"));
                if (!string.IsNullOrEmpty(st) && !st.StartsWith("Sẵn sàng", StringComparison.Ordinal))
                    e.Appearance.ForeColor = System.Drawing.Color.Firebrick;
            };
            reload.Click += (s, e) => Reload();
            upload.Click += (s, e) => OpenUpload();
            manage.Click += (s, e) => OpenManager();
            giaoDb.Click += (s, e) => OpenGiaoDbUpload();
            if (_mode == CustomerOrderCenterMode.Manage)
                bar.Controls.AddRange(new Control[] { reload, manage, close });
            else
                bar.Controls.AddRange(new Control[] { reload, upload, giaoDb, customerMap, profile, rules, close });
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
                table.Columns.Add("Status", typeof(string));
                table.Columns.Add("RuleCount", typeof(string));
                table.Columns.Add("OpenRequests", typeof(string));
                Dictionary<string, int[]> stats = LoadPartStats(site);
                Dictionary<string, bool> contract = LoadOrderContract();
                foreach (CustomerConfig cfg in configs)
                {
                    if (cfg.Delivery == null)
                        continue;
                    string orderTable = cfg.Delivery.OrderTable;
                    if (!string.IsNullOrWhiteSpace(orderTable) &&
                        !System.Text.RegularExpressions.Regex.IsMatch(orderTable, "^[A-Za-z_][A-Za-z0-9_]{0,127}$"))
                        continue;
                    _configs[cfg.CustomerNo] = cfg;
                    int[] st;
                    bool hasStats = stats.TryGetValue(cfg.CustomerNo, out st);
                    bool contractOk;
                    string status;
                    if (string.IsNullOrWhiteSpace(orderTable))
                        status = "Chưa cấu hình bảng đơn → bấm \"Delivery Profile…\"";
                    else if (contract.TryGetValue(orderTable, out contractOk) && !contractOk)
                        status = "Bảng đơn chưa nâng cấp (thiếu SourceRowId/IsDelivered, migration 261)";
                    else if (hasStats && st[0] == 0)
                        status = "Sẵn sàng upload — chưa có rule PART → FG (dòng sẽ ra NO_RULE)";
                    else
                        status = "Sẵn sàng";
                    table.Rows.Add(cfg.CustomerNo, cfg.DisplayName ?? cfg.CustomerNo,
                        string.IsNullOrWhiteSpace(orderTable) ? "(chưa cấu hình bảng đơn)" : orderTable,
                        status, hasStats ? st[0].ToString() : "—", hasStats ? st[1].ToString() : "—");
                }
                _grid.DataSource = table;
                if (_view.Columns["CustomerNo"] != null) _view.Columns["CustomerNo"].Caption = "Mã khách hàng";
                if (_view.Columns["CustomerName"] != null) _view.Columns["CustomerName"].Caption = "Khách hàng";
                if (_view.Columns["OrderTable"] != null) _view.Columns["OrderTable"].Caption = "Bảng đơn hàng hiện hữu";
                if (_view.Columns["Status"] != null) _view.Columns["Status"].Caption = "Trạng thái";
                if (_view.Columns["RuleCount"] != null) _view.Columns["RuleCount"].Caption = "Rule PART→FG";
                if (_view.Columns["OpenRequests"] != null) _view.Columns["OpenRequests"].Caption = "Yêu cầu xuất đang mở";
                _view.BestFitColumns();
                _status.Text = table.Rows.Count + " khách hàng có Delivery Profile. Upload Excel Milkrun cần cấu hình OrderTable.";
            }
            catch (Exception ex)
            {
                _status.Text = "Không tải được cấu hình: " + ex.GetBaseException().Message;
            }
        }

        /// <summary>Số rule PART→FG đang hiệu lực và số yêu cầu xuất đang mở theo khách. Lỗi/thiếu bảng → rỗng.</summary>
        private Dictionary<string, int[]> LoadPartStats(string site)
        {
            var map = new Dictionary<string, int[]>(StringComparer.OrdinalIgnoreCase);
            try
            {
                using (var cn = new SqlConnection(_sql.FVN_PCTPdb))
                using (var cmd = new SqlCommand(@"
IF OBJECT_ID(N'MES.FVN_CustomerOrderPartSupplyRule',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_CustomerOrderPartRequest',N'U') IS NULL
    SELECT CAST(NULL AS nvarchar(30)) AS CustomerNo, 0 AS RuleCount, 0 AS OpenReq WHERE 1=0;
ELSE
    SELECT c.CustomerNo,
           (SELECT COUNT(*) FROM MES.FVN_CustomerOrderPartSupplyRule r
             WHERE r.SiteCode=c.SiteCode AND r.CustomerNo=c.CustomerNo AND r.IsActive=1) AS RuleCount,
           (SELECT COUNT(*) FROM MES.FVN_CustomerOrderPartRequest q
             WHERE q.SiteCode=c.SiteCode AND q.CustomerNo=c.CustomerNo AND q.Status IN('REQUESTED','PARTIAL')) AS OpenReq
    FROM MES.FVN_CustomerMap c WHERE c.SiteCode=@s AND c.IsActive=1;", cn) { CommandTimeout = 60 })
                {
                    cmd.Parameters.Add("@s", SqlDbType.NVarChar, 30).Value = site;
                    cn.Open();
                    using (var r = cmd.ExecuteReader())
                        while (r.Read())
                            map[Convert.ToString(r["CustomerNo"])] = new[] { Convert.ToInt32(r["RuleCount"]), Convert.ToInt32(r["OpenReq"]) };
                }
            }
            catch { /* thống kê chỉ là thông tin hiển thị */ }
            return map;
        }

        /// <summary>Bảng đơn → đã có đủ SourceRowId + IsDelivered (migration 261) hay chưa.</summary>
        private Dictionary<string, bool> LoadOrderContract()
        {
            var map = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            try
            {
                using (var cn = new SqlConnection(_sql.FVN_PCTPdb))
                using (var cmd = new SqlCommand(@"
SELECT TABLE_NAME,
       MAX(CASE WHEN COLUMN_NAME='SourceRowId' THEN 1 ELSE 0 END) AS HasSrc,
       MAX(CASE WHEN COLUMN_NAME='IsDelivered' THEN 1 ELSE 0 END) AS HasDel
FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA='dbo' GROUP BY TABLE_NAME;", cn) { CommandTimeout = 60 })
                {
                    cn.Open();
                    using (var r = cmd.ExecuteReader())
                        while (r.Read())
                            map[Convert.ToString(r["TABLE_NAME"])] = Convert.ToInt32(r["HasSrc"]) == 1 && Convert.ToInt32(r["HasDel"]) == 1;
                }
            }
            catch { }
            return map;
        }

        /// <summary>Mở màn liên quan; đóng xong thì nạp lại danh sách để hai màn hình luôn khớp nhau.</summary>
        private void OpenLinked(Func<Form> factory)
        {
            try
            {
                using (Form f = factory())
                    f.ShowDialog(this);
            }
            catch (Exception ex) { _status.Text = "Không mở được màn hình: " + ex.GetBaseException().Message; }
            Reload();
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
                _status.Text = "Khách hàng chưa cấu hình OrderTable — bấm \"Delivery Profile…\" để khai báo.";
                return;
            }
            using (var form = new FRM_UploadMikrun(_sql, cfg, cfg.Delivery.OrderTable,
                "Upload đơn hàng — " + cfg.DisplayName + " [" + cfg.Delivery.OrderTable + "]"))
                form.ShowDialog(this);
            Reload();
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
                "Quản lý đơn hàng — " + cfg.DisplayName, cfg.CustomerNo))
                form.ShowDialog(this);
        }
    }
}
