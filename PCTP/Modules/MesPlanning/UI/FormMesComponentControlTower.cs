using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using DevExpress.Data;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// MES CONTROL TOWER - Dòng chảy linh kiện. Màn hình giám sát chỉ đọc 6 chặng:
    /// 01 PO linh kiện → 02 Tem thùng / pallet → 03 Nhập kho PART → 04 Yêu cầu → 05 Xuất kho → 06 Tồn LotNo &amp; toàn nhà máy.
    /// Trả lời "LotNo nào đang kẹt ở chặng nào". CHỌN DÒNG LINH KIỆN chuyển ngữ cảnh sang
    /// QUẢN LÝ LINH KIỆN MES (FormKhoLinhKien) để làm sâu; màn hình này không ghi, không chuyển trạng thái.
    /// Dữ liệu: MES.usp_FVN_ComponentFlow_Grid / _Summary (migration 082).
    /// QC / đóng gói / yêu cầu khác chưa có bảng dữ liệu; chặng 04 chỉ đếm yêu cầu sản xuất theo BOM.
    /// </summary>
    public sealed class FormMesComponentControlTower : XtraForm
    {
        private static readonly string[] StageKeys = { "PO", "LABEL", "RECEIPT", "REQUEST", "ISSUE", "STOCK" };

        private readonly IComponentFlowService _service;
        // Form theo Site: mọi lệnh gọi service truyền Site tường minh và quyền kiểm theo đúng Site đó (AuthorizationGuard.DemandScope),
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteDateRangeFilterControl _filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false };
        private readonly FvnFlowStageCardsControl _stageCards = new FvnFlowStageCardsControl();
        private readonly FvnDepartmentTaskGridControl _grid = new FvnDepartmentTaskGridControl();
        private readonly FvnConsoleStatusBarControl _statusBar = new FvnConsoleStatusBarControl();
        private readonly SimpleButton _selectLine = new SimpleButton();
        private readonly SimpleButton _filterMenu = new SimpleButton();
        private readonly LabelControl _filterChip = new LabelControl();
        private readonly LabelControl _status = new LabelControl();
        private readonly LabelControl _refreshStamp = new LabelControl();
        private readonly BackgroundWorker _worker = new BackgroundWorker();
        private readonly System.Windows.Forms.Timer _refreshTimer = new System.Windows.Forms.Timer();
        private DataTable _data = new DataTable();
        private DataRow _summary;
        private string _filterMode = "ACTIVE";
        private string _stageError;   // lỗi tải dòng chặng 04–06 (vd chưa chạy migration 230/231); không được bị câu gợi ý ghi đè

        public FormMesComponentControlTower()
            : this(MesComponentFlowComposition.Create())
        {
        }

        public FormMesComponentControlTower(IComponentFlowService service)
        {
            AuthorizationGuard.Demand(ComponentFlowService.Function, "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            Text = "MES CONTROL TOWER - Dòng chảy linh kiện";
            AutoScaleMode = AutoScaleMode.Dpi;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1280, 720);
            _filters.RefreshRequested += (s, e) => StartLoad();
            _filters.SiteChanged += (s, e) => StartLoad();
            BuildUi();
            ConfigureWorker();
            Load += (s, e) =>
            {
                // Site chuẩn: dbo.vFVN_Site (FVN_PCTPSite liên kết IFS.FVN_Site) ∩ phạm vi tài khoản của chức năng.
                _filters.LoadSites(ComponentFlowService.Function);
                if (!string.IsNullOrEmpty(_filters.SiteLoadError)) _status.Text = "⚠  " + _filters.SiteLoadError;
                // Dựng sẵn khung 6 thẻ chặng + tiêu đề cột để màn hình luôn đúng bố cục,
                // kể cả khi chưa có Site trong phạm vi hoặc chưa tải được dữ liệu.
                ShowEmptyState();
                StartLoad();
            };
            FormClosed += (s, e) => _refreshTimer.Stop();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(12, 8, 12, 4),
                ColumnCount = 1,
                RowCount = 4,
                BackColor = Color.FromArgb(243, 246, 250)
            };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 64));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 124));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));

            var header = new PanelControl { Dock = DockStyle.Fill, BorderStyle = BorderStyles.Simple, Padding = new Padding(8, 6, 8, 4) };
            var headerLayout = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                ColumnCount = 2,
                RowCount = 1,
                Margin = Padding.Empty,
                Padding = Padding.Empty
            };
            headerLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            headerLayout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 220));
            headerLayout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            _filters.Dock = DockStyle.Fill;
            _selectLine.Text = "CHỌN DÒNG LINH KIỆN";
            _selectLine.Width = 200;
            _selectLine.Height = 32;
            _selectLine.Anchor = AnchorStyles.Right | AnchorStyles.Top;
            _selectLine.Enabled = UserSession.Current.HasPermission(ComponentFlowService.Function, "VIEW");
            _selectLine.ToolTip = "Chuyển ngữ cảnh dòng đang chọn sang màn hình Quản lý linh kiện MES.";
            _selectLine.Click += (s, e) => OpenComponentConsole();
            headerLayout.Controls.Add(_filters, 0, 0);
            headerLayout.Controls.Add(_selectLine, 1, 0);
            header.Controls.Add(headerLayout);

            _stageCards.Dock = DockStyle.Fill;
            _stageCards.CardClicked += (s, e) => ApplyFilter();

            _grid.Dock = DockStyle.Fill;
            _grid.View.RowStyle += View_RowStyle;
            _grid.View.CustomUnboundColumnData += View_CustomUnboundColumnData;
            _grid.View.DoubleClick += (s, e) => { if (_grid.IsOverDataRow()) OpenComponentConsole(); };

            var gridHost = new Panel { Dock = DockStyle.Fill };
            var filterBar = new Panel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(8, 6, 8, 4) };
            _filterMenu.Text = "▼  Lọc";
            _filterMenu.Width = 84;
            _filterMenu.Height = 30;
            _filterMenu.Dock = DockStyle.Left;
            _filterMenu.Click += (s, e) => ShowFilterMenu();
            _filterChip.AutoSizeMode = LabelAutoSizeMode.None;
            _filterChip.Dock = DockStyle.Fill;
            _filterChip.Padding = new Padding(10, 0, 0, 0);
            _filterChip.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            filterBar.Controls.Add(_filterChip);
            filterBar.Controls.Add(_filterMenu);
            gridHost.Controls.Add(_grid);
            gridHost.Controls.Add(filterBar);

            var footer = new PanelControl { Dock = DockStyle.Fill, BorderStyle = BorderStyles.NoBorder };
            _status.Dock = DockStyle.Fill;
            _status.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            _refreshStamp.Dock = DockStyle.Right;
            _refreshStamp.Width = 220;
            _refreshStamp.Appearance.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Far;
            _refreshStamp.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            footer.Controls.Add(_status);
            footer.Controls.Add(_refreshStamp);

            root.Controls.Add(header, 0, 0);
            root.Controls.Add(_stageCards, 0, 1);
            root.Controls.Add(gridHost, 0, 2);
            root.Controls.Add(footer, 0, 3);

            _statusBar.UserName = UserSession.Current.DisplayName ?? UserSession.Current.UserName;
            Controls.Add(root);
            Controls.Add(_statusBar);
            UpdateFilterChip();
        }

        // ------------------------------------------------------------------ nạp dữ liệu
        /// <summary>Khung rỗng: 6 thẻ chặng giá trị 0 và đủ cột lưới, thay bằng dữ liệu thật khi tải xong.</summary>
        private void ShowEmptyState()
        {
            var table = new DataTable();
            foreach (var name in new[] { "PoLotKey", "PartDescription", "PartNo", "SiteCode", "LocationText", "FlowStage",
                "UnitCode", "MaterialStatus", "Warning", "StatusText", "PoStatus" })
                table.Columns.Add(name, typeof(string));
            foreach (var name in new[] { "Qty", "ReceivedQty" })
                table.Columns.Add(name, typeof(decimal));
            table.Columns.Add("TransactionDate", typeof(DateTime));
            table.Columns.Add("PurchaseOrderId", typeof(long));
            table.Columns.Add("ComponentLotId", typeof(long));
            table.Columns.Add("IsPrinted", typeof(bool));
            _data = table;
            _summary = null;
            PrepareColumns(_data);
            _grid.Bind(_data);
            ConfigureColumns();
            ApplyFilter();
            UpdateCards();
        }

        private void ConfigureWorker()
        {
            _worker.DoWork += (s, e) =>
            {
                var a = (LoadArgs)e.Argument;
                ComponentFlowSnapshot snap = _service.GetSnapshot(a.Site, a.From, a.To);
                string stageError = null;
                try
                {
                    DataTable extra = _service.GetStageRows(a.Site, a.From, a.To);
                    if (extra != null && extra.Rows.Count > 0)
                    {
                        if (snap.Grid == null) snap.Grid = extra.Clone();
                        snap.Grid.Merge(extra, false, MissingSchemaAction.Add);
                    }
                }
                catch (Exception ex)
                {
                    // Chưa chạy migration 230 (hoặc lỗi riêng phần này): vẫn hiện dòng PO / LotNo.
                    stageError = ex.GetBaseException().Message;
                }
                e.Result = new LoadResult { Snapshot = snap, StageError = stageError };
            };
            _worker.RunWorkerCompleted += (s, e) =>
            {
                _filters.SetBusy(false);
                if (e.Error != null)
                {
                    _status.Text = "⚠  Không tải được dòng chảy linh kiện: " + e.Error.GetBaseException().Message;
                    _statusBar.IsConnected = false;
                    return;
                }
                _statusBar.IsConnected = true;
                var loaded = (LoadResult)e.Result;
                var snapshot = loaded.Snapshot;
                _data = snapshot.Grid ?? new DataTable();
                _summary = snapshot.Summary;
                PrepareColumns(_data);
                _grid.Bind(_data);
                ConfigureColumns();
                ApplyFilter();
                UpdateCards();
                _refreshStamp.Text = "Cập nhật: " + DateTime.Now.ToString("HH:mm:ss");
                _status.Text = "Đang theo dõi " + _data.Rows.Count.ToString("N0") +
                    " dòng PO / LotNo trong phạm vi Site được cấp. Màn hình chỉ đọc.";
                _stageError = loaded.StageError;
                string notice = StatusNotice(StageHintText());
                if (notice.Length > 0) _status.Text = _status.Text + (_stageError != null ? "  |  " : string.Empty) + notice;
            };
            _refreshTimer.Interval = 15000;
            _refreshTimer.Tick += (s, e) => StartLoad();
            _refreshTimer.Start();
        }

        private void StartLoad()
        {
            if (_worker.IsBusy) return;
            if (string.IsNullOrWhiteSpace(_filters.SiteCode))
            {
                _status.Text = "⚠  Không tìm thấy Site trong phạm vi được cấp cho tài khoản.";
                return;
            }
            _filters.SetBusy(true);
            _status.Text = "Đang đồng bộ PO, tem, nhập kho, yêu cầu, xuất kho và tồn LotNo...";
            _worker.RunWorkerAsync(new LoadArgs { Site = _filters.SiteCode, From = _filters.FromDate, To = _filters.ToDate });
        }

        // ------------------------------------------------------------------ cột hiển thị
        private static string StageName(string stage)
        {
            switch (stage)
            {
                case "PO": return "01 PO linh kiện";
                case "LABEL": return "02 Tem thùng / Pallet";
                case "RECEIPT": return "03 Nhập kho PART";
                case "REQUEST": return "04 Yêu cầu SX";
                case "ISSUE": return "05 Xuất kho";
                case "STOCK": return "06 Tồn WIP / LotNo";
                default: return stage;
            }
        }

        private static void PrepareColumns(DataTable table)
        {
            foreach (var name in new[] { "StageText", "PartText", "WarningText" })
                if (!table.Columns.Contains(name)) table.Columns.Add(name, typeof(string));
            if (!table.Columns.Contains("HasWarning")) table.Columns.Add("HasWarning", typeof(bool));
            foreach (DataRow row in table.Rows)
            {
                row["StageText"] = StageName(Convert.ToString(row["FlowStage"]));
                string desc = Convert.ToString(row["PartDescription"]);
                row["PartText"] = string.IsNullOrWhiteSpace(desc) ? Convert.ToString(row["PartNo"]) : desc;
                bool warn = row["Warning"] != DBNull.Value && !string.IsNullOrWhiteSpace(Convert.ToString(row["Warning"]));
                row["HasWarning"] = warn;
                row["WarningText"] = warn ? Convert.ToString(row["Warning"]) : "—";
            }
        }

        private void ConfigureColumns()
        {
            var view = _grid.View;
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in view.Columns) column.Visible = false;
            if (view.Columns["RowNo"] == null)
                view.Columns.AddField("RowNo").UnboundType = UnboundColumnType.Integer;

            string[,] layout =
            {
                { "RowNo", "STT", "56" }, { "PoLotKey", "Mã PO / LotNo", "250" }, { "PartText", "Tên linh kiện", "230" },
                { "SiteCode", "Site", "90" }, { "LocationText", "Vị trí / Tuyến", "170" }, { "StageText", "Công đoạn di chuyển", "170" },
                { "Qty", "Số lượng", "100" }, { "PartOnHandQty", "Tồn PART", "90" }, { "WipOnHandQty", "Tồn WIP", "90" },
                { "UnitCode", "Đơn vị", "70" }, { "TransactionDate", "Ngày giao dịch", "120" },
                { "MaterialStatus", "Trạng thái vật tư", "170" }, { "WarningText", "Cảnh báo / Điểm nghẽn", "250" },
                { "StatusText", "Trạng thái", "120" }
            };
            for (int i = 0; i < layout.GetLength(0); i++)
            {
                var column = view.Columns[layout[i, 0]];
                if (column == null) continue;
                column.Caption = layout[i, 1];
                column.Width = int.Parse(layout[i, 2]);
                column.Visible = true;
                column.VisibleIndex = i;
            }
            var qty = view.Columns["Qty"];
            if (qty != null)
            {
                qty.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                qty.DisplayFormat.FormatString = "n0";
                qty.SummaryItem.SummaryType = SummaryItemType.Sum;
                qty.SummaryItem.DisplayFormat = "{0:n0}";
            }
            foreach (string stockColumn in new[] { "PartOnHandQty", "WipOnHandQty" })
            {
                var stock = view.Columns[stockColumn];
                if (stock == null) continue;
                stock.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                stock.DisplayFormat.FormatString = "n0";
            }
            var date = view.Columns["TransactionDate"];
            if (date != null)
            {
                date.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                date.DisplayFormat.FormatString = "dd/MM/yyyy";
            }
            view.OptionsView.ShowFooter = true;
            view.OptionsView.ShowAutoFilterRow = false;
        }

        private void View_CustomUnboundColumnData(object sender, DevExpress.XtraGrid.Views.Base.CustomColumnDataEventArgs e)
        {
            if (e.Column.FieldName == "RowNo" && e.IsGetData) e.Value = e.ListSourceRowIndex + 1;
        }

        private void View_RowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            var row = _grid.View.GetDataRow(e.RowHandle);
            if (row == null || !row.Table.Columns.Contains("HasWarning")) return;
            if (Convert.ToBoolean(row["HasWarning"]) && e.RowHandle != _grid.View.FocusedRowHandle)
            {
                e.Appearance.BackColor = Color.FromArgb(255, 243, 214);
                e.Appearance.Options.UseBackColor = true;
            }
        }

        // ------------------------------------------------------------------ lọc
        private void ShowFilterMenu()
        {
            var menu = new ContextMenuStrip();
            Action<string, string> add = (caption, mode) =>
            {
                var item = new ToolStripMenuItem(caption) { Checked = _filterMode == mode };
                item.Click += (s, e) => { _filterMode = mode; ApplyFilter(); };
                menu.Items.Add(item);
            };
            add("Dòng chảy Đang hoạt động & Cảnh báo", "ACTIVE");
            add("Chỉ dòng có cảnh báo", "WARNING");
            add("Hoàn thành", "DONE");
            add("Tất cả dòng chảy", "ALL");
            menu.Show(_filterMenu, new Point(0, _filterMenu.Height));
        }

        private void ApplyFilter()
        {
            if (!_data.Columns.Contains("StatusText")) { UpdateFilterChip(); return; }
            var parts = new List<string>();
            switch (_filterMode)
            {
                case "ACTIVE": parts.Add("([StatusText] <> 'Hoàn thành' OR [HasWarning] = True)"); break;
                case "WARNING": parts.Add("[HasWarning] = True"); break;
                case "DONE": parts.Add("[StatusText] = 'Hoàn thành'"); break;
            }
            int selected = _stageCards.SelectedIndex;
            if (selected >= 0 && selected < StageKeys.Length) parts.Add("[FlowStage] = '" + StageKeys[selected] + "'");
            _grid.View.ActiveFilterString = string.Join(" AND ", parts);
            UpdateFilterChip();
            string notice = StatusNotice(StageHintText());
            if (notice.Length > 0) _status.Text = notice;
        }

        /// <summary>Lỗi tải dòng chặng 04–06 (nếu có) luôn đứng trước câu gợi ý của chặng đang chọn.</summary>
        private string StatusNotice(string stageHint)
        {
            string error = string.IsNullOrEmpty(_stageError) ? string.Empty :
                "⚠ Chưa tải được dòng yêu cầu / phiếu xuất / tồn (đã chạy migration 230 và 231 chưa?): " + _stageError;
            if (error.Length == 0) return stageHint ?? string.Empty;
            return string.IsNullOrEmpty(stageHint) ? error : error + "  |  " + stageHint;
        }

        /// <summary>
        /// Thẻ 04–06 đếm theo toàn Site (yêu cầu SX, phiếu xuất, tồn) còn lưới chỉ liệt kê dòng PO/LotNo theo Ngày PO.
        /// Bấm một chặng mà lưới trống thì giải thích vì sao, thay vì để người dùng tưởng thẻ không bấm được.
        /// </summary>
        private string StageHintText()
        {
            int selected = _stageCards.SelectedIndex;
            if (selected < 0 || selected >= StageKeys.Length || _grid.View.DataRowCount > 0) return string.Empty;

            string[] names = { "01 PO linh kiện", "02 Tem thùng / Pallet", "03 Nhập kho PART", "04 Yêu cầu SX", "05 Xuất kho", "06 Tồn LotNo" };
            DateTime? from = _filters.FromDate, to = _filters.ToDate;
            string range = (from.HasValue ? from.Value.ToString("dd/MM/yyyy") : "…") + " – " + (to.HasValue ? to.Value.ToString("dd/MM/yyyy") : "…");
            string head = "Chặng " + names[selected] + ": không có dòng nào trong lưới. ";

            if (selected <= 2)
                return head + "Site " + _filters.SiteCode + " không có PO / tem / nhập kho nào có Ngày PO trong " + range +
                    ". Mở rộng Từ ngày / Đến ngày rồi Làm mới.";

            decimal count = selected == 3 ? Dec(_summary, "OpenDemandCount")
                          : selected == 4 ? Dec(_summary, "PostedIssueCount")
                          : Dec(_summary, "PartOnHandQty") + Dec(_summary, "WipOnHandQty");
            if (count <= 0m)
                return head + "Số liệu toàn Site cho chặng này cũng đang bằng 0 trong " + range + ".";

            return head + "Thẻ đếm theo toàn Site (" + Compact(count) + "), còn lưới chỉ liệt kê dòng PO / LotNo có PO trong " + range +
                ". Nếu thẻ có số mà lưới vẫn trống, kiểm tra đã chạy migration 230 / 231 chưa và bộ lọc 'Dòng chảy Đang hoạt động & Cảnh báo'.";
        }

        private void UpdateFilterChip()
        {
            string mode = _filterMode == "WARNING" ? "Chỉ dòng có cảnh báo" :
                _filterMode == "DONE" ? "Hoàn thành" :
                _filterMode == "ALL" ? "Tất cả dòng chảy" : "Dòng chảy Linh kiện Đang hoạt động & Cảnh báo";
            string[] names = { "01 PO linh kiện", "02 Tem thùng / Pallet", "03 Nhập kho PART", "04 Yêu cầu", "05 Xuất kho", "06 Tồn LotNo" };
            int selected = _stageCards.SelectedIndex;
            _filterChip.Text = "Bộ lọc: " + mode +
                (selected >= 0 && selected < names.Length
                    ? "  ›  Chặng " + names[selected] + "  (" + _grid.View.DataRowCount.ToString("N0") + " dòng)"
                    : string.Empty);
        }

        // ------------------------------------------------------------------ 6 thẻ chặng
        private static string Compact(decimal value)
        {
            if (value >= 1000000m) return (value / 1000000m).ToString("0.#") + "M";
            if (value >= 1000m) return (value / 1000m).ToString(value >= 100000m ? "0" : "0.#") + "K";
            return value.ToString("N0");
        }

        private static decimal Dec(DataRow row, string column)
        {
            if (row == null || !row.Table.Columns.Contains(column) || row[column] == DBNull.Value) return 0m;
            return Convert.ToDecimal(row[column]);
        }

        private void UpdateCards()
        {
            var poStatus = new Dictionary<long, string>();
            int lots = 0, printed = 0, received = 0, waitingReceive = 0;
            foreach (DataRow row in _data.Rows)
            {
                if (row["PurchaseOrderId"] != DBNull.Value)
                    poStatus[Convert.ToInt64(row["PurchaseOrderId"])] = Convert.ToString(row["PoStatus"]);
                if (row["ComponentLotId"] == DBNull.Value) continue;
                lots++;
                if (Convert.ToBoolean(row["IsPrinted"])) printed++;
                decimal qty = Dec(row, "Qty"), got = Dec(row, "ReceivedQty");
                if (got > 0m) received++;
                if (got < qty) waitingReceive++;
            }
            int poTotal = poStatus.Count;
            int poReleased = poStatus.Values.Count(v => v != "DRAFT" && v != "VALIDATED");
            int poWaiting = poTotal - poReleased;

            decimal partQty = Dec(_summary, "PartOnHandQty");
            decimal wipQty = Dec(_summary, "WipOnHandQty");
            int openDemand = (int)Dec(_summary, "OpenDemandCount");
            int shortDemand = (int)Dec(_summary, "ShortDemandCount");
            int readyDemand = (int)Dec(_summary, "ReadyDemandCount");
            int issues = (int)Dec(_summary, "PostedIssueCount");

            var K = PCTP.Shared.MesControls.FvnCardBadgeKind.Info;
            var W = PCTP.Shared.MesControls.FvnCardBadgeKind.Warning;
            var N = PCTP.Shared.MesControls.FvnCardBadgeKind.None;
            var cards = new List<FvnFlowStageCard>
            {
                new FvnFlowStageCard
                {
                    Caption = "01  PO LINH KIỆN", Value = poTotal.ToString("N0"), Unit = "PO", Glyph = "☰",
                    Accent = Color.FromArgb(46, 110, 190), SubText = "Draft → Released",
                    BadgeText = poReleased + " Đã phát hành", BadgeKind = K,
                    BadgeText2 = poWaiting + " Chờ", BadgeKind2 = N
                },
                new FvnFlowStageCard
                {
                    Caption = "02  TEM THÙNG / PALLET", Value = lots.ToString("N0"), Unit = "Lô", Glyph = "▥",
                    Accent = Color.FromArgb(0, 150, 160), SubText = "In mã vạch & QR LotNo",
                    BadgeText = printed + " Đã in", BadgeKind = K,
                    BadgeText2 = (lots - printed) + " Chờ in", BadgeKind2 = N
                },
                new FvnFlowStageCard
                {
                    Caption = "03  NHẬP KHO PART", Value = received.ToString("N0"), Unit = "Lô", Glyph = "⛟",
                    Accent = Color.FromArgb(92, 84, 200), SubText = "Kho linh kiện Part",
                    BadgeText = waitingReceive > 0 ? waitingReceive + " Chờ nhập" : string.Empty, BadgeKind = W
                },
                new FvnFlowStageCard
                {
                    Caption = "04  YÊU CẦU", Value = openDemand.ToString("N0"), Unit = "Yêu cầu", Glyph = "✎",
                    Accent = Color.FromArgb(232, 130, 20), SubText = "Yêu cầu SX theo BOM",
                    BadgeText = shortDemand > 0 ? shortDemand + " Thiếu linh kiện" : string.Empty, BadgeKind = W
                },
                new FvnFlowStageCard
                {
                    Caption = "05  XUẤT KHO", Value = issues.ToString("N0"), Unit = "Phiếu", Glyph = "⇥",
                    Accent = Color.FromArgb(40, 120, 210), SubText = "Part → WIP / Sản xuất",
                    BadgeText = readyDemand + " Chờ xuất", BadgeKind = K
                },
                new FvnFlowStageCard
                {
                    Caption = "06  TỒN LOTNO & TOÀN NHÀ MÁY", Value = Compact(partQty + wipQty), Unit = "pcs", Glyph = "✔",
                    Accent = Color.FromArgb(34, 160, 84), SubText = "Tồn WIP: " + Compact(wipQty),
                    BadgeText = wipQty > 0m ? "Tồn WIP chưa tiêu hao" : string.Empty, BadgeKind = W
                }
            };
            _stageCards.SetCards(cards);
        }

        // ------------------------------------------------------------------ chuyển ngữ cảnh sang Quản lý linh kiện MES
        private void OpenComponentConsole()
        {
            var row = _grid.View.GetFocusedDataRow();
            if (row == null)
            {
                XtraMessageBox.Show(this, "Hãy chọn một dòng PO / LotNo trong danh sách trước.",
                    "Chọn dòng linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            try
            {
                using (var form = new PCTP.Modules.KhoLinhKien.UI.FormKhoLinhKien())
                {
                    form.PreloadContext(
                        Convert.ToString(row["SiteCode"]),
                        Convert.ToString(row["PurchaseOrderNo"]),
                        row["LotNo"] == DBNull.Value ? string.Empty : Convert.ToString(row["LotNo"]),
                        Convert.ToString(row["PartNo"]),
                        Convert.ToString(row["FlowStage"]));
                    form.ShowDialog(this);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Quản lý linh kiện MES", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            StartLoad();
        }

        private sealed class LoadResult
        {
            public ComponentFlowSnapshot Snapshot;
            public string StageError;
        }

        private sealed class LoadArgs
        {
            public string Site;
            public DateTime? From;
            public DateTime? To;
        }
    }
}
