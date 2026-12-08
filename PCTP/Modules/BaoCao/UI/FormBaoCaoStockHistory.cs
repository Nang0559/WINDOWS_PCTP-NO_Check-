using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.BaoCao.Application.Contracts;
using PCTP.Modules.BaoCao.Application.Contracts.Queries;
using PCTP.Modules.BaoCao.Infrastructure.Queries;
using DevExpress.Data;
using DevExpress.XtraGrid.Columns;
using PCTP.Shell.UI;
using PCTP.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using PCTP.Shared.Lookup;
using System.Data;
using System.Linq;
using System.Collections.Generic;
using System.Reflection;
using System;
using System.ComponentModel;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using System.Drawing;

namespace PCTP.Modules.BaoCao.UI
{
    [DesignerCategory("Code")]
    public sealed class FormBaoCaoStockHistory : WmsTitleBarForm
    {
        private readonly IStockHistoryQuery _historyQuery;
        private readonly ICurrentStockQuery _currentStockQuery;
        private readonly ILotTraceQuery _deliveryTraceQuery;
        private SimpleButton _btnBuildTimeline;
        private readonly IWaitFormService _waitForm;
        private readonly CancellationTokenSource _lifetime = new CancellationTokenSource();
        private StockLookupControl _stockLookup;
        private SimpleButton _btnCurrentStock;
        private SimpleButton _btnExport;
        private SimpleButton _btnPrint;
        private SimpleButton _btnPdf;
        private SimpleButton _btnTraceDelivery;
        private GridControl _deliveryGrid;
        private GridView _deliveryView;
        private readonly List<DeliveryTraceRow> _deliveryRows = new List<DeliveryTraceRow>();
        private string _traceLotKey;

        /// <summary>1 dòng = 1 phiếu giao (đã gộp các lần đọc QR; truy vấn gốc nối phiếu với bảng QR nên nhân dòng theo số lần đọc).</summary>
        public sealed class DeliveryGroupRow
        {
            public DateTime? DeliveryDate { get; set; }
            public string DeliveryTime { get; set; }
            public string Factory { get; set; }
            public string DocumentNo { get; set; }
            public string CustomerCode { get; set; }
            public string CustomerName { get; set; }
            public string PartNo { get; set; }
            public string PartName { get; set; }
            public string LotNoRaw { get; set; }
            public decimal? Quantity { get; set; }
            public decimal? LotQuantity { get; set; }
            public string Unit { get; set; }
            public int QrScanCount { get; set; }
            public string QRCode { get; set; }
            public string QrLotNo { get; set; }
            public string CustomerLabelData { get; set; }
            public DateTime? QrScanDate { get; set; }
            public string QrScanTime { get; set; }
            public string QrStatus { get; set; }
            public string Status { get; set; }
        }

        private List<DeliveryGroupRow> GroupDeliveryRows()
        {
            var result = new List<DeliveryGroupRow>();
            foreach (var g in _deliveryRows.Where(x => x != null)
                .GroupBy(x => x.DeliveryKey ?? string.Empty, StringComparer.OrdinalIgnoreCase))
            {
                DeliveryTraceRow first = g.First();
                var scans = g.Where(x => !string.IsNullOrWhiteSpace(x.QRCode) || !string.IsNullOrWhiteSpace(x.QrLotNo)
                    || !string.IsNullOrWhiteSpace(x.CustomerLabelData)).ToList();
                DeliveryTraceRow firstScan = scans.FirstOrDefault();
                string more = scans.Count > 1 ? " (+" + (scans.Count - 1) + ")" : string.Empty;

                decimal? lotQty = null;
                if (!string.IsNullOrWhiteSpace(_traceLotKey))
                {
                    foreach (LotAllocation part in LotCodeHelper.ParseCompositeLotTolerant(first.LotNoRaw, first.Quantity))
                    {
                        if (part.IsValid && part.HasQuantity && LotCodeHelper.AreLotKeysEquivalent(part.LotNo, _traceLotKey))
                            lotQty = (lotQty ?? 0m) + part.Quantity;
                    }
                }

                result.Add(new DeliveryGroupRow
                {
                    DeliveryDate = first.DeliveryDate,
                    DeliveryTime = first.DeliveryTime,
                    Factory = first.Factory,
                    DocumentNo = first.DocumentNo,
                    CustomerCode = first.CustomerCode,
                    CustomerName = first.CustomerName,
                    PartNo = first.PartNo,
                    PartName = first.PartName,
                    LotNoRaw = first.LotNoRaw,
                    Quantity = first.Quantity,
                    LotQuantity = lotQty,
                    Unit = first.Unit,
                    QrScanCount = scans.Count,
                    QRCode = firstScan == null ? null : firstScan.QRCode + more,
                    QrLotNo = string.Join("; ", scans.Select(x => x.QrLotNo).Where(x => !string.IsNullOrWhiteSpace(x))
                        .Distinct(StringComparer.OrdinalIgnoreCase)),
                    CustomerLabelData = firstScan == null ? null : firstScan.CustomerLabelData + more,
                    QrScanDate = firstScan == null ? (DateTime?)null : firstScan.QrScanDate,
                    QrScanTime = firstScan == null ? null : firstScan.QrScanTime,
                    QrStatus = firstScan == null ? null : firstScan.QrStatus,
                    Status = first.Status
                });
            }
            return result;
        }
        private TraceTimelineControl _timelineView;
        private SplitContainer _bottomSplit;
        private TextBox _detailText;
        private readonly List<TraceTimelineNode> _timelineNodes = new List<TraceTimelineNode>();
        private LotTraceTimelineBuilder _timelineBuilder;
        private readonly SemaphoreSlim _timelineGate = new SemaphoreSlim(1, 1);
        private System.Windows.Forms.Timer _timelineDebounce;
        private int _timelineVersion;
        private GridControl _grid;
        private GridView _view;
        private bool _showingCurrentStock;

        public FormBaoCaoStockHistory()
            : this(new StockHistoryQueryService(), new CurrentStockQueryService()) { }

        public FormBaoCaoStockHistory(IStockHistoryQuery historyQuery, ICurrentStockQuery currentStockQuery)
        {
            if (historyQuery == null) throw new ArgumentNullException("historyQuery");
            if (currentStockQuery == null) throw new ArgumentNullException("currentStockQuery");
            _historyQuery = historyQuery;
            _currentStockQuery = currentStockQuery;
            var deliveryService = new DeliveryTraceReadService();
            _deliveryTraceQuery = deliveryService;
            _timelineBuilder = new LotTraceTimelineBuilder(
                deliveryService, deliveryService,
                new PCTP.Modules.BaoCao.Infrastructure.Repositories.ProductionLotTraceRepository(),
                historyQuery);
            _waitForm = new WaitFormService(this);
            InitializeComponent();
            Shown += async (s, e) => await LoadItemCodesAsync();
            FormClosed += (s, e) => _lifetime.Cancel();
        }

