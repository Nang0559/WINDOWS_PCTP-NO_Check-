using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Read-only: ba loại mã cạnh nhau = Sales Part (CatalogNo) | mã khách (CustomerNo: CustomerPartNo) | Inventory Part (nhà máy),
    /// kèm Item ID LOT (Bravo). Mỗi khách một dòng nên xuất Excel được thành bộ mã phẳng. Permission: MES.IFS_MAP_CENTER / VIEW.
    /// </summary>
    public sealed class FormPartCodeThreeLayer : XtraForm
    {
        private readonly string _site;
        private readonly SalesPartInventoryVariantRepository _repository;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };

        public FormPartCodeThreeLayer(string siteCode, SalesPartInventoryVariantRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(IfsMapCenterRepository.HubFunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Bộ 3 mã: Sales Part - Mã khách - Inventory Part - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1180, 620);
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
                DataRow row = _view.GetDataRow(e.RowHandle);
                if (row == null || row.Table.Columns.Contains("ItemIdStatus") == false) return;
                string status = Convert.ToString(row["ItemIdStatus"]);
                if (status == "MISSING_ITEM_ID" && (e.Column.FieldName == "ItemId5" || e.Column.FieldName == "ItemIdStatus"))
                    e.Appearance.BackColor = Color.FromArgb(255, 222, 220);
                else if (status == "INACTIVE") e.Appearance.BackColor = Color.FromArgb(255, 244, 214);
            };

            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6, 6, 6, 0) };
            toolbar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            toolbar.Controls.Add(Button("XUẤT EXCEL", 110, (s, e) => ExportExcel()));
            Controls.Add(_grid);
            Controls.Add(toolbar);
            Controls.Add(_status);
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var button = new SimpleButton { Text = text, Width = width, Height = 30 };
            button.Click += click;
            return button;
        }

        private void Reload()
        {
            try
            {
                DataTable table = _repository.GetPartCodeThreeLayer(_site);
                _grid.DataSource = table.DefaultView;
                foreach (string pair in new[]
                {
                    "CatalogNo|Sales Part (CatalogNo)",
                    "CustomerNo|Mã khách (CustomerNo)",
                    "CustomerPartNo|Mã hàng của khách (CustomerPartNo)",
                    "FactoryPartNo|Inventory PartNo (nhà máy)",
                    "ItemId5|Item ID LOT (Bravo)",
                    "ItemIdStatus|Trạng thái Item ID",
                    "MappingSource|Nguồn",
                    "IsAvailable|IFS còn hiệu lực",
                    "IsActive|Cho phép giao"
                })
                {
                    string[] parts = pair.Split('|');
                    if (_view.Columns[parts[0]] != null) _view.Columns[parts[0]].Caption = parts[1];
                }
                if (_view.Columns["SiteCode"] != null) _view.Columns["SiteCode"].Visible = false;
                string[] order = { "CatalogNo", "CustomerNo", "CustomerPartNo", "FactoryPartNo", "ItemId5", "ItemIdStatus" };
                for (int i = 0; i < order.Length; i++)
                    if (_view.Columns[order[i]] != null) _view.Columns[order[i]].VisibleIndex = i;
                _view.BestFitColumns();
                SetStatus("Site " + _site + ": " + table.Rows.Count + " dòng (mỗi khách một dòng). Ô đỏ nhạt: chưa có Item ID LOT; dòng vàng: biến thể ngưng / IFS không còn.", false);
            }
            catch (Exception ex) { SetStatus("Không tải được: " + ex.GetBaseException().Message + " (cần migration 125).", true); }
        }

        private void ExportExcel()
        {
            if (_view.RowCount == 0) { SetStatus("Không có dữ liệu để xuất.", true); return; }
            try
            {
                string file = ExcelExportHelper.AskPath(this, "Bo3Ma_" + _site);
                if (file == null) return;
                _view.ExportToXlsx(file);
                SetStatus("Đã xuất " + _view.RowCount + " dòng: " + file, false);
            }
            catch (Exception ex) { SetStatus("Xuất Excel lỗi: " + ex.GetBaseException().Message, true); }
        }

        private void SetStatus(string message, bool error)
        {
            _status.Text = message;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }
    }
}
