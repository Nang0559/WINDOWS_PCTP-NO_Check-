using System;
using System.Data;
using System.Drawing;
using System.Text;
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
    /// ItemId5 của LOT sản xuất 20 ký tự (YYMMDD + ItemId5 + Shift2 + Line3 + Machine4) theo Inventory Part (mã nhà máy) của Site.
    /// ItemId5 = Bravo B20Item.Id (5 số): đúng số này mới dùng lại được các LOT đang có trong StockTP / SlotLot.
    /// Bravo B20Item.Code là mã KHÁCH: "LẤY ID TỪ BRAVO" so cả ba mã (mã nhà máy, mã bán, mã khách trong Sales Part Cross Reference);
    /// chỉ gán khi mọi mã khớp cùng MỘT B20Item.Id. Khác Id thì bỏ qua và liệt kê các Id; mã còn lại nhập tay kèm lý do.
    /// Permission: MES.IFS_MAP_CENTER (VIEW / EDIT theo Site).
    /// </summary>
    public sealed class FormProductionLotItemId : XtraForm
    {
        private readonly string _site;
        private readonly string _partFilter;
        private readonly ProductionLotItemIdRepository _repository;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly TextEdit _part = new TextEdit { Width = 230 };
        private readonly TextEdit _itemId = new TextEdit { Width = 70 };
        private readonly TextEdit _reason = new TextEdit { Width = 330 };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(IfsMapCenterRepository.HubFunctionCode, "EDIT"); }
        }

        public FormProductionLotItemId(string siteCode, string partFilter = null)
            : this(siteCode, partFilter, new ProductionLotItemIdRepository()) { }

        public FormProductionLotItemId(string siteCode, string partFilter, ProductionLotItemIdRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(IfsMapCenterRepository.HubFunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _partFilter = string.IsNullOrWhiteSpace(partFilter) ? null : partFilter.Trim();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Item ID LOT (Bravo B20Item.Id) theo Inventory Part - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1280, 680);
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
                if (row == null) return;
                string status = Cell(row, "MapStatus");
                if (status == "MISSING_ITEM_ID") e.Appearance.BackColor = Color.FromArgb(255, 244, 214);
                else if (status == "MISMATCH_STOCK_LOT") e.Appearance.BackColor = Color.FromArgb(255, 222, 220);
            };
            _view.FocusedRowChanged += (s, e) => LoadSelected();
            _view.DoubleClick += (s, e) => LoadSelected();

            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6, 6, 6, 0) };
            toolbar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            toolbar.Controls.Add(Button("SO SÁNH 3 MÃ", 120, (s, e) => ShowCompare()));
            toolbar.Controls.Add(Button("KIỂM TRA TỪ BRAVO", 160, (s, e) => ImportFromBravo(true)));
            var apply = Button("LẤY ID TỪ BRAVO", 150, (s, e) => ImportFromBravo(false));
            var save = Button("LƯU ITEM ID", 110, (s, e) => SaveItemId());
            foreach (SimpleButton button in new[] { apply, save })
            {
                button.Enabled = CanEdit;
                button.ToolTip = CanEdit ? "Ghi MES.FVN_ProductionLotItemCodeMap; IFS sync không ghi đè." : "Cần quyền MES.IFS_MAP_CENTER / EDIT theo Site.";
                toolbar.Controls.Add(button);
            }

            var editor = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 46, Padding = new Padding(8, 5, 8, 0), WrapContents = true };
            editor.Controls.Add(Label("Inventory PartNo (nhà máy)"));
            _part.Properties.ReadOnly = true;
            editor.Controls.Add(_part);
            editor.Controls.Add(Label("ItemId5 (Bravo B20Item.Id)"));
            _itemId.Properties.MaxLength = 5;
            editor.Controls.Add(_itemId);
            editor.Controls.Add(Label("Lý do / nguồn"));
            editor.Controls.Add(_reason);
            _itemId.Enabled = CanEdit;
            _reason.Enabled = CanEdit;

            Controls.Add(_grid);
            Controls.Add(editor);
            Controls.Add(toolbar);
            Controls.Add(_status);
        }

        private static LabelControl Label(string text)
        {
            return new LabelControl { Text = text, Padding = new Padding(0, 8, 0, 0), AutoSizeMode = LabelAutoSizeMode.Default };
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var button = new SimpleButton { Text = text, Width = width, Height = 30 };
            button.Click += click;
            return button;
        }

        private static string Cell(DataRow row, string column)
        {
            return row != null && row.Table.Columns.Contains(column) && !row.IsNull(column)
                ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private DataRow Current()
        {
            return _view.FocusedRowHandle < 0 ? null : _view.GetDataRow(_view.FocusedRowHandle);
        }

        private void LoadSelected()
        {
            DataRow row = Current();
            if (row == null) return;
            _part.Text = Cell(row, "PartNo");
            string existing = Cell(row, "LegacyItemId5");
            // Chưa có ItemId5 thì gợi ý số đang nằm trong LOT của StockTP (nếu duy nhất) để người dùng đối chiếu với Bravo.
            _itemId.Text = existing.Length > 0 ? existing
                : (Cell(row, "StockLotItemIdCount") == "1" ? Cell(row, "StockLotItemId5") : string.Empty);
            _reason.Text = Cell(row, "Reason");
        }

        private void SaveItemId()
        {
            if (!CanEdit) return;
            string part = (_part.Text ?? string.Empty).Trim();
            string id5 = (_itemId.Text ?? string.Empty).Trim();
            string reason = (_reason.Text ?? string.Empty).Trim();
            if (part.Length == 0) { SetStatus("Chọn một mã nhà máy trong bảng.", true); return; }
            try
            {
                _repository.Save(_site, part, id5, reason);
                Reload();
                SetStatus("Đã lưu ItemId5 " + id5 + " cho " + part + ".", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void ImportFromBravo(bool dryRun)
        {
            if (!dryRun && !CanEdit) return;
            try
            {
                ProductionLotItemIdImportResult result = _repository.ImportBravo(_site, true);
                if (!dryRun)
                {
                    string ask = "Site " + _site + ": sẽ gán ItemId5 từ Bravo cho " + result.InsertRows + " mã nhà máy (" + result.SkippedRows
                        + " mã bị bỏ qua, không đoán; " + result.UnchangedRows + " mã đã đúng). Ghi vào MES.FVN_ProductionLotItemCodeMap?";
                    if (result.InsertRows == 0)
                    {
                        XtraMessageBox.Show(this, SkippedText(result), "Không có mã nào để gán", MessageBoxButtons.OK, MessageBoxIcon.Information);
                        return;
                    }
                    if (XtraMessageBox.Show(this, ask, "Lấy Item ID từ Bravo", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                        return;
                    result = _repository.ImportBravo(_site, false);
                    Reload();
                }
                XtraMessageBox.Show(this, SkippedText(result), dryRun ? "Kiểm tra từ Bravo (chưa ghi)" : "Đã lấy Item ID từ Bravo",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                SetStatus((dryRun ? "Kiểm tra: " : "Đã ghi: ") + result.InsertRows + " mã gán được, " + result.UnchangedRows + " đã đúng, "
                    + result.SkippedRows + " bỏ qua.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        /// <summary>
        /// Mỗi mã nhà máy khớp B20Item.Id nào theo mã nhà máy, mã bán và mã khách (chỉ đọc). Đang chọn một dòng thì chỉ hiện mã đó,
        /// chưa chọn thì hiện cả Site. Verdict: NO_MATCH / SINGLE_SOURCE / AGREE / CONFLICT (nhiều Id khác nhau, import bỏ qua).
        /// </summary>
        private void ShowCompare()
        {
            try
            {
                DataRow row = Current();
                string part = _partFilter ?? Cell(row, "PartNo");
                DataTable table = _repository.CompareWithBravo(_site, part.Length == 0 ? null : part);
                var grid = new GridControl { Dock = DockStyle.Fill };
                var view = FvnGridLocalizer.Attach(new GridView(grid));
                grid.MainView = view;
                grid.ViewCollection.Add(view);
                view.OptionsBehavior.Editable = false;
                view.OptionsView.ShowAutoFilterRow = true;
                view.OptionsView.ColumnAutoWidth = false;
                view.RowCellStyle += (s, e) =>
                {
                    DataRow r = view.GetDataRow(e.RowHandle);
                    string verdict = Cell(r, "Verdict");
                    if (verdict == "NO_MATCH") e.Appearance.BackColor = Color.FromArgb(255, 244, 214);
                    else if (verdict == "CONFLICT") e.Appearance.BackColor = Color.FromArgb(255, 222, 220);
                };
                grid.DataSource = table.DefaultView;
                foreach (string pair in new[]
                {
                    "PartNo|Inventory PartNo (nhà máy)",
                    "CatalogNos|CatalogNo (mã bán)",
                    "CustomerPartNos|Mã khách (CustomerNo: CustomerPartNo)",
                    "ByPart|Bravo Id theo mã nhà máy",
                    "ByCatalog|Bravo Id theo mã bán",
                    "ByCustomer|Bravo Id theo mã khách",
                    "DistinctIds|Số Id khác nhau",
                    "SourceCount|Số loại mã khớp",
                    "Verdict|Kết luận",
                    "LegacyItemId5|ItemId5 đã lưu",
                    "StockLotItemId5|ItemId5 trong LOT StockTP",
                    "MapStatus|Trạng thái"
                })
                {
                    string[] parts = pair.Split('|');
                    if (view.Columns[parts[0]] != null) view.Columns[parts[0]].Caption = parts[1];
                }
                view.BestFitColumns();
                int noMatch = 0, conflict = 0;
                foreach (DataRow r in table.Rows)
                {
                    string verdict = Cell(r, "Verdict");
                    if (verdict == "NO_MATCH") noMatch++;
                    else if (verdict == "CONFLICT") conflict++;
                }
                using (var form = new XtraForm
                {
                    Text = "So sánh Bravo B20Item.Code với mã nhà máy / mã bán / mã khách - Site " + _site
                        + " (" + table.Rows.Count + " mã, không khớp: " + noMatch + ", nhiều Id: " + conflict + ")",
                    StartPosition = FormStartPosition.CenterParent,
                    Size = new Size(1500, 720)
                })
                {
                    form.Controls.Add(grid);
                    form.ShowDialog(this);
                }
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message + " (cần migration 124).", true); }
        }

        private static string SkippedText(ProductionLotItemIdImportResult r)
        {
            var sb = new StringBuilder();
            sb.AppendLine("Tổng mã nhà máy: " + r.TotalParts + " | gán được: " + r.InsertRows + " | đã đúng: " + r.UnchangedRows + " | bỏ qua: " + r.SkippedRows);
            if (r.Skipped != null && r.Skipped.Rows.Count > 0)
            {
                // Tóm tắt theo lý do trước (danh sách chi tiết chỉ hiện 25 dòng đầu).
                var byReason = new System.Collections.Generic.SortedDictionary<string, int>();
                foreach (DataRow row in r.Skipped.Rows)
                {
                    string reason = Cell(row, "Reason");
                    int n;
                    byReason[reason] = byReason.TryGetValue(reason, out n) ? n + 1 : 1;
                }
                sb.AppendLine().AppendLine("Theo lý do:");
                foreach (var pair in byReason) sb.AppendLine("  " + pair.Key + ": " + pair.Value);
                sb.AppendLine().AppendLine("Mã bỏ qua (nhập tay hoặc sửa dữ liệu Bravo / IFS):");
                int shown = 0;
                foreach (DataRow row in r.Skipped.Rows)
                {
                    if (++shown > 25) { sb.AppendLine("..."); break; }
                    sb.AppendLine(Cell(row, "PartNo") + " [" + Cell(row, "Reason") + "]"
                        + (Cell(row, "CustomerPartNos").Length > 0 ? " mã khách: " + Cell(row, "CustomerPartNos") : string.Empty)
                        + (Cell(row, "BravoCode").Length > 0 ? " Bravo " + Cell(row, "BravoCode") + " = " + Cell(row, "BravoId") : string.Empty)
                        + (Cell(row, "Candidates").Length > 0 ? " các Id Bravo khác nhau: " + Cell(row, "Candidates") : string.Empty));
                }
            }
            return sb.ToString();
        }

        private void Reload()
        {
            try
            {
                DataTable table = _repository.GetStatus(_site);
                _grid.DataSource = table.DefaultView;
                foreach (string pair in new[]
                {
                    "PartNo|Inventory PartNo (nhà máy)",
                    "Description|Mô tả",
                    "CatalogNo|CatalogNo (mã bán)",
                    "CatalogCount|Số mã bán",
                    "CustomerCount|Số mã khách",
                    "CustomerPartNos|Mã khách (CustomerNo: CustomerPartNo)",
                    "LegacyItemId5|ItemId5 (Bravo)",
                    "StockLotItemId5|ItemId5 trong LOT StockTP",
                    "StockLotItemIdCount|Số ItemId5 trong StockTP",
                    "MapStatus|Trạng thái",
                    "Reason|Lý do / nguồn",
                    "ModifiedBy|Người sửa",
                    "ModifiedAtUtc|Cập nhật"
                })
                {
                    string[] parts = pair.Split('|');
                    if (_view.Columns[parts[0]] != null) _view.Columns[parts[0]].Caption = parts[1];
                }
                if (_view.Columns["SiteCode"] != null) _view.Columns["SiteCode"].Visible = false;
                _view.BestFitColumns();
                if (_partFilter != null)
                    _view.ActiveFilterString = "[PartNo] = '" + _partFilter.Replace("'", "''") + "'";
                int missing = 0, mismatch = 0;
                foreach (DataRow row in table.Rows)
                {
                    string status = Cell(row, "MapStatus");
                    if (status == "MISSING_ITEM_ID") missing++;
                    else if (status == "MISMATCH_STOCK_LOT") mismatch++;
                }
                SetStatus("Site " + _site + ": " + table.Rows.Count + " mã nhà máy, thiếu ItemId5: " + missing + ", lệch LOT StockTP: " + mismatch
                    + ". Dòng vàng thiếu ItemId5; dòng đỏ nhạt khác số đang nằm trong LOT của StockTP.", false);
            }
            catch (Exception ex) { SetStatus("Không tải được: " + ex.GetBaseException().Message + " (cần migration 121, 122 và 123).", true); }
        }

        private void SetStatus(string message, bool error)
        {
            _status.Text = message;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }
    }
}
