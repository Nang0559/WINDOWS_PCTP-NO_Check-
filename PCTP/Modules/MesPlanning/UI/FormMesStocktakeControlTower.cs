using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid.Columns;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.Helpers;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// MES CONTROL TOWER - Dòng chảy kiểm kê kho. Màn hình giám sát CHỈ ĐỌC 5 chặng:
    /// 01 Đóng kho → 02 Đang đếm → 03 Duyệt → 04 Ghi sổ &amp; mở kho → 05 Hoàn tất.
    /// Mỗi dòng lưới là một ĐỢT kiểm kê (PART / WIP / FG). Trả lời "đợt nào chưa đóng kho nên chưa đếm được, đợt nào cần đếm lại,
    /// đợt nào chờ duyệt, kho nào ghi sổ xong mà chưa mở". MỞ QUẢN LÝ LUỒNG KIỂM KÊ chuyển ngữ cảnh sang <see cref="FormMesStocktakeFlowConsole"/>;
    /// MỞ KIỂM KÊ KHO mở màn thao tác (tự kiểm quyền và SQL kiểm lại). Màn hình này không ghi, không chuyển trạng thái.
    /// Quyền: WAREHOUSE.STOCK_VIEW / VIEW + phạm vi AREA / WAREHOUSE. Số lệch chỉ hiện cho người có STOCK_ADJUST / APPROVE trong Area (đếm mù).
    /// Dữ liệu: MES.vw_FVN_StocktakeSummary (migration 206).
    /// </summary>
    public sealed class FormMesStocktakeControlTower : XtraForm
    {
        private readonly IStocktakeFlowService _service;
        // Form theo Site: Site truyền tường minh vào service, đổi Site ở đây không ghi vào Site làm việc của phiên.
        private readonly FvnSiteDateRangeFilterControl _filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false };
        private readonly CheckEdit _openOnly = new CheckEdit { Text = "Chỉ đợt cần xử lý", Checked = true, Width = 150 };
        private readonly FvnFlowStageCardsControl _cards = new FvnFlowStageCardsControl();
        private readonly FvnDepartmentTaskGridControl _grid = new FvnDepartmentTaskGridControl();
        private readonly SimpleButton _openFlow = new SimpleButton();
        private readonly SimpleButton _openStocktake = new SimpleButton();
        private readonly SimpleButton _refresh = new SimpleButton();
        private readonly BackgroundWorker _worker = new BackgroundWorker();
        private readonly System.Windows.Forms.Timer _timer = new System.Windows.Forms.Timer();
        private FvnConsoleScreenFrame _frame;
        private DataTable _data = new DataTable();

        public FormMesStocktakeControlTower()
            : this(MesStocktakeFlowComposition.Create())
        {
        }

        public FormMesStocktakeControlTower(IStocktakeFlowService service)
        {
            AuthorizationGuard.Demand(StocktakeFlowService.Function, "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            Text = "MES CONTROL TOWER - Dòng chảy kiểm kê kho";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1280, 720);
            _filters.Width = 780;
            _filters.RefreshRequested += (s, e) => StartLoad();
            _filters.SiteChanged += (s, e) => StartLoad();
            BuildUi();
            ConfigureWorker();
            Load += (s, e) =>
            {
                _filters.LoadSites(StocktakeFlowService.Function);
                if (!string.IsNullOrEmpty(_filters.SiteLoadError)) _frame.SetStatus(_filters.SiteLoadError, true);
                ShowCards();
                StartLoad();
                _timer.Start();
            };
            FormClosed += (s, e) => _timer.Stop();
        }

        private void BuildUi()
        {
            _openOnly.CheckedChanged += (s, e) => ApplyFilter();
            var filterCard = FvnConsoleScreen.CreateFilterCard(_filters, _openOnly);

            _cards.Dock = DockStyle.Top;
            _cards.Height = 124;
            _cards.CardClicked += (s, e) => ApplyFilter();

            _grid.Dock = DockStyle.Fill;
            _grid.View.DoubleClick += (s, e) => { if (_grid.IsOverDataRow()) OpenFlowConsole(); };
            _grid.View.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0 || e.RowHandle == _grid.View.FocusedRowHandle) return;
                DataRow row = _grid.View.GetDataRow(e.RowHandle);
                if (row != null && row.Table.Columns.Contains("HasWarning") && !row.IsNull("HasWarning") && Convert.ToBoolean(row["HasWarning"]))
                {
                    e.Appearance.BackColor = Color.FromArgb(255, 243, 214);
                    e.Appearance.Options.UseBackColor = true;
                }
            };

            var actions = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 44, WrapContents = false, Padding = new Padding(0, 6, 0, 0) };
            FvnConsoleScreen.StyleButton(_openFlow, "MỞ QUẢN LÝ LUỒNG KIỂM KÊ", 240, (s, e) => OpenFlowConsole());
            _openFlow.ToolTip = "Chuyển ngữ cảnh đợt đang chọn sang màn Quản lý luồng dữ liệu kiểm kê (sơ đồ).";
            bool canOpenStocktake = UserSession.Current != null && UserSession.Current.HasPermission("WAREHOUSE.STOCK_VIEW", "VIEW");
            FvnConsoleScreen.StyleButton(_openStocktake, "MỞ KIỂM KÊ KHO", 170, (s, e) => OpenStocktake(), canOpenStocktake);
            _openStocktake.ToolTip = "Mở màn thao tác Kiểm kê kho MES. Màn hình này không tự ghi; quyền và phạm vi được kiểm lại ở đó và ở SQL.";
            FvnConsoleScreen.StyleButton(_refresh, "LÀM MỚI", 110, (s, e) => StartLoad());
            actions.Controls.Add(_openFlow);
            actions.Controls.Add(_openStocktake);
            actions.Controls.Add(_refresh);

            var body = new Panel();
            // Thứ tự Add: Fill trước rồi Top / Bottom (Fill được xếp sau cùng).
            body.Controls.Add(_grid);
            body.Controls.Add(actions);
            body.Controls.Add(_cards);

            _frame = FvnConsoleScreen.Compose(this, "MES CONTROL TOWER - KIỂM KÊ KHO",
                "Đóng kho → đếm → duyệt → ghi sổ → mở kho (PART / WIP / FG) | Chỉ đọc",
                filterCard, FvnConsoleScreen.FilterCardHeight, body);
            _frame.SetRuntime("Kiểm kê kho", true);

            _timer.Interval = 30000;
            _timer.Tick += (s, e) => { if (Visible && WindowState != FormWindowState.Minimized) StartLoad(); };
        }

        private void ConfigureWorker()
        {
            _worker.DoWork += (s, e) =>
            {
                var a = (LoadArgs)e.Argument;
                e.Result = _service.GetSnapshot(a.Site, a.From, a.To);
            };
            _worker.RunWorkerCompleted += (s, e) =>
            {
                _filters.SetBusy(false);
                if (e.Error != null)
                {
                    _frame.SetStatus("Không tải được dòng chảy kiểm kê: " + e.Error.GetBaseException().Message, true);
                    _frame.StatusBar.IsConnected = false;
                    return;
                }
                _frame.StatusBar.IsConnected = true;
                long keep = FocusedId();
                _data = ((StocktakeFlowSnapshot)e.Result).Grid ?? new DataTable();
                _grid.Bind(_data);
                ConfigureColumns();
                ApplyFilter();
                ShowCards();
                RestoreFocus(keep);
                int open = 0;
                foreach (DataRow row in _data.Rows)
                    if (row.Table.Columns.Contains("IsOpen") && !row.IsNull("IsOpen") && Convert.ToBoolean(row["IsOpen"])) open++;
                _frame.SetStatus("Đang theo dõi " + _data.Rows.Count.ToString("N0") + " đợt kiểm kê (" + open.ToString("N0") +
                    " đang mở) trong phạm vi được cấp. Màn hình chỉ đọc. Cập nhật " + DateTime.Now.ToString("HH:mm:ss") + ".", false);
            };
        }

        private void StartLoad()
        {
            if (_worker.IsBusy) return;
            if (string.IsNullOrWhiteSpace(_filters.SiteCode))
            {
                _frame.SetStatus("Không tìm thấy Site trong phạm vi được cấp cho tài khoản.", true);
                return;
            }
            _filters.SetBusy(true);
            _worker.RunWorkerAsync(new LoadArgs { Site = _filters.SiteCode, From = _filters.FromDate, To = _filters.ToDate });
        }

        private void ConfigureColumns()
        {
            var view = _grid.View;
            foreach (GridColumn column in view.Columns) column.Visible = false;
            string[,] layout =
            {
                { "StageText", "Chặng", "130" }, { "StocktakeNo", "Số đợt", "130" }, { "AreaText", "Area", "60" }, { "WarehouseName", "Kho", "160" },
                { "StatusText", "Trạng thái", "100" }, { "FrozenText", "Đóng kho", "120" }, { "ProgressPct", "% đã đếm", "80" },
                { "CountedLineCount", "Đã đếm", "70" }, { "LineCount", "Tổng dòng", "80" }, { "PendingLineCount", "Chưa đếm", "80" },
                { "RecountRequiredLineCount", "Cần đếm lại", "90" }, { "VarianceLineCount", "Dòng lệch", "80" }, { "DriftLineCount", "Dòng drift", "80" },
                { "ReasonMissingLineCount", "Thiếu lý do", "85" }, { "UnexpectedLineCount", "Ngoài snapshot", "100" },
                { "CreatedBy", "Người tạo", "110" }, { "AgeText", "Tuổi đợt", "80" }, { "WarnText", "Cảnh báo", "420" }
            };
            for (int i = 0; i < layout.GetLength(0); i++)
            {
                GridColumn column = view.Columns[layout[i, 0]];
                if (column == null) continue;
                column.Caption = layout[i, 1];
                column.Width = int.Parse(layout[i, 2]);
                column.Visible = true;
                column.VisibleIndex = i;
            }
        }

        private void ShowCards()
        {
            Func<string, int> docs = stage => CountWhere("StageCode='" + stage + "'");
            Func<string, string, int> sum = (column, stage) => SumWhere(column, "StageCode='" + stage + "'");
            int freeze = docs(StocktakeStage.Freeze), count = docs(StocktakeStage.Count), review = docs(StocktakeStage.Review),
                post = docs(StocktakeStage.Post), done = docs(StocktakeStage.Done);
            int recount = sum("RecountRequiredLineCount", StocktakeStage.Count), missing = sum("ReasonMissingLineCount", StocktakeStage.Review);
            int pending = sum("PendingLineCount", StocktakeStage.Count);
            var cards = new List<FvnFlowStageCard>
            {
                new FvnFlowStageCard
                {
                    Caption = "01  ĐÓNG KHO", Value = freeze.ToString("N0"), Unit = "Đợt", Glyph = "■", Accent = Color.FromArgb(96, 84, 170),
                    SubText = "Chờ đóng kho trước khi đếm",
                    BadgeText = freeze > 0 ? freeze + " chưa đóng" : string.Empty, BadgeKind = freeze > 0 ? FvnCardBadgeKind.Warning : FvnCardBadgeKind.None
                },
                new FvnFlowStageCard
                {
                    Caption = "02  ĐANG ĐẾM", Value = count.ToString("N0"), Unit = "Đợt", Glyph = "▤", Accent = Color.FromArgb(0, 150, 160),
                    SubText = "Chưa đếm: " + pending.ToString("N0") + " dòng",
                    BadgeText = recount > 0 ? recount + " cần đếm lại" : string.Empty, BadgeKind = recount > 0 ? FvnCardBadgeKind.Warning : FvnCardBadgeKind.None
                },
                new FvnFlowStageCard
                {
                    Caption = "03  DUYỆT", Value = review.ToString("N0"), Unit = "Đợt", Glyph = "✎", Accent = Color.FromArgb(92, 84, 200),
                    SubText = "Chờ duyệt / ghi sổ",
                    BadgeText = missing > 0 ? missing + " thiếu lý do" : string.Empty, BadgeKind = missing > 0 ? FvnCardBadgeKind.Warning : FvnCardBadgeKind.None
                },
                new FvnFlowStageCard
                {
                    Caption = "04  GHI SỔ & MỞ KHO", Value = post.ToString("N0"), Unit = "Đợt", Glyph = "⚑", Accent = Color.FromArgb(232, 130, 20),
                    SubText = "Đã ghi sổ, kho còn đóng",
                    BadgeText = post > 0 ? "Cần mở kho" : string.Empty, BadgeKind = post > 0 ? FvnCardBadgeKind.Danger : FvnCardBadgeKind.None
                },
                new FvnFlowStageCard
                {
                    Caption = "05  HOÀN TẤT", Value = done.ToString("N0"), Unit = "Đợt", Glyph = "✓", Accent = Color.FromArgb(34, 160, 84),
                    SubText = "Đã ghi sổ & mở kho / đã huỷ"
                }
            };
            _cards.SetCards(cards);
        }

        private int CountWhere(string filter)
        {
            return _data.Columns.Contains("StageCode") ? _data.Select(filter).Length : 0;
        }

        private int SumWhere(string column, string filter)
        {
            if (!_data.Columns.Contains(column) || !_data.Columns.Contains("StageCode")) return 0;
            object total = _data.Compute("SUM(" + column + ")", filter);
            return total == null || total == DBNull.Value ? 0 : Convert.ToInt32(total);
        }

        private void ApplyFilter()
        {
            string filter = string.Empty;
            int selected = _cards.SelectedIndex;
            if (selected >= 0 && selected < StocktakeStage.All.Length)
                filter = "[StageCode] = '" + StocktakeStage.All[selected] + "'";
            else if (_openOnly.Checked && _data.Columns.Contains("IsOpen"))
                filter = "[IsOpen] = true OR [StageCode] = 'POST'";
            _grid.View.ActiveFilterString = filter;
        }

        private long FocusedId()
        {
            DataRow row = _grid.View.FocusedRowHandle < 0 ? null : _grid.View.GetFocusedDataRow();
            return row != null && row.Table.Columns.Contains("StocktakeId") && !row.IsNull("StocktakeId") ? Convert.ToInt64(row["StocktakeId"]) : 0;
        }

        private void RestoreFocus(long id)
        {
            if (id <= 0 || !_data.Columns.Contains("StocktakeId")) return;
            for (int i = 0; i < _grid.View.RowCount; i++)
            {
                DataRow row = _grid.View.GetDataRow(i);
                if (row != null && !row.IsNull("StocktakeId") && Convert.ToInt64(row["StocktakeId"]) == id)
                {
                    _grid.View.FocusedRowHandle = i;
                    return;
                }
            }
        }

        private void OpenFlowConsole()
        {
            long id = FocusedId();
            try
            {
                using (var form = new FormMesStocktakeFlowConsole())
                {
                    form.PreloadContext(_filters.SiteCode, id);
                    form.ShowDialog(this);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Quản lý luồng dữ liệu kiểm kê", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            StartLoad();
        }

        private void OpenStocktake()
        {
            try
            {
                var row = _grid.View.FocusedRowHandle < 0 ? null : _grid.View.GetFocusedDataRow();
                string area = row != null && row.Table.Columns.Contains("AreaCode") && !row.IsNull("AreaCode") ? Convert.ToString(row["AreaCode"]).Trim() : null;
                var form = FormWindowManager.ShowSingle(this, () => new PCTP.Modules.KhoCore.UI.FormMesStocktake());
                if (form != null) form.PreloadContext(_filters.SiteCode, area, FocusedId(), null);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Kiểm kê kho MES", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private sealed class LoadArgs
        {
            public string Site;
            public DateTime? From;
            public DateTime? To;
        }
    }
}
