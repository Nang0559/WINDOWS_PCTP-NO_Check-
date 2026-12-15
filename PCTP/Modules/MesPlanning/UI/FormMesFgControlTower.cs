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
    /// MES CONTROL TOWER - Dòng chảy kho thành phẩm. Màn hình giám sát chỉ đọc 6 chặng:
    /// 01 Đơn giao → 02 Kiểm FIFO → 03 Hàng chờ giao → 04 Đã xuất giao → 05 Hàng lỗi / trả → 06 Tồn TP &amp; đã giao trong ngày.
    /// Trả lời "đơn nào trễ, LOT nào pick sai FIFO, hàng nào đang chờ giao". Mỗi dòng lưới là một SỰ KIỆN của chặng
    /// (một đơn đã pick xuất hiện ở ORDER và cả FIFO / QUEUE). MỞ QUẢN LÝ LUỒNG KHO TP chuyển ngữ cảnh sang
    /// <see cref="FormMesFgFlowConsole"/>; màn hình này không ghi, không chuyển trạng thái.
    /// Dữ liệu: MES.usp_FVN_FgFlow_Grid / _Summary (migration 088). Quyền: SHIPPING.FG_TOWER / VIEW (migration 087).
    /// </summary>
    public sealed class FormMesFgControlTower : XtraForm
    {
        private static readonly string[] StageKeys = { "ORDER", "FIFO", "QUEUE", "ISSUED", "RETURN", "STOCK" };

        private readonly IFgFlowService _service;
        // Form theo Site: mọi lệnh gọi service truyền Site tường minh và quyền kiểm theo đúng Site đó (AuthorizationGuard.DemandScope),
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteDateRangeFilterControl _filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false };
        private readonly FvnFlowStageCardsControl _stageCards = new FvnFlowStageCardsControl();
        private readonly FvnDepartmentTaskGridControl _grid = new FvnDepartmentTaskGridControl();
        private readonly FvnConsoleStatusBarControl _statusBar = new FvnConsoleStatusBarControl();
        private readonly SimpleButton _openConsole = new SimpleButton();
        private readonly SimpleButton _filterMenu = new SimpleButton();
        private readonly LabelControl _filterChip = new LabelControl();
        private readonly LabelControl _status = new LabelControl();
        private readonly LabelControl _refreshStamp = new LabelControl();
        private readonly BackgroundWorker _worker = new BackgroundWorker();
        private readonly System.Windows.Forms.Timer _refreshTimer = new System.Windows.Forms.Timer();
        private DataTable _data = new DataTable();
        private DataRow _summary;
        private string _filterMode = "ACTIVE";

        public FormMesFgControlTower()
            : this(MesFgFlowComposition.Create())
        {
        }

        public FormMesFgControlTower(IFgFlowService service)
        {
            AuthorizationGuard.Demand(FgFlowService.Function, "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            Text = "MES CONTROL TOWER - Dòng chảy kho thành phẩm";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1440, 720);
            _filters.RefreshRequested += (s, e) => StartLoad();
            _filters.SiteChanged += (s, e) => StartLoad();
            BuildUi();
            ConfigureWorker();
            Load += (s, e) =>
            {
                _filters.LoadSites(FgFlowService.Function);
                if (!string.IsNullOrEmpty(_filters.SiteLoadError)) _status.Text = "⚠  " + _filters.SiteLoadError;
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
            _filters.Dock = DockStyle.Left;
            _filters.Width = 700;
            header.Controls.Add(_filters);
            var actions = new FlowLayoutPanel
            {
                Dock = DockStyle.Right,
                Width = 500,
                WrapContents = false,
                FlowDirection = FlowDirection.RightToLeft,
                Padding = new Padding(0, 6, 0, 0)
            };
            _openConsole.Text = "MỞ QUẢN LÝ LUỒNG KHO TP";
            _openConsole.Width = 240;
            _openConsole.Height = 32;
            _openConsole.Enabled = UserSession.Current.HasPermission(FgFlowService.Function, "VIEW");
            _openConsole.ToolTip = "Chuyển ngữ cảnh dòng đang chọn sang màn hình Quản lý luồng dữ liệu kho TP.";
            _openConsole.Click += (s, e) => OpenFlowConsole();
            actions.Controls.Add(_openConsole);

            var openReceiving = new SimpleButton
            {
                Text = "NHẬN KHO THEO QR",
                Width = 220,
                Height = 32,
                Enabled = UserSession.Current.HasPermission("WAREHOUSE.RECEIPT", "VIEW")
            };
            openReceiving.ToolTip = "Quét QR phiếu/Pallet và QR thùng, xác nhận số lượng thực nhận và MOVE WIP → FG.";
            openReceiving.Click += (s, e) =>
            {
                if (string.IsNullOrWhiteSpace(_filters.SiteCode))
                {
                    XtraMessageBox.Show(this, "Chưa xác định Site làm việc.", "Nhận kho thành phẩm",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                using (var receiving = new FormProductionOutputWarehouseReceiving(_filters.SiteCode))
                    receiving.ShowDialog(this);
                StartLoad();
            };
            actions.Controls.Add(openReceiving);
            header.Controls.Add(actions);

            _stageCards.Dock = DockStyle.Fill;
            _stageCards.CardClicked += (s, e) => ApplyFilter();

            _grid.Dock = DockStyle.Fill;
            _grid.View.RowStyle += View_RowStyle;
            _grid.View.CustomUnboundColumnData += View_CustomUnboundColumnData;
            _grid.View.DoubleClick += (s, e) => { if (_grid.IsOverDataRow()) OpenFlowConsole(); };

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
            foreach (var name in new[] { "FlowStage", "RowKey", "SiteCode", "CustomerNo", "PartNo", "PartDescription", "LotNo",
                "LocationText", "StatusCode", "StatusText", "FifoState", "DocKey", "Warning" })
                table.Columns.Add(name, typeof(string));
            foreach (var name in new[] { "Qty", "DocOkPercent" })
                table.Columns.Add(name, typeof(decimal));
            table.Columns.Add("DeliveryDate", typeof(DateTime));
            table.Columns.Add("DueAt", typeof(DateTime));
            table.Columns.Add("IsLate", typeof(bool));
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
                e.Result = _service.GetSnapshot(a.Site, a.From, a.To);
            };
            _worker.RunWorkerCompleted += (s, e) =>
            {
                _filters.SetBusy(false);
                if (e.Error != null)
                {
                    _status.Text = "⚠  Không tải được dòng chảy kho thành phẩm: " + e.Error.GetBaseException().Message;
                    _statusBar.IsConnected = false;
                    return;
                }
                _statusBar.IsConnected = true;
                var snapshot = (FgFlowSnapshot)e.Result;
                _data = snapshot.Grid ?? new DataTable();
                _summary = snapshot.Summary;
                PrepareColumns(_data);
                _grid.Bind(_data);
                ConfigureColumns();
                ApplyFilter();
                UpdateCards();
                _refreshStamp.Text = "Cập nhật: " + DateTime.Now.ToString("HH:mm:ss");
                _status.Text = "Đang theo dõi " + _data.Rows.Count.ToString("N0") +
                    " sự kiện giao hàng trong phạm vi Site được cấp. Màn hình chỉ đọc.";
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
            _status.Text = "Đang đồng bộ đơn giao, FIFO, hàng chờ giao, phiếu đã xuất, hàng trả và tồn thành phẩm...";
            _worker.RunWorkerAsync(new LoadArgs { Site = _filters.SiteCode, From = _filters.FromDate, To = _filters.ToDate });
        }

        // ------------------------------------------------------------------ cột hiển thị
        internal static string StageName(string stage)
        {
            switch (stage)
            {
                case "ORDER": return "01 Đơn giao";
                case "FIFO": return "02 Kiểm FIFO";
                case "QUEUE": return "03 Hàng chờ giao";
                case "ISSUED": return "04 Đã xuất giao";
                case "RETURN": return "05 Hàng lỗi / trả";
                case "STOCK": return "06 Tồn thành phẩm";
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
                bool warn = (row["Warning"] != DBNull.Value && !string.IsNullOrWhiteSpace(Convert.ToString(row["Warning"])))
                    || (row["IsLate"] != DBNull.Value && Convert.ToBoolean(row["IsLate"]))
                    || Convert.ToString(row["FifoState"]) == "VIOLATION";
                row["HasWarning"] = warn;
                row["WarningText"] = warn && row["Warning"] != DBNull.Value && !string.IsNullOrWhiteSpace(Convert.ToString(row["Warning"]))
                    ? Convert.ToString(row["Warning"]) : (warn ? "Cần xử lý" : "—");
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
                { "RowNo", "STT", "56" }, { "StageText", "Chặng", "150" }, { "RowKey", "Mã phiếu / khóa", "210" },
                { "CustomerNo", "Khách hàng", "120" }, { "PartText", "Tên hàng", "220" }, { "LotNo", "LotNo", "170" },
                { "Qty", "Số lượng", "100" }, { "DeliveryDate", "Ngày giao", "110" }, { "DueAt", "Hạn giao", "130" },
                { "LocationText", "Vị trí kho", "150" }, { "StatusText", "Trạng thái", "160" },
                { "DocOkPercent", "% dòng OK", "90" }, { "WarningText", "Cảnh báo / Điểm nghẽn", "260" }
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
            var date = view.Columns["DeliveryDate"];
            if (date != null)
            {
                date.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                date.DisplayFormat.FormatString = "dd/MM/yyyy";
            }
            var due = view.Columns["DueAt"];
            if (due != null)
            {
                due.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                due.DisplayFormat.FormatString = "dd/MM HH:mm";
            }
            var pct = view.Columns["DocOkPercent"];
            if (pct != null)
            {
                pct.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                pct.DisplayFormat.FormatString = "0.#\\%";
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
            add("Chỉ dòng có cảnh báo (trễ / sai FIFO / NG)", "WARNING");
            add("Tất cả dòng chảy", "ALL");
            menu.Show(_filterMenu, new Point(0, _filterMenu.Height));
        }

        private void ApplyFilter()
        {
            if (!_data.Columns.Contains("HasWarning")) { UpdateFilterChip(); return; }
            var parts = new List<string>();
            switch (_filterMode)
            {
                case "ACTIVE": parts.Add("([StatusCode] <> 'OK' OR [HasWarning] = True)"); break;
                case "WARNING": parts.Add("[HasWarning] = True"); break;
            }
            int selected = _stageCards.SelectedIndex;
            if (selected >= 0 && selected < StageKeys.Length) parts.Add("[FlowStage] = '" + StageKeys[selected] + "'");
            _grid.View.ActiveFilterString = string.Join(" AND ", parts);
            UpdateFilterChip();
        }

        private void UpdateFilterChip()
        {
            string mode = _filterMode == "WARNING" ? "Chỉ dòng có cảnh báo" :
                _filterMode == "ALL" ? "Tất cả dòng chảy" : "Dòng chảy Kho TP Đang hoạt động & Cảnh báo";
            string[] names = { "01 Đơn giao", "02 Kiểm FIFO", "03 Hàng chờ giao", "04 Đã xuất giao", "05 Hàng lỗi / trả", "06 Tồn TP" };
            int selected = _stageCards.SelectedIndex;
            _filterChip.Text = "Bộ lọc: " + mode +
                (selected >= 0 && selected < names.Length ? "  ›  Chặng " + names[selected] : string.Empty);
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
            int orderDocs = (int)Dec(_summary, "OrderDocCount");
            int orderLines = (int)Dec(_summary, "OrderLineCount");
            int lateDocs = (int)Dec(_summary, "OrderLateDocCount");
            int okDocs = (int)Dec(_summary, "DocSuccessCount");
            decimal lineOk = Dec(_summary, "LineOkPercent");
            int fifoOk = (int)Dec(_summary, "FifoOkCount");
            int fifoBad = (int)Dec(_summary, "FifoViolationCount");
            int queueDocs = (int)Dec(_summary, "QueueDocCount");
            decimal queueQty = Dec(_summary, "QueueQty");
            int issuedDocs = (int)Dec(_summary, "IssuedDocCount");
            decimal issuedQty = Dec(_summary, "IssuedQty");
            int returns = (int)Dec(_summary, "ReturnOpenCount");
            decimal ngQty = Dec(_summary, "ReturnNgQty");
            decimal available = Dec(_summary, "StockAvailableQty");
            decimal deliveredToday = Dec(_summary, "DeliveredTodayQty");
            bool fgNotConfigured = _summary != null && _summary.Table.Columns.Contains("FgSlotCount")
                                   && Dec(_summary, "FgSlotCount") == 0m;

            var I = FvnCardBadgeKind.Info;
            var W = FvnCardBadgeKind.Warning;
            var D = FvnCardBadgeKind.Danger;
            var N = FvnCardBadgeKind.None;
            var cards = new List<FvnFlowStageCard>
            {
                new FvnFlowStageCard
                {
                    Caption = "01  ĐƠN GIAO", Value = orderDocs.ToString("N0"), Unit = "Phiếu", Glyph = "☰",
                    Accent = Color.FromArgb(46, 110, 190),
                    SubText = orderLines.ToString("N0") + " dòng · " + lineOk.ToString("0.#") + "% OK",
                    BadgeText = lateDocs > 0 ? lateDocs + " Trễ giờ giao" : string.Empty, BadgeKind = W,
                    BadgeText2 = okDocs + " Thành công", BadgeKind2 = I
                },
                new FvnFlowStageCard
                {
                    Caption = "02  KIỂM FIFO", Value = fifoOk.ToString("N0"), Unit = "Dòng đạt", Glyph = "⇅",
                    Accent = Color.FromArgb(0, 150, 160), SubText = "Mã bật EnforceFifo theo Site",
                    BadgeText = fifoBad > 0 ? fifoBad + " Sai thứ tự LOT" : string.Empty, BadgeKind = D
                },
                new FvnFlowStageCard
                {
                    Caption = "03  HÀNG CHỜ GIAO", Value = queueDocs.ToString("N0"), Unit = "Phiếu chờ", Glyph = "⏳",
                    Accent = Color.FromArgb(92, 84, 200), SubText = "SL chờ: " + Compact(queueQty),
                    BadgeText = string.Empty, BadgeKind = N
                },
                new FvnFlowStageCard
                {
                    Caption = "04  ĐÃ XUẤT GIAO", Value = issuedDocs.ToString("N0"), Unit = "Phiếu", Glyph = "⇥",
                    Accent = Color.FromArgb(40, 120, 210), SubText = "SL đã xuất: " + Compact(issuedQty),
                    BadgeText = string.Empty, BadgeKind = N
                },
                new FvnFlowStageCard
                {
                    Caption = "05  HÀNG LỖI / TRẢ", Value = returns.ToString("N0"), Unit = "Phiếu trả mở", Glyph = "↩",
                    Accent = Color.FromArgb(232, 130, 20), SubText = "Phiếu trả + xử lý bất thường",
                    BadgeText = ngQty > 0m ? "NG " + Compact(ngQty) + " pcs" : string.Empty, BadgeKind = W
                },
                new FvnFlowStageCard
                {
                    Caption = "06  TỒN TP & ĐÃ GIAO HÔM NAY", Value = fgNotConfigured ? "—" : Compact(available),
                    Unit = fgNotConfigured ? "chưa có kho FG" : "pcs khả dụng", Glyph = "✔",
                    Accent = Color.FromArgb(34, 160, 84), SubText = "Đã giao hôm nay: " + Compact(deliveredToday),
                    BadgeText = fgNotConfigured ? "Site chưa gán slot FG" : string.Empty,
                    BadgeKind = fgNotConfigured ? W : N
                }
            };
            _stageCards.SetCards(cards);
        }

        // ------------------------------------------------------------------ chuyển ngữ cảnh sang Quản lý luồng kho TP
        private void OpenFlowConsole()
        {
            var row = _grid.View.GetFocusedDataRow();
            try
            {
                using (var form = new FormMesFgFlowConsole())
                {
                    if (row != null)
                        form.PreloadContext(
                            Convert.ToString(row["SiteCode"]), Convert.ToString(row["DocKey"]), Convert.ToString(row["RowKey"]),
                            Convert.ToString(row["PartNo"]), Convert.ToString(row["LotNo"]), Convert.ToString(row["FlowStage"]));
                    form.ShowDialog(this);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Quản lý luồng dữ liệu kho TP", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            StartLoad();
        }

        private sealed class LoadArgs
        {
            public string Site;
            public DateTime? From;
            public DateTime? To;
        }
    }
}
