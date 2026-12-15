using System;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>
    /// Read-only history of customer-order uploads: per-row result of
    /// MES.usp_FVN_CustomerOrderPartRequest_Import (CREATED, NO_RULE, CHANGE_BLOCKED, ...).
    /// </summary>
    public sealed class FormCustomerOrderImportHistory : XtraForm
    {
        private const string Function = "SHIPPING.ORDER_UPLOAD_HISTORY";
        private static readonly string[] OkCodes =
            { "CREATED", "UPDATED", "UNCHANGED", "CANCELLED_SOURCE_REMOVED" };

        private readonly SQLPROVIDER _sql = new SQLPROVIDER();
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly TextEdit _customer = new TextEdit { Width = 120 };
        private readonly ComboBoxEdit _result = new ComboBoxEdit { Width = 190 };

        public FormCustomerOrderImportHistory()
        {
            string site = AppSettingsSiteContext.Default.SiteCode;
            AuthorizationGuard.DemandScope(Function, "SITE", site, site);
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Đơn hàng khách hàng — Lịch sử upload / kết quả kiểm tra";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1200, 640);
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
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                string code = Convert.ToString(_view.GetRowCellValue(e.RowHandle, "ResultCode"));
                if (!string.IsNullOrEmpty(code) && Array.IndexOf(OkCodes, code) < 0)
                    e.Appearance.BackColor = Color.FromArgb(255, 235, 200);
            };

            _result.Properties.Items.AddRange(new object[]
            {
                "(Tất cả)", "CREATED", "UPDATED", "UNCHANGED", "FG_DIRECT", "NO_RULE", "CHANGE_BLOCKED",
                "ORPHAN_BLOCKED", "CANCELLED_SOURCE_REMOVED", "CANCELLED_EXISTS", "CODE_NOT_FOUND",
                "MULTIPLE_STOCK_PART", "QTY_CONVERSION", "INVALID_ROW"
            });
            _result.SelectedIndex = 0;

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6) };
            var reload = new SimpleButton { Text = "Tải lại", Width = 90, Height = 28 };
            var close = new SimpleButton { Text = "Đóng", Width = 90, Height = 28, DialogResult = DialogResult.Cancel };
            reload.Click += (s, e) => Reload();
            bar.Controls.Add(new LabelControl { Text = "Khách hàng:", Margin = new Padding(3, 8, 3, 0) });
            bar.Controls.Add(_customer);
            bar.Controls.Add(new LabelControl { Text = "Kết quả:", Margin = new Padding(12, 8, 3, 0) });
            bar.Controls.Add(_result);
            bar.Controls.Add(reload);
            bar.Controls.Add(close);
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
                AuthorizationGuard.DemandScope(Function, "SITE", site, site);
                string customer = (_customer.Text ?? string.Empty).Trim();
                string result = Convert.ToString(_result.SelectedItem);
                if (result == "(Tất cả)") result = string.Empty;

                DataTable table = _sql.LoadData1(_sql.FVN_PCTPdb, @"
SELECT TOP (2000)
       CheckId, BatchId, CustomerNo, SourceTableName, SourceRowId, OrderNo, CustomerPartNo,
       CatalogNo, StockPartNo, Qty, ResultCode, [Message], RequestNo, CheckedAtUtc, CheckedBy
FROM MES.FVN_CustomerOrderImportCheck
WHERE SiteCode = @site
  AND (@customer = N'' OR CustomerNo = @customer)
  AND (@result = N'' OR ResultCode = @result)
ORDER BY CheckId DESC;",
                    new SqlParameter("@site", site),
                    new SqlParameter("@customer", customer),
                    new SqlParameter("@result", result));

                _grid.DataSource = table;
                Caption("CheckedAtUtc", "Thời điểm (UTC)");
                Caption("CheckedBy", "Người upload");
                Caption("CustomerNo", "Khách hàng");
                Caption("SourceTableName", "Bảng đơn");
                Caption("SourceRowId", "Dòng nguồn");
                Caption("OrderNo", "Số đơn");
                Caption("CustomerPartNo", "Mã KH");
                Caption("CatalogNo", "Catalog");
                Caption("StockPartNo", "Mã tồn PART");
                Caption("Qty", "SL");
                Caption("ResultCode", "Kết quả");
                Caption("Message", "Diễn giải");
                Caption("RequestNo", "Yêu cầu xuất");
                _view.BestFitColumns();
                _status.Text = table.Rows.Count + " dòng (tối đa 2000 dòng mới nhất). Dòng màu cam = cần xử lý.";
            }
            catch (Exception ex)
            {
                _status.Text = "Không tải được lịch sử: " + ex.GetBaseException().Message;
            }
        }

        private void Caption(string column, string caption)
        {
            if (_view.Columns[column] != null) _view.Columns[column].Caption = caption;
        }
    }
}
