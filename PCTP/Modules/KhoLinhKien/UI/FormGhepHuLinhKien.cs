using System;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Modules.KhoLinhKien;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// Điểm vào độc lập cho nghiệp vụ ghép HU linh kiện.
    /// Chọn PO để mở đúng hồ sơ PO, tab Vòng đời HU; không mở màn hình điều hành kho tổng hợp.
    /// </summary>
    public sealed class FormGhepHuLinhKien : XtraForm
    {
        private readonly IComponentPurchaseOrderService _po;
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view;
        private readonly LabelControl _hint = new LabelControl();
        private DataTable _orders;

        public FormGhepHuLinhKien()
            : this(new ComponentPurchaseOrderService(
                new ComponentPurchaseOrderRepository(),
                new WorkflowTransitionService(new ComponentPoWorkflowRepository())))
        {
        }

        public FormGhepHuLinhKien(IComponentPurchaseOrderService po)
        {
            _po = po ?? throw new ArgumentNullException(nameof(po));
            AuthorizationGuard.DemandAction("HU.COMPONENT.MERGE", "CREATE");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "GHÉP HU LINH KIỆN - CHỌN PO";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1080, 680);
            MinimumSize = new Size(850, 520);
            BuildUi();
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 1, RowCount = 3 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            var title = new LabelControl
            {
                Dock = DockStyle.Fill,
                Text = "CHỌN PO LINH KIỆN CÓ HU CẦN GHÉP\r\nMở hồ sơ PO và thao tác tại tab “Vòng đời HU”."
            };
            title.Appearance.Font = new Font("Tahoma", 10F, FontStyle.Bold);
            title.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            root.Controls.Add(title, 0, 0);

            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _view;
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsSelection.EnableAppearanceFocusedCell = false;
            _view.DoubleClick += (s, e) => OpenSelected();
            root.Controls.Add(_grid, 0, 1);

            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
            var open = new SimpleButton { Text = "MỞ SỔ HU / GHÉP", Width = 180, Height = 34 };
            open.Click += (s, e) => OpenSelected();
            var refresh = new SimpleButton { Text = "TẢI LẠI", Width = 110, Height = 34 };
            refresh.Click += (s, e) => Reload();
            bar.Controls.Add(open);
            bar.Controls.Add(refresh);
            root.Controls.Add(bar, 0, 2);
            Controls.Add(root);
        }

        private void Reload()
        {
            try
            {
                _orders = _po.ListOrders();
                if (_orders == null) _orders = new DataTable();
                if (!_orders.Columns.Contains("StatusText")) _orders.Columns.Add("StatusText", typeof(string));
                foreach (DataRow row in _orders.Rows)
                    row["StatusText"] = ComponentPoStatus.Text(Convert.ToInt32(row["StatusCode"]));

                // Không hiển thị PO ngoài Site mà quyền ghép HU đang được cấp.
                if (_orders.Columns.Contains("SiteCode") && UserSession.Current != null)
                {
                    var visible = _orders.Clone();
                    foreach (DataRow row in _orders.Rows)
                    {
                        string site = Convert.ToString(row["SiteCode"]);
                        if (UserSession.Current.HasDataScope("HU.COMPONENT.MERGE", "SITE", site, site))
                            visible.ImportRow(row);
                    }
                    _orders = visible;
                }
                _grid.DataSource = _orders;
                ShowColumn("SiteCode", "Site", 70);
                ShowColumn("PurchaseOrderNo", "Số PO", 150);
                ShowColumn("OrderDate", "Ngày đặt", 100);
                ShowColumn("SupplierCode", "Mã NCC", 100);
                ShowColumn("SupplierName", "Nhà cung cấp", 240);
                ShowColumn("StatusText", "Trạng thái", 150);
                ShowColumn("PurchaseOrderId", "Mã PO", 80);
                _hint.Text = "Có " + _orders.Rows.Count + " PO trong phạm vi quyền ghép HU.";
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không tải được danh sách PO: " + ex.Message,
                    "Ghép HU linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void ShowColumn(string field, string caption, int width)
        {
            var column = _view.Columns.ColumnByFieldName(field);
            if (column == null) return;
            column.Visible = true;
            column.Caption = caption;
            column.Width = width;
        }

        private void OpenSelected()
        {
            int handle = _view.FocusedRowHandle;
            if (handle < 0) return;
            DataRow row = _view.GetDataRow(handle);
            if (row == null) return;
            try
            {
                long id = Convert.ToInt64(row["PurchaseOrderId"]);
                string site = Convert.ToString(row["SiteCode"]);
                AuthorizationGuard.DemandActionAndScope("HU.COMPONENT.MERGE", "CREATE", "SITE", site, site);
                string poNo = Convert.ToString(row["PurchaseOrderNo"]);
                string supplierCode = row.Table.Columns.Contains("SupplierCode") && row["SupplierCode"] != DBNull.Value ? Convert.ToString(row["SupplierCode"]) : string.Empty;
                string supplierName = row.Table.Columns.Contains("SupplierName") && row["SupplierName"] != DBNull.Value ? Convert.ToString(row["SupplierName"]) : string.Empty;
                DateTime orderDate = row.Table.Columns.Contains("OrderDate") && row["OrderDate"] != DBNull.Value ? Convert.ToDateTime(row["OrderDate"]) : DateTime.Today;
                int status = Convert.ToInt32(row["StatusCode"]);
                string createdBy = row.Table.Columns.Contains("CreatedBy") && row["CreatedBy"] != DBNull.Value ? Convert.ToString(row["CreatedBy"]) : string.Empty;
                using (var form = new FormComponentPurchaseOrderDetail(_po, id, site, poNo, supplierCode, supplierName, orderDate, status, createdBy))
                    form.ShowDialog(this);
                Reload();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không mở được sổ HU của PO: " + ex.Message,
                    "Ghép HU linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}