using System;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Khai báo Ca sản xuất (theo Site, MES.FVN_ProductionShift, nguồn Bravo B20Shift) và Gear (dùng chung, dbo.FVN_Gear, nguồn Bravo B20Gear).
    /// Cùng kiểu màn hình Quy cách đóng gói: Thêm / Sửa / Vô hiệu và "Đồng bộ từ Bravo…" (chạy thử → xem kết quả → hỏi → ghi).
    /// Ca nạp từ Bravo chưa có giờ bắt đầu / kết thúc; vẫn dùng được để upload kế hoạch, giờ khai báo bổ sung bằng nút Sửa.
    /// Quyền và Site được service kiểm lại; SQL (migration 178) là chốt chặn cuối.
    /// </summary>
    public sealed class FormShiftGearSetup : XtraForm
    {
        private string _site;
        // Form master theo Site: mọi lệnh gọi service truyền _site tường minh và quyền kiểm theo đúng Site đó,
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteLookupEdit _siteLookup = new FvnSiteLookupEdit { SyncActiveSite = false };
        private FvnConsoleScreenFrame _frame;
        private readonly ShiftGearSetupService _service;
        private readonly XtraTabControl _tabs = new XtraTabControl { Dock = DockStyle.Fill };
        private readonly GridControl _shiftGrid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _shiftView;
        private readonly GridControl _gearGrid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _gearView;

        public FormShiftGearSetup(string siteCode)
            : this(siteCode, new ShiftGearSetupService(new ShiftGearSetupRepository())) { }

        public FormShiftGearSetup(string siteCode, ShiftGearSetupService service)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            _site = siteCode.Trim().ToUpperInvariant();
            _service = service ?? throw new ArgumentNullException("service");
            _shiftView = FvnGridLocalizer.Attach(new GridView(_shiftGrid));
            _gearView = FvnGridLocalizer.Attach(new GridView(_gearGrid));
            Text = "Ca sản xuất & Gear - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 640);
            MinimumSize = new Size(860, 480);
            KeyPreview = true;
            KeyDown += (s, e) => { if (e.KeyCode == Keys.F5) { e.Handled = true; Reload(); } };
            BuildUi();
            Load += (s, e) => Reload();
        }

        // ───────────────────────────── Giao diện ─────────────────────────────

        private void BuildUi()
        {
            ConfigureGrid(_shiftGrid, _shiftView, EditShiftFocused);
            ConfigureGrid(_gearGrid, _gearView, EditGearFocused);

            var shiftPage = _tabs.TabPages.Add("Ca sản xuất (theo Site)");
            shiftPage.Controls.Add(_shiftGrid);
            shiftPage.Controls.Add(BuildActions(
                new[] { "Tải lại (F5)", "Thêm ca…", "Sửa…", "Vô hiệu", "Đồng bộ ca từ Bravo…" },
                new EventHandler[] { (s, e) => Reload(), (s, e) => EditShift(null), (s, e) => EditShiftFocused(), (s, e) => DeactivateShift(), (s, e) => SyncShifts() },
                new[] { 100, 100, 90, 90, 190 }));

            var gearPage = _tabs.TabPages.Add("Gear (dùng chung mọi Site)");
            gearPage.Controls.Add(_gearGrid);
            gearPage.Controls.Add(BuildActions(
                new[] { "Tải lại (F5)", "Thêm Gear…", "Sửa…", "Vô hiệu", "Đồng bộ Gear từ Bravo…" },
                new EventHandler[] { (s, e) => Reload(), (s, e) => EditGear(null), (s, e) => EditGearFocused(), (s, e) => DeactivateGear(), (s, e) => SyncGears() },
                new[] { 100, 100, 90, 90, 190 }));

            _siteLookup.Width = 150;
            _siteLookup.LoadForFunction(ShiftGearSetupService.ShiftFunction, false, _site);
            if (!string.IsNullOrEmpty(_siteLookup.SiteCode)) _site = _siteLookup.SiteCode.ToUpperInvariant();
            _siteLookup.SiteChanged += (s, e) =>
            {
                if (string.IsNullOrEmpty(_siteLookup.SiteCode)) return;
                _site = _siteLookup.SiteCode.ToUpperInvariant();
                Text = "Ca sản xuất & Gear - Site " + _site;
                Reload();
            };
            var filter = FvnConsoleScreen.CreateFilterCard(FvnConsoleScreen.Caption("Site (áp cho tab Ca)"), _siteLookup);

            var body = new Panel { Dock = DockStyle.Fill, BackColor = FvnConsoleTheme.Background };
            body.Controls.Add(_tabs);

            _frame = FvnConsoleScreen.Compose(this,
                "CA SẢN XUẤT & GEAR",
                "Ca (B20Shift → MES.FVN_ProductionShift) dùng để upload kế hoạch sản xuất; Gear (B20Gear → dbo.FVN_Gear) dùng cho LOT / QR | Site từ dbo.vFVN_Site",
                filter, FvnConsoleScreen.FilterCardHeight, body);
            if (_siteLookup.SiteCount == 0)
                SetStatus(string.IsNullOrEmpty(_siteLookup.LastError)
                    ? "Không tìm thấy Site trong phạm vi được cấp cho tài khoản." : _siteLookup.LastError, true);
        }

        private static Control BuildActions(string[] captions, EventHandler[] handlers, int[] widths)
        {
            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(4, 6, 4, 4), WrapContents = false };
            for (int i = 0; i < captions.Length; i++)
            {
                var b = new SimpleButton { Text = captions[i], Width = widths[i], Height = 30, Margin = new Padding(0, 0, 8, 0) };
                b.Click += handlers[i];
                bar.Controls.Add(b);
            }
            return bar;
        }

        private static void ConfigureGrid(GridControl grid, GridView view, Action onDoubleClick)
        {
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowAutoFilterRow = true;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
            view.DoubleClick += (s, e) => onDoubleClick();
        }

        private void SetStatus(string text, bool error)
        {
            if (_frame != null) _frame.SetStatus(text, error);
        }

        private void Fail(string caption, Exception ex)
        {
            string message = ex.GetBaseException().Message;
            SetStatus(caption + " thất bại: " + message, true);
            XtraMessageBox.Show(this, message, caption, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        // ───────────────────────────── Dữ liệu ─────────────────────────────

        private void Reload()
        {
            try
            {
                DataTable shifts = _service.ListShifts(_site);
                AddDisplayColumns(shifts);
                _shiftGrid.DataSource = shifts;
                Caption(_shiftView, "ShiftCode", "Mã ca", 90); Caption(_shiftView, "ShiftName", "Tên ca", 220);
                Caption(_shiftView, "TimeText", "Giờ ca", 140); Caption(_shiftView, "IsActive", "Hoạt động", 90);
                foreach (string hidden in new[] { "SiteCode", "StartTime", "EndTime", "CrossesMidnight" })
                    if (_shiftView.Columns[hidden] != null) _shiftView.Columns[hidden].Visible = false;
                int missing = shifts.Rows.Cast<DataRow>().Count(r => Convert.ToBoolean(r["IsActive"]) && r["StartTime"] == DBNull.Value);
                SetStatus("Site " + _site + ": " + shifts.Rows.Count + " ca" + (missing > 0 ? ", " + missing + " ca đang dùng chưa khai báo giờ." : "."), false);
            }
            catch (Exception ex) { Fail("Tải ca sản xuất", ex); }

            try
            {
                _gearGrid.DataSource = _service.ListGears();
                Caption(_gearView, "GearCode", "Mã Gear", 90); Caption(_gearView, "GearName", "Tên Gear", 160);
                Caption(_gearView, "IsActive", "Hoạt động", 90); Caption(_gearView, "CreatedBy", "Người tạo", 140);
                Caption(_gearView, "LastUpdateUtc", "Cập nhật (UTC)", 150); Caption(_gearView, "ModifiedBy", "Người sửa", 140);
            }
            catch (Exception ex) { Fail("Tải Gear", ex); }
        }

        private static void AddDisplayColumns(DataTable shifts)
        {
            shifts.Columns.Add("TimeText", typeof(string));
            foreach (DataRow r in shifts.Rows)
            {
                if (r["StartTime"] == DBNull.Value) { r["TimeText"] = "(chưa khai báo)"; continue; }
                var s = (TimeSpan)r["StartTime"]; var e = (TimeSpan)r["EndTime"];
                r["TimeText"] = s.ToString(@"hh\:mm") + " – " + e.ToString(@"hh\:mm") + (Convert.ToBoolean(r["CrossesMidnight"]) ? " (qua đêm)" : string.Empty);
            }
        }

        private static void Caption(GridView view, string field, string caption, int width)
        {
            var col = view.Columns[field];
            if (col == null) return;
            col.Caption = caption; col.Width = width; col.Visible = true;
        }

        // ───────────────────────────── Ca sản xuất ─────────────────────────────

        private DataRow FocusedRow(GridView view)
        {
            return view.FocusedRowHandle < 0 ? null : view.GetDataRow(view.FocusedRowHandle);
        }

        private void EditShiftFocused()
        {
            DataRow r = FocusedRow(_shiftView);
            if (r == null) return;
            EditShift(new ProductionShiftRow
            {
                SiteCode = _site, ShiftCode = Convert.ToString(r["ShiftCode"]), ShiftName = Convert.ToString(r["ShiftName"]),
                StartTime = r["StartTime"] == DBNull.Value ? (TimeSpan?)null : (TimeSpan)r["StartTime"],
                EndTime = r["EndTime"] == DBNull.Value ? (TimeSpan?)null : (TimeSpan)r["EndTime"],
                CrossesMidnight = Convert.ToBoolean(r["CrossesMidnight"]), IsActive = Convert.ToBoolean(r["IsActive"])
            });
        }

        private void EditShift(ProductionShiftRow existing)
        {
            try
            {
                using (var dlg = new Form { Text = existing == null ? "Thêm ca sản xuất" : "Sửa ca " + existing.ShiftCode, StartPosition = FormStartPosition.CenterParent,
                           FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false, ClientSize = new Size(420, 250) })
                {
                    var code = new TextEdit { Left = 130, Top = 14, Width = 270 }; code.Properties.MaxLength = 20;
                    var name = new TextEdit { Left = 130, Top = 48, Width = 270 }; name.Properties.MaxLength = 100;
                    var hasTime = new CheckEdit { Left = 130, Top = 82, Width = 270, Text = "Khai báo giờ ca" };
                    var start = new TimeEdit { Left = 130, Top = 112, Width = 120 };
                    var end = new TimeEdit { Left = 280, Top = 112, Width = 120 };
                    var active = new CheckEdit { Left = 130, Top = 146, Width = 270, Text = "Hoạt động", Checked = true };
                    hasTime.CheckedChanged += (s, e) => { start.Enabled = end.Enabled = hasTime.Checked; };
                    Label L(string t, int top) { return new Label { Text = t, Left = 14, Top = top + 4, Width = 110 }; }
                    if (existing != null)
                    {
                        code.Text = existing.ShiftCode; code.Properties.ReadOnly = true; name.Text = existing.ShiftName;
                        hasTime.Checked = existing.StartTime.HasValue;
                        start.Time = DateTime.Today + (existing.StartTime ?? new TimeSpan(7, 0, 0));
                        end.Time = DateTime.Today + (existing.EndTime ?? new TimeSpan(15, 0, 0));
                        active.Checked = existing.IsActive;
                    }
                    else { start.Time = DateTime.Today + new TimeSpan(7, 0, 0); end.Time = DateTime.Today + new TimeSpan(15, 0, 0); }
                    start.Enabled = end.Enabled = hasTime.Checked;
                    var ok = new SimpleButton { Text = "Lưu", Left = 230, Top = 200, Width = 80, DialogResult = DialogResult.OK };
                    var cancel = new SimpleButton { Text = "Hủy", Left = 320, Top = 200, Width = 80, DialogResult = DialogResult.Cancel };
                    dlg.Controls.AddRange(new Control[] { L("Mã ca", 14), code, L("Tên ca", 48), name, hasTime, L("Bắt đầu / Kết thúc", 112), start, end, active, ok, cancel });
                    dlg.AcceptButton = ok; dlg.CancelButton = cancel;
                    if (dlg.ShowDialog(this) != DialogResult.OK) return;

                    _service.SaveShift(new ProductionShiftRow
                    {
                        SiteCode = _site, ShiftCode = code.Text, ShiftName = name.Text,
                        StartTime = hasTime.Checked ? start.Time.TimeOfDay : (TimeSpan?)null,
                        EndTime = hasTime.Checked ? end.Time.TimeOfDay : (TimeSpan?)null,
                        IsActive = active.Checked
                    });
                    Reload();
                    SetStatus("Đã lưu ca " + code.Text.Trim() + " của Site " + _site + ".", false);
                }
            }
            catch (Exception ex) { Fail("Lưu ca sản xuất", ex); }
        }

        private void DeactivateShift()
        {
            DataRow r = FocusedRow(_shiftView);
            if (r == null) return;
            string code = Convert.ToString(r["ShiftCode"]);
            if (XtraMessageBox.Show(this, "Ngừng dùng ca " + code + " của Site " + _site + "?\r\nKế hoạch upload sẽ không còn nhận mã ca này.",
                    "Vô hiệu ca", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _service.SaveShift(new ProductionShiftRow
                {
                    SiteCode = _site, ShiftCode = code, ShiftName = Convert.ToString(r["ShiftName"]),
                    StartTime = r["StartTime"] == DBNull.Value ? (TimeSpan?)null : (TimeSpan)r["StartTime"],
                    EndTime = r["EndTime"] == DBNull.Value ? (TimeSpan?)null : (TimeSpan)r["EndTime"], IsActive = false
                });
                Reload();
            }
            catch (Exception ex) { Fail("Vô hiệu ca", ex); }
        }

        private void SyncShifts()
        {
            try
            {
                BravoImportResult dry = _service.ImportShiftsFromBravo(_site, true);
                string summary = Describe("Bravo B20Shift", dry);
                if (dry.InsertRows + dry.UpdateRows == 0)
                {
                    XtraMessageBox.Show(this, summary + "\r\n\r\nKhông có gì để ghi.", "Đồng bộ ca từ Bravo", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                if (XtraMessageBox.Show(this, summary + "\r\n\r\nGhi vào ca sản xuất của Site " + _site + "?\r\n(Chỉ cập nhật mã / tên / hoạt động; giờ ca đã khai báo được giữ nguyên.)",
                        "Đồng bộ ca từ Bravo", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                BravoImportResult done = _service.ImportShiftsFromBravo(_site, false);
                Reload();
                SetStatus("Đã đồng bộ ca từ Bravo: thêm " + done.InsertRows + ", cập nhật " + done.UpdateRows + ", bỏ qua " + done.SkippedRows +
                          (done.TimesMissing > 0 ? "; " + done.TimesMissing + " ca đang dùng chưa có giờ." : "."), false);
            }
            catch (Exception ex) { Fail("Đồng bộ ca từ Bravo", ex); }
        }

        // ───────────────────────────── Gear ─────────────────────────────

        private void EditGearFocused()
        {
            DataRow r = FocusedRow(_gearView);
            if (r == null) return;
            EditGear(new GearRow { GearCode = Convert.ToInt32(r["GearCode"]), GearName = Convert.ToString(r["GearName"]), IsActive = Convert.ToBoolean(r["IsActive"]) });
        }

        private void EditGear(GearRow existing)
        {
            try
            {
                using (var dlg = new Form { Text = existing == null ? "Thêm Gear" : "Sửa Gear " + existing.GearCode, StartPosition = FormStartPosition.CenterParent,
                           FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false, ClientSize = new Size(380, 170) })
                {
                    var code = new SpinEdit { Left = 110, Top = 14, Width = 120 };
                    code.Properties.MinValue = 0; code.Properties.MaxValue = int.MaxValue; code.Properties.IsFloatValue = false;
                    code.Properties.Mask.EditMask = "d"; code.Properties.Mask.UseMaskAsDisplayFormat = true;
                    var name = new TextEdit { Left = 110, Top = 48, Width = 250 }; name.Properties.MaxLength = 20;
                    var active = new CheckEdit { Left = 110, Top = 82, Width = 250, Text = "Hoạt động", Checked = true };
                    if (existing != null)
                    {
                        code.Value = existing.GearCode; code.Properties.ReadOnly = true; name.Text = existing.GearName; active.Checked = existing.IsActive;
                    }
                    var ok = new SimpleButton { Text = "Lưu", Left = 190, Top = 124, Width = 80, DialogResult = DialogResult.OK };
                    var cancel = new SimpleButton { Text = "Hủy", Left = 280, Top = 124, Width = 80, DialogResult = DialogResult.Cancel };
                    dlg.Controls.AddRange(new Control[]
                    {
                        new Label { Text = "Mã Gear", Left = 14, Top = 18, Width = 90 }, code,
                        new Label { Text = "Tên Gear", Left = 14, Top = 52, Width = 90 }, name, active, ok, cancel
                    });
                    dlg.AcceptButton = ok; dlg.CancelButton = cancel;
                    if (dlg.ShowDialog(this) != DialogResult.OK) return;

                    _service.SaveGear(new GearRow { GearCode = Convert.ToInt32(code.Value), GearName = name.Text, IsActive = active.Checked });
                    Reload();
                    SetStatus("Đã lưu Gear " + Convert.ToInt32(code.Value) + ".", false);
                }
            }
            catch (Exception ex) { Fail("Lưu Gear", ex); }
        }

        private void DeactivateGear()
        {
            DataRow r = FocusedRow(_gearView);
            if (r == null) return;
            int code = Convert.ToInt32(r["GearCode"]);
            if (XtraMessageBox.Show(this, "Ngừng dùng Gear " + code + "?", "Vô hiệu Gear", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _service.SaveGear(new GearRow { GearCode = code, GearName = Convert.ToString(r["GearName"]), IsActive = false });
                Reload();
            }
            catch (Exception ex) { Fail("Vô hiệu Gear", ex); }
        }

        private void SyncGears()
        {
            try
            {
                BravoImportResult dry = _service.ImportGearsFromBravo(true);
                string summary = Describe("Bravo B20Gear", dry);
                if (dry.InsertRows + dry.UpdateRows == 0)
                {
                    XtraMessageBox.Show(this, summary + "\r\n\r\nKhông có gì để ghi.", "Đồng bộ Gear từ Bravo", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                if (XtraMessageBox.Show(this, summary + "\r\n\r\nGhi vào danh mục Gear (dùng chung mọi Site)?",
                        "Đồng bộ Gear từ Bravo", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                BravoImportResult done = _service.ImportGearsFromBravo(false);
                Reload();
                SetStatus("Đã đồng bộ Gear từ Bravo: thêm " + done.InsertRows + ", cập nhật " + done.UpdateRows + ", bỏ qua " + done.SkippedRows + ".", false);
            }
            catch (Exception ex) { Fail("Đồng bộ Gear từ Bravo", ex); }
        }

        // ───────────────────────────── Báo cáo chạy thử ─────────────────────────────

        private static string Describe(string source, BravoImportResult r)
        {
            var sb = new StringBuilder();
            sb.AppendLine(source + ": " + r.TotalRows + " dòng (đã bỏ dòng nhóm, lấy dòng mới nhất cho mỗi mã).");
            sb.AppendLine("  Thêm mới: " + r.InsertRows);
            sb.AppendLine("  Cập nhật: " + r.UpdateRows);
            sb.AppendLine("  Không đổi: " + r.UnchangedRows);
            sb.AppendLine("  Bỏ qua: " + r.SkippedRows);
            foreach (var group in r.Skipped.GroupBy(s => s.Reason))
            {
                sb.AppendLine();
                sb.AppendLine(ReasonText(group.Key) + " (" + group.Count() + "): " +
                              string.Join(", ", group.Select(s => s.Code).Distinct().Take(10)) + (group.Count() > 10 ? ", …" : string.Empty));
            }
            return sb.ToString().TrimEnd();
        }

        private static string ReasonText(string reason)
        {
            switch (reason)
            {
                case "GEAR_CODE_NOT_INT": return "Mã Gear Bravo không phải số nguyên (FVN_Gear.GearCode là int)";
                case "NAME_INVALID": return "Tên Gear trống hoặc dài hơn 20 ký tự";
                case "NAME_DUPLICATE_IN_BRAVO": return "Hai Gear Bravo trùng tên (FVN_Gear.GearName là duy nhất)";
                case "NAME_USED_BY_OTHER_GEAR": return "Tên đã được Gear khác trong PC-TP dùng";
                case "SHIFT_CODE_INVALID": return "Mã ca dài hơn 20 ký tự";
                default: return reason;
            }
        }
    }
}