        private void InitializeComponent()
        {
            Text = "Báo cáo - Lịch sử kho";
            ClientSize = new System.Drawing.Size(1184, 710);
            StartPosition = FormStartPosition.CenterScreen;

            var top = new PanelControl { Dock = DockStyle.Top, Height = 198 }; // ô tra cứu cao ~136px (đã gồm khối "Lọc theo ngày")
            var historyGroup = new GroupControl { Text = "Tra cứu lịch sử nhập xuất", Dock = DockStyle.Fill };
            var currentGroup = new GroupControl { Text = "Kho hiện tại", Dock = DockStyle.Left, Width = 190 };
            var actionPanel = new PanelControl { Dock = DockStyle.Right, Width = 205 };

            // Mặc định 30 ngày gần nhất (trước đây để trống/1 ngày nên tra theo mã hàng thường ra 0 dòng).

            _stockLookup = new StockLookupControl
            {
                Left = 12,
                Top = 28,
                Width = 560,
                Height = 136,
                Anchor = AnchorStyles.Top | AnchorStyles.Left,
                ShowDateRange = true
            };
            _stockLookup.SetLotQrPlaceholder("Quét QR / nhập LOT / số phiếu để tra cứu...");
            _stockLookup.SearchRequested += async (s, e) => await SearchAsync();

            _btnCurrentStock = new SimpleButton { Left = 10, Top = 29, Width = 165, Text = "Thống kê kho hiện tại" };
            _btnCurrentStock.Click += async (s, e) => await LoadCurrentStockAsync();
            _btnExport = new SimpleButton { Left = 8, Top = 22, Width = 90, Text = "Xuất Excel" };
            _btnExport.Click += ExportClick;
            _btnPrint = new SimpleButton { Left = 105, Top = 22, Width = 90, Text = "In báo cáo" };
            _btnPrint.Click += PrintClick;
            _btnPdf = new SimpleButton { Left = 8, Top = 142, Width = 187, Text = "Xuất PDF (kèm timeline)" };
            _btnPdf.Click += ExportPdfClick;
            _btnTraceDelivery = new SimpleButton { Left = 8, Top = 62, Width = 187, Text = "Truy vết giao hàng →" };
            _btnTraceDelivery.Click += async (s, e) => await TraceDeliveryAsync();
            // Timeline tách riêng: chỉ dựng khi người dùng bấm nút / nhấp đúp dòng LOT (không tự chạy theo dòng focus).
            _btnBuildTimeline = new SimpleButton { Left = 8, Top = 102, Width = 187, Text = "Dựng timeline LOT" };
            _btnBuildTimeline.Click += async (s, e) => await BuildTimelineForFocusedRowAsync(true);

            historyGroup.Controls.Add(_stockLookup);
            // Anchor Right tính theo kích thước LÚC TẠO (group chưa dock xong) nên ô tra cứu bị tràn ra ngoài,
            // nút "Tra cứu mã" / "Tra cứu LOT / QR" nằm ngoài vùng nhìn thấy. Co giãn thủ công theo group.
            EventHandler fitLookup = (s2, e2) =>
            {
                Size client = historyGroup.ClientSize;
                if (client.Width <= 0 || client.Height <= 0) return;
                _stockLookup.Width = Math.Max(320, client.Width - _stockLookup.Left - 12);
                _stockLookup.Height = Math.Max(60, client.Height - _stockLookup.Top - 6);
            };
            historyGroup.SizeChanged += fitLookup;
            historyGroup.HandleCreated += fitLookup;
            currentGroup.Controls.Add(_btnCurrentStock);
            actionPanel.Controls.AddRange(new Control[] { _btnExport, _btnPrint, _btnPdf, _btnTraceDelivery, _btnBuildTimeline });
            top.Controls.Add(historyGroup);
            top.Controls.Add(currentGroup);
            top.Controls.Add(actionPanel);

            _grid = new GridControl { Dock = DockStyle.Fill };
            _view = new GridView(_grid);
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ColumnAutoWidth = false;      // nhiều cột -> cuộn ngang thay vì ép hẹp
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ShowFooter = true;
            _view.RowStyle += ViewRowStyle;

            _deliveryGrid = new GridControl { Dock = DockStyle.Fill };
            _deliveryView = new GridView(_deliveryGrid);
            _deliveryGrid.MainView = _deliveryView;
            _deliveryGrid.ViewCollection.Add(_deliveryView);
            _deliveryView.OptionsBehavior.Editable = false;
            _deliveryView.OptionsView.ColumnAutoWidth = false;
            _deliveryView.OptionsView.ShowAutoFilterRow = true;
            _deliveryView.OptionsView.ShowFooter = true;

            var split = new SplitContainer
            {
                Dock = DockStyle.Fill,
                Orientation = Orientation.Horizontal,
                SplitterWidth = 5
            };
            split.Panel1.Controls.Add(_grid);

            var deliveryPanel = new PanelControl { Dock = DockStyle.Fill };
            var deliveryCaption = new LabelControl
            {
                Text = "TRUY VẾT XUÔI: TỪ LOT SẢN XUẤT / LỊCH SỬ KHO → PHIẾU GIAO HÀNG VÀ QR",
                Dock = DockStyle.Top,
                Height = 28,
                Padding = new Padding(8, 5, 0, 0)
            };
            deliveryPanel.Controls.Add(_deliveryGrid);
            deliveryPanel.Controls.Add(deliveryCaption);

            _timelineView = new TraceTimelineControl { Dock = DockStyle.Fill };
            _timelineView.SelectedNodeChanged += (s2, e2) =>
            {
                TraceTimelineNode node = _timelineView.SelectedNode;
                if (_detailText == null) return;
                _detailText.Text = node == null ? string.Empty : node.Title + System.Environment.NewLine +
                    System.Environment.NewLine + node.DetailText();
            };
            _timelineView.Clear("Chọn một dòng LOT trong lưới trên (hoặc bấm \"Truy vết giao hàng →\") để xem timeline.");
            _detailText = new TextBox
            {
                Dock = DockStyle.Fill,
                Multiline = true,
                ReadOnly = true,
                ScrollBars = ScrollBars.Vertical,
                BorderStyle = BorderStyle.FixedSingle,
                Font = new System.Drawing.Font("Consolas", 9F),
                BackColor = System.Drawing.Color.White
            };
            var timelinePanel = new PanelControl { Dock = DockStyle.Fill };
            var timelineCaption = new LabelControl
            {
                Text = "TIMELINE LOT: SẢN XUẤT → KHO → GIAO HÀNG (theo từng LOT)",
                Dock = DockStyle.Top,
                Height = 28,
                Padding = new Padding(8, 5, 0, 0)
            };
            // Timeline (trái) | Chi tiết node (phải): chia ngang thay vì chồng trên-dưới.
            var detailPanel = new Panel { Dock = DockStyle.Fill };
            var detailCaption = new LabelControl
            {
                Text = "CHI TIẾT NODE ĐANG CHỌN",
                Dock = DockStyle.Top,
                Height = 24,
                Padding = new Padding(8, 3, 0, 0)
            };
            detailPanel.Controls.Add(_detailText);
            detailPanel.Controls.Add(detailCaption);

            var timelineSplit = new SplitContainer
            {
                Dock = DockStyle.Fill,
                Orientation = Orientation.Vertical,
                SplitterWidth = 5
            };
            timelineSplit.Panel1.Controls.Add(_timelineView);
            timelineSplit.Panel2.Controls.Add(detailPanel);
            timelineSplit.SizeChanged += (s2, e2) => ApplySplit(timelineSplit, timelineSplit.Width * 60 / 100, 320, 260);
            timelineSplit.HandleCreated += (s2, e2) => ApplySplit(timelineSplit, timelineSplit.Width * 60 / 100, 320, 260);

            timelinePanel.Controls.Add(timelineSplit);
            timelinePanel.Controls.Add(timelineCaption);

            var bottom = new SplitContainer
            {
                Dock = DockStyle.Fill,
                Orientation = Orientation.Vertical,
                SplitterWidth = 5
            };
            _bottomSplit = bottom;
            bottom.Panel1.Controls.Add(deliveryPanel);
            bottom.Panel2.Controls.Add(timelinePanel);
            // Lưới "Truy vết xuôi" chỉ hiện khi có phiếu giao/QR; chưa có thì timeline chiếm toàn bộ chiều ngang.
            bottom.Panel1Collapsed = true;
            // Đặt splitter SAU khi control có kích thước thật, luôn kẹp trong giới hạn hợp lệ
            // (đặt trong initializer gây "SplitterDistance must be between Panel1MinSize and Width - Panel2MinSize").
            split.SizeChanged += (s2, e2) => ApplySplit(split, 260, 120, 220);
            split.HandleCreated += (s2, e2) => ApplySplit(split, 260, 120, 220);
            bottom.SizeChanged += (s2, e2) => ApplySplit(bottom, bottom.Width * 45 / 100, 200, 260);
            bottom.HandleCreated += (s2, e2) => ApplySplit(bottom, bottom.Width * 45 / 100, 200, 260);
            split.Panel2.Controls.Add(bottom);

            _timelineDebounce = new System.Windows.Forms.Timer { Interval = 250 };
            _timelineDebounce.Tick += (s2, e2) => _timelineDebounce.Stop();
            // Không tự dựng timeline khi đổi dòng/focus: dựng timeline gọi nhiều truy vấn (sản xuất, kho, giao hàng) nên
            // làm tra cứu bị chờ lâu. Chỉ huỷ timeline cũ (đang lệch dòng) và nhắc người dùng.
            _view.FocusedRowChanged += (s2, e2) =>
            {
                _timelineVersion++;
                if (_timelineNodes.Count > 0)
                {
                    _timelineNodes.Clear();
                    _timelineView.Clear("Bấm \"Dựng timeline LOT\" (hoặc nhấp đúp dòng LOT) để xem timeline của dòng đang chọn.");
                    _detailText.Text = string.Empty;
                }
            };
            _view.DoubleClick += async (s2, e2) =>
            {
                var hit = _view.CalcHitInfo(_view.GridControl.PointToClient(Control.MousePosition));
                if (hit != null && hit.InRow) await BuildTimelineForFocusedRowAsync(true);
            };
            Controls.Add(split);
            Controls.Add(top);
        }

