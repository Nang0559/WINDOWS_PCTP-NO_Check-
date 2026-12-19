using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Mã hàng theo chuyền (IFS Production Line by Part) của một Site.
    /// Xem toàn bộ dữ liệu đã đồng bộ từ IFS (kể cả mã IFS đã gỡ) và cho phép PC-TP điều chỉnh riêng:
    /// THÊM (ALLOW) mã IFS không có, hoặc CHẶN (BLOCK) mã IFS có. Điều chỉnh chỉ lưu trong FVN_PCTP (MES.FVN_ProductionLinePartOverride),
    /// KHÔNG ghi ngược IFS và đồng bộ không ghi đè. Upload kế hoạch sản xuất kiểm tra theo kết quả sau điều chỉnh.
    /// </summary>
    public sealed class FormProductionLinePart : XtraForm
    {
        private const string AllLines = "(Tất cả chuyền)";
        private string _site;
        private readonly ProductionLinePartService _service;
        // Form master theo Site: mọi lệnh gọi service truyền _site tường minh và quyền kiểm theo đúng Site đó,
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteLookupEdit _siteLookup = new FvnSiteLookupEdit { SyncActiveSite = false };
        private FvnConsoleScreenFrame _frame;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly ComboBoxEdit _line = new ComboBoxEdit { Width = 190 };
        private readonly ComboBoxEdit _source = new ComboBoxEdit { Width = 190 };
        private readonly TextEdit _search = new TextEdit { Width = 170 };
        private readonly LabelControl _note = new LabelControl
        {
            Dock = DockStyle.Top, Height = 28, AutoSizeMode = LabelAutoSizeMode.None,
            Text = "Dữ liệu gốc từ IFS (chỉ đọc). Điều chỉnh MES chỉ áp dụng ở PC-TP, không sửa ngược IFS; đồng bộ IFS không xóa điều chỉnh."
        };
        private readonly List<string> _lineCodes = new List<string>();
        private DataTable _parts;
        private bool _loading;
        private bool CanConfigure { get { return UserSession.Current != null && UserSession.Current.HasPermission(ProductionLinePartService.Function, "CREATE"); } }

        private static readonly string[][] SourceChoices =
        {
            new[] { "", "(Tất cả nguồn)" },
            new[] { "IFS", "Từ IFS" },
            new[] { "MES_ALLOW", "MES thêm (ALLOW)" },
            new[] { "MES_BLOCK", "MES chặn (BLOCK)" },
            new[] { "IFS_RETIRED", "IFS đã gỡ" },
            new[] { "NOT_EFFECTIVE", "Không được sản xuất" }
        };

        public FormProductionLinePart(string siteCode)
            : this(siteCode, new ProductionLinePartService(new ProductionLinePartRepository())) { }

        public FormProductionLinePart(string siteCode, ProductionLinePartService service)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            _site = siteCode.Trim().ToUpperInvariant();
            _service = service ?? throw new ArgumentNullException("service");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Mã hàng theo chuyền - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1280, 700);
            BuildUi();
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            FvnConsoleScreen.StyleGrid(_grid, _view);
            _view.DoubleClick += (s, e) => EditFocused();
            _view.RowStyle += OnRowStyle;

            _siteLookup.Width = 150;
            _siteLookup.LoadForFunction(ProductionLinePartService.Function, false, _site);
            if (!string.IsNullOrEmpty(_siteLookup.SiteCode)) _site = _siteLookup.SiteCode.ToUpperInvariant();
            _siteLookup.SiteChanged += (s, e) =>
            {
                if (string.IsNullOrEmpty(_siteLookup.SiteCode)) return;
                _site = _siteLookup.SiteCode.ToUpperInvariant();
                Text = "Mã hàng theo chuyền - Site " + _site;
                Reload();
            };

            _line.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _source.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            foreach (var c in SourceChoices) _source.Properties.Items.Add(c[1]);
            _source.SelectedIndex = 0;
            _search.Properties.NullValuePrompt = "Tìm mã hàng…";
            _line.SelectedIndexChanged += (s, e) => { if (!_loading) ApplyFilter(); };
            _source.SelectedIndexChanged += (s, e) => { if (!_loading) ApplyFilter(); };
            _search.EditValueChanged += (s, e) => { if (!_loading) ApplyFilter(); };

            var reload = new SimpleButton(); FvnConsoleScreen.StyleButton(reload, "TẢI LẠI", 90, (s, e) => Reload());
            var sync = new SimpleButton();
            FvnConsoleScreen.StyleButton(sync, "ĐỒNG BỘ IFS…", 120, (s, e) =>
            {
                using (var form = new PCTP.Modules.IfsSync.FormIfsSync()) form.ShowDialog(this);
                Reload();
            });
            var add = new SimpleButton(); FvnConsoleScreen.StyleButton(add, "THÊM / CHẶN MÃ…", 140, (s, e) => AddOverride(), CanConfigure);
            var edit = new SimpleButton(); FvnConsoleScreen.StyleButton(edit, "SỬA ĐIỀU CHỈNH…", 140, (s, e) => EditFocused(), CanConfigure);
            var remove = new SimpleButton(); FvnConsoleScreen.StyleButton(remove, "BỎ ĐIỀU CHỈNH", 120, (s, e) => RemoveFocused(), CanConfigure);
            var history = new SimpleButton(); FvnConsoleScreen.StyleButton(history, "LỊCH SỬ…", 90, (s, e) => ShowHistory());
            string tip = CanConfigure ? "Điều chỉnh chỉ áp dụng ở PC-TP, không ghi ngược IFS." : "Bạn chỉ có quyền xem; cần " + ProductionLinePartService.Function + " / CREATE.";
            add.ToolTip = tip; edit.ToolTip = tip; remove.ToolTip = tip;

            var filter = FvnConsoleScreen.CreateFilterCard(
                FvnConsoleScreen.Caption("Site"), _siteLookup, FvnConsoleScreen.Caption("Chuyền"), _line,
                FvnConsoleScreen.Caption("Nguồn"), _source, _search, reload, sync, add, edit, remove, history);

            _note.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            var gridCard = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1) };
            gridCard.Controls.Add(_grid);
            var body = new Panel { Dock = DockStyle.Fill, BackColor = FvnConsoleTheme.Background };
            body.Controls.Add(gridCard);
            body.Controls.Add(_note);

            _frame = FvnConsoleScreen.Compose(this,
                "MÃ HÀNG THEO CHUYỀN (IFS PRODUCTION LINE BY PART)",
                "Xem dữ liệu đồng bộ từ IFS và điều chỉnh riêng ở PC-TP | Upload kế hoạch kiểm tra theo kết quả sau điều chỉnh",
                filter, FvnConsoleScreen.FilterCardHeight, body);
            if (_siteLookup.SiteCount == 0)
                SetStatus(string.IsNullOrEmpty(_siteLookup.LastError)
                    ? "Không tìm thấy Site trong phạm vi được cấp cho tài khoản." : _siteLookup.LastError, true);
        }

        private void SetStatus(string text, bool error) { if (_frame != null) _frame.SetStatus(text, error); }

        private void OnRowStyle(object sender, RowStyleEventArgs e)
        {
            var rv = e.RowHandle >= 0 ? _view.GetRow(e.RowHandle) as DataRowView : null;
            if (rv == null) return;
            switch (Convert.ToString(rv["SourceCode"]))
            {
                case "MES_ALLOW": e.Appearance.BackColor = Color.FromArgb(220, 240, 255); break;
                case "MES_BLOCK": e.Appearance.BackColor = Color.FromArgb(255, 226, 226); break;
                case "IFS_RETIRED": e.Appearance.BackColor = Color.FromArgb(235, 235, 235); e.Appearance.ForeColor = Color.DimGray; break;
            }
        }

        private void Reload()
        {
            if (string.IsNullOrEmpty(_site)) return;
            try
            {
                _frame.SetRuntime("Site " + _site, true);
                DataTable lines = _service.ListLines(_site);
                _parts = _service.ListParts(_site);
                string keepLine = SelectedLine;
                _loading = true;
                try
                {
                    _lineCodes.Clear(); _line.Properties.Items.Clear();
                    _lineCodes.Add(null); _line.Properties.Items.Add(AllLines);
                    foreach (DataRow r in lines.Rows)
                    {
                        string code = Convert.ToString(r["ProductionLineCode"]);
                        string desc = r.IsNull("Description") ? string.Empty : Convert.ToString(r["Description"]).Trim();
                        _lineCodes.Add(code);
                        _line.Properties.Items.Add(code + (desc.Length > 0 ? " — " + desc : string.Empty) + "  [" + Convert.ToInt32(r["PartCount"]) + " mã]");
                    }
                    int idx = keepLine == null ? 0 : _lineCodes.FindIndex(c => string.Equals(c, keepLine, StringComparison.OrdinalIgnoreCase));
                    _line.SelectedIndex = idx < 0 ? 0 : idx;
                }
                finally { _loading = false; }
                ApplyFilter();

                int empty = lines.Rows.Cast<DataRow>().Count(r => Convert.ToInt32(r["PartCount"]) == 0 && Convert.ToBoolean(r["HasActiveLotMap"]) && Convert.ToBoolean(r["LineIsActive"]));
                int overrides = _parts.Rows.Cast<DataRow>().Count(r => !r.IsNull("OverrideAction"));
                SetStatus(lines.Rows.Count == 0
                    ? "Site " + _site + " chưa có chuyền IFS. Đồng bộ PRODUCTION_LINE rồi PRODUCTION_LINE_PART."
                    : lines.Rows.Count + " chuyền, " + _parts.Rows.Count + " dòng mã hàng, " + overrides + " điều chỉnh MES" +
                      (empty > 0 ? "; " + empty + " chuyền đã map LOT nhưng chưa có mã hàng nào được phép (upload kế hoạch bị từ chối)." : "."),
                    lines.Rows.Count == 0 || empty > 0);
            }
            catch (Exception ex) { SetStatus("Không tải được (đã chạy migration 173 / 174 / 175 chưa?): " + ex.GetBaseException().Message, true); }
        }

        private string SelectedLine
        {
            get { int i = _line.SelectedIndex; return i > 0 && i < _lineCodes.Count ? _lineCodes[i] : null; }
        }

        private void ApplyFilter()
        {
            if (_parts == null) return;
            var parts = new List<string>();
            string line = SelectedLine;
            if (line != null) parts.Add("ProductionLineCode = '" + line.Replace("'", "''") + "'");
            int s = _source.SelectedIndex;
            string src = s > 0 ? SourceChoices[s][0] : null;
            if (src == "NOT_EFFECTIVE") parts.Add("IsEffective = 0");
            else if (src != null) parts.Add("SourceCode = '" + src + "'");
            string q = (_search.Text ?? string.Empty).Trim().Replace("'", "''").Replace("[", "[[]").Replace("%", "[%]").Replace("*", "[*]");
            if (q.Length > 0) parts.Add("PartNo LIKE '%" + q + "%'");
            _parts.DefaultView.RowFilter = string.Join(" AND ", parts);
            _grid.DataSource = _parts.DefaultView;
            Cap("ProductionLineCode", "Chuyền"); Cap("PartNo", "Mã hàng"); Cap("SourceCode", "Nguồn");
            Cap("IsEffective", "Được sản xuất"); Cap("IfsPresent", "IFS đang có"); Cap("IfsSyncedAtUtc", "Đồng bộ IFS (UTC)");
            Cap("OverrideAction", "Điều chỉnh MES"); Cap("OverrideReason", "Lý do"); Cap("OverrideBy", "Người sửa"); Cap("OverrideAtUtc", "Sửa lúc (UTC)");
            _view.BestFitColumns();
        }

        private void Cap(string field, string caption) { var c = _view.Columns[field]; if (c != null) c.Caption = caption; }

        private new DataRow Focused() { var rv = _view.GetFocusedRow() as DataRowView; return rv == null ? null : rv.Row; }
        private static string Str(DataRow r, string c) { return r.IsNull(c) ? string.Empty : Convert.ToString(r[c]).Trim(); }

        private void AddOverride()
        {
            DataRow row = Focused();
            Open(SelectedLine ?? (row == null ? null : Str(row, "ProductionLineCode")), null, null, null, true);
        }

        private void EditFocused()
        {
            if (!CanConfigure) return;
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            Open(Str(row, "ProductionLineCode"), Str(row, "PartNo"), Str(row, "OverrideAction"), Str(row, "OverrideReason"), false);
        }

        private void Open(string line, string part, string action, string reason, bool isNew)
        {
            try
            {
                var lines = _lineCodes.Where(c => c != null).ToList();
                if (lines.Count == 0) { SetStatus("Site chưa có chuyền nào.", true); return; }
                using (var dlg = new OverrideDialog(lines, line, part, action, reason, isNew))
                {
                    if (dlg.ShowDialog(this) != DialogResult.OK) return;
                    _service.SetOverride(_site, dlg.LineCode, dlg.PartNo, dlg.Action, dlg.Reason);
                }
                Reload();
                SetStatus("Đã lưu điều chỉnh MES (không ghi ngược IFS).", false);
            }
            catch (Exception ex) { Fail("Lưu điều chỉnh", ex); }
        }

        private void RemoveFocused()
        {
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            try
            {
                if (row.IsNull("OverrideAction")) { SetStatus("Dòng này không có điều chỉnh MES (đang theo IFS).", true); return; }
                string line = Str(row, "ProductionLineCode"), part = Str(row, "PartNo");
                if (XtraMessageBox.Show(this, "Bỏ điều chỉnh " + Str(row, "OverrideAction") + " của mã " + part + " trên chuyền " + line + "?\r\nMã sẽ quay về đúng theo IFS.",
                        Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                _service.RemoveOverride(_site, line, part);
                Reload();
                SetStatus("Đã bỏ điều chỉnh MES của " + part + " / " + line + ".", false);
            }
            catch (Exception ex) { Fail("Bỏ điều chỉnh", ex); }
        }

        private void ShowHistory()
        {
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            try
            {
                DataTable audit = _service.ListAudit(_site, Str(row, "ProductionLineCode"), Str(row, "PartNo"));
                string text = audit.Rows.Count == 0 ? "Chưa có thay đổi MES nào cho cặp này." :
                    string.Join("\r\n", audit.Rows.Cast<DataRow>().Select(r =>
                        Convert.ToDateTime(r["ChangedAtUtc"]).ToString("yyyy-MM-dd HH:mm") + " UTC | " + Str(r, "ChangedBy") + " | " + Str(r, "ChangeType") +
                        " " + Str(r, "OverrideAction") + " | " + Str(r, "Reason")));
                XtraMessageBox.Show(this, text, "Lịch sử " + Str(row, "PartNo") + " / " + Str(row, "ProductionLineCode"), MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex) { Fail("Xem lịch sử", ex); }
        }

        private void Fail(string caption, Exception ex)
        {
            string message = ex.GetBaseException().Message;
            SetStatus(caption + " thất bại: " + message, true);
            XtraMessageBox.Show(this, message, caption, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        private sealed class OverrideDialog : XtraForm
        {
            private readonly ComboBoxEdit _line = new ComboBoxEdit();
            private readonly TextEdit _part = new TextEdit();
            private readonly ComboBoxEdit _action = new ComboBoxEdit();
            private readonly MemoEdit _reason = new MemoEdit();
            public string LineCode { get; private set; }
            public string PartNo { get; private set; }
            public string Action { get; private set; }
            public string Reason { get; private set; }

            public OverrideDialog(IList<string> lines, string line, string part, string action, string reason, bool isNew)
            {
                Text = isNew ? "Thêm / chặn mã hàng theo chuyền" : "Sửa điều chỉnh MES";
                StartPosition = FormStartPosition.CenterParent;
                FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
                ClientSize = new Size(520, 300);
                Row(0, "Chuyền IFS:", _line);
                foreach (var l in lines) _line.Properties.Items.Add(l);
                _line.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
                Row(1, "Mã hàng (PartNo):", _part);
                Row(2, "Hành động:", _action);
                _action.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
                _action.Properties.Items.Add("ALLOW — cho phép sản xuất dù IFS không có");
                _action.Properties.Items.Add("BLOCK — chặn sản xuất dù IFS có");
                Controls.Add(new LabelControl { Text = "Lý do (bắt buộc):", Location = new Point(12, 107), Width = 140 });
                _reason.Location = new Point(160, 104); _reason.Size = new Size(348, 100); _reason.Properties.MaxLength = 400;
                Controls.Add(_reason);
                Controls.Add(new LabelControl
                {
                    Text = "Chỉ áp dụng ở PC-TP; không sửa dữ liệu IFS và không bị đồng bộ IFS ghi đè.",
                    Location = new Point(12, 214), AutoSizeMode = LabelAutoSizeMode.None, Size = new Size(496, 36),
                    Appearance = { ForeColor = Color.DarkSlateGray }
                });
                var ok = new SimpleButton { Text = "Lưu", Width = 90, Location = new Point(320, 260) };
                var cancel = new SimpleButton { Text = "Hủy", Width = 90, Location = new Point(418, 260), DialogResult = DialogResult.Cancel };
                ok.Click += (s, e) => Accept();
                Controls.Add(ok); Controls.Add(cancel); CancelButton = cancel;

                int li = line == null ? -1 : lines.ToList().FindIndex(c => string.Equals(c, line, StringComparison.OrdinalIgnoreCase));
                _line.SelectedIndex = li >= 0 ? li : (lines.Count == 1 ? 0 : -1);
                _part.Text = part ?? string.Empty;
                _action.SelectedIndex = string.Equals(action, "BLOCK", StringComparison.OrdinalIgnoreCase) ? 1 : 0;
                _reason.Text = reason ?? string.Empty;
                if (!isNew) { _line.Enabled = false; _part.Enabled = false; }
            }

            private void Row(int index, string caption, Control editor)
            {
                int y = 20 + index * 28;
                Controls.Add(new LabelControl { Text = caption, Location = new Point(12, y + 3), Width = 140 });
                editor.Location = new Point(160, y); editor.Width = 348;
                Controls.Add(editor);
            }

            private void Accept()
            {
                string part = (_part.Text ?? string.Empty).Trim();
                string reason = (_reason.Text ?? string.Empty).Trim();
                string error = _line.SelectedIndex < 0 ? "Chọn chuyền."
                    : part.Length == 0 ? "Nhập mã hàng."
                    : _action.SelectedIndex < 0 ? "Chọn hành động."
                    : reason.Length == 0 ? "Nhập lý do điều chỉnh." : null;
                if (error != null) { XtraMessageBox.Show(this, error, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
                LineCode = Convert.ToString(_line.Properties.Items[_line.SelectedIndex]);
                PartNo = part; Action = _action.SelectedIndex == 1 ? "BLOCK" : "ALLOW"; Reason = reason;
                DialogResult = DialogResult.OK;
            }
        }
    }
}
