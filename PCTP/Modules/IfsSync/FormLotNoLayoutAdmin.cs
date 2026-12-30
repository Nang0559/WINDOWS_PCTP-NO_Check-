using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Common;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>Quản trị cấu trúc LotNo nội bộ theo Site + LotType; độc lập với mã LOT nghiệp vụ.</summary>
    public sealed class FormLotNoLayoutAdmin : XtraForm
    {
        private readonly string _site;
        private readonly LotNoLayoutRepository _repository;
        private readonly GridControl _layoutGrid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _layoutView;
        private readonly GridControl _segmentGrid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _segmentView;
        private readonly ComboBoxEdit _lotType = new ComboBoxEdit { Width = 90 };
        private readonly ComboBoxEdit _mode = new ComboBoxEdit { Width = 115 };
        private readonly DateEdit _effectiveFrom = new DateEdit { Width = 125 };
        private readonly SpinEdit _maxLength = new SpinEdit { Width = 65 };
        private readonly TextEdit _sampleLot = new TextEdit { Width = 210, Text = "26080700748100851600" };
        private readonly TextEdit _plantCode = new TextEdit { Width = 55 };
        private readonly CheckEdit _plantActive = new CheckEdit { Text = "Kích hoạt", Checked = true, Width = 90 };
        private readonly LabelControl _status = new LabelControl { AutoSizeMode = LabelAutoSizeMode.None, Dock = DockStyle.Bottom, Height = 30, Padding = new Padding(10, 5, 0, 0) };
        private DataTable _layouts;
        private DataTable _segments;
        private DataTable _plantRows;
        private long? _layoutId;
        private string _layoutStatus;

        public FormLotNoLayoutAdmin(string site)
        {
            _site = (site ?? string.Empty).Trim().ToUpperInvariant();
            if (_site.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.", "site");
            _repository = new LotNoLayoutRepository();
            _plantCode.Properties.MaxLength = 2;
            Text = "Cấu hình cấu trúc LOT nội bộ - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1050, 680);

            _layoutView = FvnGridLocalizer.Attach(new GridView(_layoutGrid));
            _layoutGrid.MainView = _layoutView;
            _layoutGrid.ViewCollection.Add(_layoutView);
            _layoutView.OptionsBehavior.Editable = false;
            _layoutView.OptionsView.ShowAutoFilterRow = true;
            _layoutView.OptionsView.ColumnAutoWidth = false;
            _layoutView.FocusedRowChanged += (s, e) => LoadFocusedLayout();

            _segmentView = FvnGridLocalizer.Attach(new GridView(_segmentGrid));
            _segmentGrid.MainView = _segmentView;
            _segmentGrid.ViewCollection.Add(_segmentView);
            _segmentView.OptionsView.NewItemRowPosition = NewItemRowPosition.Bottom;
            _segmentView.OptionsView.ShowGroupPanel = false;
            _segmentView.OptionsView.ColumnAutoWidth = false;
            _segmentView.OptionsBehavior.AllowAddRows = DevExpress.Utils.DefaultBoolean.True;
            _segmentView.OptionsBehavior.AllowDeleteRows = DevExpress.Utils.DefaultBoolean.True;

            BuildUi();
            Reload();
        }

        private void BuildUi()
        {
            var root = new PanelControl { Dock = DockStyle.Fill, BorderStyle = DevExpress.XtraEditors.Controls.BorderStyles.NoBorder };
            var top = new FlowLayoutPanel
            {
                Dock = DockStyle.Top, Height = 92, Padding = new Padding(8), AutoScroll = true,
                WrapContents = true, FlowDirection = FlowDirection.LeftToRight
            };
            top.Controls.Add(MakeLabel("Site"));
            top.Controls.Add(new LabelControl { Text = _site, AutoSizeMode = LabelAutoSizeMode.None, Width = 75, Padding = new Padding(0, 5, 0, 0) });
            top.Controls.Add(MakeLabel("Loại LOT"));
            _lotType.Properties.Items.AddRange(new[] { "RAW", "WIP", "FG", "PACK" });
            _lotType.SelectedIndex = 1;
            top.Controls.Add(_lotType);
            top.Controls.Add(MakeLabel("Chế độ"));
            _mode.Properties.Items.AddRange(new[] { "GENERATED", "EXTERNAL" });
            _mode.SelectedIndex = 0;
            top.Controls.Add(_mode);
            top.Controls.Add(MakeLabel("Hiệu lực từ"));
            _effectiveFrom.DateTime = DateTime.Today.AddDays(1);
            top.Controls.Add(_effectiveFrom);
            top.Controls.Add(MakeLabel("Max length"));
            _maxLength.Properties.MinValue = 1;
            _maxLength.Properties.MaxValue = 120;
            _maxLength.EditValue = 60;
            top.Controls.Add(_maxLength);
            top.Controls.Add(MakeButton("Bản nháp mới", NewDraft));
            top.Controls.Add(MakeButton("Lưu bản nháp", SaveDraft));
            top.Controls.Add(MakeButton("Xem trước", Preview));
            top.Controls.Add(MakeButton("Kiểm tra tác động", Impact));
            top.Controls.Add(MakeButton("Publish", Publish));
            top.Controls.Add(MakeButton("Retire", Retire));
            top.Controls.Add(MakeButton("Làm mới", (s, e) => Reload()));
            top.Controls.Add(MakeLabel("LOT mẫu"));
            top.Controls.Add(_sampleLot);
            top.Controls.Add(MakeLabel("PlantCode"));
            top.Controls.Add(_plantCode);
            top.Controls.Add(_plantActive);
            top.Controls.Add(MakeButton("Lưu Plant", SavePlant));

            var split = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = true, SplitterPosition = 285 };
            split.Panel1.Controls.Add(_layoutGrid);
            var lower = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = false, SplitterPosition = 155 };
            var help = new MemoEdit
            {
                Dock = DockStyle.Fill,
                ReadOnly = true,
                Text = "SEGMENT: DATE / ITEM / SHIFT / GEAR / LINE / DEPT / MACHINE / PLANT và các trường mở rộng. " +
                       "ValueSource xác định nguồn dữ liệu; SourceParameter dùng CHAR_INDEX=1/2 khi đọc ký tự ShiftCode. " +
                       "V1 WIP/FG = DATE(6)+ITEM(5)+SHIFT(1)+GEAR(1)+LINE(3)+DEPARTMENT(4). " +
                       "Segment MACHINE của V1 (tên cũ) chứa DepartmentCode. " +
                       "RAW/PACK mặc định là EXTERNAL, không sinh lại LOT nhà cung cấp."
            };
            lower.Panel1.Controls.Add(help);
            lower.Panel2.Controls.Add(_segmentGrid);
            split.Panel2.Controls.Add(lower);
            root.Controls.Add(split);
            root.Controls.Add(top);
            root.Controls.Add(_status);
            Controls.Add(root);
        }

        private static LabelControl MakeLabel(string text)
        {
            return new LabelControl { Text = text, AutoSizeMode = LabelAutoSizeMode.None, Width = 72, Padding = new Padding(4, 5, 0, 0) };
        }

        private static SimpleButton MakeButton(string text, EventHandler click)
        {
            var button = new SimpleButton { Text = text, AutoSize = true, Height = 30, Margin = new Padding(4, 2, 4, 2) };
            button.Click += click;
            return button;
        }

        private void Reload()
        {
            try
            {
                DataSet data = _repository.GetLayouts(_site);
                _layouts = data.Tables.Count > 0 ? data.Tables[0] : new DataTable();
                _segments = data.Tables.Count > 1 ? data.Tables[1] : new DataTable();
                _plantRows = data.Tables.Count > 2 ? data.Tables[2] : new DataTable();
                _layoutGrid.DataSource = _layouts;
                foreach (string name in new[] { "LayoutId", "SiteCode", "LotType", "VersionNo", "LayoutMode", "LayoutStatus", "EffectiveFrom", "MaxLotLength", "PublishedAtUtc", "PublishedBy" })
                    if (_layoutView.Columns[name] != null) _layoutView.Columns[name].Visible = true;
                foreach (string name in new[] { "CreatedBy", "CreatedAtUtc", "RetiredBy", "RetiredAtUtc" })
                    if (_layoutView.Columns[name] != null) _layoutView.Columns[name].Visible = false;
                if (_plantRows.Rows.Count > 0 && !Convert.IsDBNull(_plantRows.Rows[0]["PlantCode"]))
                    _plantCode.Text = Convert.ToString(_plantRows.Rows[0]["PlantCode"]);
                else _plantCode.Text = string.Empty;
                if (_plantRows.Rows.Count > 0) _plantActive.Checked = Convert.ToBoolean(_plantRows.Rows[0]["IsActive"]);
                if (_layoutView.RowCount > 0) _layoutView.FocusedRowHandle = 0;
                LoadFocusedLayout();
                SetStatus("Đã tải cấu trúc LOT nội bộ của Site " + _site + ".", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void LoadFocusedLayout()
        {
            if (_layouts == null || _layoutView.FocusedRowHandle < 0)
            {
                _layoutId = null; _layoutStatus = null;
                _segmentGrid.DataSource = CreateEmptySegments();
                return;
            }
            object id = _layoutView.GetFocusedRowCellValue("LayoutId");
            if (id == null || id == DBNull.Value) return;
            _layoutId = Convert.ToInt64(id);
            _layoutStatus = Convert.ToString(_layoutView.GetFocusedRowCellValue("LayoutStatus"));
            _lotType.EditValue = Convert.ToString(_layoutView.GetFocusedRowCellValue("LotType"));
            _mode.EditValue = Convert.ToString(_layoutView.GetFocusedRowCellValue("LayoutMode"));
            object effective = _layoutView.GetFocusedRowCellValue("EffectiveFrom");
            if (effective != null && effective != DBNull.Value) _effectiveFrom.DateTime = Convert.ToDateTime(effective);
            _maxLength.EditValue = Convert.ToInt32(_layoutView.GetFocusedRowCellValue("MaxLotLength"));

            var rows = CreateEmptySegments();
            foreach (DataRow row in _segments.Select("LayoutId=" + _layoutId.Value))
                rows.Rows.Add(row["SequenceNo"], row["SegmentCode"], row["SegmentLength"], row["ValueSource"],
                    row.IsNull("SourceParameter") ? (object)DBNull.Value : row["SourceParameter"],
                    row.IsNull("FormatCode") ? (object)DBNull.Value : row["FormatCode"], row["IsRequired"]);
            _segmentGrid.DataSource = rows;
            _segmentView.OptionsBehavior.Editable = string.Equals(_layoutStatus, "DRAFT", StringComparison.OrdinalIgnoreCase);
            SetStatus("LayoutId=" + _layoutId + " · " + _lotType.EditValue + " · V" +
                Convert.ToString(_layoutView.GetFocusedRowCellValue("VersionNo")) + " · " + _layoutStatus, false);
        }

        private static DataTable CreateEmptySegments()
        {
            var table = new DataTable();
            table.Columns.Add("SequenceNo", typeof(int));
            table.Columns.Add("SegmentCode", typeof(string));
            table.Columns.Add("SegmentLength", typeof(int));
            table.Columns.Add("ValueSource", typeof(string));
            table.Columns.Add("SourceParameter", typeof(string));
            table.Columns.Add("FormatCode", typeof(string));
            table.Columns.Add("IsRequired", typeof(bool));
            return table;
        }

        private void NewDraft(object sender, EventArgs e)
        {
            long? sourceLayoutId = _layoutId;
            string type = Convert.ToString(_lotType.EditValue);
            var table = CreateEmptySegments();
            bool cloned = false;
            if (sourceLayoutId.HasValue && _segments != null)
            {
                foreach (DataRow row in _segments.Select("LayoutId=" + sourceLayoutId.Value))
                {
                    table.Rows.Add(row["SequenceNo"], row["SegmentCode"], row["SegmentLength"], row["ValueSource"],
                        row.IsNull("SourceParameter") ? (object)DBNull.Value : row["SourceParameter"],
                        row.IsNull("FormatCode") ? (object)DBNull.Value : row["FormatCode"], row["IsRequired"]);
                    cloned = true;
                }
            }

            if (!cloned)
            {
                bool generated = type == "WIP" || type == "FG";
                _mode.EditValue = generated ? "GENERATED" : "EXTERNAL";
                _maxLength.EditValue = generated ? 60 : 120;
                if (generated)
                {
                    AddSegment(table, 1, "DATE", 6, "PRODUCTION_DATE", null, "YYMMDD");
                    AddSegment(table, 2, "ITEM", 5, "ITEM_ID5", null, "ZERO_PAD");
                    AddSegment(table, 3, "SHIFT", 1, "SHIFT_CODE_CHAR", "CHAR_INDEX=1", null);
                    AddSegment(table, 4, "GEAR", 1, "SHIFT_CODE_CHAR", "CHAR_INDEX=2", null);
                    AddSegment(table, 5, "LINE", 3, "PRODUCTION_LINE_CODE", null, null);
                    AddSegment(table, 6, "DEPT", 4, "PRODUCTION_DEPARTMENT_CODE", null, null);
                }
                else AddSegment(table, 1, "EXTERNAL", 0, "ORIGINAL_LOT", null, null);
            }

            _layoutId = null;
            _layoutStatus = "DRAFT";
            _effectiveFrom.DateTime = DateTime.Today.AddDays(1);
            _segmentGrid.DataSource = table;
            _segmentView.OptionsBehavior.Editable = true;
            SetStatus(cloned
                ? "Đã sao chép segment từ layout đang chọn sang bản nháp mới. Chỉnh sửa rồi lưu để tạo VersionNo tiếp theo."
                : "Bản nháp mới. Lưu trước khi xem trước / publish.", false);
        }

        private static void AddSegment(DataTable table, int sequence, string code, int length, string source, string parameter, string format)
        {
            table.Rows.Add(sequence, code, length, source, parameter == null ? (object)DBNull.Value : parameter,
                format == null ? (object)DBNull.Value : format, true);
        }

        private void SaveDraft(object sender, EventArgs e)
        {
            try
            {
                _segmentView.CloseEditor();
                _segmentView.UpdateCurrentRow();
                var table = _segmentGrid.DataSource as DataTable;
                if (table == null || table.Rows.Count == 0) throw new InvalidOperationException("Layout phải có ít nhất một segment.");
                var segments = new List<LotNoLayoutSegment>();
                foreach (DataRow row in table.Rows)
                {
                    if (row.RowState == DataRowState.Deleted) continue;
                    segments.Add(new LotNoLayoutSegment
                    {
                        SequenceNo = Convert.ToInt32(row["SequenceNo"]),
                        SegmentCode = Convert.ToString(row["SegmentCode"]),
                        Length = Convert.ToInt32(row["SegmentLength"]),
                        ValueSource = Convert.ToString(row["ValueSource"]),
                        SourceParameter = row.IsNull("SourceParameter") ? null : Convert.ToString(row["SourceParameter"]),
                        FormatCode = row.IsNull("FormatCode") ? null : Convert.ToString(row["FormatCode"]),
                        IsRequired = !row.IsNull("IsRequired") && Convert.ToBoolean(row["IsRequired"])
                    });
                }
                long id = _repository.SaveDraft(_site, Convert.ToString(_lotType.EditValue), _layoutId,
                    Convert.ToString(_mode.EditValue), _effectiveFrom.DateTime, Convert.ToInt32(_maxLength.Value),
                    segments, Actor());
                Reload();
                FocusLayout(id);
                SetStatus("Đã lưu DRAFT LayoutId=" + id + ". Bản nháp chưa có hiệu lực.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Preview(object sender, EventArgs e)
        {
            try
            {
                if (!_layoutId.HasValue) throw new InvalidOperationException("Lưu bản nháp trước khi xem trước.");
                DataSet result = _repository.Preview(_site, _layoutId.Value, _sampleLot.Text);
                using (var form = new XtraForm
                {
                    Text = "Xem trước segment LOT - LayoutId=" + _layoutId,
                    StartPosition = FormStartPosition.CenterParent,
                    Size = new Size(1000, 520)
                })
                {
                    var grid = new GridControl { Dock = DockStyle.Fill, DataSource = result.Tables.Count > 1 ? result.Tables[1] : null };
                    var view = FvnGridLocalizer.Attach(new GridView(grid));
                    grid.MainView = view; grid.ViewCollection.Add(view);
                    view.OptionsBehavior.Editable = false; view.OptionsView.ShowGroupPanel = false;
                    form.Controls.Add(grid);
                    form.ShowDialog(this);
                }
                SetStatus("Đã xem vị trí và giá trị từng segment. Preview không phát hành và không tạo LOT.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Impact(object sender, EventArgs e)
        {
            try
            {
                DataTable result = _repository.GetImpact(_site, Convert.ToString(_lotType.EditValue));
                using (var form = new XtraForm
                {
                    Text = "Tác động LOT / tồn theo Gear - Site " + _site + " / " + _lotType.EditValue,
                    StartPosition = FormStartPosition.CenterParent,
                    Size = new Size(1050, 520)
                })
                {
                    var grid = new GridControl { Dock = DockStyle.Fill, DataSource = result };
                    var view = FvnGridLocalizer.Attach(new GridView(grid));
                    grid.MainView = view; grid.ViewCollection.Add(view);
                    view.OptionsBehavior.Editable = false;
                    view.OptionsView.ShowAutoFilterRow = true;
                    view.OptionsView.ShowGroupPanel = false;
                    view.OptionsView.ColumnAutoWidth = false;
                    view.BestFitColumns();
                    form.Controls.Add(grid);
                    form.ShowDialog(this);
                }
                SetStatus("Đã thống kê LOT, LOT sản xuất và tồn OnHand/Reserved theo GearCode đã lưu. Không thay đổi dữ liệu.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Publish(object sender, EventArgs e)
        {
            if (!_layoutId.HasValue || !string.Equals(_layoutStatus, "DRAFT", StringComparison.OrdinalIgnoreCase))
            { SetStatus("Chọn một bản DRAFT đã lưu để publish.", true); return; }
            if (XtraMessageBox.Show(this, "Publish cấu trúc LOT cho Site " + _site + " / " + _lotType.EditValue +
                " từ " + _effectiveFrom.DateTime.ToString("yyyy-MM-dd") + "? LOT đã tạo giữ nguyên LayoutId cũ.",
                "Publish LOT layout", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
            try { _repository.Publish(_site, _layoutId.Value, Actor()); Reload(); SetStatus("Đã publish layout. Chỉ LOT mới từ ngày hiệu lực dùng phiên bản này.", false); }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void Retire(object sender, EventArgs e)
        {
            if (!_layoutId.HasValue || !string.Equals(_layoutStatus, "PUBLISHED", StringComparison.OrdinalIgnoreCase))
            { SetStatus("Chọn một layout PUBLISHED để retire.", true); return; }
            if (XtraMessageBox.Show(this, "Retire layout này? LOT đã tạo vẫn giữ LayoutId và GearCode đã lưu.",
                "Retire LOT layout", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
            try { _repository.Retire(_site, _layoutId.Value, Actor()); Reload(); SetStatus("Đã retire layout.", false); }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void SavePlant(object sender, EventArgs e)
        {
            try
            {
                _repository.SavePlantCode(_site, _plantCode.Text, _plantActive.Checked, Actor());
                Reload();
                SetStatus("Đã lưu ánh xạ Site → PlantCode. Mã này không được tự suy ra từ SiteCode.", false);
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private void FocusLayout(long id)
        {
            for (int i = 0; i < _layoutView.RowCount; i++)
                if (Convert.ToInt64(_layoutView.GetRowCellValue(i, "LayoutId")) == id)
                { _layoutView.FocusedRowHandle = i; break; }
            LoadFocusedLayout();
        }

        private static string Actor()
        {
            return UserSession.Current != null && !string.IsNullOrWhiteSpace(UserSession.Current.ActorCode)
                ? UserSession.Current.ActorCode : Environment.UserName;
        }

        private void SetStatus(string message, bool error)
        {
            _status.Text = message;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(65, 85, 100);
        }
    }
}