        private static void ApplySplit(SplitContainer sc, int desired, int min1, int min2)
        {
            if (sc == null || sc.IsDisposed || !sc.IsHandleCreated) return;
            if (sc.Panel1Collapsed || sc.Panel2Collapsed) return;
            int total = sc.Orientation == Orientation.Horizontal ? sc.Height : sc.Width;
            int available = total - sc.SplitterWidth;
            if (available <= 0) return;
            try
            {
                sc.Panel1MinSize = 0;
                sc.Panel2MinSize = 0;
                if (available >= min1 + min2)
                {
                    sc.Panel1MinSize = min1;
                    sc.Panel2MinSize = min2;
                    desired = Math.Max(min1, Math.Min(desired, available - min2));
                }
                else desired = Math.Max(0, Math.Min(desired, available));
                if (sc.SplitterDistance != desired) sc.SplitterDistance = desired;
            }
            catch (InvalidOperationException) { }
            catch (ArgumentException) { }
        }

        private async Task LoadItemCodesAsync()
        {
            try
            {
                ToggleBusy(false);
                var codes = await _waitForm.RunAsync(
                    () => Task.Run(() => _historyQuery.GetItemCodesAsync(_lifetime.Token), _lifetime.Token),
                    "Đang tải danh sách mã hàng...");
                var lookupRows = new DataTable();
                lookupRows.Columns.Add("PART", typeof(string));
                foreach (string code in codes ?? Array.Empty<string>())
                    if (!string.IsNullOrWhiteSpace(code))
                        lookupRows.Rows.Add(code);
                _stockLookup.SetItemSuggestions(lookupRows, "PART", null);
                ToggleBusy(true);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                ToggleBusy(true);
                XtraMessageBox.Show(this, ex.Message, "Không thể tải mã hàng", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private async Task SearchAsync()
        {
            try
            {
                _showingCurrentStock = false;
                StockLookupCriteria lookupCriteria = _stockLookup.GetCriteria();
                // Ngày giao dịch kho không cùng nghĩa với 3 kiểu ngày của ô tra cứu: khi tick lọc ngày thì
                // truy vấn gốc để rộng (null) và việc khoanh vùng do ReportLookupDateFilter đảm nhiệm.
                DateTime? rangeFrom, rangeTo;
                ReportLookupDateFilter.ResolveRange(lookupCriteria, false, ReportLookupDateFilter.DefaultDays, out rangeFrom, out rangeTo);
                var criteria = new HistorySearchCriteria
                {
                    From = rangeFrom,
                    To = rangeTo,
                    PartNo = _stockLookup.IsItemSearch && !string.IsNullOrWhiteSpace(_stockLookup.InputText)
                        ? _stockLookup.InputText
                        : null
                };
                string search = _stockLookup.IsItemSearch ? string.Empty : _stockLookup.InputText;
                if (!string.IsNullOrEmpty(search))
                {
                    if (search.IndexOf(':') >= 0)
                    {
                        var qr = QRCodeParser.ParseQRCode(search.ToUpperInvariant());
                        criteria.LotNo = qr.LotNo;
                        criteria.QrCode = search;
                        if (string.IsNullOrWhiteSpace(criteria.PartNo)) criteria.PartNo = qr.ItemCode;
                    }
                    else if (LotCodeHelper.ClassifyLotKey(search) != LotKeyKind.Unknown) criteria.LotNo = search;
                    else criteria.QrCode = search;
                }
                // Tra cứu theo một LOT cụ thể thì không giới hạn 30 ngày gần nhất: LOT nhập từ nhiều tháng trước vốn nằm
                // ngoài cửa sổ mặc định nên trước đây luôn trả 0 giao dịch. Khi người dùng tick "Lọc theo ngày" thì
                // ReportLookupDateFilter vẫn khoanh vùng như cũ; tra theo mã hàng (không có LOT) giữ cửa sổ mặc định.
                if (!lookupCriteria.DateEnabled && !string.IsNullOrWhiteSpace(criteria.LotNo))
                {
                    criteria.From = null;
                    criteria.To = null;
                }
                var rows = await _waitForm.RunAsync(
                    async () =>
                    {
                        IReadOnlyList<ItemHistoryRow> list = await Task.Run(
                            () => _historyQuery.SearchAsync(criteria, _lifetime.Token), _lifetime.Token);
                        if (!lookupCriteria.DateEnabled)
                            return list;

                        // Lọc thêm theo "Lọc theo ngày" của ô tra cứu chung (cùng định nghĩa với các form khác).
                        var matcher = await ReportLookupDateFilter.BuildMatcherAsync(lookupCriteria);
                        return (IReadOnlyList<ItemHistoryRow>)ReportLookupDateFilter.Apply(
                            list, lookupCriteria, matcher, x => x.ItemCode, x => x.LotNo);
                    },
                    "Đang truy vấn lịch sử nhập xuất kho...");
                Bind(rows, ConfigureHistoryColumns);
                _deliveryRows.Clear();
                _deliveryGrid.DataSource = null;
                SetDeliveryPanelVisible(false);
                _timelineNodes.Clear();
                _timelineVersion++;
                bool noRows = rows == null || rows.Count == 0;
                // LOT cụ thể nhưng StockHistory không có dòng nào (dữ liệu cũ): vẫn dựng timeline từ sản xuất / STOCKTP /
                // giao hàng để không bị màn hình trống.
                string lotWithoutHistory = noRows ? criteria.LotNo : null;
                bool buildForLot = !string.IsNullOrWhiteSpace(lotWithoutHistory);
                _timelineView.Clear(noRows
                    ? (buildForLot
                        ? "StockHistory không có giao dịch cho LOT này. Đang dựng timeline từ sản xuất / STOCKTP / giao hàng..."
                        : "Không có giao dịch kho phù hợp. Kiểm tra khoảng ngày (Từ ngày/Đến ngày) và mã hàng/LOT.")
                    : "Chọn một dòng LOT rồi bấm \"Dựng timeline LOT\" (hoặc nhấp đúp dòng) để xem timeline.");
                _detailText.Text = string.Empty;
                if (buildForLot)
                    await BuildTimelineForLotAsync(lotWithoutHistory, criteria.PartNo);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Không thể tra cứu lịch sử kho", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        /// <summary>
        /// CHỈ chạy khi người dùng bấm "Truy vết giao hàng →" (đã có sẵn danh sách phiếu giao của LOT, không truy vấn lại):
        /// so tổng SL giao theo phiếu giao (đã tách LOT ghép) với tổng SL xuất đã có trong lịch sử kho. Nếu phiếu giao nhiều hơn
        /// thì thêm các dòng "DOI_SOAT_GIAO_HANG" (hướng "Khác", KHÔNG cộng vào SL nhập/xuất) vào lưới để thấy từng lần giao
        /// (vd 93 pcs) mà lịch sử kho còn thiếu dòng xuất. Không nằm trong luồng tra cứu vì truy vấn phiếu giao chậm.
        /// </summary>
        private async Task ReconcileGridWithDeliveriesAsync(string lot, string part, IReadOnlyList<DeliveryTraceRow> hits)
        {
            try
            {
                string lotKey = LotCodeHelper.GetSearchKey(lot);
                var current = _grid.DataSource as IEnumerable<ItemHistoryRow>;
                if (string.IsNullOrWhiteSpace(lotKey) || current == null) return;

                // Bỏ các dòng đối soát của lần trước (bấm truy vết nhiều lần không bị nhân đôi).
                List<ItemHistoryRow> baseRows = current
                    .Where(x => x != null && !string.Equals(x.ActionType, "DOI_SOAT_GIAO_HANG", StringComparison.OrdinalIgnoreCase)).ToList();

                var deliveries = (hits ?? new List<DeliveryTraceRow>())
                    .Where(x => x != null)
                    .GroupBy(x => x.DeliveryKey ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                    .Select(g => g.First()).ToList();

                var recon = new List<ItemHistoryRow>();
                decimal delivered = 0m;
                foreach (DeliveryTraceRow d in deliveries)
                {
                    // LOT ghép đã nằm sẵn trong d.LotNoRaw: tách tại chỗ, KHÔNG truy vấn lại DB cho từng phiếu.
                    foreach (LotAllocation a in LotCodeHelper.ParseCompositeLotTolerant(d.LotNoRaw, d.Quantity))
                    {
                        if (a == null || !a.IsValid || !a.HasQuantity) continue;
                        if (!LotCodeHelper.AreLotKeysEquivalent(a.LotNo, lotKey)) continue;
                        delivered += a.Quantity;
                        recon.Add(new ItemHistoryRow
                        {
                            ItemCode = d.PartNo ?? part,
                            LotNo = a.LotNo,
                            ActionType = "DOI_SOAT_GIAO_HANG",
                            Quantity = a.Quantity,
                            EventTime = d.DeliveryDate,
                            DocumentNo = d.DocumentNo,
                            UserName = "PHIẾU GIAO",
                            Note = "Phiếu giao " + (d.DocumentNo ?? "-") + " - " + (d.CustomerName ?? "-") +
                                   ": LOT này giao " + a.Quantity.ToString("N0") +
                                   (LotCodeHelper.ClassifyLotKey(a.LotNo) == LotKeyKind.Legacy13 &&
                                    LotCodeHelper.ClassifyLotKey(lotKey) == LotKeyKind.Full20
                                        ? " (phiếu lưu LOT 13 ký tự, khớp theo 13 ký tự đầu)" : string.Empty)
                        });
                    }
                }

                decimal alreadyOut = baseRows.Where(x => !x.IsDefectTicketEvent
                        && LotCodeHelper.AreLotKeysEquivalent(x.LotNo, lotKey)).Sum(x => x.QuantityOut);
                if (recon.Count == 0 || delivered <= alreadyOut) return;

                string deficit = (delivered - alreadyOut).ToString("N0");
                foreach (ItemHistoryRow r in recon)
                    r.Note += " | Phiếu giao tổng " + delivered.ToString("N0") + " > lịch sử kho đã xuất " +
                              alreadyOut.ToString("N0") + " (thiếu " + deficit + ")";

                List<ItemHistoryRow> merged = baseRows.Concat(recon)
                    .OrderByDescending(x => x.EventTime.HasValue).ThenByDescending(x => x.EventTime).ToList();
                Bind(merged, ConfigureHistoryColumns);
            }
            catch (OperationCanceledException) { }
            catch (Exception) { /* đối soát chỉ là thông tin bổ sung */ }
        }

        private async Task LoadCurrentStockAsync()
        {
            try
            {
                _showingCurrentStock = true;
                var rows = await _waitForm.RunAsync(
                    () => Task.Run(() => _currentStockQuery.GetAsync(_lifetime.Token), _lifetime.Token),
                    "Đang tải dữ liệu sản xuất và tồn kho...");
                string search = _stockLookup.InputText;
                if (!string.IsNullOrEmpty(search))
                {
                    if (_stockLookup.IsItemSearch)
                    {
                        rows = rows.Where(x => ContainsSearch(x.ItemCode, search)).ToList();
                    }
                    else
                    {
                    QRCodeInfo qr = null;
                    if (search.IndexOf(':') >= 0) { try { qr = QRCodeParser.ParseQRCode(search.ToUpperInvariant()); } catch (FormatException) { } }
                    rows = qr != null
                        ? rows.Where(x => string.Equals(x.ItemCode, qr.ItemCode, StringComparison.OrdinalIgnoreCase) && LotCodeHelper.AreLotKeysEquivalent(x.LotNo, qr.LotNo)).ToList()
                        : LotCodeHelper.ClassifyLotKey(search) != LotKeyKind.Unknown
                            ? rows.Where(x => LotCodeHelper.AreLotKeysEquivalent(x.LotNo, search)).ToList()
                            : rows.Where(x => ContainsSearch(x.ItemCode, search) || ContainsSearch(x.LotNo, search) || ContainsSearch(x.QrCode, search) || ContainsSearch(x.DocumentNo, search)).ToList();
                    }
                }
                StockLookupCriteria dateCriteria = _stockLookup.GetCriteria();
                if (dateCriteria.DateEnabled)
                {
                    var matcher = await ReportLookupDateFilter.BuildMatcherAsync(dateCriteria);
                    rows = ReportLookupDateFilter.Apply(rows, dateCriteria, matcher, x => x.ItemCode, x => x.LotNo);
                }
                Bind(rows, ConfigureCurrentStockColumns);
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Không thể tải tồn kho hiện tại", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private async Task TraceDeliveryAsync()
        {
            try
            {
                string lot = null;
                string part = null;
                int handle = _view.FocusedRowHandle;

                if (handle >= 0)
                {
                    CurrentStockRow stock = _view.GetRow(handle) as CurrentStockRow;
                    ItemHistoryRow history = _view.GetRow(handle) as ItemHistoryRow;
                    if (stock != null) { lot = stock.LotNo; part = stock.ItemCode; }
                    else if (history != null) { lot = history.LotNo; part = history.ItemCode; }
                }

                if (string.IsNullOrWhiteSpace(lot))
                {
                    string search = _stockLookup.InputText;
                    if (!_stockLookup.IsItemSearch && !string.IsNullOrWhiteSpace(search))
                    {
                        if (search.IndexOf(':') >= 0)
                        {
                            QRCodeInfo qr = QRCodeParser.ParseQRCode(search.ToUpperInvariant());
                            lot = qr.LotNo;
                            if (string.IsNullOrWhiteSpace(part)) part = qr.ItemCode;
                        }
                        else if (LotCodeHelper.ClassifyLotKey(search) != LotKeyKind.Unknown)
                            lot = search;
                    }
                }

                if (string.IsNullOrWhiteSpace(lot))
                {
                    // Chưa chọn dòng: dùng LOT đầu tiên đang có trong lưới (nếu có) thay vì bắt người dùng làm lại.
                    var first = _grid.DataSource as System.Collections.IEnumerable;
                    if (first != null)
                    {
                        foreach (object o in first)
                        {
                            var h = o as ItemHistoryRow; var c = o as CurrentStockRow;
                            string l = h != null ? h.LotNo : c != null ? c.LotNo : null;
                            if (!string.IsNullOrWhiteSpace(l)) { lot = l; part = h != null ? h.ItemCode : c.ItemCode; break; }
                        }
                    }
                }

                if (string.IsNullOrWhiteSpace(lot))
                {
                    XtraMessageBox.Show(this,
                        "Hãy tra cứu lịch sử kho trước, rồi chọn một dòng có LOT (hoặc nhập LOT/QR ở ô tra cứu).",
                        "Truy vết giao hàng", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }

                // Truy vết một LOT cụ thể: chỉ giới hạn theo NGAYGIAO khi người dùng chọn "Ngày xuất hàng"; còn lại để rộng.
                DateTime? traceFrom, traceTo;
                ReportLookupDateFilter.ResolveRange(_stockLookup.GetCriteria(), true, 0, out traceFrom, out traceTo);

                IReadOnlyList<DeliveryTraceRow> rows = await _waitForm.RunAsync(
                    () => Task.Run(() => _deliveryTraceQuery.SearchAsync(
                        lot, part, null, traceFrom, traceTo, _lifetime.Token), _lifetime.Token),
                    "Đang truy vết LOT từ sản xuất/kho sang phiếu giao hàng và dữ liệu đọc QR...");

                _deliveryRows.Clear();
                if (rows != null) _deliveryRows.AddRange(rows);
                _traceLotKey = LotCodeHelper.GetSearchKey(lot);
                BindDeliveryRows();
                if (_deliveryRows.Count > 0 && !_showingCurrentStock)
                    await _waitForm.RunAsync(
                        () => ReconcileGridWithDeliveriesAsync(lot, part, rows),
                        "Đang đối soát SL giao với lịch sử kho...");
                // Không tự dựng timeline ở đây: đã có nút "Dựng timeline LOT" (hoặc nhấp đúp dòng) riêng.
                if (_deliveryRows.Count == 0)
                {
                    XtraMessageBox.Show(this,
                        "Không tìm thấy phiếu giao hàng/QR tương ứng với LOT " + lot +
                        ". Kiểm tra khoảng ngày giao, mã hàng và dữ liệu LOT trên LUUPHIEUGIAOHANG/LOTFCC.",
                        "Truy vết giao hàng", MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Không thể truy vết giao hàng",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private async Task BuildTimelineForFocusedRowAsync(bool explicitRequest)
        {
            string lot = null, part = null;
            int handle = _view.FocusedRowHandle;
            if (handle >= 0)
            {
                var history = _view.GetRow(handle) as ItemHistoryRow;
                var stock = _view.GetRow(handle) as CurrentStockRow;
                if (history != null) { lot = history.LotNo; part = history.ItemCode; }
                else if (stock != null) { lot = stock.LotNo; part = stock.ItemCode; }
            }

            // Lưới trống hoặc chưa chọn dòng (vd LOT cũ không có dòng StockHistory): dùng LOT đang nhập ở ô tra cứu.
            if (string.IsNullOrWhiteSpace(lot))
                ResolveSearchedLot(out lot, out part);

            if (string.IsNullOrWhiteSpace(lot))
            {
                if (explicitRequest)
                    XtraMessageBox.Show(this, "Hãy chọn một dòng có LOT trong lưới, hoặc nhập LOT/QR ở ô tra cứu.", "Dựng timeline",
                        MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            await BuildTimelineForLotAsync(lot, part);
        }

        /// <summary>LOT (và mã hàng nếu có) đang nhập ở ô tra cứu LOT/QR; rỗng nếu đang tra theo mã hàng hoặc không phải LOT/QR hợp lệ.</summary>
        private void ResolveSearchedLot(out string lot, out string part)
        {
            lot = null;
            part = null;
            string search = _stockLookup.InputText;
            if (_stockLookup.IsItemSearch || string.IsNullOrWhiteSpace(search)) return;

            if (search.IndexOf(':') >= 0)
            {
                QRCodeInfo qr = QRCodeParser.ParseQRCode(search.ToUpperInvariant());
                lot = qr.LotNo;
                part = qr.ItemCode;
            }
            else if (LotCodeHelper.ClassifyLotKey(search) != LotKeyKind.Unknown)
                lot = search;
        }

        /// <summary>
        /// Timeline xuôi cho 1 LOT: sản xuất → lịch sử kho → các phiếu giao chứa LOT (đã tách LOT ghép).
        /// Không giới hạn ngày giao để không bỏ sót phiếu giao sau khoảng ngày đang lọc.
        /// </summary>
        private async Task BuildTimelineForLotAsync(string lot, string part)
        {
            int version = ++_timelineVersion;
            await _timelineGate.WaitAsync();
            try
            {
                if (version != _timelineVersion || IsDisposed) return;
                TraceTimelineResult result = await _waitForm.RunAsync(
                    () => Task.Run(() => _timelineBuilder.BuildForLotAsync(lot, part, null, null, _lifetime.Token), _lifetime.Token),
                    "Đang dựng timeline LOT: sản xuất, lịch sử kho và giao hàng...");
                if (version != _timelineVersion || IsDisposed) return;
                _timelineNodes.Clear();
                if (result.Nodes != null) _timelineNodes.AddRange(result.Nodes);
                _timelineView.SetNodes(result.Nodes, result.Summary ?? "Không có sự kiện cho LOT này.");
                if (result.Nodes.Count == 0) _detailText.Text = result.Summary ?? string.Empty;
            }
            catch (OperationCanceledException) { }
            catch (Exception ex)
            {
                if (version == _timelineVersion && !IsDisposed)
                    _timelineView.Clear("Không dựng được timeline: " + ex.Message);
            }
            finally { _timelineGate.Release(); }
        }

        private void BindDeliveryRows()
        {
            _deliveryView.BeginUpdate();
            try
            {
                _deliveryView.Columns.Clear();
                _deliveryGrid.DataSource = GroupDeliveryRows();
                _deliveryView.PopulateColumns();
                ConfigureDeliveryColumns();
            }
            finally { _deliveryView.EndUpdate(); }
            SetDeliveryPanelVisible(_deliveryRows.Count > 0);
        }

        private void SetDeliveryPanelVisible(bool visible)
        {
            if (_bottomSplit == null || _bottomSplit.IsDisposed) return;
            if (_bottomSplit.Panel1Collapsed == !visible) return;
            _bottomSplit.Panel1Collapsed = !visible;
            if (visible) ApplySplit(_bottomSplit, _bottomSplit.Width * 45 / 100, 200, 260);
        }

        private void ConfigureDeliveryColumns()
        {
            int index = 0;
            SetDeliveryColumn("DeliveryDate", "Ngày giao", 115, index++, "dd/MM/yyyy");
            SetDeliveryColumn("DeliveryTime", "Giờ giao", 85, index++);
            SetDeliveryColumn("Factory", "Nhà máy", 180, index++);
            SetDeliveryColumn("DocumentNo", "Chứng từ / PO", 130, index++);
            SetDeliveryColumn("CustomerCode", "Mã KH", 75, index++);
            SetDeliveryColumn("CustomerName", "Khách hàng", 160, index++);
            SetDeliveryColumn("PartNo", "Mã hàng", 145, index++);
            SetDeliveryColumn("PartName", "Tên hàng", 180, index++);
            SetDeliveryColumn("LotNoRaw", "LOT giao (có thể ghép)", 260, index++);
            SetDeliveryColumn("Quantity", "SL phiếu giao", 95, index++, "n0");
            SetDeliveryColumn("LotQuantity", "SL của LOT này", 105, index++, "n0");
            SetDeliveryColumn("Unit", "ĐVT", 55, index++);
            SetDeliveryColumn("QrScanCount", "Số lần đọc QR", 100, index++, "n0");
            SetDeliveryColumn("QRCode", "QR FCC", 230, index++);
            SetDeliveryColumn("QrLotNo", "LOT QR FCC", 190, index++);
            SetDeliveryColumn("CustomerLabelData", "LOT tem KH", 180, index++);
            SetDeliveryColumn("QrScanDate", "Ngày đọc QR", 115, index++, "dd/MM/yyyy");
            SetDeliveryColumn("QrScanTime", "Giờ đọc QR", 90, index++);
            SetDeliveryColumn("QrStatus", "Trạng thái QR", 110, index++);
            SetDeliveryColumn("Status", "Trạng thái giao", 110, index++);
        }

        private void SetDeliveryColumn(string field, string caption, int width, int visibleIndex, string format = null)
        {
            GridColumn column = _deliveryView.Columns[field];
            if (column == null) return;
            column.Caption = caption;
            column.Width = width;
            column.Visible = true;
            column.VisibleIndex = visibleIndex;
            column.OptionsColumn.AllowEdit = false;
            if (!string.IsNullOrWhiteSpace(format))
            {
                column.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Custom;
                column.DisplayFormat.FormatString = format;
            }
            // Chỉ cộng SL của LOT đang truy vết (SL phiếu giao gồm cả LOT khác trong LOT ghép nên không cộng).
            column.Summary.Clear();
            if (field == "LotQuantity")
                column.Summary.Add(new GridColumnSummaryItem(SummaryItemType.Sum, field, "SUM={0:n0}"));
        }

        private void ToggleBusy(bool enabled)
        {
            if (_stockLookup != null) _stockLookup.Enabled = enabled;
            if (_btnCurrentStock != null) _btnCurrentStock.Enabled = enabled;
            if (_btnTraceDelivery != null) _btnTraceDelivery.Enabled = enabled;
            if (_btnExport != null) _btnExport.Enabled = enabled;
            if (_btnPrint != null) _btnPrint.Enabled = enabled;
            if (_btnPdf != null) _btnPdf.Enabled = enabled;
        }

        /// <summary>Đổi bộ dữ liệu: xoá cột cũ để 2 chế độ (lịch sử / kho hiện tại) không dính cột của nhau.</summary>
        private void Bind(object rows, Action configure)
        {
            _view.BeginUpdate();
            try
            {
                _view.Columns.Clear();
                _view.GroupSummary.Clear();
                _grid.DataSource = rows;
                _view.PopulateColumns();
                configure();
            }
            finally { _view.EndUpdate(); }
        }

        private void Col(string field, string caption, int width, string format = null, bool sum = false, bool right = false)
        {
            var c = _view.Columns[field];
            if (c == null) return;
            c.Caption = caption;
            c.Width = width;
            c.Visible = true;
            c.VisibleIndex = _colIndex++;
            c.OptionsColumn.AllowEdit = false;
            if (!string.IsNullOrEmpty(format))
            {
                c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Custom;
                c.DisplayFormat.FormatString = format;
            }
            if (right) c.AppearanceCell.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Far;
            if (sum)
            {
                c.SummaryItem.SummaryType = SummaryItemType.Sum;
                c.SummaryItem.DisplayFormat = "Σ {0:n0}";
            }
        }

        private int _colIndex;

        private void HideOthers(params string[] keep)
        {
            foreach (GridColumn c in _view.Columns)
                if (Array.IndexOf(keep, c.FieldName) < 0) c.Visible = false;
        }

        private void ConfigureCurrentStockColumns()
        {
            _colIndex = 0;
            // LotNo / QrCode là chuỗi -> không bị định dạng số; dạng "2.61E+19" nếu có là do dữ liệu gốc (xem cột Cảnh báo).
            Col("LastReceivedDate", "Ngày nhập mới nhất", 125, "dd/MM/yyyy HH:mm");
            Col("ItemCode", "Mã hàng", 140);
            Col("ItemName", "Tên sản phẩm", 190);
            Col("Model", "Model", 70);
            Col("LotNo", "LOT No", 190);
            Col("QrCode", "QR Code", 300);
            Col("LocationCode", "Vị trí (Kho-Rack-Slot)", 190);
            Col("Quantity", "SL tại vị trí", 90, "n0", true, true);
            Col("QtyProduced", "SL sản xuất", 90, "n0", false, true);
            Col("QtyReceived", "SL đã nhập (LOT)", 105, "n0", false, true);
            Col("QtyIssued", "SL đã xuất (LOT)", 105, "n0", false, true);
            Col("QtyOnHandLot", "Tồn LOT", 80, "n0", false, true);
            Col("Status", "Trạng thái LOT", 100);
            Col("ProductionDate", "Ngày SX", 85, "dd/MM/yyyy");
            Col("ShiftNo", "Ca SX", 50);
            Col("ReceivedDate", "Ngày nhập LOT", 120, "dd/MM/yyyy HH:mm");
            Col("SlotImportDate", "Ngày nhập slot", 125, "dd/MM/yyyy HH:mm");
            Col("IssuedDate", "Ngày xuất gần nhất", 115, "dd/MM/yyyy");
            Col("DocumentNo", "Số phiếu", 120);
            Col("Warning", "Cảnh báo", 300);
            HideOthers("LastReceivedDate", "ItemCode", "ItemName", "Model", "LotNo", "QrCode", "LocationCode", "Quantity", "QtyProduced",
                "QtyReceived", "QtyIssued", "QtyOnHandLot", "Status", "ProductionDate", "ShiftNo", "ReceivedDate",
                "SlotImportDate", "IssuedDate", "DocumentNo", "Warning");
            var item = _view.Columns["ItemCode"];
            if (item != null) { item.SummaryItem.SummaryType = SummaryItemType.Count; item.SummaryItem.DisplayFormat = "{0:n0} dòng"; }

            // Ngày nhập mới nhất lên trên (dòng chưa có ngày nhập xuống cuối), cùng ngày thì gom theo LOT.
            _view.SortInfo.Clear();
            var newest = _view.Columns["LastReceivedDate"];
            var lot = _view.Columns["LotNo"];
            if (newest != null) _view.SortInfo.Add(new GridColumnSortInfo(newest, DevExpress.Data.ColumnSortOrder.Descending));
            if (lot != null) _view.SortInfo.Add(new GridColumnSortInfo(lot, DevExpress.Data.ColumnSortOrder.Ascending));
        }

        private void ConfigureHistoryColumns()
        {
            _colIndex = 0;
            Col("EventTime", "Thời gian", 125, "dd/MM/yyyy HH:mm:ss");
            Col("ActionType", "Loại giao dịch", 130);
            Col("Direction", "Nhập/Xuất", 75);
            Col("ItemCode", "Mã hàng", 140);
            Col("LotNo", "LOT No", 190);
            Col("QrCode", "QR Code", 300);
            Col("TemCode", "Mã tem", 130);
            Col("QuantityIn", "SL nhập", 80, "#,##0;-#,##0;", true, true);   // 0 hiển thị trống (không dùng "n0;-n0;": chuỗi có dấu ; là custom format nên "n0" bị in nguyên văn)
            Col("QuantityOut", "SL xuất", 80, "#,##0;-#,##0;", true, true);
            Col("Quantity", "SL giao dịch", 90, "n0", false, true);
            Col("FromLocation", "Từ vị trí", 190);
            Col("ToLocation", "Đến vị trí", 190);
            Col("DocumentNo", "Số phiếu", 130);
            Col("UserName", "Người thực hiện", 120);
            Col("Note", "Ghi chú / nội dung phiếu", 260);
            HideOthers("EventTime", "ActionType", "Direction", "ItemCode", "LotNo", "QrCode", "TemCode", "QuantityIn", "QuantityOut",
                "Quantity", "FromLocation", "ToLocation", "DocumentNo", "UserName", "Note");
            var ev = _view.Columns["EventTime"];
            if (ev != null) { ev.SummaryItem.SummaryType = SummaryItemType.Count; ev.SummaryItem.DisplayFormat = "{0:n0} giao dịch"; }
            _view.SortInfo.Clear();
            if (ev != null) ev.SortOrder = DevExpress.Data.ColumnSortOrder.Descending;
        }

        /// <summary>Tô đỏ nhạt dòng có LOT sai định dạng (2.61E+19) để người dùng biết đó là lỗi dữ liệu gốc.</summary>
        private void ViewRowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            var cur = _view.GetRow(e.RowHandle) as CurrentStockRow;
            var his = _view.GetRow(e.RowHandle) as ItemHistoryRow;
            if ((cur != null && cur.LotNoFormatError) || (his != null && his.LotNoFormatError))
            {
                e.Appearance.BackColor = System.Drawing.Color.FromArgb(255, 225, 225);
            }
        }

        private List<ReportOverviewRow> BuildReportOverview()
        {
            List<ReportOverviewRow> rows = TraceReportExporter.NewOverview(
                _showingCurrentStock ? "Báo cáo - Sản xuất & tồn kho hiện tại" : "Báo cáo - Lịch sử nhập xuất kho");
            rows.AddRow("Chế độ", _showingCurrentStock ? "Thống kê kho hiện tại" : "Tra cứu lịch sử nhập xuất");
            if (!_showingCurrentStock)
            {
            }
            rows.AddRow(_stockLookup.IsItemSearch ? "Tra cứu theo mã hàng" : "Tra cứu theo LOT / QR", _stockLookup.InputText);
            rows.AddRow("Lọc theo ngày", ReportLookupDateFilter.DescribeApplied(_stockLookup.GetCriteria()));
            rows.AddRow("Số dòng lưới chính", _view.RowCount.ToString());
            if (!_showingCurrentStock)
            {
                var history = (_grid.DataSource as IEnumerable<ItemHistoryRow>);
                if (history != null)
                {
                    decimal totalIn = 0m, totalOut = 0m;
                    for (int i = 0; i < _view.RowCount; i++)
                    {
                        var r = _view.GetRow(i) as ItemHistoryRow;
                        if (r == null) continue;
                        totalIn += r.QuantityIn;
                        totalOut += r.QuantityOut;
                    }
                    rows.AddRow("Tổng SL nhập (theo lưới đang hiển thị)", totalIn.ToString("N0"));
                    rows.AddRow("Tổng SL xuất (theo lưới đang hiển thị)", totalOut.ToString("N0"));
                }
            }
            rows.AddRow("Số phiếu giao / lần đọc QR (truy vết xuôi)", _deliveryRows.Select(x => x.DeliveryKey ?? string.Empty).Distinct(StringComparer.OrdinalIgnoreCase).Count() + " / " + _deliveryRows.Count);
            rows.AddRow("Số node timeline", _timelineNodes.Count.ToString());
            return rows;
        }

        private List<ReportGridSection> BuildReportSections()
        {
            var sections = new List<ReportGridSection>();
            if (_grid.DataSource != null)
                sections.Add(new ReportGridSection(
                    _showingCurrentStock ? "Tồn kho hiện tại" : "Lịch sử nhập xuất",
                    _showingCurrentStock ? "SẢN XUẤT & TỒN KHO HIỆN TẠI" : "LỊCH SỬ NHẬP XUẤT KHO",
                    _grid, _view));
            if (_deliveryGrid.DataSource != null && _deliveryRows.Count > 0)
                sections.Add(new ReportGridSection(
                    "Giao hàng - QR",
                    "TRUY VẾT XUÔI: TỪ LOT SẢN XUẤT / LỊCH SỬ KHO → PHIẾU GIAO HÀNG VÀ QR",
                    _deliveryGrid, _deliveryView));
            return sections;
        }

        private void ExportClick(object sender, EventArgs e)
        {
            if (_grid.DataSource == null)
            {
                XtraMessageBox.Show(this, "Chưa có dữ liệu để xuất. Hãy tra cứu trước.", "Xuất Excel",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            using (var dialog = new SaveFileDialog())
            {
                dialog.Filter = "Excel Workbook (*.xlsx)|*.xlsx";
                dialog.DefaultExt = "xlsx";
                dialog.AddExtension = true;
                dialog.FileName = (_showingCurrentStock ? "KhoHienTai_" : "LichSuNhapXuat_") +
                    DateTime.Now.ToString("yyyyMMdd_HHmmss") + ".xlsx";
                if (dialog.ShowDialog(this) != DialogResult.OK) return;

                try
                {
                    Cursor = Cursors.WaitCursor;
                    // 1 file duy nhất, nhiều sheet: Tổng quan | lưới chính | Giao hàng - QR | Timeline.
                    TraceReportExporter.ExportWorkbook(dialog.FileName, BuildReportOverview(), BuildReportSections(), _timelineNodes);
                    Cursor = Cursors.Default;

                    if (XtraMessageBox.Show(this, "Đã xuất báo cáo đầy đủ (Tổng quan, dữ liệu đang hiển thị, Giao hàng - QR, Timeline):\r\n" +
                            dialog.FileName + "\r\n\r\nMở file ngay?", "Xuất Excel",
                            MessageBoxButtons.YesNo, MessageBoxIcon.Information) == DialogResult.Yes)
                        System.Diagnostics.Process.Start(dialog.FileName);
                }
                catch (Exception ex)
                {
                    Cursor = Cursors.Default;
                    XtraMessageBox.Show(this, "Không thể xuất Excel: " + ex.Message, "Xuất Excel",
                        MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
            }
        }

        private void ExportPdfClick(object sender, EventArgs e)
        {
            if (!(_grid.DataSource != null))
            {
                XtraMessageBox.Show(this, "Chưa có dữ liệu để xuất. Hãy tra cứu trước.", "Xuất PDF",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            using (var dialog = new SaveFileDialog())
            {
                dialog.Filter = "PDF (*.pdf)|*.pdf";
                dialog.DefaultExt = "pdf";
                dialog.AddExtension = true;
                dialog.FileName = "LichSuKho_" + DateTime.Now.ToString("yyyyMMdd_HHmmss") + ".pdf";
                if (dialog.ShowDialog(this) != DialogResult.OK) return;

                try
                {
                    Cursor = Cursors.WaitCursor;
                    // Cùng nội dung bản in: Tổng quan, các lưới, Timeline đồ hoạ kèm chi tiết từng node, bảng chi tiết.
                    TraceReportExporter.ExportPdf(dialog.FileName, BuildReportOverview(), BuildReportSections(), _timelineNodes);
                    Cursor = Cursors.Default;

                    if (XtraMessageBox.Show(this, "Đã xuất PDF:\r\n" + dialog.FileName + "\r\n\r\nMở file ngay?", "Xuất PDF",
                            MessageBoxButtons.YesNo, MessageBoxIcon.Information) == DialogResult.Yes)
                        System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(dialog.FileName) { UseShellExecute = true });
                }
                catch (Exception ex)
                {
                    Cursor = Cursors.Default;
                    XtraMessageBox.Show(this, "Không thể xuất PDF: " + ex.Message, "Xuất PDF",
                        MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
            }
        }

        private void PrintClick(object sender, EventArgs e)
        {
            if (_grid.DataSource == null)
            {
                XtraMessageBox.Show(this, "Chưa có dữ liệu để in. Hãy tra cứu trước.", "In báo cáo",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            try
            {
                TraceReportExporter.ShowPrintPreview(BuildReportOverview(), BuildReportSections(), _timelineNodes);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không thể tạo bản in: " + ex.Message, "In báo cáo",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private static bool ContainsSearch(string value, string search)
        {
            return !string.IsNullOrEmpty(value) && value.IndexOf(search, StringComparison.OrdinalIgnoreCase) >= 0;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _lifetime.Cancel();
                if (_timelineDebounce != null) { _timelineDebounce.Stop(); _timelineDebounce.Dispose(); }
                _lifetime.Dispose();
            }
            base.Dispose(disposing);
        }
    }
}
