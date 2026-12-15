using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Base;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// Vùng (PART / WIP / FG) › Kho › Rack của một Site. Vùng là thuộc tính của KHO (mỗi Kho một vùng); Rack và Slot kế thừa, và mỗi Kho thật luôn có rack ảo A0
    /// (migration 249). Màn hình vì vậy liệt kê từng Rack (nhóm theo Kho), không liệt kê từng Slot. Location IFS cũng chọn ở cấp Kho (nút "Map Kho ↔ Location IFS…").
    /// Cần xem hoặc sửa riêng từng Slot: nút "Chi tiết Slot…" mở màn cũ. Quyền WAREHOUSE.SLOT_MES_LOCATION (VIEW xem, EDIT ghi, theo Site).
    /// </summary>
    public sealed class FormWarehouseRackArea : XtraForm
    {
        private readonly string _site;
        private readonly IWarehouseRackAreaRepository _repository;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26 };
        private DataTable _lastTable;
        private readonly CheckEdit _onlyPending = new CheckEdit { Text = "Chỉ Rack chưa sẵn sàng", Width = 170 };

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(SlotMesLocationRepository.FunctionCode, "EDIT"); }
        }

        public FormWarehouseRackArea(string siteCode) : this(siteCode, new WarehouseRackAreaRepository()) { }

        public FormWarehouseRackArea(string siteCode, IWarehouseRackAreaRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(SlotMesLocationRepository.FunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Vùng ↔ Kho ↔ Rack - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1180, 680);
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
            _view.OptionsSelection.MultiSelect = true;
            _view.OptionsSelection.MultiSelectMode = GridMultiSelectMode.RowSelect;
            _view.RowCellStyle += RowCellStyle;
            _view.DoubleClick += (s, e) => AssignSelected();

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0) };
            bar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            var assign = Button("Gán vùng cho Kho…", 150, (s, e) => AssignSelected());
            assign.ToolTip = "Chọn Rack / Kho rồi gán vùng cho cả Kho: mọi Rack và Slot của Kho theo vùng đó (mỗi Kho chỉ một vùng).";
            var a0 = Button("Tạo rack ảo A0", 120, (s, e) => EnsureA0Selected());
            a0.ToolTip = "Thêm rack A0 (Slot 1) cho Kho đang chọn nếu còn thiếu.";
            var sync = Button("Đồng bộ Location", 130, (s, e) => SyncSelected());
            sync.ToolTip = "Chiếu lại Location IFS của Kho xuống mọi Slot của Kho.";
            string tip = CanEdit ? null : "Bạn chỉ có quyền xem; cần " + SlotMesLocationRepository.FunctionCode + " / EDIT.";
            foreach (SimpleButton b in new[] { assign, a0, sync })
            {
                b.Enabled = CanEdit;
                if (tip != null) b.ToolTip = tip;
                bar.Controls.Add(b);
            }
            var warehouseMap = Button("Map Kho ↔ Location IFS…", 190, (s, e) => OpenWarehouseMap());
            warehouseMap.ToolTip = "Chọn Kho IFS và Location IFS cho từng Kho (IFS không có Rack / Slot).";
            bar.Controls.Add(warehouseMap);
            var slots = Button("Chi tiết Slot…", 110, (s, e) => OpenSlotDetail());
            slots.ToolTip = "Mở danh sách từng Slot (màn cũ).";
            bar.Controls.Add(slots);
            _onlyPending.CheckedChanged += (s, e) => ApplyFilter();
            bar.Controls.Add(_onlyPending);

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

        private static string Cell(DataRow row, string column)
        {
            return row != null && row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private DataTable Reload()
        {
            try
            {
                DataTable table = _repository.GetStatus(_site);
                _lastTable = table;
                table.Columns.Add("AreaText", typeof(string));
                table.Columns.Add("StatusText", typeof(string));
                table.Columns.Add("A0Text", typeof(string));
                var khos = new HashSet<string>();
                var khosReady = new HashSet<string>();
                var khosNotReady = new HashSet<string>();
                foreach (DataRow r in table.Rows)
                {
                    string kho = Cell(r, "WarehouseId");
                    khos.Add(kho);
                    if (Cell(r, "RackStatus") == "READY") khosReady.Add(kho); else khosNotReady.Add(kho);
                    r["AreaText"] = Cell(r, "WarehouseAreaCode").Length > 0 ? Cell(r, "WarehouseAreaCode") : "(chưa gán)";
                    r["A0Text"] = Cell(r, "RackId").Length == 0 ? string.Empty : (IsTrue(r, "IsA0Rack") ? "A0 (ảo)" : string.Empty);
                    r["StatusText"] = StatusText(r);
                }
                _grid.DataSource = table.DefaultView;
                Caption("AreaText", "Vùng của Kho"); Caption("WarehouseName", "Kho MES"); Caption("RackName", "Rack"); Caption("A0Text", "Rack ảo");
                Caption("SlotCount", "Số Slot"); Caption("SlotWithAreaCount", "Slot có vùng"); Caption("SlotReadyCount", "Slot sẵn sàng");
                Caption("IfsWarehouseCode", "Kho IFS"); Caption("WarehouseLocationNo", "Location IFS (theo Kho)"); Caption("StatusText", "Trạng thái");
                foreach (string hidden in new[] { "SiteCode", "WarehouseId", "RackId", "WarehouseAreaCode", "IsA0Rack", "IsSystemA0Warehouse", "WarehouseHasA0Rack", "RackStatus" })
                    if (_view.Columns[hidden] != null) _view.Columns[hidden].Visible = false;
                if (_view.Columns["AreaText"] != null) _view.Columns["AreaText"].GroupIndex = 0;
                if (_view.Columns["WarehouseName"] != null) _view.Columns["WarehouseName"].GroupIndex = 1;
                ApplyFilter();
                _view.ExpandAllGroups();
                _view.BestFitColumns();
                SetStatus(table.Rows.Count == 0
                    ? "Site " + _site + " chưa có Kho. Tạo Kho / Rack ở màn quản lý kho trước."
                    : khos.Count + " Kho, " + khosReady.Count + " Kho đủ sẵn sàng" + (khosNotReady.Count > 0 ? ", " + khosNotReady.Count + " Kho còn Rack chưa sẵn sàng" : string.Empty)
                      + ". Vùng gán cho Kho; Rack / Slot kế thừa. Location IFS chọn ở \"Map Kho ↔ Location IFS…\".",
                    table.Rows.Count == 0);
                return table;
            }
            catch (Exception ex) { SetStatus("Không tải được: " + ex.GetBaseException().Message, true); return null; }
        }

        private static bool IsTrue(DataRow r, string column)
        {
            string v = Cell(r, column);
            return string.Equals(v, "True", StringComparison.OrdinalIgnoreCase) || v == "1";
        }

        private static string StatusText(DataRow r)
        {
            switch (Cell(r, "RackStatus"))
            {
                case "READY": return IsTrue(r, "IsSystemA0Warehouse") || IsTrue(r, "WarehouseHasA0Rack") ? "Sẵn sàng" : "Sẵn sàng (Kho chưa có rack ảo A0)";
                case "WAREHOUSE_NO_AREA": return "Kho chưa gán vùng";
                case "NO_RACK": return "Kho chưa có Rack";
                case "SLOT_AREA_MISSING": return "Còn Slot chưa theo vùng của Kho - bấm \"Gán vùng cho Kho…\" để áp lại";
                case "NO_IFS_MAP": return "Kho chưa map Kho IFS - dùng \"Map Kho ↔ Location IFS…\"";
                case "NO_WH_LOCATION": return "Kho chưa chọn Location IFS - dùng \"Map Kho ↔ Location IFS…\" (gán vùng không thay được bước này)";
                case "LOCATION_NOT_SYNCED": return "Location của Kho chưa xuống hết Slot - bấm \"Đồng bộ Location\"";
                default: return Cell(r, "RackStatus");
            }
        }

        private void ApplyFilter()
        {
            var view = _grid.DataSource as DataView;
            if (view == null) return;
            view.RowFilter = _onlyPending.Checked ? "RackStatus <> 'READY'" : string.Empty;
        }

        private void Caption(string field, string caption)
        {
            if (_view.Columns[field] != null) _view.Columns[field].Caption = caption;
        }

        private void RowCellStyle(object sender, RowCellStyleEventArgs e)
        {
            if (e.RowHandle < 0 || e.Column.FieldName != "StatusText") return;
            string state = Convert.ToString(_view.GetRowCellValue(e.RowHandle, "RackStatus"));
            e.Appearance.ForeColor = state == "READY" ? Color.FromArgb(24, 110, 66) : Color.FromArgb(160, 90, 0);
            e.Appearance.Options.UseForeColor = true;
        }

        /// <summary>Kho (không trùng) của các dòng đang chọn, kể cả khi chọn cả nhóm Vùng / Kho.</summary>
        private List<int> SelectedWarehouseIds(out DataRow focused)
        {
            var ids = new List<int>();
            var seen = new HashSet<int>();
            focused = _view.GetFocusedDataRow();
            foreach (int handle in _view.GetSelectedRows()) Collect(handle, ids, seen);
            if (ids.Count == 0)
            {
                if (focused != null && !focused.IsNull("WarehouseId")) ids.Add(Convert.ToInt32(focused["WarehouseId"]));
                else if (_view.FocusedRowHandle < 0 && _view.IsGroupRow(_view.FocusedRowHandle)) Collect(_view.FocusedRowHandle, ids, seen);
            }
            return ids;
        }

        private void Collect(int handle, List<int> ids, HashSet<int> seen)
        {
            if (_view.IsGroupRow(handle))
            {
                int n = _view.GetChildRowCount(handle);
                for (int i = 0; i < n; i++) Collect(_view.GetChildRowHandle(handle, i), ids, seen);
                return;
            }
            DataRow row = _view.GetDataRow(handle);
            if (row == null || row.IsNull("WarehouseId")) return;
            int id = Convert.ToInt32(row["WarehouseId"]);
            if (seen.Add(id)) ids.Add(id);
        }

        private void AssignSelected()
        {
            if (!CanEdit) { SetStatus("Bạn không có quyền " + SlotMesLocationRepository.FunctionCode + " / EDIT.", true); return; }
            DataRow focused;
            List<int> ids = SelectedWarehouseIds(out focused);
            if (ids.Count == 0) { SetStatus("Chưa chọn Kho nào.", true); return; }
            try
            {
                using (var dlg = new AssignDialog(ids.Count, Cell(focused, "WarehouseAreaCode")))
                {
                    if (dlg.ShowDialog(this) != DialogResult.OK) return;
                    Dictionary<int, KhoState> before = Snapshot(_lastTable);
                    var failures = new List<string>();
                    int done = _repository.AssignWarehouseArea(_site, ids, dlg.AreaCode, failures);
                    DataTable after = Reload();
                    Report("Gán vùng", "Đã gán vùng " + dlg.AreaCode + " cho " + done + " / " + ids.Count + " Kho.", failures,
                           Summarize(ids, before, after, dlg.AreaCode));
                }
            }
            catch (Exception ex) { Fail("Gán vùng", ex); }
        }

        private void EnsureA0Selected()
        {
            if (!CanEdit) { SetStatus("Bạn không có quyền " + SlotMesLocationRepository.FunctionCode + " / EDIT.", true); return; }
            DataRow focused;
            List<int> ids = SelectedWarehouseIds(out focused);
            if (ids.Count == 0) { SetStatus("Chưa chọn Kho nào.", true); return; }
            try
            {
                var failures = new List<string>();
                int done = _repository.EnsureA0Rack(_site, ids, failures);
                Reload();
                Report("Rack ảo A0", "Đã kiểm tra rack ảo A0 cho " + done + " Kho.", failures);
            }
            catch (Exception ex) { Fail("Rack ảo A0", ex); }
        }

        private void SyncSelected()
        {
            if (!CanEdit) { SetStatus("Bạn không có quyền " + SlotMesLocationRepository.FunctionCode + " / EDIT.", true); return; }
            DataRow focused;
            List<int> ids = SelectedWarehouseIds(out focused);
            if (ids.Count == 0) { SetStatus("Chưa chọn Kho nào.", true); return; }
            try
            {
                var failures = new List<string>();
                int done = _repository.SyncSlotLocations(_site, ids, failures);
                Reload();
                Report("Đồng bộ Location", "Đã đồng bộ Location xuống Slot của " + done + " Kho.", failures);
            }
            catch (Exception ex) { Fail("Đồng bộ Location", ex); }
        }

        private void OpenWarehouseMap()
        {
            try
            {
                using (var form = new PCTP.Modules.IfsSync.FormWarehouseIfsMap(_site)) form.ShowDialog(this);
                Reload();
            }
            catch (Exception ex) { Fail("Map Kho ↔ Location IFS", ex); }
        }

        private void OpenSlotDetail()
        {
            try
            {
                using (var form = new FormSlotMesLocation(_site)) form.ShowDialog(this);
                Reload();
            }
            catch (Exception ex) { Fail("Chi tiết Slot", ex); }
        }

        private void Report(string caption, string success, List<string> failures)
        {
            Report(caption, success, failures, null);
        }

        /// <summary>Luôn hiện hộp thoại kết quả (không chỉ dòng trạng thái nhỏ ở đáy form) để việc gán không bao giờ "im lặng".</summary>
        private void Report(string caption, string success, List<string> failures, string detail)
        {
            var sb = new StringBuilder();
            sb.AppendLine(success);
            if (!string.IsNullOrEmpty(detail)) { sb.AppendLine(); sb.AppendLine(detail); }
            if (failures.Count > 0)
            {
                sb.AppendLine();
                sb.AppendLine("Lỗi " + failures.Count + " Kho:");
                foreach (string f in failures) sb.AppendLine(f);
            }
            SetStatus(failures.Count == 0 ? success : success + " Lỗi " + failures.Count + " Kho.", failures.Count > 0);
            XtraMessageBox.Show(this, sb.ToString(), caption, MessageBoxButtons.OK, failures.Count == 0 ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
        }

        private sealed class KhoState
        {
            public string Name;
            public string Area;
            public int Racks;
            public bool HasA0;
            public bool NeedsIfsLocation;
        }

        private static Dictionary<int, KhoState> Snapshot(DataTable table)
        {
            var map = new Dictionary<int, KhoState>();
            if (table == null) return map;
            foreach (DataRow r in table.Rows)
            {
                if (r.IsNull("WarehouseId")) continue;
                int id = Convert.ToInt32(r["WarehouseId"]);
                KhoState k;
                if (!map.TryGetValue(id, out k)) { k = new KhoState { Name = Cell(r, "WarehouseName"), Area = Cell(r, "WarehouseAreaCode") }; map[id] = k; }
                if (!r.IsNull("RackId")) { k.Racks++; if (IsTrue(r, "IsA0Rack")) k.HasA0 = true; }
                string st = Cell(r, "RackStatus");
                if (st == "NO_IFS_MAP" || st == "NO_WH_LOCATION") k.NeedsIfsLocation = true;
            }
            return map;
        }

        /// <summary>Mỗi Kho một dòng: vùng trước → sau, số Rack, rack A0, và còn thiếu Location IFS hay không.</summary>
        private static string Summarize(List<int> ids, Dictionary<int, KhoState> before, DataTable afterTable, string area)
        {
            Dictionary<int, KhoState> after = Snapshot(afterTable);
            var sb = new StringBuilder();
            bool needLocation = false;
            foreach (int id in ids)
            {
                KhoState b, a;
                before.TryGetValue(id, out b); after.TryGetValue(id, out a);
                string name = a != null ? a.Name : (b != null ? b.Name : "Kho " + id);
                string oldArea = b == null || b.Area.Length == 0 ? "(chưa gán)" : b.Area;
                string newArea = a == null || a.Area.Length == 0 ? "(chưa gán)" : a.Area;
                if (oldArea == newArea)
                    sb.Append("• " + name + ": đã thuộc vùng " + newArea + ", vùng không đổi");
                else
                    sb.Append("• " + name + ": " + oldArea + " → " + newArea);
                if (a != null)
                {
                    sb.Append("; " + a.Racks + " Rack" + (a.HasA0 && (b == null || !b.HasA0) ? " (đã tạo rack ảo A0)" : string.Empty));
                    if (a.NeedsIfsLocation) needLocation = true;
                }
                sb.AppendLine();
            }
            if (needLocation)
            {
                sb.AppendLine();
                sb.AppendLine("Một số Kho vẫn \"chưa sẵn sàng\" vì chưa map Kho IFS / Location IFS. Đó là bước riêng: bấm \"Map Kho ↔ Location IFS…\" (gán vùng không thay được bước này).");
            }
            return sb.ToString();
        }

        private void Fail(string caption, Exception ex)
        {
            string message = ex.GetBaseException().Message;
            SetStatus(caption + " thất bại: " + message, true);
            XtraMessageBox.Show(this, message, caption, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        private sealed class AssignDialog : XtraForm
        {
            private readonly ComboBoxEdit _area = new ComboBoxEdit();

            public string AreaCode { get; private set; }

            public AssignDialog(int warehouseCount, string currentArea)
            {
                Text = "Gán vùng cho " + warehouseCount + " Kho";
                StartPosition = FormStartPosition.CenterParent;
                FormBorderStyle = FormBorderStyle.FixedDialog;
                MaximizeBox = false; MinimizeBox = false;
                ClientSize = new Size(560, 190);

                _area.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
                _area.Properties.Items.AddRange(new object[] { "PART", "WIP", "FG" });
                int idx = _area.Properties.Items.IndexOf((currentArea ?? string.Empty).ToUpperInvariant());
                _area.SelectedIndex = idx >= 0 ? idx : 0;

                Controls.Add(new LabelControl { Text = "Vùng kho:", Location = new Point(12, 23), AutoSizeMode = LabelAutoSizeMode.None, Width = 150 });
                _area.Location = new Point(170, 20); _area.Width = 378;
                Controls.Add(_area);

                Controls.Add(new LabelControl
                {
                    Text = "Vùng gán cho cả Kho: mọi Rack (kể cả rack ảo A0) và Slot của Kho theo vùng này; Rack / Slot thêm sau cũng kế thừa. "
                         + "PART: nhận linh kiện từ PO. WIP: linh kiện chuyển sang sản xuất. FG: thành phẩm. "
                         + "Kho đang có tồn ở Location của nó thì không đổi vùng được.",
                    AutoSizeMode = LabelAutoSizeMode.None, Location = new Point(12, 60), Size = new Size(536, 70)
                });

                var ok = new SimpleButton { Text = "Lưu", Width = 90, Location = new Point(360, 146) };
                var cancel = new SimpleButton { Text = "Hủy", Width = 90, Location = new Point(460, 146), DialogResult = DialogResult.Cancel };
                ok.Click += (s, e) => { AreaCode = Convert.ToString(_area.SelectedItem); DialogResult = DialogResult.OK; };
                Controls.Add(ok); Controls.Add(cancel);
                CancelButton = cancel;
            }
        }
    }
}
