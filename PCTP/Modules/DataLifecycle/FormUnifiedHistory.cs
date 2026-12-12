using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Modules.BaoCao.UI;
using PCTP.Shared.Common;

namespace PCTP.Modules.DataLifecycle
{
    /// <summary>
    /// Một điểm tra cứu lịch sử: Site / Mã hàng / LOT / QR quét giao / khoảng thời gian. Hệ thống tự gộp sổ cái và quét giao hàng
    /// (HOT / WARM / COLD) — người dùng không chọn vùng lưu trữ. Luôn có giới hạn thời gian hoặc khóa mạnh (LOT/QR).
    /// </summary>
    public sealed class FormUnifiedHistory : XtraForm
    {
        public const string FunctionCode = "SYSTEM.DATA_HISTORY";
        private readonly DataLifecycleRepository _repo = new DataLifecycleRepository();
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly TextEdit _site = new TextEdit { Width = 70 };
        private readonly TextEdit _part = new TextEdit { Width = 130 };
        private readonly TextEdit _lot = new TextEdit { Width = 150 };
        private readonly TextEdit _qr = new TextEdit { Width = 220 };
        private readonly DateEdit _from = new DateEdit { Width = 110 };
        private readonly DateEdit _to = new DateEdit { Width = 110 };
        private readonly SpinEdit _max = new SpinEdit { Width = 70 };
        private readonly TraceTimelineControl _timeline = new TraceTimelineControl { Dock = DockStyle.Fill };
        private readonly TextBox _detail = new TextBox
        {
            Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical,
            BorderStyle = BorderStyle.FixedSingle, Font = new Font("Consolas", 9F), BackColor = Color.White
        };
        private readonly CancellationTokenSource _lifetime = new CancellationTokenSource();
        private SplitContainer _mainSplit, _timelineSplit;
        private const int MaxRowsLimit = 5000;

        public FormUnifiedHistory()
        {
            AuthorizationGuard.Demand(FunctionCode, "VIEW");
            _view = new GridView(_grid);
            Text = "Tra cứu lịch sử thống nhất (sổ cái, quét giao, sự kiện vật tư, genealogy; HOT / WARM / COLD)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1250, 820);
            _site.Text = AppSettingsSiteContext.Default.SiteCode;
            _from.DateTime = DateTime.Today.AddDays(-7);
            _to.DateTime = DateTime.Today;
            // Đặt giới hạn TRƯỚC rồi mới gán giá trị: gán 500 khi Min/Max còn mặc định (0/0) làm ô "Tối đa" bị kẹp về 1,
            // nên mỗi lần tra cứu chỉ trả 1 dòng.
            _max.Properties.IsFloatValue = false;
            _max.Properties.MinValue = 1; _max.Properties.MaxValue = 5000;
            _max.Value = 500;
            BuildUi();
            FormClosed += (s, e) => _lifetime.Cancel();
            Shown += (s, e) => ApplySplits();
        }

