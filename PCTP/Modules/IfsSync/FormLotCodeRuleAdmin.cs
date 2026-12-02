using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.IfsSync
{
    /// <summary>Administra reglas/versiones del código LOT de negocio; no cambia LotNo interno ni MaterialLotId.</summary>
    public sealed class FormLotCodeRuleAdmin : XtraForm
    {
        private readonly string _site;
        private readonly LotCodeRuleRepository _repository;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly TextEdit _ruleCode = new TextEdit { Width = 130 };
        private readonly TextEdit _ruleName = new TextEdit { Width = 230 };
        private readonly ComboBoxEdit _lotType = new ComboBoxEdit { Width = 90 };
        private readonly TextEdit _partNo = new TextEdit { Width = 150 };
        private readonly TextEdit _department = new TextEdit { Width = 60 };
        private readonly TextEdit _lineCode = new TextEdit { Width = 50 };
        private readonly TextEdit _template = new TextEdit { Width = 420 };
        private readonly ComboBoxEdit _dateFormat = new ComboBoxEdit { Width = 100 };
        private readonly TextEdit _sequenceWidth = new TextEdit { Width = 45, Text = "1" };
        private readonly ComboBoxEdit _sequenceReset = new ComboBoxEdit { Width = 155 };
        private readonly DateEdit _effectiveFrom = new DateEdit { Width = 120, EditValue = DateTime.Today };
        private readonly TextEdit _shift = new TextEdit { Width = 70 };
        private readonly TextEdit _machine = new TextEdit { Width = 90 };
        private readonly ComboBoxEdit _purpose = new ComboBoxEdit { Width = 70 };
        private readonly TextEdit _previewSequence = new TextEdit { Width = 45, Text = "1" };
        private readonly TextEdit _materialLotId = new TextEdit { Width = 100 };
        private readonly TextEdit _registerPartNo = new TextEdit { Width = 150 };
        private readonly TextEdit _internalLotNo = new TextEdit { Width = 220 };
        private readonly DateEdit _registerDate = new DateEdit { Width = 120, EditValue = DateTime.Today };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private long? _ruleId;
        private long? _versionId;
        private bool _selectedDraft;
        private bool _loading;

        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(LotCodeRuleRepository.FunctionCode, "EDIT"); }
        }

        public FormLotCodeRuleAdmin(string siteCode) : this(siteCode, new LotCodeRuleRepository()) { }

        public FormLotCodeRuleAdmin(string siteCode, LotCodeRuleRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(LotCodeRuleRepository.FunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _view = new GridView(_grid);
            Text = "Đăng ký / phát hành quy tắc mã LOT - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1450, 820);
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
            _view.FocusedRowChanged += (s, e) => LoadSelected();
            _view.DoubleClick += (s, e) => LoadSelected();

            foreach (var pair in new[] { Tuple.Create(_lotType, new[] { "RAW", "WIP", "FG", "PACK" }),
                Tuple.Create(_dateFormat, new[] { "ddMMyy", "yyMMdd", "yyyyMMdd", "MMddyy" }),
                Tuple.Create(_sequenceReset, new[] { "DAILY", "DAILY_SHIFT", "DAILY_MACHINE", "DAILY_PART", "DAILY_PART_SHIFT", "DAILY_PART_MACHINE", "DAILY_SHIFT_MACHINE", "GLOBAL" }),
                Tuple.Create(_purpose, new[] { "1", "2", "3" }) })
            {
                pair.Item1.Properties.Items.AddRange(pair.Item2);
            }
            _lotType.SelectedIndex = 2;
            _dateFormat.SelectedIndex = 0;
            _sequenceReset.SelectedIndex = 0;
            _purpose.SelectedIndex = 0;

            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6, 6, 6, 0) };
            toolbar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            toolbar.Controls.Add(Button("THÊM QUY TẮC", 130, (s, e) => NewRule()));
            toolbar.Controls.Add(Button("LƯU BẢN NHÁP", 130, (s, e) => SaveDraft()));
            toolbar.Controls.Add(Button("XEM TRƯỚC", 100, (s, e) => Preview()));
            toolbar.Controls.Add(Button("LOT CODE ĐÃ CẤP", 145, (s, e) => ShowIssuedCodes()));
            var validate = Button("KIỂM TRA", 100, (s, e) => Validate());
            var publish = Button("PHÁT HÀNH", 110, (s, e) => Publish());
            var retire = Button("NGỪNG HIỆU LỰC", 140, (s, e) => Retire());
            validate.Enabled = publish.Enabled = retire.Enabled = CanEdit;
            toolbar.Controls.Add(validate);
            toolbar.Controls.Add(publish);
            toolbar.Controls.Add(retire);

            var editor = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 160, Padding = new Padding(8), WrapContents = true };
            AddField(editor, "Mã rule", _ruleCode); AddField(editor, "Tên quy tắc", _ruleName);
            AddField(editor, "Loại LOT", _lotType); AddField(editor, "PartNo (trống = mọi mã)", _partNo);
            AddField(editor, "Bộ phận 4 ký tự (trống = mọi bộ phận)", _department); AddField(editor, "Chuyền 3 ký tự (trống = mọi chuyền)", _lineCode);
            AddField(editor, "Template", _template); AddField(editor, "Date format", _dateFormat);
            AddField(editor, "Độ rộng số lô", _sequenceWidth); AddField(editor, "Reset sequence", _sequenceReset);
            AddField(editor, "Hiệu lực từ", _effectiveFrom);

            var register = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 70, Padding = new Padding(8, 5, 8, 0), WrapContents = true };
            register.Controls.Add(new LabelControl { Text = "CẤP MÃ CHO LOT ĐÃ CÓ", Padding = new Padding(0, 8, 0, 0) });
            _materialLotId.Properties.ReadOnly = true;
            AddField(register, "MaterialLotId (tự tìm)", _materialLotId);
            AddField(register, "PartNo", _registerPartNo);
            AddField(register, "LotNo nội bộ", _internalLotNo);
            AddField(register, "Ngày", _registerDate);
            AddField(register, "Ca", _shift); AddField(register, "Máy", _machine);
            AddField(register, "Loại 1/2/3", _purpose); AddField(register, "Preview Seq", _previewSequence);
            register.Controls.Add(Button("ĐĂNG KÝ / CẤP MÃ", 160, (s, e) => RegisterExistingLot()));

            Controls.Add(_grid);
            Controls.Add(editor);
            Controls.Add(register);
            Controls.Add(toolbar);
            Controls.Add(_status);
            SetEditable(CanEdit);
        }

        private static void AddField(FlowLayoutPanel panel, string label, Control control)
        {
            var box = new FlowLayoutPanel { AutoSize = true, Height = 34, WrapContents = false, Margin = new Padding(3, 2, 8, 2) };
            box.Controls.Add(new LabelControl { Text = label, Padding = new Padding(0, 8, 4, 0), AutoSizeMode = LabelAutoSizeMode.Default });
            box.Controls.Add(control);
            panel.Controls.Add(box);
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var b = new SimpleButton { Text = text, Width = width, Height = 30 };
            b.Click += click;
            return b;
        }

        private static string Cell(DataRow row, string name)
        {
            return row != null && row.Table.Columns.Contains(name) && !row.IsNull(name) ? Convert.ToString(row[name]).Trim() : string.Empty;
        }

        private DataRow Current() { return _view.FocusedRowHandle < 0 ? null : _view.GetDataRow(_view.FocusedRowHandle); }

        private void NewRule()
        {
            _loading = true;
            _ruleId = _versionId = null;
            _selectedDraft = false;
            _ruleCode.Text = _ruleName.Text = _partNo.Text = _department.Text = _lineCode.Text = string.Empty;
            _template.Text = "[{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}";
            _lotType.SelectedItem = "FG";
            _dateFormat.SelectedItem = "ddMMyy";
            _sequenceReset.SelectedItem = "DAILY_SHIFT_MACHINE";
            _sequenceWidth.Text = "3";
            _effectiveFrom.DateTime = DateTime.Today;
            _loading = false;
            SetStatus("Quy tắc mới ở trạng thái DRAFT. Lưu, preview rồi mới phát hành.", false);
        }

        private void LoadSelected()
        {
            if (_loading) return;
            DataRow row = Current();
            if (row == null) return;
            _loading = true;
            _ruleId = ParseNullableLong(Cell(row, "RuleId"));
            _versionId = ParseNullableLong(Cell(row, "RuleVersionId"));
            _selectedDraft = Cell(row, "RuleStatus") == "DRAFT" || Cell(row, "RuleStatus") == "VALIDATED";
            _ruleCode.Text = Cell(row, "RuleCode");
            _ruleName.Text = Cell(row, "RuleName");
            _partNo.Text = Cell(row, "PartNo");
            _department.Text = Cell(row, "DepartmentCode");
            _lineCode.Text = Cell(row, "LotLineCode");
            _template.Text = Cell(row, "FormatTemplate");
            _lotType.SelectedItem = Cell(row, "LotType");
            _dateFormat.SelectedItem = Cell(row, "DateFormat");
            _sequenceReset.SelectedItem = Cell(row, "SequenceReset");
            _sequenceWidth.Text = Cell(row, "SequenceWidth");
            DateTime effective;
            if (DateTime.TryParse(Cell(row, "EffectiveFrom"), out effective)) _effectiveFrom.DateTime = effective;
            _loading = false;
            SetStatus("Rule " + Cell(row, "RuleCode") + " / V" + Cell(row, "VersionNo") + " / " + Cell(row, "RuleStatus")
                + ". Published version không sửa trực tiếp; LƯU sẽ tạo version mới.", false);
        }

        private void SaveDraft()
        {
            if (!CanEdit || _loading) return;
            try
            {
                int width;
                if (!int.TryParse(_sequenceWidth.Text, out width)) throw new InvalidOperationException("Độ rộng số lô phải là số 1..8.");
                string actor = Actor();
                var ids = _repository.SaveDraft(_site, _ruleId, _selectedDraft ? _versionId : null,
                    Convert.ToString(_lotType.SelectedItem), _partNo.Text, _ruleCode.Text, _ruleName.Text,
                    _template.Text, Convert.ToString(_dateFormat.SelectedItem), width,
                    Convert.ToString(_sequenceReset.SelectedItem), _effectiveFrom.DateTime, actor,
                    _department.Text, _lineCode.Text);
                _ruleId = ids.Item1; _versionId = ids.Item2; _selectedDraft = true;
                Reload();
                SetStatus("Đã lưu bản nháp RuleId=" + _ruleId + ", VersionId=" + _versionId + ". Chưa có hiệu lực cho LOT mới.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Preview()
        {
            try
            {
                if (!_versionId.HasValue)
                {
                    SaveDraft();
                    if (!_versionId.HasValue) return;
                }
                long sequence;
                if (!long.TryParse(_previewSequence.Text, out sequence) || sequence < 1) sequence = 1;
                string code = _repository.Preview(_versionId.Value, _registerDate.DateTime,
                    _shift.Text, _machine.Text, Convert.ToString(_purpose.SelectedItem), sequence);
                SetStatus("PREVIEW: " + code + " | Chưa cấp số / chưa phát hành.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Validate()
        {
            if (!CanEdit || !_versionId.HasValue) { SetStatus("Lưu bản nháp trước khi kiểm tra.", true); return; }
            try
            {
                _repository.Validate(_site, _versionId.Value, Actor());
                Reload();
                SetStatus("Version đạt kiểm tra (VALIDATED). Chưa có hiệu lực cho tới khi phát hành.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Publish()
        {
            if (!CanEdit || !_versionId.HasValue) { SetStatus("Lưu bản nháp trước khi phát hành.", true); return; }
            if (XtraMessageBox.Show(this, "Phát hành version này cho LOT mới từ ngày " + _effectiveFrom.DateTime.ToString("yyyy-MM-dd")
                + "? LOT đã tạo không bị đổi mã.", "Phát hành quy tắc LOT", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _repository.Publish(_site, _versionId.Value, Actor());
                Reload();
                SetStatus("Đã phát hành version. Quy tắc được áp dụng cho LOT mới theo ngày hiệu lực.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Retire()
        {
            if (!CanEdit || !_versionId.HasValue) return;
            if (XtraMessageBox.Show(this, "Ngừng sử dụng version đang chọn? Các LOT đã đăng ký giữ nguyên mã.", "Ngừng hiệu lực", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
            try { _repository.Retire(_site, _versionId.Value, Actor()); Reload(); SetStatus("Đã ngừng hiệu lực version.", false); }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void ShowIssuedCodes()
        {
            try
            {
                DataTable table = _repository.GetRegistrations(_site);
                var grid = new GridControl { Dock = DockStyle.Fill, DataSource = table.DefaultView };
                var view = new GridView(grid);
                grid.MainView = view;
                grid.ViewCollection.Add(view);
                view.OptionsBehavior.Editable = false;
                view.OptionsView.ShowAutoFilterRow = true;
                view.OptionsView.ColumnAutoWidth = false;
                foreach (string pair in new[] {
                    "MaterialLotId|MaterialLotId","PartNo|Inventory Part","InternalLotNo|LOT nội bộ 20 ký tự",
                    "ProductionLotCode|Mã LOT phát hành","LotType|Loại LOT","RequestDate|Ngày lô",
                    "RuleDepartmentCode|Bộ phận (rule)","RuleLotLineCode|Chuyền (rule)","ShiftCode|Ca","MachineCode|Máy","LotPurposeCode|Loại 1/2/3",
                    "SequenceNo|Số lô","RuleCode|Rule","VersionNo|Version",
                    "RegisteredBy|Người cấp","RegisteredAtUtc|Thời điểm cấp"
                })
                {
                    string[] p = pair.Split('|');
                    if (view.Columns[p[0]] != null) view.Columns[p[0]].Caption = p[1];
                }
                view.BestFitColumns();
                using (var form = new XtraForm
                {
                    Text = "Danh sách LOT code đã đăng ký / phát hành - Site " + _site,
                    StartPosition = FormStartPosition.CenterParent,
                    Size = new Size(1400, 650)
                })
                {
                    form.Controls.Add(grid);
                    form.ShowDialog(this);
                }
            }
            catch (Exception ex) { SetStatus("Không tải được danh sách LOT code: " + ex.GetBaseException().Message, true); }
        }

        private void RegisterExistingLot()
        {
            if (!CanEdit) return;
            long materialLotId;
            try
            {
                materialLotId = _repository.FindMaterialLotId(_site, _registerPartNo.Text, _internalLotNo.Text);
                _materialLotId.Text = materialLotId.ToString();
                DataTable result = _repository.RegisterExistingLot(_site, materialLotId, _registerDate.DateTime,
                    _shift.Text, _machine.Text, Convert.ToString(_purpose.SelectedItem), Actor());
                string code = result.Rows.Count > 0 && result.Columns.Contains("ProductionLotCode")
                    ? Convert.ToString(result.Rows[0]["ProductionLotCode"]) : "(đã đăng ký)";
                SetStatus("Đã đăng ký mã LOT: " + code + ". MaterialLotId=" + materialLotId, false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Reload()
        {
            try
            {
                _grid.DataSource = _repository.GetRules(_site).DefaultView;
                foreach (string pair in new[] {
                    "RuleCode|Mã rule","RuleName|Tên quy tắc","LotType|Loại LOT","PartNo|Inventory Part","DepartmentCode|Bộ phận","LotLineCode|Chuyền",
                    "VersionNo|Version","RuleStatus|Trạng thái","FormatTemplate|Template","DateFormat|Ngày",
                    "SequenceWidth|Độ rộng số","SequenceReset|Reset sequence","EffectiveFrom|Hiệu lực từ",
                    "PublishedAtUtc|Ngày phát hành","PublishedBy|Người phát hành"
                })
                {
                    string[] p = pair.Split('|');
                    if (_view.Columns[p[0]] != null) _view.Columns[p[0]].Caption = p[1];
                }
                foreach (string hidden in new[] { "SiteCode", "RuleId", "RuleVersionId", "IsEnabled", "CreatedBy", "CreatedAtUtc", "ModifiedBy", "ModifiedAtUtc", "VersionModifiedBy", "VersionModifiedAtUtc" })
                    if (_view.Columns[hidden] != null) _view.Columns[hidden].Visible = false;
                _view.BestFitColumns();
            }
            catch (Exception ex) { SetStatus("Không tải được rule LOT. Cần migration 154, 158 và 159: " + ex.GetBaseException().Message, true); }
        }

        private void SetEditable(bool enabled)
        {
            foreach (Control c in new Control[] { _ruleCode, _ruleName, _lotType, _partNo, _department, _lineCode, _template, _dateFormat, _sequenceWidth, _sequenceReset, _effectiveFrom })
                c.Enabled = enabled;
        }

        private static long? ParseNullableLong(string value)
        {
            long n;
            return long.TryParse(value, out n) ? (long?)n : null;
        }

        private static string Actor()
        {
            return UserSession.Current != null && !string.IsNullOrWhiteSpace(UserSession.Current.ActorCode)
                ? UserSession.Current.ActorCode : Environment.UserName;
        }

        private void SetStatus(string message, bool error)
        {
            _status.Text = message;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }
    }
}