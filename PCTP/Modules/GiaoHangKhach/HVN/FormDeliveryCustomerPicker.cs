using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Common;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.GiaoHangKhach.HVN
{
    /// <summary>Customer picker backed by active Site-scoped MES delivery profiles; no compiled customer list.</summary>
    public sealed class FormDeliveryCustomerPicker : XtraForm
    {
        private readonly string _site;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };

        /// <summary>
        /// Khách hàng đã chọn (chỉ có giá trị khi hộp thoại đóng với DialogResult.OK). Hộp thoại KHÔNG tự mở phiếu giao hàng:
        /// phiếu phải được mở sau khi hộp thoại này đã đóng, nếu không nó là form "owned" của hộp thoại modal và bị Windows
        /// đóng cùng lúc hộp thoại đóng (người dùng thấy phiếu chớp rồi biến mất).
        /// </summary>
        public string SelectedCustomerNo { get; private set; }

        public FormDeliveryCustomerPicker(string siteCode = null)
        {
            _site = string.IsNullOrWhiteSpace(siteCode)
                ? AppSettingsSiteContext.Default.SiteCode
                : siteCode.Trim().ToUpperInvariant();
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Chọn khách hàng giao hàng — " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(760, 520);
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
            _view.DoubleClick += (s, e) => OpenSelected();
            _view.CustomColumnDisplayText += (s, e) =>
            {
                if (e.Column != null && e.Column.FieldName == "HasRuntimeConfig" && e.Value != null && e.Value != DBNull.Value)
                    e.DisplayText = Convert.ToInt32(e.Value) == 1 ? "Đã cấu hình" : "Chưa cấu hình";
            };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6) };
            var reload = new SimpleButton { Text = "TẢI LẠI", Width = 90, Height = 28 };
            var open = new SimpleButton { Text = "MỞ GIAO HÀNG", Width = 150, Height = 28 };
            var cancel = new SimpleButton { Text = "ĐÓNG", Width = 90, Height = 28, DialogResult = DialogResult.Cancel };
            reload.Click += (s, e) => Reload();
            open.Click += (s, e) => OpenSelected();
            bar.Controls.Add(reload);
            bar.Controls.Add(open);
            bar.Controls.Add(cancel);
            Controls.Add(_grid);
            Controls.Add(bar);
            Controls.Add(_status);
            CancelButton = cancel;
        }

        private void Reload()
        {
            try
            {
                var table = new CustomerDeliveryProfileResolver().GetActiveCustomers(_site);
                _grid.DataSource = table.DefaultView;
                if (_view.Columns["CustomerNo"] != null) _view.Columns["CustomerNo"].Caption = "Mã khách hàng";
                if (_view.Columns["CustomerName"] != null) _view.Columns["CustomerName"].Caption = "Tên khách hàng";
                if (_view.Columns["HasRuntimeConfig"] != null)
                {
                    _view.Columns["HasRuntimeConfig"].Caption = "Đã cấu hình runtime";
                    _view.Columns["HasRuntimeConfig"].Visible = true;
                }
                _view.BestFitColumns();
                _status.Text = table.Rows.Count + " khách hàng có Delivery Profile tại Site.";
            }
            catch (Exception ex) { _status.Text = "Không tải được danh sách: " + ex.GetBaseException().Message; }
        }

        private void OpenSelected()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) { _status.Text = "Chọn khách hàng trước."; return; }
            if (row["HasRuntimeConfig"] == DBNull.Value || Convert.ToInt32(row["HasRuntimeConfig"]) != 1)
            {
                _status.Text = "Khách hàng chưa có DeliveryConfigJson. Hãy cấu hình tại Trung tâm đồng bộ & Map IFS.";
                return;
            }
            string customerNo = (Convert.ToString(row["CustomerNo"]) ?? string.Empty).Trim();
            try
            {
                // Kiểm tra profile ngay trong hộp thoại để lỗi hiện tại chỗ; việc mở phiếu do người gọi làm sau khi đóng.
                new CustomerDeliveryProfileResolver().ResolveAny(_site, customerNo);
                SelectedCustomerNo = customerNo;
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex) { _status.Text = ex.GetBaseException().Message; }
        }
    }
}