        private void BuildUi()
        {
            _grid.MainView = _view; _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                if (Convert.ToString(_view.GetRowCellValue(e.RowHandle, "OnHold")) == "True")
                    e.Appearance.BackColor = Color.FromArgb(255, 220, 220);
                else if (Convert.ToString(_view.GetRowCellValue(e.RowHandle, "Zone")) == "COLD")
                    e.Appearance.ForeColor = Color.DimGray;
            };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 74, Padding = new Padding(6), WrapContents = true };
            var search = new SimpleButton { Text = "Tra cứu", Width = 90, Height = 28 };
            search.Click += (s, e) => Search();
            AddLabelled(bar, "Site:", _site); AddLabelled(bar, "Mã hàng:", _part); AddLabelled(bar, "LOT:", _lot);
            AddLabelled(bar, "QR quét giao:", _qr);
            AddLabelled(bar, "Từ ngày:", _from); AddLabelled(bar, "Đến ngày:", _to); AddLabelled(bar, "Tối đa:", _max);
            bar.Controls.Add(search);
            var traceDown = new SimpleButton { Text = "Truy vết xuống (thành phẩm)", Width = 190, Height = 28 };
            traceDown.ToolTip = "Từ LOT linh kiện: những LOT thành phẩm đã dùng nó (nhiều tầng).";
            traceDown.Click += (s, e) => Trace("DOWN");
            var traceUp = new SimpleButton { Text = "Truy vết lên (linh kiện)", Width = 170, Height = 28 };
            traceUp.ToolTip = "Từ LOT thành phẩm: những LOT linh kiện đã tiêu thụ (nhiều tầng).";
            traceUp.Click += (s, e) => Trace("UP");
            bar.Controls.Add(traceDown); bar.Controls.Add(traceUp);
            var buildTimeline = new SimpleButton { Text = "Dựng timeline LOT", Width = 150, Height = 28 };
            buildTimeline.ToolTip = "Timeline đầy đủ của LOT (sổ cái, quét giao, vật tư, genealogy, sản xuất, công đoạn) từ HOT / WARM / COLD. LOT lấy từ dòng đang chọn hoặc ô LOT; nhấp đúp một dòng cũng dựng timeline.";
            buildTimeline.Click += (s, e) => BuildTimelineForLot();
            var detailTimeline = new SimpleButton { Text = "Timeline chi tiết (BOM / SX)", Width = 190, Height = 28 };
            detailTimeline.ToolTip = "Timeline như màn Báo cáo - Lịch sử kho: sản xuất, công đoạn, cây BOM linh kiện, nhập/xuất kho và phiếu giao.";
            detailTimeline.Click += (s, e) => BuildDetailedTimeline();
            bar.Controls.Add(buildTimeline); bar.Controls.Add(detailTimeline);
            AcceptButton = null;

