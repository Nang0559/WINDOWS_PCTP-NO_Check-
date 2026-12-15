using DevExpress.Data.Filtering;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach.Repositories;
using DevExpress.XtraEditors.Controls;
using PCTP.Shared.Common;   // ★ THÊM — IUnitOfWork
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>
    /// Màn hình quản trị: bật/tắt bắt buộc FIFO theo Site / Area / Location / Mã hàng (migration 237).
    /// Quy tắc cụ thể nhất thắng; không có quy tắc nào = không buộc. UI dựng hoàn toàn bằng code.
    /// </summary>
    public partial class FormItemFifoConfig : XtraForm
    {
        private readonly FifoPolicyRepository _repo;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _gridView;
        private readonly DataTable _dt = new DataTable();
        private readonly bool _canCreate = Can("CREATE");
        private readonly bool _canEdit = Can("EDIT");
        private readonly bool _canDelete = Can("DELETE");

        public FormItemFifoConfig(string siteCode)
            : this(CreateRepo(siteCode))
        {
        }

        private static FifoPolicyRepository CreateRepo(string siteCode)
        {
            var provider = new SQLPROVIDER();
            return new FifoPolicyRepository(new PhieuSqlExecutor(provider), new UnitOfWork(provider), new SelectedSite(siteCode));
        }

        /// <summary>Site đã chọn khi mở màn hình, cố định suốt vòng đời form (đổi Site ở shell không làm lẫn dữ liệu).</summary>
        private sealed class SelectedSite : ISiteContext
        {
            public SelectedSite(string siteCode) { SiteCode = siteCode; }
            public string SiteCode { get; }
        }

        private static bool Can(string action)
        {
            var session = PCTP.Security.UserSession.Current;
            return session != null && session.HasPermission(FifoPolicyRepository.FunctionCode, action);
        }

        public FormItemFifoConfig(FifoPolicyRepository repo)
        {
            _repo = repo ?? throw new ArgumentNullException(nameof(repo));
            _gridView = FvnGridLocalizer.Attach(new GridView(_grid));
            BuildUI();
            Load += (s, e) => LoadData();
        }

        private void BuildUI()
        {
            Text = "Cấu hình bắt buộc FIFO - Site " + _repo.SiteCode;
            Size = new Size(1280, 640);
            StartPosition = FormStartPosition.CenterScreen;

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(4) };
            AddButton(bar, "Thêm quy tắc", 120, AddRules).Enabled = _canCreate;
            AddButton(bar, "Xóa dòng chọn", 120, DeleteRule).Enabled = _canDelete || _canCreate;
            AddButton(bar, "Làm mới", 90, () => { if (ConfirmDiscard()) LoadData(); });
            AddButton(bar, "Lưu", 90, Save).Enabled = _canCreate || _canEdit;
            AddButton(bar, "Kiểm tra áp dụng", 140, CheckEffective);
            AddButton(bar, "Lịch sử", 90, ShowHistory);
            AddButton(bar, "Đóng", 90, Close);

            var note = new LabelControl
            {
                Dock = DockStyle.Bottom, AutoSizeMode = LabelAutoSizeMode.None, Height = 40, Padding = new Padding(6, 2, 6, 2),
                Text = "Ưu tiên: Mã hàng+Location > Mã hàng+Area > Mã hàng > Location > Area > Cả Site; không có quy tắc = không buộc. " +
                       "Giao thành phẩm hiện CHỈ đọc quy tắc \"Mã hàng (cả Site)\"."
            };
            note.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;

            foreach (string c in new[] { "Scope", "SiteCode", "AreaCode", "LocationAreaCode", "LocationNo", "PartNo", "TenHang",
                         "Effective", "AppliesTo", "UpdatedBy" })
                _dt.Columns.Add(c, typeof(string));
            _dt.Columns.Add("EnforceFifo", typeof(bool));
            _dt.Columns.Add("UpdatedAt", typeof(DateTime));

            _grid.MainView = _gridView;
            _grid.ViewCollection.Add(_gridView);
            _gridView.OptionsView.ShowGroupPanel = false;
            _gridView.OptionsView.ColumnAutoWidth = false;
            _gridView.OptionsView.ShowAutoFilterRow = true;
            _gridView.OptionsBehavior.AutoPopulateColumns = false;
            AddColumn("Scope", "Phạm vi", 150);
            AddColumn("SiteCode", "Site", 60);
            AddColumn("AreaCode", "Area", 60);
            AddColumn("LocationNo", "Location", 130);
            AddColumn("PartNo", "Mã hàng", 140);
            AddColumn("TenHang", "Tên hàng", 200);
            GridColumn enforce = AddColumn("EnforceFifo", "Bắt buộc FIFO", 95);
            enforce.OptionsColumn.AllowEdit = true;
            var check = new RepositoryItemCheckEdit();
            check.EditValueChanged += (s, e) => _gridView.PostEditor();
            _grid.RepositoryItems.Add(check);
            enforce.ColumnEdit = check;
            AddColumn("Effective", "Áp dụng thực tế", 230);
            AddColumn("AppliesTo", "Hiệu lực tại", 230);
            GridColumn updated = AddColumn("UpdatedAt", "Cập nhật lúc", 120);
            updated.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
            updated.DisplayFormat.FormatString = "dd/MM/yyyy HH:mm";
            AddColumn("UpdatedBy", "Người cập nhật", 110);
            // Dòng mới (chưa lưu) cần quyền CREATE; sửa dòng đã có cần quyền EDIT.
            _gridView.ShowingEditor += (s, e) =>
            {
                DataRow row = _gridView.GetFocusedDataRow();
                e.Cancel = row == null || !(row.RowState == DataRowState.Added ? _canCreate : _canEdit);
            };
            _gridView.CellValueChanged += (s, e) => { if (e.Column.FieldName == "EnforceFifo") RefreshEffective(); };
            _grid.DataSource = _dt;

            Controls.Add(_grid);
            Controls.Add(note);
            Controls.Add(bar);
        }

        private static SimpleButton AddButton(Control bar, string text, int width, Action action)
        {
            var button = new SimpleButton { Text = text, Width = width, Height = 28 };
            button.Click += (s, e) => action();
            bar.Controls.Add(button);
            return button;
        }

        private GridColumn AddColumn(string field, string caption, int width)
        {
            GridColumn column = _gridView.Columns.AddField(field);
            column.Caption = caption;
            column.Width = width;
            column.Visible = true;
            column.OptionsColumn.AllowEdit = false;
            return column;
        }

        private static string Value(DataRow row, string column)
        {
            return row.IsNull(column) || Convert.ToString(row[column]).Trim().Length == 0 ? null : Convert.ToString(row[column]).Trim();
        }

        private static FifoRule ToRule(DataRow row)
        {
            return new FifoRule
            {
                AreaCode = Value(row, "AreaCode"), LocationAreaCode = Value(row, "LocationAreaCode"),
                LocationNo = Value(row, "LocationNo"), PartNo = Value(row, "PartNo"),
                Enforce = !row.IsNull("EnforceFifo") && (bool)row["EnforceFifo"]
            };
        }

        private void LoadData()
        {
            try
            {
                DataTable data = _repo.GetRules();
                _dt.BeginLoadData();
                _dt.Rows.Clear();
                foreach (DataRow source in data.Rows)
                {
                    DataRow row = _dt.NewRow();
                    foreach (DataColumn column in data.Columns)
                        if (_dt.Columns.Contains(column.ColumnName)) row[column.ColumnName] = source[column];
                    row["Scope"] = FifoPolicyRules.ScopeName(FifoPolicyRules.Level(ToRule(row)));
                    _dt.Rows.Add(row);
                }
                _dt.EndLoadData();
                RefreshEffective();
                _dt.AcceptChanges();
            }
            catch (Exception ex) { ShowError("Lỗi tải cấu hình FIFO", ex); }
        }

        /// <summary>Cột "Áp dụng thực tế": giá trị của quy tắc và số quy tắc cụ thể hơn đang cho kết quả ngược lại.</summary>
        private void RefreshEffective()
        {
            var rows = _dt.Rows.Cast<DataRow>().Where(r => r.RowState != DataRowState.Deleted).ToList();
            var rules = rows.Select(ToRule).ToList();
            for (int i = 0; i < rows.Count; i++)
            {
                int over = FifoPolicyRules.OverrideCount(rules[i], rules);
                string text = (rules[i].Enforce ? "BẬT" : "TẮT") +
                    (over == 0 ? string.Empty : " - trừ " + over + " quy tắc cụ thể hơn đang " + (rules[i].Enforce ? "TẮT" : "BẬT"));
                string applies = FifoPolicyRules.AppliesTo(rules[i]);
                // Chỉ ghi khi đổi để dòng chưa sửa không bị đánh dấu "Modified".
                bool unchanged = rows[i].RowState == DataRowState.Unchanged;
                if (Value(rows[i], "Effective") != text) rows[i]["Effective"] = text;
                if (Value(rows[i], "AppliesTo") != applies) rows[i]["AppliesTo"] = applies;
                if (unchanged && rows[i].RowState == DataRowState.Modified && !IsEnforceChanged(rows[i])) rows[i].AcceptChanges();
            }
        }

        private static bool IsEnforceChanged(DataRow row)
        {
            return row.HasVersion(DataRowVersion.Original) &&
                !Equals(row["EnforceFifo", DataRowVersion.Original], row["EnforceFifo", DataRowVersion.Current]);
        }

        private List<DataRow> Pending()
        {
            return _dt.Rows.Cast<DataRow>()
                .Where(r => r.RowState == DataRowState.Added || (r.RowState == DataRowState.Modified && IsEnforceChanged(r))).ToList();
        }

        private bool ConfirmDiscard()
        {
            return Pending().Count == 0 || XtraMessageBox.Show(this, "Bỏ các thay đổi chưa lưu?", Text,
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
        }

        private void AddRules()
        {
            try
            {
                using (var form = new FormThemQuyTacFifo(_repo))
                {
                    if (form.ShowDialog(this) != DialogResult.OK) return;
                    int skipped = 0;
                    foreach (FifoRule rule in form.Rules)
                    {
                        bool exists = _dt.Rows.Cast<DataRow>().Any(r =>
                            string.Equals(Value(r, "AreaCode"), rule.AreaCode, StringComparison.OrdinalIgnoreCase) &&
                            string.Equals(Value(r, "LocationNo"), rule.LocationNo, StringComparison.OrdinalIgnoreCase) &&
                            string.Equals(Value(r, "PartNo"), rule.PartNo, StringComparison.OrdinalIgnoreCase));
                        if (exists) { skipped++; continue; }
                        DataRow row = _dt.NewRow();
                        row["Scope"] = FifoPolicyRules.ScopeName(FifoPolicyRules.Level(rule));
                        row["SiteCode"] = _repo.SiteCode;
                        row["AreaCode"] = (object)rule.AreaCode ?? DBNull.Value;
                        row["LocationAreaCode"] = (object)rule.LocationAreaCode ?? DBNull.Value;
                        row["LocationNo"] = (object)rule.LocationNo ?? DBNull.Value;
                        row["PartNo"] = (object)rule.PartNo ?? DBNull.Value;
                        string name;
                        if (rule.PartNo != null && form.PartNames.TryGetValue(rule.PartNo, out name)) row["TenHang"] = name;
                        row["EnforceFifo"] = rule.Enforce;
                        _dt.Rows.Add(row);
                    }
                    RefreshEffective();
                    if (skipped > 0)
                        XtraMessageBox.Show(this, "Bỏ qua " + skipped + " quy tắc đã có trong danh sách (sửa trực tiếp ô \"Bắt buộc FIFO\").", Text);
                }
            }
            catch (Exception ex) { ShowError("Lỗi thêm quy tắc", ex); }
        }

        private void DeleteRule()
        {
            DataRow row = _gridView.GetFocusedDataRow();
            if (row == null) return;
            if (row.RowState != DataRowState.Added && !_canDelete)
            {
                XtraMessageBox.Show(this, "Bạn không có quyền xóa quy tắc FIFO đã lưu.", Text);
                return;
            }
            if (XtraMessageBox.Show(this, "Xóa quy tắc \"" + row["Scope"] + "\" " + row["AreaCode"] + " " + row["LocationNo"] + " " + row["PartNo"] + "?",
                    "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                if (row.RowState != DataRowState.Added)
                    _repo.Delete(Value(row, "AreaCode"), Value(row, "LocationNo"), Value(row, "PartNo"));
                _dt.Rows.Remove(row);
                RefreshEffective();
            }
            catch (Exception ex) { ShowError("Lỗi xóa", ex); }
        }

        private void Save()
        {
            _gridView.CloseEditor();
            _gridView.UpdateCurrentRow();
            List<DataRow> pending = Pending();
            if (pending.Count == 0) { XtraMessageBox.Show(this, "Không có thay đổi cần lưu.", Text); return; }
            int saved = 0;
            try
            {
                foreach (DataRow row in pending)
                {
                    _repo.Save(Value(row, "AreaCode"), Value(row, "LocationNo"), Value(row, "PartNo"),
                        !row.IsNull("EnforceFifo") && (bool)row["EnforceFifo"], row.RowState == DataRowState.Added);
                    row.AcceptChanges();
                    saved++;
                }
                XtraMessageBox.Show(this, "Đã lưu " + saved + " quy tắc.", "Thành công");
                LoadData();
            }
            catch (Exception ex) { ShowError("Đã lưu " + saved + "/" + pending.Count + " quy tắc. Lỗi lưu quy tắc tiếp theo", ex); }
        }

        private void CheckEffective()
        {
            try
            {
                DataRow focused = _gridView.GetFocusedDataRow();
                using (var form = new FormKiemTraFifo(_repo, focused == null ? null : Value(focused, "LocationNo"),
                           focused == null ? null : Value(focused, "PartNo")))
                    form.ShowDialog(this);
            }
            catch (Exception ex) { ShowError("Lỗi kiểm tra", ex); }
        }

        private void ShowHistory()
        {
            try
            {
                using (var form = new XtraForm { Text = "Lịch sử cấu hình FIFO", Size = new Size(900, 500), StartPosition = FormStartPosition.CenterParent })
                {
                    var grid = new GridControl { Dock = DockStyle.Fill };
                    var view = FvnGridLocalizer.Attach(new GridView(grid));
                    grid.MainView = view;
                    grid.ViewCollection.Add(view);
                    view.OptionsBehavior.Editable = false;
                    view.OptionsView.ShowAutoFilterRow = true;
                    form.Controls.Add(grid);
                    grid.DataSource = _repo.GetHistory();
                    form.Load += (s, e) =>
                    {
                        if (view.Columns["ThoiGian"] == null) return;
                        view.Columns["ThoiGian"].DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                        view.Columns["ThoiGian"].DisplayFormat.FormatString = "dd/MM/yyyy HH:mm:ss";
                        view.BestFitColumns();
                    };
                    form.ShowDialog(this);
                }
            }
            catch (Exception ex) { ShowError("Lỗi tải lịch sử", ex); }
        }

        private void ShowError(string title, Exception ex)
        {
            XtraMessageBox.Show(this, title + ": " + ex.Message, "Lỗi", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }

    /// <summary>Chọn phạm vi trước, rồi chỉ hiện các ô cần cho phạm vi đó.</summary>
    internal sealed class FormThemQuyTacFifo : XtraForm
    {
        private readonly FifoPolicyRepository _repo;
        private readonly ComboBoxEdit _scope = new ComboBoxEdit();
        private readonly ComboBoxEdit _area = new ComboBoxEdit();
        private readonly LookUpEdit _location = new LookUpEdit();
        private readonly SimpleButton _pick = new SimpleButton { Text = "Chọn mã hàng..." };
        private readonly CheckEdit _enforce = new CheckEdit { Text = "Bắt buộc FIFO", Checked = true };
        private readonly DataTable _locations;
        private readonly List<string> _parts = new List<string>();
        private static readonly int[] Levels =
        {
            FifoPolicyRules.Site, FifoPolicyRules.Area, FifoPolicyRules.Location,
            FifoPolicyRules.Part, FifoPolicyRules.PartArea, FifoPolicyRules.PartLocation
        };

        public List<FifoRule> Rules { get; } = new List<FifoRule>();
        public Dictionary<string, string> PartNames { get; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        private int Level { get { return Levels[Math.Max(0, _scope.SelectedIndex)]; } }

        public FormThemQuyTacFifo(FifoPolicyRepository repo)
        {
            _repo = repo;
            _locations = repo.GetLocations();
            Text = "Thêm quy tắc FIFO - Site " + repo.SiteCode;
            Size = new Size(460, 300);
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;

            foreach (int level in Levels) _scope.Properties.Items.Add(FifoPolicyRules.ScopeName(level));
            _scope.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _area.Properties.Items.AddRange(new object[] { "PART", "WIP", "FG" });
            _area.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _area.SelectedIndex = 0;
            _location.Properties.DataSource = _locations;
            _location.Properties.DisplayMember = "LocationNo";
            _location.Properties.ValueMember = "LocationNo";
            _location.Properties.NullText = "(chọn Location)";
            _location.Properties.Columns.Add(new LookUpColumnInfo("LocationNo", "Location", 140));
            _location.Properties.Columns.Add(new LookUpColumnInfo("AreaCode", "Area", 60));

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 6, Padding = new Padding(10) };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 90));
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int i = 0; i < 6; i++) layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));
            AddRow(layout, 0, "Phạm vi", _scope);
            LabelControl areaLabel = AddRow(layout, 1, "Area", _area);
            LabelControl locationLabel = AddRow(layout, 2, "Location", _location);
            LabelControl partLabel = AddRow(layout, 3, "Mã hàng", _pick);
            AddRow(layout, 4, string.Empty, _enforce);
            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
            var cancel = new SimpleButton { Text = "Hủy", Width = 80, DialogResult = DialogResult.Cancel };
            var ok = new SimpleButton { Text = "Thêm", Width = 90 };
            ok.Click += (s, e) => Accept();
            buttons.Controls.Add(cancel);
            buttons.Controls.Add(ok);
            layout.Controls.Add(buttons, 1, 5);
            Controls.Add(layout);
            CancelButton = cancel;

            _pick.Click += (s, e) => PickParts();
            // Đổi phạm vi / Area / Location thì danh sách mã ứng viên đổi: bỏ lựa chọn cũ để không giữ mã của phạm vi khác.
            _area.SelectedIndexChanged += (s, e) => ClearParts();
            _location.EditValueChanged += (s, e) => ClearParts();
            _scope.SelectedIndexChanged += (s, e) =>
            {
                ClearParts();
                int level = Level;
                _area.Visible = areaLabel.Visible = level == FifoPolicyRules.Area || level == FifoPolicyRules.PartArea;
                _location.Visible = locationLabel.Visible = level == FifoPolicyRules.Location || level == FifoPolicyRules.PartLocation;
                _pick.Visible = partLabel.Visible = level <= FifoPolicyRules.Part;
            };
            _scope.SelectedIndex = Array.IndexOf(Levels, FifoPolicyRules.Part);
        }

        private void ClearParts()
        {
            if (_parts.Count == 0) return;
            _parts.Clear();
            _pick.Text = "Chọn mã hàng...";
        }

        private static LabelControl AddRow(TableLayoutPanel layout, int row, string caption, Control editor)
        {
            var label = new LabelControl { Text = caption, Padding = new Padding(0, 6, 0, 0) };
            editor.Dock = DockStyle.Top;
            layout.Controls.Add(label, 0, row);
            layout.Controls.Add(editor, 1, row);
            return label;
        }

        private void PickParts()
        {
            // Danh sách mã theo phạm vi đang chọn: Mã hàng+Area → mã thuộc Area (Accounting Group IFS), Mã hàng+Location → mã có tồn
            // ở Location, Mã hàng (cả Site) → mọi mã của Site. Chưa chọn Location thì không mở hộp chọn (không đoán phạm vi).
            string areaFilter, locationFilter;
            try
            {
                FifoPartScopeQuery.ScopeOf(Level, Convert.ToString(_area.EditValue), _location.EditValue as string,
                    out areaFilter, out locationFilter);
            }
            catch (ArgumentException ex)
            {
                XtraMessageBox.Show(this, ex.Message, Text);
                return;
            }

            DataTable parts;
            try { parts = _repo.GetParts(areaFilter, locationFilter); }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không tải được danh sách mã theo phạm vi: " + ex.GetBaseException().Message, Text);
                return;
            }

            using (var form = new FormChonMaHang(parts, FifoPartScopeQuery.Describe(_repo.SiteCode, areaFilter, locationFilter),
                       FifoPartScopeQuery.FilterCaption(areaFilter, locationFilter)))
            {
                if (form.ShowDialog(this) != DialogResult.OK) return;
                _parts.Clear();
                foreach (var item in form.SelectedItems)
                {
                    _parts.Add(item.Key);
                    PartNames[item.Key] = item.Value;
                }
                _pick.Text = _parts.Count == 1 ? _parts[0] : "Đã chọn " + _parts.Count + " mã hàng";
            }
        }

        private void Accept()
        {
            int level = Level;
            string area = level == FifoPolicyRules.Area || level == FifoPolicyRules.PartArea ? Convert.ToString(_area.EditValue) : null;
            string location = null, locationArea = null;
            if (level == FifoPolicyRules.Location || level == FifoPolicyRules.PartLocation)
            {
                location = _location.EditValue as string;
                if (string.IsNullOrWhiteSpace(location)) { XtraMessageBox.Show(this, "Chọn Location.", Text); return; }
                DataRow row = _locations.Rows.Cast<DataRow>().First(r => Convert.ToString(r["LocationNo"]) == location);
                locationArea = Convert.ToString(row["AreaCode"]);
            }
            if (level <= FifoPolicyRules.Part && _parts.Count == 0) { XtraMessageBox.Show(this, "Chọn ít nhất một mã hàng.", Text); return; }

            Rules.Clear();
            foreach (string part in level <= FifoPolicyRules.Part ? _parts : new List<string> { null })
                Rules.Add(new FifoRule { AreaCode = area, LocationNo = location, LocationAreaCode = locationArea, PartNo = part, Enforce = _enforce.Checked });
            DialogResult = DialogResult.OK;
        }
    }

    /// <summary>Mã X lấy từ Location Y: có bị buộc FIFO không và do quy tắc nào (theo cấu hình ĐÃ LƯU).</summary>
    internal sealed class FormKiemTraFifo : XtraForm
    {
        public FormKiemTraFifo(FifoPolicyRepository repo, string locationNo, string partNo)
        {
            Text = "Kiểm tra áp dụng FIFO (theo cấu hình đã lưu)";
            Size = new Size(520, 220);
            StartPosition = FormStartPosition.CenterParent;
            var location = new LookUpEdit { Dock = DockStyle.Top };
            location.Properties.DataSource = repo.GetLocations();
            location.Properties.DisplayMember = "LocationNo";
            location.Properties.ValueMember = "LocationNo";
            location.Properties.NullText = "(chọn Location lấy hàng)";
            location.EditValue = locationNo;
            var part = new TextEdit { Dock = DockStyle.Top, Text = partNo ?? string.Empty };
            part.Properties.NullValuePrompt = "Mã hàng";
            part.Properties.NullValuePromptShowForEmptyValue = true;
            var result = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None, Padding = new Padding(8) };
            var check = new SimpleButton { Text = "Kiểm tra", Dock = DockStyle.Bottom, Height = 32 };
            check.Click += (s, e) =>
            {
                try
                {
                    if (string.IsNullOrWhiteSpace(location.EditValue as string) || string.IsNullOrWhiteSpace(part.Text))
                    { result.Text = "Chọn Location và nhập mã hàng."; return; }
                    DataRow row = repo.Check((string)location.EditValue, part.Text).Rows[0];
                    result.Text = row.IsNull("RuleLevel")
                        ? "KHÔNG buộc FIFO (không có quy tắc nào khớp). Area: " + row["AreaCode"]
                        : (Convert.ToBoolean(row["EnforceFifo"]) ? "BẮT BUỘC FIFO" : "KHÔNG buộc FIFO") + " theo quy tắc \"" +
                          FifoPolicyRules.ScopeName(Convert.ToInt32(row["RuleLevel"])) + "\". Area: " + row["AreaCode"];
                }
                catch (Exception ex) { result.Text = ex.Message; }
            };
            Controls.Add(result);
            Controls.Add(part);
            Controls.Add(location);
            Controls.Add(check);
        }
    }

    // ════════════════════════════════════════════════════════════════════
    // Dialog chọn mã hàng — cho phép TICK chọn NHIỀU mã.
    // Lọc bằng ActiveFilterCriteria của GridView (không dựng lại DataTable) nên các
    // mã đã tick vẫn được giữ khi đổi từ khóa tìm kiếm.
    // ════════════════════════════════════════════════════════════════════
    internal sealed class FormChonMaHang : XtraForm
    {
        private const string ColChon = "_Chon";

        private readonly DataTable _dt;
        private readonly GridControl _grid;
        private readonly GridView _gridView;
        private readonly LabelControl _lblDem;
        private readonly SimpleButton _btnOk;

        /// <summary>Danh sách (Code, Name) đã chọn.</summary>
        public List<KeyValuePair<string, string>> SelectedItems { get; private set; }
            = new List<KeyValuePair<string, string>>();

        // Giữ tương thích code cũ: mã đầu tiên được chọn.
        public string SelectedItemCode => SelectedItems.Count > 0 ? SelectedItems[0].Key : null;
        public string SelectedItemName => SelectedItems.Count > 0 ? SelectedItems[0].Value : null;

        private const string ColInScope = "InScope";
        private readonly CheckEdit _onlyInScope = new CheckEdit { Checked = true };
        private string _keyword = string.Empty;
        private bool _hasScope;

        public FormChonMaHang(DataTable dsMaHang) : this(dsMaHang, null, null) { }

        /// <summary>
        /// scopeText: phạm vi ghi trên tiêu đề. filterCaption != null và bảng có cột InScope: hiện ô lọc phạm vi (mặc định bật),
        /// tắt ô này để thấy mọi mã của Site. Bảng có cột StockQty thì hiện cột Tồn.
        /// </summary>
        public FormChonMaHang(DataTable dsMaHang, string scopeText, string filterCaption)
        {
            _dt = dsMaHang ?? new DataTable();
            if (!_dt.Columns.Contains("Code")) _dt.Columns.Add("Code", typeof(string));
            if (!_dt.Columns.Contains("Name")) _dt.Columns.Add("Name", typeof(string));
            if (!_dt.Columns.Contains(ColChon))
            {
                var c = _dt.Columns.Add(ColChon, typeof(bool));
                c.DefaultValue = false;
                foreach (DataRow r in _dt.Rows) r[ColChon] = false;
            }

            _hasScope = filterCaption != null && _dt.Columns.Contains(ColInScope);
            this.Text = scopeText != null
                ? "Chọn Mã Hàng - " + scopeText + " (tick để chọn nhiều)"
                : "Chọn Mã Hàng (tick để chọn nhiều)";
            this.Size = new Size(660, 600);
            this.StartPosition = FormStartPosition.CenterParent;

            // ── Ô tìm kiếm ──────────────────────────────────────────
            var txtSearch = new TextEdit { Dock = DockStyle.Top };
            txtSearch.Properties.NullValuePrompt = "Nhập mã hoặc tên hàng để lọc...";
            txtSearch.Properties.NullValuePromptShowForEmptyValue = true;
            txtSearch.EditValueChanged += (s, e) => ApDungLoc(txtSearch.Text);

            PanelControl panelScope = null;
            if (_hasScope)
            {
                int inScope = _dt.AsEnumerable().Count(r => r[ColInScope] != DBNull.Value && (bool)r[ColInScope]);
                _onlyInScope.Text = filterCaption + "  (" + inScope + " / " + _dt.Rows.Count + " mã)";
                _onlyInScope.Dock = DockStyle.Fill;
                _onlyInScope.CheckedChanged += (s, e) =>
                {
                    if (_onlyInScope.Checked)
                    {
                        // Bật lọc theo phạm vi: bỏ tick các mã nằm ngoài phạm vi để "Đã chọn" khớp danh sách đang thấy.
                        foreach (DataRow r in _dt.Rows)
                            if (r[ColInScope] != DBNull.Value && !(bool)r[ColInScope]) r[ColChon] = false;
                    }
                    CapNhatDem();
                    CapNhatLoc();
                };
                panelScope = new PanelControl { Dock = DockStyle.Top, Height = 30, Padding = new Padding(6, 4, 6, 0) };
                panelScope.Controls.Add(_onlyInScope);
            }

            // ── Thanh nút chọn nhanh ────────────────────────────────
            var panelTools = new PanelControl { Dock = DockStyle.Top, Height = 40 };
            var btnChonLoc = new SimpleButton
            {
                Text = "Chọn tất cả (đang lọc)",
                Location = new Point(8, 6),
                Width = 160
            };
            btnChonLoc.Click += (s, e) => DatCheckDangLoc(true);
            var btnBoChon = new SimpleButton
            {
                Text = "Bỏ chọn tất cả",
                Location = new Point(btnChonLoc.Right + 8, 6),
                Width = 120
            };
            btnBoChon.Click += (s, e) => DatCheckTatCa(false);
            _lblDem = new LabelControl
            {
                Location = new Point(btnBoChon.Right + 12, 12),
                Text = "Đã chọn: 0"
            };
            panelTools.Controls.AddRange(new Control[] { btnChonLoc, btnBoChon, _lblDem });

            // ── Lưới ────────────────────────────────────────────────
            _grid = new GridControl { Dock = DockStyle.Fill, DataSource = _dt };
            _gridView = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.MainView = _gridView;
            _grid.ViewCollection.Add(_gridView);
            _gridView.OptionsView.ShowGroupPanel = false;
            _gridView.OptionsView.ColumnAutoWidth = false;
            _gridView.OptionsBehavior.Editable = true;   // chỉ cột tick được sửa

            var colChon = _gridView.Columns.AddField(ColChon);
            colChon.Caption = "Chọn";
            colChon.Visible = true;
            colChon.VisibleIndex = 0;
            colChon.Width = 60;
            var riCheck = new RepositoryItemCheckEdit();
            riCheck.CheckedChanged += (s, e) => { _gridView.PostEditor(); CapNhatDem(); };
            _grid.RepositoryItems.Add(riCheck);
            colChon.ColumnEdit = riCheck;

            var colCode = _gridView.Columns.AddField("Code");
            colCode.Caption = "Mã Hàng";
            colCode.Visible = true;
            colCode.VisibleIndex = 1;
            colCode.Width = 180;
            colCode.OptionsColumn.AllowEdit = false;

            var colName = _gridView.Columns.AddField("Name");
            colName.Caption = "Tên Hàng";
            colName.Visible = true;
            colName.VisibleIndex = 2;
            colName.Width = 260;
            colName.OptionsColumn.AllowEdit = false;

            if (_dt.Columns.Contains("StockQty"))
            {
                var colQty = _gridView.Columns.AddField("StockQty");
                colQty.Caption = "Tồn";
                colQty.Visible = true;
                colQty.VisibleIndex = 3;
                colQty.Width = 90;
                colQty.OptionsColumn.AllowEdit = false;
                colQty.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                colQty.DisplayFormat.FormatString = "#,##0.###";
            }
            // Lọc đã do ô lọc phạm vi điều khiển: không hiện thanh Filter "In Scope = Checked" của DevExpress.
            _gridView.OptionsView.ShowFilterPanelMode = DevExpress.XtraGrid.Views.Base.ShowFilterPanelMode.Never;
            if (_hasScope)
            {
                var colScope = _gridView.Columns.AddField(ColInScope);
                colScope.Visible = false;
            }

            // Bấm đúp vào dòng = đổi trạng thái tick
            _gridView.DoubleClick += (s, e) =>
            {
                int h = _gridView.FocusedRowHandle;
                if (h < 0) return;
                bool cur = Convert.ToBoolean(_gridView.GetRowCellValue(h, ColChon));
                _gridView.SetRowCellValue(h, ColChon, !cur);
                _gridView.PostEditor();
                CapNhatDem();
            };

            // ── Nút dưới ────────────────────────────────────────────
            var panelBottom = new PanelControl { Dock = DockStyle.Bottom, Height = 44 };
            _btnOk = new SimpleButton
            {
                Text = "Thêm đã chọn",
                Anchor = AnchorStyles.Top | AnchorStyles.Right,
                Width = 140,
                Height = 30
            };
            _btnOk.Click += (s, e) => XacNhan();
            var btnHuy = new SimpleButton
            {
                Text = "Hủy",
                Anchor = AnchorStyles.Top | AnchorStyles.Right,
                Width = 90,
                Height = 30,
                DialogResult = DialogResult.Cancel
            };
            panelBottom.Controls.AddRange(new Control[] { _btnOk, btnHuy });
            panelBottom.Resize += (s, e) =>
            {
                btnHuy.Location = new Point(panelBottom.Width - btnHuy.Width - 10, 7);
                _btnOk.Location = new Point(btnHuy.Left - _btnOk.Width - 8, 7);
            };
            btnHuy.Location = new Point(panelBottom.Width - btnHuy.Width - 10, 7);
            _btnOk.Location = new Point(btnHuy.Left - _btnOk.Width - 8, 7);
            this.CancelButton = btnHuy;

            this.Controls.Add(_grid);
            this.Controls.Add(panelBottom);
            this.Controls.Add(panelTools);
            if (panelScope != null) this.Controls.Add(panelScope);
            this.Controls.Add(txtSearch);
            CapNhatDem();
            CapNhatLoc();
        }

        // ── Lọc theo mã/tên, KHÔNG đụng tới trạng thái tick ───────────
        private void ApDungLoc(string keyword)
        {
            _keyword = (keyword ?? "").Trim();
            CapNhatLoc();
        }

        // Bộ lọc = (mã hoặc tên chứa từ khóa) VÀ (trong phạm vi, khi bật ô lọc phạm vi).
        private void CapNhatLoc()
        {
            CriteriaOperator criteria = null;
            if (_keyword.Length > 0)
                criteria = new GroupOperator(
                    GroupOperatorType.Or,
                    new FunctionOperator(FunctionOperatorType.Contains,
                        new OperandProperty("Code"), new OperandValue(_keyword)),
                    new FunctionOperator(FunctionOperatorType.Contains,
                        new OperandProperty("Name"), new OperandValue(_keyword)));
            if (_hasScope && _onlyInScope.Checked)
            {
                CriteriaOperator scope = new BinaryOperator(ColInScope, true, BinaryOperatorType.Equal);
                criteria = ReferenceEquals(criteria, null) ? scope : CriteriaOperator.And(criteria, scope);
            }
            _gridView.ActiveFilterCriteria = criteria;
        }

        // Tick/bỏ tick mọi dòng đang HIỂN THỊ sau khi lọc
        private void DatCheckDangLoc(bool value)
        {
            _gridView.CloseEditor();
            _gridView.BeginUpdate();
            try
            {
                for (int i = 0; i < _gridView.DataRowCount; i++)
                {
                    int src = _gridView.GetDataSourceRowIndex(i);
                    if (src >= 0) _dt.Rows[src][ColChon] = value;
                }
            }
            finally { _gridView.EndUpdate(); }
            CapNhatDem();
        }

        private void DatCheckTatCa(bool value)
        {
            _gridView.CloseEditor();
            _gridView.BeginUpdate();
            try { foreach (DataRow r in _dt.Rows) r[ColChon] = value; }
            finally { _gridView.EndUpdate(); }
            CapNhatDem();
        }

        private void CapNhatDem()
        {
            int n = _dt.AsEnumerable().Count(r => r[ColChon] != DBNull.Value && (bool)r[ColChon]);
            _lblDem.Text = $"Đã chọn: {n}";
            _btnOk.Text = n > 0 ? $"Thêm đã chọn ({n})" : "Thêm đã chọn";
        }

        private void XacNhan()
        {
            _gridView.CloseEditor();
            _gridView.UpdateCurrentRow();

            var ds = _dt.AsEnumerable()
                .Where(r => r[ColChon] != DBNull.Value && (bool)r[ColChon])
                .Select(r => new KeyValuePair<string, string>(
                    Convert.ToString(r["Code"]).Trim(),
                    Convert.ToString(r["Name"]).Trim()))
                .Where(kv => kv.Key.Length > 0)
                .ToList();

            // Chưa tick gì nhưng đang đứng ở 1 dòng -> coi như chọn dòng đó (giữ hành vi cũ)
            if (ds.Count == 0 && _gridView.FocusedRowHandle >= 0)
            {
                string code = (_gridView.GetFocusedRowCellDisplayText("Code") ?? "").Trim();
                string name = (_gridView.GetFocusedRowCellDisplayText("Name") ?? "").Trim();
                if (code.Length > 0) ds.Add(new KeyValuePair<string, string>(code, name));
            }

            if (ds.Count == 0)
            {
                XtraMessageBox.Show("Vui lòng tick chọn ít nhất một mã hàng.",
                    "Chưa chọn", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            SelectedItems = ds;
            this.DialogResult = DialogResult.OK;
            this.Close();
        }
    }

    internal static class DataTableExtensions
    {
        public static DataTable CopyToDataTable2(this System.Collections.Generic.IEnumerable<DataRow> rows)
        {
            var list = rows.ToList();
            if (list.Count == 0) return new DataTable();
            return list.CopyToDataTable();
        }
    }
}