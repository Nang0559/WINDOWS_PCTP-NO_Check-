using System;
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
    /// QUẢN LÝ LUỒNG DỮ LIỆU KIỂM KÊ KHO - cùng khuôn với "Quản lý luồng dữ liệu kho TP": sơ đồ 6 làn (<see cref="MesStocktakeFlowMapControl"/>)
    /// + danh sách đợt kiểm kê + khối ACTIVE CONTEXT (số đợt, Area, kho, trạng thái, đóng kho, tiến độ đếm...) và nút MỞ KIỂM KÊ KHO / LÀM MỚI.
    /// CHỈ ĐỌC: dữ liệu từ <see cref="IStocktakeFlowService"/> (MES.vw_FVN_StocktakeSummary, migration 206); không có đường ghi mới.
    /// Quyền: WAREHOUSE.STOCK_VIEW / VIEW + phạm vi AREA / WAREHOUSE; số lệch / drift / thiếu lý do chỉ hiện cho người có STOCK_ADJUST / APPROVE trong Area.
    /// </summary>
    public sealed class FormMesStocktakeFlowConsole : XtraForm
    {
        private readonly IStocktakeFlowService _service;
        private readonly FvnSiteDateRangeFilterControl _filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false };
        private readonly Panel _body = new Panel { BackColor = FvnConsoleTheme.Background };
        private readonly MesStocktakeFlowMapControl _flowMap = new MesStocktakeFlowMapControl();
        private readonly FvnDepartmentTaskGridControl _grid = new FvnDepartmentTaskGridControl();
        private readonly BackgroundWorker _worker = new BackgroundWorker();
        private readonly TextEdit _ctxNo = ReadOnlyBox(), _ctxArea = ReadOnlyBox(), _ctxWarehouse = ReadOnlyBox(), _ctxStatus = ReadOnlyBox(),
            _ctxFrozen = ReadOnlyBox(), _ctxProgress = ReadOnlyBox(), _ctxRecount = ReadOnlyBox(), _ctxPeople = ReadOnlyBox();
        private readonly SimpleButton _btnOpen = new SimpleButton();
        private readonly SimpleButton _btnRefresh = new SimpleButton();
        private Control _contextPanel;
        private FvnConsoleScreenFrame _frame;
        private DataTable _data = new DataTable();
        private string _pendingSite;
        private long _pendingId;

        public FormMesStocktakeFlowConsole()
            : this(MesStocktakeFlowComposition.Create())
        {
        }

        public FormMesStocktakeFlowConsole(IStocktakeFlowService service)
        {
            AuthorizationGuard.Demand(StocktakeFlowService.Function, "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            Text = "QUẢN LÝ LUỒNG DỮ LIỆU KIỂM KÊ KHO - Stocktake Flow Console";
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
                LayoutBody();
                _filters.LoadSites(StocktakeFlowService.Function, _pendingSite);
                if (!string.IsNullOrEmpty(_filters.SiteLoadError)) _frame.SetStatus(_filters.SiteLoadError, true);
                StartLoad();
            };
        }

        private static TextEdit ReadOnlyBox()
        {
            return new TextEdit { Properties = { ReadOnly = true }, Dock = DockStyle.Fill };
        }

        /// <summary>Nhận ngữ cảnh từ Control Tower: Site + đợt kiểm kê để chọn lại đúng dòng sau khi nạp.</summary>
        public void PreloadContext(string siteCode, long stocktakeId)
        {
            _pendingSite = siteCode;
            _pendingId = stocktakeId;
        }

        private void BuildUi()
        {
            var filterCard = FvnConsoleScreen.CreateFilterCard(_filters);

            _grid.Dock = DockStyle.Fill;
            _grid.View.FocusedRowChanged += (s, e) => UpdateContext();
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

            // Bố cục DOCK (như màn kho TP): sơ đồ (Top) + Active Context (Bottom) có chiều cao tính sẵn, lưới (Fill) nhận phần còn lại.
            _contextPanel = BuildContextPanel();
            _contextPanel.Dock = DockStyle.Bottom;
            _flowMap.Dock = DockStyle.Top;
            _flowMap.MinimumSize = new Size(0, 0);
            _flowMap.NodeClicked += FlowNodeClicked;
            _body.Controls.Add(_grid);
            _body.Controls.Add(_contextPanel);
            _body.Controls.Add(_flowMap);
            _body.Resize += (s, e) => LayoutBody();

            _frame = FvnConsoleScreen.Compose(this, "QUẢN LÝ LUỒNG DỮ LIỆU KIỂM KÊ KHO",
                "Sơ đồ luồng kiểm kê: lập đợt → đóng kho → đếm → nộp & duyệt → ghi sổ → mở kho | Chỉ đọc",
                filterCard, FvnConsoleScreen.FilterCardHeight, _body);
            _frame.SetRuntime("Kiểm kê kho", true);
        }

        private void LayoutBody()
        {
            if (_body.ClientSize.Height <= 0 || _body.ClientSize.Width <= 0) return;
            int rowHeight = Math.Max(40, Font.Height + 22);
            int contextHeight = rowHeight * 2 + 56;
            int available = _body.ClientSize.Height - contextHeight;
            int byWidth = (int)(_body.ClientSize.Width * (MesFlowCanvasControl.CanvasHeight / MesFlowCanvasControl.CanvasWidth));
            int flow = Math.Min(byWidth, (int)(available * 0.52));
            flow = Math.Min(flow, available - 180);
            flow = Math.Max(flow, 0);
            _contextPanel.Height = contextHeight;
            _flowMap.Height = flow;
            _flowMap.Visible = flow >= 160;   // màn quá thấp: ẩn sơ đồ, giữ lưới + Active Context
        }

        private Control BuildContextPanel()
        {
            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 9, RowCount = 2, Padding = new Padding(8, 4, 8, 4) };
            for (int i = 0; i < 8; i++)
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, i % 2 == 0 ? 8 : 16));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 340));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));

            Action<string, Control, int, int> field = (caption, box, col, row) =>
            {
                grid.Controls.Add(new LabelControl { Text = caption, Dock = DockStyle.Fill }, col, row);
                grid.Controls.Add(box, col + 1, row);
            };
            field("Số đợt", _ctxNo, 0, 0);
            field("Area / Kho", _ctxArea, 2, 0);
            field("Trạng thái", _ctxStatus, 4, 0);
            field("Đóng kho", _ctxFrozen, 6, 0);
            field("Tiến độ đếm", _ctxProgress, 0, 1);
            field("Cần đếm lại", _ctxRecount, 2, 1);
            field("Người", _ctxPeople, 4, 1);
            field("Kho", _ctxWarehouse, 6, 1);

            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Padding = new Padding(0, 6, 0, 0) };
            bool canOpen = UserSession.Current != null && UserSession.Current.HasPermission("WAREHOUSE.STOCK_VIEW", "VIEW");
            FvnConsoleScreen.StyleButton(_btnOpen, "MỞ KIỂM KÊ KHO", 160, (s, e) => OpenStocktake(null), canOpen);
            _btnOpen.ToolTip = "Mở màn thao tác Kiểm kê kho MES. Màn hình này không tự ghi; quyền và phạm vi được kiểm lại ở đó và ở SQL.";
            FvnConsoleScreen.StyleButton(_btnRefresh, "LÀM MỚI", 110, (s, e) => StartLoad());
            actions.Controls.Add(_btnOpen);
            actions.Controls.Add(_btnRefresh);
            grid.Controls.Add(actions, 8, 0);
            grid.SetRowSpan(actions, 2);

            return new GroupControl { Text = "THÔNG TIN ĐỢT KIỂM KÊ && THAO TÁC NHANH (ACTIVE CONTEXT)", Dock = DockStyle.Fill, Controls = { grid } };
        }

        // ------------------------------------------------------------------ nạp dữ liệu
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
                    _frame.SetStatus("Không tải được luồng kiểm kê: " + e.Error.GetBaseException().Message, true);
                    _frame.StatusBar.IsConnected = false;
                    return;
                }
                _frame.StatusBar.IsConnected = true;
                long keep = _pendingId > 0 ? _pendingId : FocusedId();
                _data = ((StocktakeFlowSnapshot)e.Result).Grid ?? new DataTable();
                _grid.Bind(_data);
                ConfigureColumns();
                SelectId(keep);
                _pendingId = 0;
                UpdateContext();
                _frame.SetStatus("Đang hiển thị " + _data.Rows.Count.ToString("N0") + " đợt kiểm kê. Màn hình chỉ đọc.", false);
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
                { "LineCount", "Tổng dòng", "80" }, { "PendingLineCount", "Chưa đếm", "80" }, { "RecountRequiredLineCount", "Cần đếm lại", "90" },
                { "CreatedBy", "Người tạo", "110" }, { "WarnText", "Cảnh báo", "420" }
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

        private long FocusedId()
        {
            DataRow row = _grid.View.FocusedRowHandle < 0 ? null : _grid.View.GetFocusedDataRow();
            return row != null && row.Table.Columns.Contains("StocktakeId") && !row.IsNull("StocktakeId") ? Convert.ToInt64(row["StocktakeId"]) : 0;
        }

        private void SelectId(long id)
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

        // ------------------------------------------------------------------ Active Context (chỉ hiển thị)
        private void UpdateContext()
        {
            DataRow row = _grid.View.FocusedRowHandle < 0 ? null : _grid.View.GetFocusedDataRow();
            Func<string, string> text = column =>
                row != null && row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;

            _ctxNo.Text = text("StocktakeNo");
            _ctxArea.Text = text("AreaText");
            _ctxWarehouse.Text = text("WarehouseName").Length == 0 && row != null ? "Toàn Area" : text("WarehouseName");
            _ctxStatus.Text = text("StatusText");
            _ctxFrozen.Text = text("FrozenText");
            _ctxProgress.Text = row == null ? string.Empty : text("CountedLineCount") + " / " + text("LineCount") + " dòng (" + text("ProgressPct") + "%)";
            string recount = text("RecountRequiredLineCount");
            _ctxRecount.Text = recount.Length == 0 ? string.Empty : recount + " dòng";
            _ctxPeople.Text = row == null ? string.Empty : "Tạo: " + text("CreatedBy")
                + (text("SubmittedBy").Length > 0 ? " · Nộp: " + text("SubmittedBy") : string.Empty)
                + (text("ApprovedBy").Length > 0 ? " · Duyệt: " + text("ApprovedBy") : string.Empty);

            string status = text("Status");
            bool frozen = text("IsFrozen") == "True";
            bool requireFreeze = text("RequireFreeze") != "False";
            bool canSee = text("CanSeeVariance") == "True";
            Func<string, bool> positive = column => { int n; return int.TryParse(text(column), out n) && n > 0; };
            _flowMap.ApplyRowState(text("StageCode"), status, frozen, requireFreeze,
                positive("RecountRequiredLineCount"),
                canSee && positive("DriftLineCount"),
                canSee && positive("ReasonMissingLineCount"));

            bool open = text("IsOpen") == "True";
            // Node chỉ bấm được khi có đợt đang chọn (trừ "Tạo đợt"); bấm = mở màn Kiểm kê kho MES tại đúng đợt / đúng nút.
            bool has = row != null;
            const string pick = "Chọn một đợt kiểm kê trong danh sách để mở bước này.";
            Action<string, FlowNodeVisual, bool, string> node = (key, visual, enabled, tip) =>
                _flowMap.SetNode(key, enabled ? visual : FlowNodeVisual.Disabled, enabled, enabled ? tip : pick);
            node("create", FlowNodeVisual.Ready, true, "Tạo đợt: mở màn Kiểm kê kho MES (chụp snapshot tồn theo Area / kho).");
            node("freeze", status.Length > 0 && open && !frozen && requireFreeze ? FlowNodeVisual.Current : FlowNodeVisual.Ready, has,
                "Đóng kho cần WAREHOUSE.STOCKTAKE_FREEZE / CONFIRM; thường do người duyệt thực hiện trước khi đếm.");
            node("count", text("StageCode") == StocktakeStage.Count ? FlowNodeVisual.Current : FlowNodeVisual.Ready, has,
                "Đếm tay, nhập Excel hoặc xác nhận khớp; đếm mù (người đếm không thấy tồn).");
            node("submit", Ready(status == "COUNTING"), has, "Nộp khi mọi dòng đã đếm và không còn dòng cần đếm lại.");
            node("approve", text("StageCode") == StocktakeStage.Review ? FlowNodeVisual.Current : FlowNodeVisual.Ready, has,
                "Người duyệt khác người đếm / nộp; ghi lý do lệch tại bước này.");
            node("post", status == "POSTED" ? FlowNodeVisual.Done : FlowNodeVisual.Ready, has,
                "Ghi chênh lệch qua ledger (ADJUST_IN / ADJUST_OUT); không ghi trực tiếp bảng tồn.");
            node("unfreeze", text("StageCode") == StocktakeStage.Post ? FlowNodeVisual.Current : FlowNodeVisual.Ready, has,
                "Mở kho cần WAREHOUSE.STOCKTAKE_FREEZE / CANCEL và lý do.");
            node("audit", Ready(has), has, "Lịch sử từng lần đếm / duyệt: mở màn Kiểm kê kho MES (nút Lịch sử).");
        }

        private static FlowNodeVisual Ready(bool current)
        {
            return current ? FlowNodeVisual.Current : FlowNodeVisual.Ready;
        }

        /// <summary>Bấm node = mở màn Kiểm kê kho MES tại đúng đợt và đưa focus tới nút thao tác; không tự ghi dữ liệu.</summary>
        private void FlowNodeClicked(object sender, FlowNodeEventArgs e)
        {
            if (!e.Enabled)
            {
                _frame.SetStatus(string.IsNullOrWhiteSpace(e.Tooltip) ? "Bước này chưa đủ điều kiện thao tác." : e.Tooltip, false);
                return;
            }
            if (!(UserSession.Current != null && UserSession.Current.HasPermission("WAREHOUSE.STOCK_VIEW", "VIEW")))
            {
                _frame.SetStatus("Bạn không có quyền WAREHOUSE.STOCK_VIEW để mở màn Kiểm kê kho MES.", true);
                return;
            }
            OpenStocktake(e.Key);
        }

        private void OpenStocktake(string nodeKey)
        {
            try
            {
                DataRow row = _grid.View.FocusedRowHandle < 0 ? null : _grid.View.GetFocusedDataRow();
                string area = row != null && row.Table.Columns.Contains("AreaCode") && !row.IsNull("AreaCode") ? Convert.ToString(row["AreaCode"]).Trim() : null;
                var form = FormWindowManager.ShowSingle(this, () => new PCTP.Modules.KhoCore.UI.FormMesStocktake());
                if (form != null) form.PreloadContext(_filters.SiteCode, area, FocusedId(), nodeKey);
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