            // Lưới sự kiện (trên) | Timeline LOT + chi tiết node (dưới) — cùng cách bố trí với "Báo cáo - Lịch sử kho".
            _mainSplit = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Horizontal, SplitterWidth = 5 };
            _mainSplit.Panel1.Controls.Add(_grid);
            _mainSplit.Panel2.Controls.Add(BuildTimelinePanel());
            _grid.DoubleClick += (s, e) =>
            {
                var hit = _view.CalcHitInfo(_grid.PointToClient(Control.MousePosition));
                if (hit != null && hit.InRow) BuildTimelineForLot();
            };

            Controls.Add(_mainSplit); Controls.Add(bar); Controls.Add(_status);
            _timeline.Clear("Tra cứu theo LOT / QR để thấy timeline, hoặc chọn một dòng có LOT rồi bấm \"Dựng timeline LOT\" (hoặc nhấp đúp dòng).");
            _status.Text = "Nhập LOT hoặc QR; hoặc mã hàng + khoảng ≤ 366 ngày; hoặc khoảng ≤ 31 ngày. Dòng đỏ = đang có Data hold.";
        }

        private Control BuildTimelinePanel()
        {
            var panel = new PanelControl { Dock = DockStyle.Fill };
            var caption = new LabelControl
            {
                Text = "TIMELINE LOT: SẢN XUẤT → KHO → GIAO HÀNG (hợp nhất HOT / WARM / COLD; giờ địa phương)",
                Dock = DockStyle.Top, Height = 28, Padding = new Padding(8, 5, 0, 0)
            };
            var detailPanel = new Panel { Dock = DockStyle.Fill };
            detailPanel.Controls.Add(_detail);
            detailPanel.Controls.Add(new LabelControl { Text = "CHI TIẾT NODE ĐANG CHỌN", Dock = DockStyle.Top, Height = 24, Padding = new Padding(8, 3, 0, 0) });
            _timelineSplit = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Vertical, SplitterWidth = 5 };
            _timelineSplit.Panel1.Controls.Add(_timeline);
            _timelineSplit.Panel2.Controls.Add(detailPanel);
            _timeline.SelectedNodeChanged += (s, e) =>
            {
                TraceTimelineNode node = _timeline.SelectedNode;
                _detail.Text = node == null ? string.Empty : node.Title + Environment.NewLine + Environment.NewLine + node.DetailText();
            };
            panel.Controls.Add(_timelineSplit);
            panel.Controls.Add(caption);
            return panel;
        }

        private void ApplySplits()
        {
            try
            {
                if (_mainSplit.Height > 300) _mainSplit.SplitterDistance = _mainSplit.Height * 42 / 100;
                if (_timelineSplit.Width > 700) _timelineSplit.SplitterDistance = _timelineSplit.Width * 62 / 100;
            }
            catch (InvalidOperationException) { /* kích thước chưa ổn định: giữ mặc định */ }
        }

        private static void AddLabelled(Control parent, string caption, Control editor)
        {
            parent.Controls.Add(new LabelControl { Text = caption, Margin = new Padding(8, 8, 3, 0) });
            parent.Controls.Add(editor);
        }

        private void Search()
        {
            try
            {
                Cursor = Cursors.WaitCursor;
                DateTime? from = _from.EditValue == null ? (DateTime?)null : _from.DateTime.Date.ToUniversalTime();
                DateTime? to = _to.EditValue == null ? (DateTime?)null : _to.DateTime.Date.AddDays(1).AddMilliseconds(-1).ToUniversalTime();
                int max = Convert.ToInt32(_max.Value);
                DataTable t = _repo.SearchHistory(_site.Text, _part.Text, _lot.Text, _qr.Text, from, to, max);
                _grid.DataSource = t;
                _view.PopulateColumns();
                Cap("SourceType", "Nguồn"); Cap("RecordId", "Mã bản ghi"); Cap("EventAtUtc", "Thời điểm (UTC)"); Cap("SiteCode", "Site");
                Cap("PartNo", "Mã hàng"); Cap("LotNo", "LOT"); Cap("MaterialLotId", "MaterialLotId"); Cap("EventType", "Loại / trạng thái");
                Cap("Quantity", "Số lượng"); Cap("Detail", "Chi tiết"); Cap("RelatedLotNo", "LOT liên quan"); Cap("Zone", "Vùng"); Cap("OnHold", "Data hold");
                _view.BestFitColumns();
                _status.Text = t.Rows.Count + " dòng" + (t.Rows.Count >= max ? " (đã chạm giới hạn — thu hẹp bộ lọc để thấy đủ)" : "")
                               + ". Lưới hiển thị giờ UTC; timeline hiển thị giờ địa phương.";
                // Có khóa mạnh (LOT / QR) thì kết quả chính là vòng đời của LOT: dựng timeline ngay từ các dòng đã tải, không gọi thêm SQL.
                if (!string.IsNullOrWhiteSpace(_lot.Text) || !string.IsNullOrWhiteSpace(_qr.Text)) ShowTimeline(t, max);
                else _timeline.Clear("Chọn một dòng có LOT rồi bấm \"Dựng timeline LOT\" (hoặc nhấp đúp dòng) để xem timeline.");
            }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { Cursor = Cursors.Default; }
        }

        private string FocusedText(string column)
        {
            if (_view.FocusedRowHandle < 0 || _view.Columns[column] == null) return null;
            string v = Convert.ToString(_view.GetFocusedRowCellValue(column));
            return string.IsNullOrWhiteSpace(v) ? null : v.Trim();
        }

        /// <summary>Timeline của một LOT từ nguồn thống nhất (sổ cái + quét giao + sự kiện vật tư + genealogy), không giới hạn ngày.</summary>
        private void BuildTimelineForLot()
        {
            try
            {
                string lot = FocusedText("LotNo") ?? (string.IsNullOrWhiteSpace(_lot.Text) ? null : _lot.Text.Trim());
                if (lot == null) { _status.Text = "Chọn một dòng có LOT hoặc nhập LOT để dựng timeline."; return; }
                string part = FocusedText("LotNo") != null ? FocusedText("PartNo") : (string.IsNullOrWhiteSpace(_part.Text) ? null : _part.Text.Trim());
                Cursor = Cursors.WaitCursor;
                DataTable t = _repo.SearchHistory(_site.Text, part, lot, null, null, null, MaxRowsLimit);
                ShowTimeline(t, MaxRowsLimit);
            }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { Cursor = Cursors.Default; }
        }

        private void ShowTimeline(DataTable rows, int maxRows)
        {
            List<TraceTimelineNode> nodes = UnifiedHistoryTimeline.Build(rows, maxRows);
            _timeline.SetNodes(nodes, "Không có sự kiện nào cho bộ lọc này.");
            _status.Text = nodes.Count + " node timeline từ " + (rows == null ? 0 : rows.Rows.Count) + " bản ghi (HOT / WARM / COLD). " +
                           "Bấm \"Timeline chi tiết (BOM / SX)\" để xem thêm cây BOM linh kiện và bàn giao giữa các công đoạn.";
        }

        /// <summary>Cùng bộ dựng timeline với "Báo cáo - Lịch sử kho": sản xuất, công đoạn, BOM linh kiện, kho và phiếu giao.</summary>
        private async void BuildDetailedTimeline()
        {
            try
            {
                string lot = FocusedText("LotNo") ?? (string.IsNullOrWhiteSpace(_lot.Text) ? null : _lot.Text.Trim());
                if (lot == null) { _status.Text = "Chọn một dòng có LOT hoặc nhập LOT để dựng timeline chi tiết."; return; }
                string part = FocusedText("LotNo") != null ? FocusedText("PartNo") : (string.IsNullOrWhiteSpace(_part.Text) ? null : _part.Text.Trim());
                Cursor = Cursors.WaitCursor;
                _status.Text = "Đang dựng timeline chi tiết cho LOT " + lot + "...";
                CancellationToken ct = _lifetime.Token;
                TraceTimelineResult result = await Task.Run(() =>
                    LotTraceTimelineBuilderFactory.CreateDefault().BuildForLotAsync(lot, part, null, null, ct), ct);
                if (IsDisposed) return;
                _timeline.SetNodes(result.Nodes, "Không dựng được timeline chi tiết cho LOT này.");
                _status.Text = (result.Summary ?? (result.Nodes.Count + " node")) + " — timeline chi tiết (BOM / SX).";
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            { if (!IsDisposed) XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { if (!IsDisposed) Cursor = Cursors.Default; }
        }

        private void Trace(string direction)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(_lot.Text))
                { _status.Text = "Nhập LOT để truy vết."; return; }
                Cursor = Cursors.WaitCursor;
                DataTable t = _repo.TraceLot(_site.Text, _lot.Text, _part.Text, direction, 6, 2000);
                _grid.DataSource = t;
                _view.PopulateColumns();
                Cap("Lvl", "Tầng"); Cap("Direction", "Hướng"); Cap("SiteCode", "Site");
                Cap("FromPartNo", "Mã (từ)"); Cap("FromLotNo", "LOT (từ)"); Cap("ToPartNo", "Mã (đến)"); Cap("ToLotNo", "LOT (đến)");
                Cap("ProductionOrderId", "Lệnh SX"); Cap("ConsumedQty", "SL tiêu thụ"); Cap("LastAtUtc", "Lần cuối (UTC)");
                _view.BestFitColumns();
                _status.Text = t.Rows.Count + " liên kết (" + (direction == "DOWN" ? "xuống thành phẩm" : "lên linh kiện") +
                               ", tối đa 6 tầng). Bấm \"Tra cứu\" để quay lại lịch sử.";
            }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { Cursor = Cursors.Default; }
        }

        private void Cap(string column, string caption) { if (_view.Columns[column] != null) _view.Columns[column].Caption = caption; }
    }

    /// <summary>
    /// Chuyển kết quả MES.usp_FVN_History_Search (LEDGER / DELIVERY_SCAN / MATERIAL_EVENT / GENEALOGY / PRODUCTION / OPERATION) thành node timeline chuẩn
    /// (cùng TraceTimelineNode / màu / bố cục với màn Lịch sử kho). Giờ UTC của SQL được đổi sang giờ địa phương. Chỉ đọc.
    /// </summary>
    internal static class UnifiedHistoryTimeline
    {
        public static List<TraceTimelineNode> Build(DataTable rows, int maxRows)
        {
            var nodes = new List<TraceTimelineNode>();
            if (rows == null) return nodes;
            foreach (DataRow r in rows.Rows)
            {
                TraceTimelineNode n = FromRow(r);
                if (n != null) nodes.Add(n);
            }
            if (maxRows > 0 && rows.Rows.Count >= maxRows)
                nodes.Add(new TraceTimelineNode
                {
                    Kind = TraceNodeKind.Missing, Title = "Kết quả bị cắt ở " + maxRows + " bản ghi", EventType = "HISTORY_TRUNCATED",
                    SourceName = "MES.usp_FVN_History_Search", SourceKey = "MaxRows=" + maxRows,
                    EvidenceStatus = "Danh sách KHÔNG đầy đủ",
                    Subtitle = "Thu hẹp bộ lọc (LOT / mã hàng / khoảng thời gian) để xem đủ sự kiện.",
                    Note = "Đây là cảnh báo giới hạn kết quả, không phải một sự kiện nghiệp vụ.",
                    SortTime = DateTime.MaxValue, SortOrder = 99
                });
            return nodes.OrderBy(x => x.SortTime).ThenBy(x => x.SortOrder).ToList();
        }

        private static string S(DataRow r, string c) { return r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? Convert.ToString(r[c]).Trim() : null; }

        private static DateTime Local(DataRow r)
        {
            if (!r.Table.Columns.Contains("EventAtUtc") || r["EventAtUtc"] == DBNull.Value) return DateTime.MaxValue;
            return DateTime.SpecifyKind(Convert.ToDateTime(r["EventAtUtc"]), DateTimeKind.Utc).ToLocalTime();
        }

        private static TraceTimelineNode FromRow(DataRow r)
        {
            string source = S(r, "SourceType") ?? string.Empty;
            string type = S(r, "EventType") ?? string.Empty;
            string zone = S(r, "Zone");
            bool hold = string.Equals(Convert.ToString(r.Table.Columns.Contains("OnHold") ? r["OnHold"] : null), "True", StringComparison.OrdinalIgnoreCase);
            decimal q;
            decimal? qty = decimal.TryParse(S(r, "Quantity"), out q) ? q : (decimal?)null;
            DateTime when = Local(r);
            string recordId = S(r, "RecordId");

            var n = new TraceTimelineNode
            {
                EventType = source + "/" + type,
                EventTime = when == DateTime.MaxValue ? (DateTime?)null : when,
                LotNo = S(r, "LotNo"), PartNo = S(r, "PartNo"), Quantity = qty,
                SourceKey = "Site=" + (S(r, "SiteCode") ?? "-") + " | " + source + "#" + recordId + " | MaterialLotId=" + (S(r, "MaterialLotId") ?? "-"),
                EvidenceStatus = "Vùng " + (zone ?? "-") + (hold ? " • ĐANG CÓ DATA HOLD" : string.Empty),
                SortTime = when, SortOrder = 10
            };
            switch (source)
            {
                case "LEDGER":
                    n.Kind = LedgerMovementClassifier.Kind(type); n.Title = LedgerMovementClassifier.Title(type);
                    n.SourceName = "MES.FVN_InventoryTransaction";
                    n.Subtitle = "SL: " + (qty.HasValue ? qty.Value.ToString("N0") : "-") + " | LOT: " + (n.LotNo ?? "-")
                        + (string.IsNullOrEmpty(S(r, "Detail")) ? string.Empty : " | " + S(r, "Detail"));
                    n.Note = "Dòng sổ cái bất biến. Số lượng luôn dương; chiều nhập/xuất suy ra từ loại giao dịch.";
                    n.SortOrder = n.Kind == TraceNodeKind.Production ? 5 : 10;
                    break;
                case "DELIVERY_SCAN":
                    n.Kind = TraceNodeKind.Delivery; n.Title = "Quét giao hàng: " + type;
                    n.SourceName = "MES.FVN_DeliveryScan"; n.UserName = S(r, "Detail");
                    n.Subtitle = "SL quét: " + (qty.HasValue ? qty.Value.ToString("N0") : "-") + " | Người quét: " + (n.UserName ?? "-");
                    n.Note = "Lần quét QR thực tế tại cửa giao hàng.";
                    n.SortOrder = 30;
                    break;
                case "MATERIAL_EVENT":
                    n.SourceName = "MES.FVN_MaterialExecutionEvent"; n.UserName = S(r, "Detail");
                    switch (type.ToUpperInvariant())
                    {
                        case "ISSUE": n.Kind = TraceNodeKind.StockOut; n.Title = "Xuất vật tư ra SX"; break;
                        case "CONSUME": n.Kind = TraceNodeKind.Component; n.Title = "Tiêu hao vật tư"; break;
                        case "RETURN": n.Kind = TraceNodeKind.StockIn; n.Title = "Hoàn trả vật tư"; break;
                        case "SCRAP": n.Kind = TraceNodeKind.StockOther; n.Title = "Hủy vật tư"; break;
                        default: n.Kind = TraceNodeKind.StockOther; n.Title = "Sự kiện vật tư: " + type; break;
                    }
                    n.Subtitle = "SL: " + (qty.HasValue ? qty.Value.ToString("N0") : "-") + " | Người thực hiện: " + (n.UserName ?? "-");
                    n.Note = "Sự kiện vật tư trong sản xuất; số lượng lấy từ dòng sổ cái của sự kiện.";
                    n.SortOrder = 4;
                    break;
                case "PRODUCTION":
                    n.Kind = TraceNodeKind.Production;
                    n.Title = string.Equals(type, "FINISHED", StringComparison.OrdinalIgnoreCase) ? "Sản xuất: LOT thành phẩm" : "Sản xuất: LOT bán thành phẩm";
                    n.SourceName = "MES.FVN_ProductionLot";
                    n.Subtitle = "SL đạt: " + (qty.HasValue ? qty.Value.ToString("N0") : "-") + " | " + (S(r, "Detail") ?? "-");
                    n.Note = "LOT sản xuất được ghi nhận (MES.FVN_ProductionLot); mốc thời gian là ProducedAtUtc.";
                    n.SortOrder = 5;
                    break;
                case "OPERATION":
                {
                    string detail = S(r, "Detail") ?? string.Empty;
                    int cut = detail.IndexOf(" | ", StringComparison.Ordinal);
                    n.Kind = TraceNodeKind.Production;
                    n.Title = "Công đoạn " + (cut > 0 ? detail.Substring(0, cut) : detail)
                              + (string.Equals(type, "OP_FINAL", StringComparison.OrdinalIgnoreCase) ? " (công đoạn cuối)" : string.Empty);
                    n.SourceName = "MES.FVN_ProductionOperationExecution";
                    n.Subtitle = "SL đạt: " + (qty.HasValue ? qty.Value.ToString("N0") : "-") + (cut > 0 ? " | " + detail.Substring(cut + 3) : string.Empty);
                    n.Note = "Công đoạn hoàn thành (MES.FVN_ProductionOperationExecution); mốc thời gian là CompletedAtUtc. Bàn giao giữa công đoạn xem ở \"Timeline chi tiết\".";
                    n.SortOrder = 6;
                    break;
                }
                case "GENEALOGY":
                    n.Kind = TraceNodeKind.Component; n.Title = "Genealogy: dùng LOT linh kiện " + (S(r, "RelatedLotNo") ?? "-");
                    n.SourceName = "MES.FVN_FinishedLotGenealogy"; n.Subtitle = S(r, "Detail");
                    n.Note = "LOT thành phẩm " + (n.LotNo ?? "-") + " đã tiêu thụ LOT linh kiện " + (S(r, "RelatedLotNo") ?? "-") + ".";
                    n.SortOrder = 4;
                    break;
                default:
                    n.Kind = TraceNodeKind.StockOther; n.Title = source + ": " + type; n.SourceName = source;
                    break;
            }
            return n;
        }
    }
}
