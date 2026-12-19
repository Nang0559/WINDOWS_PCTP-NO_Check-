using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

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
        // Scope of a rule = Site (fixed by this screen) + LotType + Part + Department + Line; an empty choice means "all".
        // Part / Department / Line / Shift / Machine are standard lookups over the Site master data (FvnMasterDataDirectory): never typed by hand.
        private readonly FvnPartLookupEdit _partNo = new FvnPartLookupEdit { Width = 170, AllowEmpty = true };
        private readonly FvnDepartmentLookupEdit _department = new FvnDepartmentLookupEdit { Width = 190, AllowEmpty = true };
        private readonly FvnProductionLineLookupEdit _lineCode = new FvnProductionLineLookupEdit { Width = 150, AllowEmpty = true };
        private readonly LabelControl _scopeSummary = new LabelControl { Dock = DockStyle.Bottom, Height = 24, Padding = new Padding(10, 4, 0, 0) };
        private readonly TextEdit _template = new TextEdit { Width = 420 };
        private readonly ComboBoxEdit _dateFormat = new ComboBoxEdit { Width = 100 };
        private readonly TextEdit _sequenceWidth = new TextEdit { Width = 45, Text = "1" };
        private readonly ComboBoxEdit _sequenceReset = new ComboBoxEdit { Width = 155 };
        private readonly DateEdit _effectiveFrom = new DateEdit { Width = 120, EditValue = DateTime.Today };
        // "CẤP MÃ CHO LOT ĐÃ CÓ": registers an existing MaterialLot. Independent from the preview boxes below.
        private readonly FvnShiftLookupEdit _shift = new FvnShiftLookupEdit { Width = 120, AllowEmpty = true };
        private readonly FvnMachineLookupEdit _machine = new FvnMachineLookupEdit { Width = 210, AllowEmpty = true };
        private readonly ComboBoxEdit _purpose = new ComboBoxEdit { Width = 70 };
        private readonly TextEdit _materialLotId = new TextEdit { Width = 100 };
        private readonly FvnPartLookupEdit _registerPartNo = new FvnPartLookupEdit { Width = 170 };
        private readonly TextEdit _internalLotNo = new TextEdit { Width = 220 };
        private readonly DateEdit _registerDate = new DateEdit { Width = 120, EditValue = DateTime.Today };
        // "XEM TRƯỚC MÃ / TEM": sample inputs used only to render a code and a label; nothing is issued or stored.
        private readonly DateEdit _pvDate = new DateEdit { Width = 120, EditValue = DateTime.Today };
        private readonly FvnShiftLookupEdit _pvShift = new FvnShiftLookupEdit { Width = 120, AllowEmpty = true };
        private readonly FvnMachineLookupEdit _pvMachine = new FvnMachineLookupEdit { Width = 210, AllowEmpty = true };
        private readonly ComboBoxEdit _pvPurpose = new ComboBoxEdit { Width = 60 };
        private readonly TextEdit _pvSequence = new TextEdit { Width = 45, Text = "1" };
        private readonly FvnPartLookupEdit _pvPart = new FvnPartLookupEdit { Width = 170, AllowEmpty = true };
        private readonly TextEdit _pvQty = new TextEdit { Width = 60, Text = "100" };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 44, AutoSizeMode = LabelAutoSizeMode.Vertical, Padding = new Padding(10, 4, 10, 4) };
        private DataTable _scopeLookups = new DataTable();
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
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Đăng ký / phát hành quy tắc mã LOT - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1450, 820);
            BuildUi();
            Load += (s, e) => { LoadLookups(); Reload(); UpdateScopeSummary(); };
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
                Tuple.Create(_purpose, new[] { "1", "2", "3" }),
                Tuple.Create(_pvPurpose, new[] { "1", "2", "3" }) })
            {
                pair.Item1.Properties.Items.AddRange(pair.Item2);
            }
            _lotType.SelectedIndex = 2;
            _dateFormat.SelectedIndex = 0;
            _sequenceReset.SelectedIndex = 0;
            _purpose.SelectedIndex = 0;
            _pvPurpose.SelectedIndex = 0;

            // Line -> Department (each department belongs to exactly one line) -> Machine of the preview.
            _partNo.CodeChanged += (s, e) => UpdateScopeSummary();
            _department.CodeChanged += (s, e) => { SyncMachineScope(); UpdateScopeSummary(); };
            _lineCode.CodeChanged += (s, e) => { _department.LineFilter = _lineCode.Code; SyncMachineScope(); UpdateScopeSummary(); };
            _lotType.SelectedIndexChanged += (s, e) => UpdateScopeSummary();
            _status.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _scopeSummary.Appearance.ForeColor = Color.FromArgb(0, 70, 140);

            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6, 6, 6, 0) };
            toolbar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            toolbar.Controls.Add(Button("THÊM QUY TẮC", 130, (s, e) => NewRule()));
            toolbar.Controls.Add(Button("LƯU BẢN NHÁP", 130, (s, e) => SaveDraft()));
            toolbar.Controls.Add(Button("XEM TRƯỚC", 100, (s, e) => Preview()));
            toolbar.Controls.Add(Button("XEM TEM", 90, (s, e) => PreviewLabel()));
            toolbar.Controls.Add(Button("RULE ÁP DỤNG", 120, (s, e) => ShowApplicableRule()));
            toolbar.Controls.Add(Button("LOT CODE ĐÃ CẤP", 145, (s, e) => ShowIssuedCodes()));
            var validate = Button("KIỂM TRA", 100, (s, e) => Validate());
            var publish = Button("PHÁT HÀNH", 110, (s, e) => Publish());
            var retire = Button("NGỪNG HIỆU LỰC", 140, (s, e) => Retire());
            validate.Enabled = publish.Enabled = retire.Enabled = CanEdit;
            toolbar.Controls.Add(validate);
            toolbar.Controls.Add(publish);
            toolbar.Controls.Add(retire);

            var editor = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 150, Padding = new Padding(8), WrapContents = true };
            AddField(editor, "Mã rule", _ruleCode); AddField(editor, "Tên quy tắc", _ruleName);
            AddField(editor, "Loại LOT", _lotType); AddField(editor, "PartNo (trống = mọi mã)", _partNo);
            AddField(editor, "Chuyền (trống = mọi chuyền)", _lineCode); AddField(editor, "Bộ phận (trống = mọi bộ phận)", _department);
            AddField(editor, "Template", _template); AddField(editor, "Date format", _dateFormat);
            AddField(editor, "Độ rộng số lô", _sequenceWidth); AddField(editor, "Reset sequence", _sequenceReset);
            AddField(editor, "Hiệu lực từ", _effectiveFrom);

            // Preview of the business code and of the printed box label. Uses its own sample inputs (not the "existing LOT" boxes).
            var preview = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 84, Padding = new Padding(8, 5, 8, 0), WrapContents = true };
            preview.Controls.Add(new LabelControl { Text = "XEM TRƯỚC MÃ / TEM (dữ liệu mẫu, không cấp số)", Padding = new Padding(0, 8, 0, 0) });
            AddField(preview, "Ngày", _pvDate);
            AddField(preview, "Ca", _pvShift);
            AddField(preview, "Máy", _pvMachine);
            AddField(preview, "Loại 1/2/3", _pvPurpose);
            AddField(preview, "Số lô mẫu", _pvSequence);
            AddField(preview, "Part mẫu (khi rule áp dụng mọi part)", _pvPart);
            AddField(preview, "SL mẫu", _pvQty);
            preview.Controls.Add(Button("XEM MÃ", 80, (s, e) => Preview()));
            preview.Controls.Add(Button("XEM TEM", 80, (s, e) => PreviewLabel()));

            var register = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 80, Padding = new Padding(8, 5, 8, 0), WrapContents = true };
            register.Controls.Add(new LabelControl { Text = "CẤP MÃ CHO LOT ĐÃ CÓ", Padding = new Padding(0, 8, 0, 0) });
            _materialLotId.Properties.ReadOnly = true;
            AddField(register, "MaterialLotId (tự tìm)", _materialLotId);
            AddField(register, "PartNo", _registerPartNo);
            AddField(register, "LotNo nội bộ", _internalLotNo);
            AddField(register, "Ngày", _registerDate);
            AddField(register, "Ca", _shift); AddField(register, "Máy", _machine);
            AddField(register, "Loại 1/2/3", _purpose);
            register.Controls.Add(Button("ĐĂNG KÝ / CẤP MÃ", 160, (s, e) => RegisterExistingLot()));

            // Docking order: later bottom-docked controls sit closer to the bottom edge.
            Controls.Add(_grid);
            Controls.Add(editor);
            Controls.Add(_scopeSummary);
            Controls.Add(preview);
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
            _ruleCode.Text = _ruleName.Text = string.Empty;
            _lineCode.Code = _department.Code = _partNo.Code = string.Empty;   // line first: it filters the departments
            _template.Text = "[{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}";
            _lotType.SelectedItem = "FG";
            _dateFormat.SelectedItem = "ddMMyy";
            _sequenceReset.SelectedItem = "DAILY_SHIFT_MACHINE";
            _sequenceWidth.Text = "3";
            _effectiveFrom.DateTime = DateTime.Today;
            _loading = false;
            UpdateScopeSummary();
            SetStatus("Quy tắc mới ở trạng thái DRAFT. Chọn phạm vi (Part / Bộ phận / Chuyền, trống = tất cả), lưu, xem trước rồi mới phát hành.", false);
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
            _lineCode.Code = Cell(row, "LotLineCode");          // line first: it filters the departments
            _department.Code = Cell(row, "DepartmentCode");
            _partNo.Code = Cell(row, "PartNo");
            _template.Text = Cell(row, "FormatTemplate");
            _lotType.SelectedItem = Cell(row, "LotType");
            _dateFormat.SelectedItem = Cell(row, "DateFormat");
            _sequenceReset.SelectedItem = Cell(row, "SequenceReset");
            _sequenceWidth.Text = Cell(row, "SequenceWidth");
            DateTime effective;
            if (DateTime.TryParse(Cell(row, "EffectiveFrom"), out effective)) _effectiveFrom.DateTime = effective;
            _loading = false;
            UpdateScopeSummary();
            SetStatus("Rule " + Cell(row, "RuleCode") + " / V" + Cell(row, "VersionNo") + " / " + Cell(row, "RuleStatus")
                + ". Published version không sửa trực tiếp; LƯU sẽ tạo version mới.", false);
        }

        private void SaveDraft()
        {
            if (!CanEdit || _loading) return;
            try
            {
                EnsureScopeKnown();
                int width;
                if (!int.TryParse(_sequenceWidth.Text, out width)) throw new InvalidOperationException("Độ rộng số lô phải là số 1..8.");
                string actor = Actor();
                var ids = _repository.SaveDraft(_site, _ruleId, _selectedDraft ? _versionId : null,
                    Convert.ToString(_lotType.SelectedItem), _partNo.Code, _ruleCode.Text, _ruleName.Text,
                    _template.Text, Convert.ToString(_dateFormat.SelectedItem), width,
                    Convert.ToString(_sequenceReset.SelectedItem), _effectiveFrom.DateTime, actor,
                    _department.Code, _lineCode.Code);
                _ruleId = ids.Item1; _versionId = ids.Item2; _selectedDraft = true;
                Reload();
                SetStatus("Đã lưu bản nháp RuleId=" + _ruleId + ", VersionId=" + _versionId + ". Chưa có hiệu lực cho LOT mới.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        /// <summary>
        /// Renders the business LOT code of the SAVED version from the sample inputs of the preview panel.
        /// The machine is taken from the Department + Line scope (MES.FVN_ProductionLotMachineCodeMap) when the box is empty.
        /// Nothing is issued: no sequence is reserved and nothing is stored.
        /// </summary>
        private bool TryBuildPreview(out string code, out string part, out string machine)
        {
            code = part = machine = string.Empty;
            if (!_versionId.HasValue)
            {
                SaveDraft();
                if (!_versionId.HasValue) return false;
            }
            part = _partNo.Code.Length > 0 ? _partNo.Code : _pvPart.Code;
            machine = _pvMachine.Code;
            if (machine.Length == 0)
            {
                machine = MachineFor(_department.Code, _lineCode.Code);
                if (machine.Length > 0) _pvMachine.Code = machine;
            }
            if ((_template.Text.Contains("{Machine}") || _template.Text.Contains("{MachineNo}")) && machine.Length == 0)
            {
                SetStatus("Rule có đoạn Máy ({MachineNo}) nhưng chưa xác định được máy: chọn Bộ phận + Chuyền của Site (hệ thống tự lấy mã máy) hoặc chọn Máy ở khung XEM TRƯỚC.", true);
                return false;
            }
            long sequence;
            if (!long.TryParse(_pvSequence.Text, out sequence) || sequence < 1) sequence = 1;
            code = _repository.Preview(_versionId.Value, _pvDate.DateTime, _pvShift.Code, machine,
                Convert.ToString(_pvPurpose.SelectedItem), sequence, part);
            return true;
        }

        private void Preview()
        {
            try
            {
                string code, part, machine;
                if (!TryBuildPreview(out code, out part, out machine)) return;
                SetStatus("PREVIEW mã lô: " + code + "  (theo bản đã LƯU; Máy=" + (machine.Length == 0 ? "-" : machine)
                    + "). Chưa cấp số / chưa phát hành. LotNo nội bộ 20 ký tự vẫn do MES cấp riêng.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        /// <summary>
        /// Shows the box label (the same HandlingUnitLabelReport that FormHandlingUnitPacking prints) with the previewed LOT code.
        /// The QR / container / internal LotNo are placeholders and the page carries a watermark: it is a layout preview, not a label to use.
        /// </summary>
        private void PreviewLabel()
        {
            try
            {
                string code, part, machine;
                if (!TryBuildPreview(out code, out part, out machine)) return;
                decimal qty;
                if (!decimal.TryParse(_pvQty.Text, NumberStyles.Number, CultureInfo.InvariantCulture, out qty) || qty <= 0) qty = 1;
                var table = new DataTable();
                foreach (string column in new[] { "PartNo", "ProductionLotCode", "InternalLotNo", "PackedQty", "ContainerCode", "QrPayload" })
                    table.Columns.Add(column, typeof(string));
                table.Rows.Add(part.Length == 0 ? "(PartNo)" : part, code, "(MES tự cấp khi tạo LOT)",
                    qty.ToString("#,##0.###", CultureInfo.InvariantCulture), "(MẪU - chưa phát hành)",
                    PCTP.Shared.Labels.FvnLabelSampleQr.Build(PCTP.Shared.Labels.FvnLabelCodec.CategoryFg, PCTP.Shared.Labels.FvnLabelCodec.TypeCarton, part, code, qty));
                using (var report = new PCTP.Modules.MesPlanning.Reports.HandlingUnitLabelReport())
                {
                    report.DataSource = PCTP.Shared.Labels.MergedTemLabel.Prepare(table);
                    report.Watermark.Text = "MẪU XEM TRƯỚC";
                    new DevExpress.XtraReports.UI.ReportPrintTool(report).ShowPreviewDialog();
                }
                SetStatus("Tem mẫu với mã lô " + code + ". Đây là bản xem trước bố cục: QR / thùng / LotNo là giá trị giả, không ghi vào hệ thống. "
                    + "Tem thật được in ở màn Đóng gói LOT / QR thùng.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        /// <summary>Which published rule a LOT of the chosen LotType / Part / Department / Line would get on the preview date.</summary>
        private void ShowApplicableRule()
        {
            try
            {
                string scope = DescribeScope(_partNo.Code, _department.Code, _lineCode.Code);
                DataRow rule = _repository.ResolveApplicableRule(_site, Convert.ToString(_lotType.SelectedItem),
                    _partNo.Code, _department.Code, _lineCode.Code, _pvDate.DateTime);
                if (rule == null)
                {
                    SetStatus("Phạm vi [" + scope + "] chưa có rule PUBLISHED nào áp dụng ngày " + _pvDate.DateTime.ToString("yyyy-MM-dd")
                        + ". LOT mới chỉ có LotNo nội bộ 20 ký tự, chưa có mã lô. Hãy KIỂM TRA rồi PHÁT HÀNH một rule.", true);
                    return;
                }
                SetStatus("Phạm vi [" + scope + "] sẽ dùng rule " + Cell(rule, "RuleCode") + " / V" + Cell(rule, "VersionNo")
                    + " (phạm vi rule: " + DescribeScope(Cell(rule, "PartNo"), Cell(rule, "DepartmentCode"), Cell(rule, "LotLineCode"))
                    + "; template " + Cell(rule, "FormatTemplate") + "). Rule cụ thể hơn (Part > Bộ phận > Chuyền) được ưu tiên.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        /// <summary>
        /// Loads every scope / code lookup from the Site master data once and shares the tables between the editors.
        /// GetScopeLookups runs first: it demands VIEW on the Site, which FvnMasterDataDirectory itself does not check.
        /// </summary>
        private void LoadLookups()
        {
            try
            {
                _scopeLookups = _repository.GetScopeLookups(_site);   // machine map: used by MachineFor
                DataTable lines = FvnMasterDataDirectory.ProductionLines(_site);
                DataTable departments = FvnMasterDataDirectory.Departments(_site);
                DataTable shifts = FvnMasterDataDirectory.Shifts(_site);
                DataTable machines = FvnMasterDataDirectory.Machines(_site);
                DataTable parts = FvnMasterDataDirectory.Parts(_site);

                _lineCode.LoadFrom(lines);
                _department.LoadFrom(departments);
                _shift.LoadFrom(shifts); _pvShift.LoadFrom(shifts);
                _machine.LoadFrom(machines); _pvMachine.LoadFrom(machines);
                _partNo.LoadFrom(parts); _registerPartNo.LoadFrom(parts); _pvPart.LoadFrom(parts);
                SyncMachineScope();
                if (_lineCode.ItemCount == 0 || _department.ItemCount == 0)
                    SetStatus("Site " + _site + " chưa có danh mục Chuyền / Bộ phận (dbo.FVN_ProductionLine, dbo.FVN_ProductionDepartment): "
                        + "chỉ tạo được rule áp dụng cho mọi bộ phận / chuyền cho tới khi khai báo.", true);
            }
            catch (Exception ex) { SetStatus("Không tải được danh mục Part / Bộ phận / Chuyền / Ca / Máy của Site: " + ex.GetBaseException().Message, true); }
        }

        /// <summary>The preview machine list follows the Department + Line scope of the rule.</summary>
        private void SyncMachineScope()
        {
            _pvMachine.LineFilter = _lineCode.Code;
            _pvMachine.DepartmentFilter = _department.Code;
        }

        /// <summary>Scope choices must exist in the Site master data (a rule loaded with an old code shows it flagged, but cannot be saved).</summary>
        private void EnsureScopeKnown()
        {
            if (!_partNo.IsKnownCode)
                throw new InvalidOperationException("Part " + _partNo.Code + " không có trong danh mục Part của Site " + _site + ". Chọn lại Part trong danh sách.");
            if (!_lineCode.IsKnownCode)
                throw new InvalidOperationException("Chuyền " + _lineCode.Code + " không có (hoặc đã ngừng) trong danh mục Chuyền của Site " + _site + ". Chọn lại Chuyền trong danh sách.");
            if (!_department.IsKnownCode)
                throw new InvalidOperationException("Bộ phận " + _department.Code + " không có (hoặc đã ngừng, hoặc không thuộc chuyền đang chọn) trong danh mục Bộ phận của Site " + _site + ". Chọn lại Bộ phận trong danh sách.");
        }

        /// <summary>Machine code of the Department + Line scope; empty when the scope is incomplete or maps to several machines.</summary>
        private string MachineFor(string department, string line)
        {
            var machines = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow row in _scopeLookups.Rows)
            {
                if (department.Length > 0 && !string.Equals(Cell(row, "DepartmentCode"), department, StringComparison.OrdinalIgnoreCase)) continue;
                if (line.Length > 0 && !string.Equals(Cell(row, "LotLineCode"), line, StringComparison.OrdinalIgnoreCase)) continue;
                string machine = Cell(row, "MachineCode4");
                if (machine.Length > 0) machines.Add(machine);
            }
            if (machines.Count != 1) return string.Empty;
            foreach (string machine in machines) return machine;
            return string.Empty;
        }

        private static string DescribeScope(string part, string department, string line)
        {
            part = part ?? string.Empty; department = department ?? string.Empty; line = line ?? string.Empty;
            if (part.Length == 0 && department.Length == 0 && line.Length == 0) return "Toàn Site (mọi part / bộ phận / chuyền)";
            return (part.Length == 0 ? "mọi part" : "Part " + part) + " · "
                 + (department.Length == 0 ? "mọi bộ phận" : "Bộ phận " + department) + " · "
                 + (line.Length == 0 ? "mọi chuyền" : "Chuyền " + line);
        }

        private void UpdateScopeSummary()
        {
            _scopeSummary.Text = "Rule này áp dụng cho: Site " + _site + " · LOT " + Convert.ToString(_lotType.SelectedItem) + " · "
                + DescribeScope(_partNo.Code, _department.Code, _lineCode.Code)
                + "   (trống = tất cả; rule cụ thể hơn được ưu tiên: Part > Bộ phận > Chuyền)";
        }

        private new void Validate()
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
                var view = FvnGridLocalizer.Attach(new GridView(grid));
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
                if (_registerPartNo.Code.Length == 0) throw new InvalidOperationException("Chọn Part của LOT cần cấp mã.");
                if (!_registerPartNo.IsKnownCode) throw new InvalidOperationException("Part " + _registerPartNo.Code + " không có trong danh mục Part của Site " + _site + ".");
                materialLotId = _repository.FindMaterialLotId(_site, _registerPartNo.Code, _internalLotNo.Text);
                _materialLotId.Text = materialLotId.ToString();
                DataTable result = _repository.RegisterExistingLot(_site, materialLotId, _registerDate.DateTime,
                    _shift.Code, _machine.Code, Convert.ToString(_purpose.SelectedItem), Actor());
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
                DataTable rules = _repository.GetRules(_site);
                if (!rules.Columns.Contains("ScopeText")) rules.Columns.Add("ScopeText", typeof(string));
                foreach (DataRow rule in rules.Rows)
                    rule["ScopeText"] = DescribeScope(Cell(rule, "PartNo"), Cell(rule, "DepartmentCode"), Cell(rule, "LotLineCode"));
                _grid.DataSource = rules.DefaultView;
                foreach (string pair in new[] {
                    "RuleCode|Mã rule","RuleName|Tên quy tắc","LotType|Loại LOT","ScopeText|Phạm vi áp dụng","PartNo|Inventory Part","DepartmentCode|Bộ phận","LotLineCode|Chuyền",
                    "VersionNo|Version","RuleStatus|Trạng thái","FormatTemplate|Template","DateFormat|Ngày",
                    "SequenceWidth|Độ rộng số","SequenceReset|Reset sequence","EffectiveFrom|Hiệu lực từ",
                    "PublishedAtUtc|Ngày phát hành","PublishedBy|Người phát hành",
                    "ValidatedAtUtc|Kiểm tra lúc (UTC)","ValidatedBy|Người kiểm tra","RetiredAtUtc|Ngừng lúc (UTC)","RetiredBy|Người ngừng"
                })
                {
                    string[] p = pair.Split('|');
                    if (_view.Columns[p[0]] != null) _view.Columns[p[0]].Caption = p[1];
                }
                foreach (string hidden in new[] { "SiteCode", "RuleId", "RuleVersionId", "IsEnabled", "CreatedBy", "CreatedAtUtc", "ModifiedBy", "ModifiedAtUtc", "VersionModifiedBy", "VersionModifiedAtUtc" })
                    if (_view.Columns[hidden] != null) _view.Columns[hidden].Visible = false;
                // Scope columns right after the rule identity so the scope is visible without scrolling.
                int index = 0;
                foreach (string name in new[] { "RuleCode", "RuleName", "LotType", "ScopeText", "VersionNo", "RuleStatus", "FormatTemplate",
                    "DateFormat", "SequenceWidth", "SequenceReset", "EffectiveFrom" })
                    if (_view.Columns[name] != null && _view.Columns[name].Visible) _view.Columns[name].VisibleIndex = index++;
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