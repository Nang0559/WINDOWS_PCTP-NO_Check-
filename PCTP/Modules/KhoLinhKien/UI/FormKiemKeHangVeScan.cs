using DevExpress.Data;
using DevExpress.LookAndFeel;
using DevExpress.Utils;
using DevExpress.Utils.Layout;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Modules.KhoLinhKien;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Modules.NhapKho.ComponentReceiving;
using PCTP.Security;
using PCTP.Shell.UI;
using PCTP.Shared.Labels;
using System;
using System.Data;
using System.Drawing;
using System.Media;
using System.Linq;
using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// Màn hình "KIỂM KÊ HÀNG VỀ" của một yêu cầu: quét QR tem → nhận hàng vào Slot PART
    /// (MES.usp_FVN_ComponentReceipt_Post qua IComponentReceivingService) và cập nhật SL thực tế / chênh lệch.
    ///
    /// Giao diện theo chuẩn DevExpress: GroupControl + TablePanel (không còn TableLayoutPanel/Label WinForms, không cố định font),
    /// khung kết quả quét màu theo trạng thái, ProgressBar tiến độ, GridView dùng FormatRules / unbound progress column /
    /// footer summary / auto-filter row. Font và màu nền lấy theo skin của ứng dụng.
    /// </summary>
    public sealed class FormKiemKeHangVeScan : XtraForm
    {
        private enum Kind { Info, Success, Warning, Error }

        // Slot gần nhất người dùng chọn — nhớ trong phiên làm việc để mỗi yêu cầu mới không phải chọn lại.
        private static int? _lastSlotId;
        private readonly SimpleButton _mapSlot = new SimpleButton();
        private bool _themeHooked;

        private readonly IComponentReceivingService _receiving;
        private readonly IComponentReceivingQueryService _query;
        private readonly IComponentSlotLookupService _slotLookup;
        private readonly ComponentDemandRepository _labelRepository;

        private readonly long _purchaseOrderId;
        private readonly string _siteCode;
        private readonly string _purchaseOrderNo;

        private readonly TextEdit _txtQr = new TextEdit();
        private readonly LookUpEdit _slot = new LookUpEdit();
        private readonly LookUpEdit _deliverySchedule = new LookUpEdit();
        private DataTable _deliverySchedules;
        private readonly SpinEdit _qty = new SpinEdit();
        private readonly CheckEdit _onlyPending = new CheckEdit();
        private readonly TextEdit _txtSupplier = new TextEdit();
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly PanelControl _bannerPanel = new PanelControl();
        private readonly LabelControl _banner = new LabelControl();
        private readonly LabelControl _summary = new LabelControl();
        private readonly ProgressBarControl _progress = new ProgressBarControl();

        private DataTable _lots;               // một DataTable duy nhất, nạp lại bằng Merge để giữ cột / bộ lọc / vị trí cuộn
        private string _pendingPayload;        // QR vừa lỗi — giữ khóa chống trùng để quét lại không ghi 2 lần
        private string _pendingKey;
        private string _pendingReceiptNo;
        private long? _pendingDeliveryScheduleId;
        private decimal _pendingBatchTotalQty;
        private decimal _pendingQtyRemaining;
        private decimal _pendingPackQty;
        private bool _busy;
        private bool _canReceive = true;
        private string _lastReceivedHuQr;
        private readonly SimpleButton _reprintLastHu = new SimpleButton();

        public FormKiemKeHangVeScan(long purchaseOrderId, string siteCode, string purchaseOrderNo,
            DateTime orderDate, string createdBy)
            : this(purchaseOrderId, siteCode, purchaseOrderNo, orderDate, createdBy,
                new ComponentReceivingService(new ComponentReceivingRepository()),
                new ComponentReceivingQueryService(new ComponentReceivingQueryRepository()),
                new ComponentSlotLookupService(new ComponentSlotLookupRepository()))
        {
        }

        public FormKiemKeHangVeScan(long purchaseOrderId, string siteCode, string purchaseOrderNo,
            DateTime orderDate, string createdBy,
            IComponentReceivingService receiving, IComponentReceivingQueryService query,
            IComponentSlotLookupService slotLookup)
        {
            AuthorizationGuard.DemandScope("WAREHOUSE.COMPONENT_RECEIPT", "SITE", siteCode, siteCode);
            _receiving = receiving ?? throw new ArgumentNullException(nameof(receiving));
            _query = query ?? throw new ArgumentNullException(nameof(query));
            _slotLookup = slotLookup ?? throw new ArgumentNullException(nameof(slotLookup));
            _labelRepository = new ComponentDemandRepository();
            _purchaseOrderId = purchaseOrderId;
            _siteCode = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            _purchaseOrderNo = purchaseOrderNo;

            Text = "Kiểm kê hàng về — " + purchaseOrderNo;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1000, 600);
            KeyPreview = true;
            KeyDown += FormKeyDown;

            BuildLayout(orderDate, createdBy);
            Load += (s, e) =>
            {
                LoadSlots();
                try { LoadDeliverySchedules(); }
                catch(Exception scheduleEx)
                {
                    _canReceive = false;
                    _txtQr.Enabled = false; _slot.Enabled = false; _qty.Enabled = false; _deliverySchedule.Enabled = false;
                    SetStatus("Thiếu migration 326 hoặc không đọc được lịch giao PO. Đã khóa xác nhận nhận hàng để tránh ghi receipt không đối chiếu được lịch: "+scheduleEx.Message,Kind.Warning);
                }
                try { LoadLots(null); }
                catch (Exception ex) { SetStatus("Không tải được danh sách tem: " + ex.Message, Kind.Error); }
                _txtQr.Focus();
            };
        }

        // ───────────────────────────── Layout ─────────────────────────────

        /// <summary>Single entry point used by PO console, PO dossier and receiving worklist.</summary>
        public static DialogResult OpenForPurchaseOrder(IWin32Window owner, long purchaseOrderId, string siteCode,
            string purchaseOrderNo, DateTime orderDate, string releasedBy)
        {
            using (var form = new FormKiemKeHangVeScan(purchaseOrderId, siteCode, purchaseOrderNo, orderDate, releasedBy))
                return form.ShowDialog(owner);
        }

        private void BuildLayout(DateTime orderDate, string createdBy)
        {
            // 1) Chứng từ (chỉ đọc): Số | Ngày | Nhà cung cấp | Người lập
            var info = new GroupControl { Text = "Chứng từ", Dock = DockStyle.Top, Height = 74 };
            var infoTable = NewTable(info, 1, new[]
            {
                Auto(), Rel(18), Auto(), Rel(14), Auto(), Rel(36), Auto(), Rel(18)
            });
            AddCaption(infoTable, "Số", 0, 0);            AddEditor(infoTable, ReadOnly(new TextEdit(), _purchaseOrderNo), 0, 1);
            AddCaption(infoTable, "Ngày", 0, 2);          AddEditor(infoTable, ReadOnly(new TextEdit(), orderDate.ToString("dd/MM/yyyy")), 0, 3);
            AddCaption(infoTable, "Nhà cung cấp", 0, 4);  AddEditor(infoTable, ReadOnly(_txtSupplier, string.Empty), 0, 5);
            AddCaption(infoTable, "Người lập", 0, 6);     AddEditor(infoTable, ReadOnly(new TextEdit(), createdBy ?? string.Empty), 0, 7);

            // 2) Quét tem: QR (lớn) | Slot | SL mỗi lần | chỉ tem chưa nhận
            var scan = new GroupControl { Text = "Quét tem nhập kho", Dock = DockStyle.Top, Height = 154 };
            var scanTable = NewTable(scan, 3, new[]
            {
                Auto(), Rel(46), Auto(), Rel(30), Auto(), Rel(24)
            });

            _txtQr.Properties.NullValuePrompt = "Quét QR HU đã cấp khi phát hành PO (" + PCTP.Shared.QrKindRegistry.FormatHint(PCTP.Shared.QrKind.Component) + ") rồi nhấn Enter";
            _txtQr.Properties.NullValuePromptShowForEmptyValue = true;
            _txtQr.Properties.Appearance.FontSizeDelta = 4;
            _txtQr.Properties.Appearance.Options.UseFont = true;
            _txtQr.KeyDown += TxtQrKeyDown;

            _slot.Properties.NullText = "Chọn Slot nhập kho PART";
            _slot.Properties.Columns.Add(new LookUpColumnInfo("SlotDisplay", "Slot"));
            _slot.Properties.DisplayMember = "SlotDisplay";
            _slot.Properties.ValueMember = "SlotId";
            _slot.Properties.ShowHeader = false;
            _slot.Properties.SearchMode = SearchMode.AutoComplete;
            _slot.Properties.TextEditStyle = TextEditStyles.Standard;
            _slot.EditValueChanged += (s, e) =>
            {
                if (_slot.EditValue != null && _slot.EditValue != DBNull.Value)
                    _lastSlotId = Convert.ToInt32(_slot.EditValue);
            };

            _qty.Properties.Increment = 1;
            // RepositoryItemSpinEdit không có DecimalPlaces; cấu hình độ chính xác qua numeric mask.
            _qty.Properties.Mask.EditMask = "n3";
            _qty.Properties.Mask.UseMaskAsDisplayFormat = true;
            _qty.Properties.MinValue = 0;
            _qty.Properties.MaxValue = 1000000000;
            _qty.Value = 0;
            _qty.ToolTip = "Mỗi QR HU là một thùng đã cấp cho nhà cung cấp. Mặc định nhận hết số lượng còn lại của HU; nhập số nhỏ hơn để nhận một phần. Không nhập gộp số lượng nhiều QR vào một lần quét.";

            _onlyPending.Text = "Chỉ hiện tem chưa nhận đủ";
            _onlyPending.CheckedChanged += (s, e) =>
                _view.ActiveFilterString = _onlyPending.Checked ? "[ReceivedQty] < [IssuedQty]" : string.Empty;

            AddCaption(scanTable, "Quét QR tem", 0, 0);   AddEditor(scanTable, _txtQr, 0, 1, 5);
            AddCaption(scanTable, "Slot nhập kho", 1, 0); AddEditor(scanTable, _slot, 1, 1);
            AddCaption(scanTable, "Tổng SL nhận", 1, 2);    AddEditor(scanTable, _qty, 1, 3);
            AddEditor(scanTable, _onlyPending, 1, 4, 2);

            _deliverySchedule.Properties.NullText = "Chọn đợt giao của dòng PO (nếu có)";
            _deliverySchedule.Properties.Columns.Add(new LookUpColumnInfo("ScheduleDisplay", "Đợt giao"));
            _deliverySchedule.Properties.DisplayMember = "ScheduleDisplay";
            _deliverySchedule.Properties.ValueMember = "DeliveryScheduleId";
            _deliverySchedule.Properties.ShowHeader = false;
            _deliverySchedule.Properties.SearchMode = SearchMode.AutoComplete;
            _deliverySchedule.Properties.TextEditStyle = TextEditStyles.Standard;
            AddCaption(scanTable, "Đợt giao", 2, 0); AddEditor(scanTable, _deliverySchedule, 2, 1, 5);

            // 3) Khung kết quả quét (màu theo trạng thái)
            _bannerPanel.Dock = DockStyle.Top;
            _bannerPanel.Height = 52;
            _bannerPanel.BorderStyle = BorderStyles.NoBorder;
            _banner.Dock = DockStyle.Fill;
            _banner.AutoSizeMode = LabelAutoSizeMode.None;
            _banner.Appearance.FontSizeDelta = 3;
            _banner.Appearance.FontStyleDelta = FontStyle.Bold;
            _banner.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _banner.Padding = new Padding(12, 0, 12, 0);
            _bannerPanel.Controls.Add(_banner);
            // Site chưa có Slot PART map sang MES Location: mở thẳng màn khai báo thay vì chỉ báo lỗi.
            _mapSlot.Text = "Map Slot ↔ Vùng kho…";
            _mapSlot.Dock = DockStyle.Right;
            _mapSlot.Width = 190;
            _mapSlot.Visible = false;
            _mapSlot.ToolTip = "Mở màn Map Slot kho MES ↔ Vùng PART / WIP (Location IFS chọn ở cấp Kho); đóng lại để tải lại danh sách Slot.";
            _mapSlot.Click += (s, e) => OpenSlotMapping();
            _reprintLastHu.Text = "In lại tem HU gần nhất";
            _reprintLastHu.Dock = DockStyle.Right;
            _reprintLastHu.Width = 180;
            _reprintLastHu.Enabled = false;
            _reprintLastHu.ToolTip = "In lại tem HU vừa nhận nếu tem rách, mờ hoặc không đọc được.";
            _reprintLastHu.Click += (s, e) => ReprintLastReceivedHu();
            _bannerPanel.Controls.Add(_reprintLastHu);
            _bannerPanel.Controls.Add(_mapSlot);

            // 4) Lưới tem
            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ShowFooter = true;
            _view.OptionsView.EnableAppearanceEvenRow = true;
            _view.OptionsSelection.EnableAppearanceFocusedCell = false;
            _view.IndicatorWidth = 40;
            _view.CustomDrawRowIndicator += (s, e) =>
            { if (e.RowHandle >= 0) e.Info.DisplayText = (e.RowHandle + 1).ToString(); };
            _view.Appearance.HeaderPanel.Options.UseTextOptions = true;
            _view.Appearance.HeaderPanel.TextOptions.WordWrap = WordWrap.Wrap;
            _view.Appearance.HeaderPanel.TextOptions.HAlignment = HorzAlignment.Center;
            _view.ColumnPanelRowHeight = 40;

            // 5) Thanh dưới: tiến độ + tổng hợp + nút
            var bottom = new PanelControl { Dock = DockStyle.Bottom, Height = 60, BorderStyle = BorderStyles.NoBorder };
            var btnClose = new SimpleButton { Text = "Đóng", Width = 100, Dock = DockStyle.Right };
            btnClose.Click += (s, e) => Close();
            var btnRefresh = new SimpleButton { Text = "Làm mới (F5)", Width = 120, Dock = DockStyle.Right };
            btnRefresh.Click += (s, e) => Reload();
            _progress.Dock = DockStyle.Bottom;
            _progress.Height = 22;
            _progress.Properties.Minimum = 0;
            _progress.Properties.Maximum = 100;
            _progress.Properties.ShowTitle = true;
            _progress.Properties.PercentView = true;
            _summary.Dock = DockStyle.Fill;
            _summary.AutoSizeMode = LabelAutoSizeMode.None;
            _summary.Appearance.FontStyleDelta = FontStyle.Bold;
            _summary.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _summary.Padding = new Padding(6, 0, 0, 0);
            bottom.Controls.Add(_summary);
            bottom.Controls.Add(btnRefresh);
            bottom.Controls.Add(btnClose);
            bottom.Controls.Add(_progress);

            // Thứ tự add: Fill trước, các vùng Dock sau (add sau = nằm trên cùng).
            Controls.Add(_grid);
            Controls.Add(bottom);
            Controls.Add(_bannerPanel);
            Controls.Add(scan);
            Controls.Add(info);

            // Không có quyền xác nhận nhận hàng → chỉ xem.
            var session = UserSession.Current;
            if (session == null || !session.HasPermission("WAREHOUSE.COMPONENT_RECEIPT", "CONFIRM"))
            {
                _canReceive = false;
                _txtQr.Enabled = false; _slot.Enabled = false; _qty.Enabled = false;
                SetStatus("Tài khoản chỉ có quyền xem — không được xác nhận nhận hàng.", Kind.Warning);
            }
            else
            {
                SetStatus("Sẵn sàng — quét QR HU đã in và gửi nhà cung cấp trên từng thùng. Nhận đủ giữ nguyên QR HU; nhận một phần sẽ hủy tem này, cấp tem mới cho cả phần nhận và phần còn thiếu. F2: ô quét · F5: làm mới.", Kind.Info);
            }
        }

        private static TablePanelColumn Auto() { return new TablePanelColumn { Style = TablePanelEntityStyle.AutoSize }; }
        private static TablePanelColumn Rel(float w) { return new TablePanelColumn { Style = TablePanelEntityStyle.Relative, Width = w }; }

        private static TablePanel NewTable(GroupControl host, int rows, TablePanelColumn[] columns)
        {
            var t = new TablePanel { Dock = DockStyle.Fill };
            t.Columns.AddRange(columns);
            for (int i = 0; i < rows; i++)
                t.Rows.Add(new TablePanelRow { Style = TablePanelEntityStyle.Relative, Height = 1F });
            host.Controls.Add(t);
            return t;
        }

        private static void AddCaption(TablePanel t, string caption, int row, int col)
        {
            var l = new LabelControl { Text = caption };
            l.Appearance.FontStyleDelta = FontStyle.Bold;
            l.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            l.Padding = new Padding(0, 0, 8, 0);
            t.Controls.Add(l);
            t.SetCell(l, row, col);
        }

        private static void AddEditor(TablePanel t, Control editor, int row, int col, int colSpan = 1)
        {
            editor.Dock = DockStyle.Fill;
            editor.Margin = new Padding(0, 2, 12, 2);
            t.Controls.Add(editor);
            t.SetCell(editor, row, col);
            if (colSpan > 1) t.SetColumnSpan(editor, colSpan);
        }

        private static TextEdit ReadOnly(TextEdit edit, string text)
        {
            edit.Text = text;
            edit.Properties.ReadOnly = true;
            return edit;
        }

        // ───────────────────────────── Dữ liệu ─────────────────────────────

        private void OpenSlotMapping()
        {
            try
            {
                using (var form = new FormSlotMesLocation(_siteCode)) form.ShowDialog(this);
            }
            catch (Exception ex)
            {
                SetStatus("Không mở được màn Map Slot: " + ex.GetBaseException().Message, Kind.Error);
                return;
            }
            LoadSlots();
        }

        private void LoadDeliverySchedules()
        {
            _deliverySchedules = new ComponentPoDeliveryScheduleRepository().ListForPurchaseOrder(_purchaseOrderId);
            if(!_deliverySchedules.Columns.Contains("ScheduleDisplay"))
                throw new InvalidOperationException("Read model lịch giao thiếu ScheduleDisplay.");
            var activeSchedules = new DataView(_deliverySchedules) { RowFilter = "Status = 'PLANNED'" };
            _deliverySchedule.Properties.DataSource = activeSchedules;
            _deliverySchedule.Properties.DisplayMember = "ScheduleDisplay";
            _deliverySchedule.Properties.ValueMember = "DeliveryScheduleId";
            _deliverySchedule.EditValue = null;
            _deliverySchedule.Enabled = _canReceive && activeSchedules.Count > 0;
            if(activeSchedules.Count==0)
                _deliverySchedule.ToolTip = "PO chưa có lịch giao nhiều đợt. Receipt sẽ được ghi nhận ngoài lịch.";
            else
                _deliverySchedule.ToolTip = "Chọn đúng đợt giao cho dòng PO của QR đang quét. Không chọn lịch khác mã hàng.";
        }

        private void LoadSlots()
        {
            try
            {
                DataTable slots = _slotLookup.GetReceivingSlots(_siteCode);
                _slot.Properties.DataSource = slots;
                int readyCount = slots.Select("IsReady = 1").Length;
                bool wasMissing = _mapSlot.Visible;
                // Slot A0 luôn hiện trong danh sách; nút Map chỉ cần khi chưa có Slot nào nhận hàng được.
                _mapSlot.Visible = readyCount == 0;
                if (readyCount == 0)
                    SetStatus("Site " + _siteCode + " chưa có Slot PART sẵn sàng nhận hàng. " + DiagnoseNoSlots() + " Bấm \"Map Slot ↔ Vùng kho…\" để khai báo.", Kind.Warning);
                else if (wasMissing)
                    SetStatus("Đã có " + readyCount + " Slot PART sẵn sàng. Chọn Slot rồi quét tem.", Kind.Success);
                if (slots.Rows.Count == 1)
                    _slot.EditValue = slots.Rows[0]["SlotId"];
                else if (_lastSlotId.HasValue && slots.Select("SlotId = " + _lastSlotId.Value).Length > 0)
                    _slot.EditValue = _lastSlotId.Value;
                else if (readyCount == 1)
                    _slot.EditValue = slots.Select("IsReady = 1")[0]["SlotId"];
            }
            catch (Exception ex)
            {
                SetStatus("Không tải được Slot: " + ex.Message, Kind.Error);
            }
        }

        /// <summary>
        /// Slot A0 luôn hiện trong danh sách nhưng chỉ ghi được khi Kho đã map Location IFS (proc nhận hàng và sổ kho cần Location primary active).
        /// Chặn tại đây để báo đúng việc cần làm thay vì lỗi 53232 từ SQL.
        /// </summary>
        private bool SelectedSlotReady()
        {
            var row = _slot.GetSelectedDataRow() as DataRowView;
            if (row == null || !row.DataView.Table.Columns.Contains("IsReady")) return true;
            if (!row.Row.IsNull("IsReady") && Convert.ToBoolean(row["IsReady"])) return true;
            Reject("Slot " + row["SlotDisplay"] + " chưa nhận hàng được: Kho chưa map Location IFS. "
                 + "Bấm \"Map Slot ↔ Vùng kho…\" → \"Map Kho ↔ Location IFS…\", chọn Kho IFS + Location cho kho A0 rồi chọn lại Slot.");
            _mapSlot.Visible = true;
            return false;
        }

        /// <summary>Nêu đúng khâu còn thiếu (vùng Slot / Kho IFS / Location của Kho). Người chỉ có quyền nhận hàng không đọc được bảng Map Slot thì dùng câu chung.</summary>
        private string DiagnoseNoSlots()
        {
            const string generic = "Cần vùng PART của Slot và Location IFS của Kho.";
            try
            {
                string reason = SlotMesLocationRepository.DescribePartShortage(new SlotMesLocationRepository().GetStatus(_siteCode));
                return string.IsNullOrWhiteSpace(reason) ? generic : reason;
            }
            catch (Exception) { return generic; }
        }

        private void Reload()
        {
            try { LoadLots(null); SetStatus("Đã làm mới danh sách tem.", Kind.Info); }
            catch (Exception ex) { SetStatus("Không tải được danh sách tem: " + ex.Message, Kind.Error); }
            _txtQr.Focus();
        }

        private void LoadLots(string focusQr)
        {
            DataTable fresh = _query.ListLots(_purchaseOrderId);
            if (_lots == null)
            {
                _lots = fresh;
                _grid.DataSource = _lots;
                ConfigureColumns();
            }
            else
            {
                _lots.BeginLoadData();
                _lots.Clear();
                _lots.Merge(fresh);
                _lots.EndLoadData();
            }

            if (_lots.Rows.Count > 0) _txtSupplier.Text = Convert.ToString(_lots.Rows[0]["SupplierName"]);
            UpdateSummary(_lots);

            if (!string.IsNullOrEmpty(focusQr))
                for (int i = 0; i < _view.DataRowCount; i++)
                    if (string.Equals(Convert.ToString(_view.GetRowCellValue(i, "QrPayload")), focusQr,
                        StringComparison.OrdinalIgnoreCase))
                    { _view.FocusedRowHandle = i; _view.MakeRowVisible(i); break; }
            SuggestPackQty();
        }

        private void ConfigureColumns()
        {
            _view.BeginUpdate();
            try
            {
                foreach (GridColumn c in _view.Columns) c.Visible = false;
                Col("PurchaseOrderNo", "Đơn hàng", 100, 0);
                Col("SupplierName", "Nhà cung cấp", 230, 1);
                Col("SupplierCode", "Mã Maker", 80, 2);
                Col("PartNo", "Mặt hàng", 150, 3);
                Col("PartDescription", "Tên hàng hóa, dịch vụ", 240, 4);
                Col("UnitCode", "Đvt", 55, 5);
                Col("OrderDate", "Ngày đặt", 90, 6, "dd/MM/yyyy");
                Col("NeedByDate", "Ngày yêu cầu", 90, 7, "dd/MM/yyyy");
                Col("OrderQty", "SL đặt", 80, 8, "#,##0.###");
                Col("LotNo", "Mã LOT nội bộ", 160, 9);
                Col("TemNo", "Tem", 50, 10, "#,##0");
                Col("ContainerCode", "Mã thùng HU", 150, 11);
                Col("ArrivalDateUtc", "Ngày về", 95, 12, "dd/MM/yyyy");
                GridColumn issued = Col("IssuedQty", "SL theo LOT", 85, 13, "#,##0.###");
                GridColumn received = Col("ReceivedQty", "SL thực tế", 85, 14, "#,##0.###");
                GridColumn diff = Col("DiffQty", "Chênh lệch", 85, 15, "#,##0.###");
                Sum(issued); Sum(received); Sum(diff);

                // Cột tiến độ nhận (unbound, tính bằng expression nên không cần code cập nhật).
                GridColumn pct = _view.Columns.AddField("PctReceived");
                pct.Caption = "% đã nhận";
                pct.UnboundType = UnboundColumnType.Decimal;
                pct.UnboundExpression = "Iif([IssuedQty] > 0, [ReceivedQty] * 100 / [IssuedQty], 0)";
                var bar = new RepositoryItemProgressBar { Minimum = 0, Maximum = 100, ShowTitle = true, PercentView = false };
                // Hiện "100%" (không phải "100") để không bị đọc nhầm thành số lượng.
                bar.DisplayFormat.FormatType = FormatType.Custom;
                bar.DisplayFormat.FormatString = "{0:0}%";
                _grid.RepositoryItems.Add(bar);
                pct.ColumnEdit = bar;
                pct.Width = 110; pct.Visible = true;
                Col("PackQty", "SL / thùng theo quy cách", 110, 12, "#,##0.###");
                pct.VisibleIndex = 16;

                _view.FocusedRowChanged += (s, e) => SuggestPackQty();
                ApplyFormatRules();
                if (!_themeHooked)
                {
                    _themeHooked = true;
                    EventHandler onStyleChanged = (s, e) => ApplyFormatRules();
                    UserLookAndFeel.Default.StyleChanged += onStyleChanged;
                    FormClosed += (s, e) => UserLookAndFeel.Default.StyleChanged -= onStyleChanged;
                }
            }
            finally { _view.EndUpdate(); }
        }

        private GridColumn Col(string field, string caption, int width, int order, string format = null)
        {
            GridColumn c = _view.Columns[field];
            if (c == null) return null;
            c.Caption = caption; c.Width = width; c.Visible = true; c.VisibleIndex = order;
            if (format != null)
            {
                c.DisplayFormat.FormatType = FormatType.Custom;
                c.DisplayFormat.FormatString = format;
            }
            return c;
        }

        private static void Sum(GridColumn c)
        {
            if (c == null) return;
            c.Summary.Clear();
            c.Summary.Add(SummaryItemType.Sum, c.FieldName, "{0:#,##0.###}");
        }

        private static GridFormatRule Rule(string name, string expression, Color back)
        {
            var cond = new FormatConditionRuleExpression { Expression = expression };
            cond.Appearance.BackColor = back;
            cond.Appearance.Options.UseBackColor = true;
            return new GridFormatRule { Name = name, ApplyToRow = true, Rule = cond };
        }

        /// <summary>Luật tô màu cho MỘT cột (không tô cả dòng): nền pha từ màu skin, chữ đậm.</summary>
        private static GridFormatRule ColumnRule(string name, GridColumn column, string expression, Color back, Color fore)
        {
            var cond = new FormatConditionRuleExpression { Expression = expression };
            cond.Appearance.BackColor = back;
            cond.Appearance.Options.UseBackColor = true;
            cond.Appearance.ForeColor = fore;
            cond.Appearance.Options.UseForeColor = true;
            cond.Appearance.FontStyleDelta = FontStyle.Bold;
            cond.Appearance.Options.UseFont = true;
            return new GridFormatRule { Name = name, Column = column, ApplyToRow = false, Rule = cond, StopIfTrue = true };
        }

        /// <summary>Màu nhấn lấy từ skin DevExpress đang chọn (Critical / Warning / Information); skin không có thì dùng màu dự phòng.</summary>
        private static Color SkinAccent(string skinColorName, Color fallback)
        {
            try
            {
                Color c = DevExpress.Skins.CommonSkins.GetSkin(UserLookAndFeel.Default).Colors[skinColorName];
                if (!c.IsEmpty && c.A > 0) return c;
            }
            catch (Exception) { }
            return fallback;
        }

        /// <summary>
        /// Tô màu grid theo trạng thái nhận. Mọi màu đều pha từ nền / chữ / màu nhấn của SKIN hiện tại (ShellTheme.Blend) nên đúng cả skin sáng lẫn tối;
        /// gọi lại mỗi khi UserLookAndFeel.Default.StyleChanged.
        ///   - Cả dòng: đủ = xanh lá nhạt, một phần = vàng nhạt.
        ///   - Cột "SL thực tế" + "% đã nhận": nền xanh dương (Information) khi đã nhận &gt; 0 — khác màu dòng.
        ///   - Cột "Chênh lệch": chữ + nền đỏ (Critical) khi còn lệch.
        /// Luật theo cột đứng trước luật theo dòng nên thắng màu dòng ở đúng ô đó.
        /// </summary>
        private void ApplyFormatRules()
        {
            if (_view == null) return;
            Color surface = ShellTheme.Surface();
            Color ok = Color.FromArgb(46, 160, 67);
            Color warn = SkinAccent("Warning", Color.FromArgb(240, 165, 0));
            Color danger = SkinAccent("Critical", Color.FromArgb(215, 45, 60));
            Color info = SkinAccent("Information", Color.FromArgb(0, 120, 212));
            Color text = ShellTheme.Foreground();

            _view.BeginUpdate();
            try
            {
                _view.FormatRules.Clear();
                GridColumn received = _view.Columns["ReceivedQty"];
                GridColumn pct = _view.Columns["PctReceived"];
                GridColumn diff = _view.Columns["DiffQty"];
                Color infoBack = ShellTheme.Blend(surface, info, 0.30);
                Color infoFore = ShellTheme.Blend(info, text, 0.35);
                Color dangerBack = ShellTheme.Blend(surface, danger, 0.18);
                Color dangerFore = ShellTheme.Blend(danger, text, 0.10);
                if (diff != null)
                    _view.FormatRules.Add(ColumnRule("diff", diff, "[DiffQty] <> 0", dangerBack, dangerFore));
                if (received != null)
                    _view.FormatRules.Add(ColumnRule("received", received, "[ReceivedQty] > 0", infoBack, infoFore));
                if (pct != null)
                    _view.FormatRules.Add(ColumnRule("pct", pct, "[ReceivedQty] > 0", infoBack, infoFore));
                _view.FormatRules.Add(Rule("done", "[IssuedQty] > 0 And [ReceivedQty] >= [IssuedQty]", ShellTheme.Blend(surface, ok, 0.18)));
                _view.FormatRules.Add(Rule("partial", "[ReceivedQty] > 0 And [ReceivedQty] < [IssuedQty]", ShellTheme.Blend(surface, warn, 0.22)));
            }
            finally { _view.EndUpdate(); }
        }

        private void UpdateSummary(DataTable lots)
        {
            int total = lots.Rows.Count, done = 0, partial = 0;
            decimal issuedSum = 0m, receivedSum = 0m;
            foreach (DataRow r in lots.Rows)
            {
                decimal issued = Convert.ToDecimal(r["IssuedQty"]), received = Convert.ToDecimal(r["ReceivedQty"]);
                issuedSum += issued; receivedSum += received;
                if (received >= issued) done++; else if (received > 0) partial++;
            }
            _summary.Text = string.Format("Tổng {0} tem — đã nhận đủ {1}, nhận một phần {2}, chưa nhận {3}",
                total, done, partial, total - done - partial);
            _progress.Position = issuedSum <= 0m ? 0 : (int)Math.Min(100m, Math.Floor(receivedSum * 100m / issuedSum));
        }

        // ───────────────────────────── Phím tắt ─────────────────────────────

        private void FormKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode == Keys.F2) { e.Handled = true; _txtQr.Focus(); _txtQr.SelectAll(); }
            else if (e.KeyCode == Keys.F5) { e.Handled = true; Reload(); }
        }

        // ───────────────────────────── Quét QR ─────────────────────────────

        private void TxtQrKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode != Keys.Enter) return;
            e.Handled = true;
            e.SuppressKeyPress = true;
            ProcessScan();
        }

        private void ProcessScan()
        {
            if (_busy || !_canReceive) return;
            string payload = Convert.ToString(_txtQr.EditValue ?? string.Empty).Trim();
            if (payload.Length == 0) return;
            string canonicalPayload;
            string matchError;
            DataRow lot = FindLot(payload, out canonicalPayload, out matchError);
            if (lot == null)
            {
                Reject(matchError);
                return;
            }
            payload = canonicalPayload;
            if (!string.IsNullOrWhiteSpace(_pendingPayload)
                && !string.Equals(_pendingPayload, payload, StringComparison.Ordinal))
            {
                Reject("Đang có batch nhận hàng chưa hoàn tất cho QR trước. Hãy quét lại đúng QR tem nguồn của PO " + _purchaseOrderNo + " để tiếp tục trước khi chuyển HU khác.");
                return;
            }
            SuggestPackQty(lot);

            long lineId = Convert.ToInt64(lot["PurchaseOrderLineId"]);
            DataRow[] lineSchedules = _deliverySchedules == null
                || !_deliverySchedules.Columns.Contains("PurchaseOrderLineId")
                || !_deliverySchedules.Columns.Contains("Status")
                ? new DataRow[0]
                : _deliverySchedules.Select("PurchaseOrderLineId=" + lineId.ToString(System.Globalization.CultureInfo.InvariantCulture) + " AND Status='PLANNED'");
            long? selectedScheduleId = null;
            if (lineSchedules.Length > 0)
            {
                if (_deliverySchedule.EditValue == null || _deliverySchedule.EditValue == DBNull.Value)
                {
                    if (lineSchedules.Length == 1)
                    {
                        selectedScheduleId = Convert.ToInt64(lineSchedules[0]["DeliveryScheduleId"]);
                        _deliverySchedule.EditValue = selectedScheduleId.Value;
                    }
                    else
                    {
                        Reject("Chọn đúng đợt giao trước khi quét QR HU; dòng PO này có nhiều đợt giao.");
                        _deliverySchedule.Focus();
                        return;
                    }
                }
                else
                {
                    selectedScheduleId = Convert.ToInt64(_deliverySchedule.EditValue);
                    if (!lineSchedules.Any(x => Convert.ToInt64(x["DeliveryScheduleId"]) == selectedScheduleId.Value))
                    {
                        Reject("Đợt giao đang chọn không thuộc mã hàng của QR HU này. Hãy chọn đúng đợt giao.");
                        _deliverySchedule.Focus();
                        return;
                    }
                }
            }
            else if (_deliverySchedule.EditValue != null && _deliverySchedule.EditValue != DBNull.Value)
            {
                Reject("Đợt giao đang chọn không thuộc dòng PO của QR HU này. Hãy xóa lựa chọn lịch giao.");
                _deliverySchedule.EditValue = null;
                return;
            }

            decimal remaining = Convert.ToDecimal(lot["IssuedQty"]) - Convert.ToDecimal(lot["ReceivedQty"]);
            bool resumeBatch = !string.IsNullOrWhiteSpace(_pendingPayload)
                && string.Equals(_pendingPayload, payload, StringComparison.OrdinalIgnoreCase);
            if (remaining <= 0 && !resumeBatch)
            {
                Reject("Tem " + lot["LotNo"] + " #" + lot["TemNo"] + " đã nhận đủ.");
                return;
            }
            if (_slot.EditValue == null || _slot.EditValue == DBNull.Value)
            {
                Reject("Chưa chọn Slot nhập kho PART.");
                _slot.Focus();
                return;
            }
            if (!SelectedSlotReady()) return;

            if (!string.IsNullOrWhiteSpace(_pendingPayload) && !resumeBatch)
            {
                Reject("Đang có batch nhận hàng chưa hoàn tất cho QR trước. Hãy quét lại đúng QR đó để tiếp tục trước khi chuyển LOT khác.");
                return;
            }

            decimal requestedTotal = _qty.Value > 0 ? _qty.Value : remaining;
            decimal packQty = lot.Table.Columns.Contains("PackQty") && lot["PackQty"] != DBNull.Value
                ? Convert.ToDecimal(lot["PackQty"]) : 0m;
            if (packQty <= 0m) packQty = remaining;

            if (!resumeBatch)
            {
                if (requestedTotal <= 0m || requestedTotal > remaining)
                {
                    Reject(string.Format("SL nhận {0:N3} vượt phần còn lại của HU ({1:N3}).", requestedTotal, remaining));
                    return;
                }
                if (requestedTotal > packQty)
                {
                    Reject(string.Format("QR này đại diện một HU, quy cách tối đa {0:N3}. Không gộp số lượng nhiều thùng vào một QR; hãy quét từng tem HU.", packQty));
                    return;
                }

                _pendingPayload = payload;
                _pendingKey = Guid.NewGuid().ToString("N");
                _pendingReceiptNo = "KK-" + _purchaseOrderNo + "-" + DateTime.Now.ToString("yyMMddHHmm")
                    + "-" + Guid.NewGuid().ToString("N").Substring(0, 5).ToUpperInvariant();
                _pendingDeliveryScheduleId = selectedScheduleId;
                _pendingBatchTotalQty = requestedTotal;
                _pendingQtyRemaining = requestedTotal;
                _pendingPackQty = packQty;
            }
            else
            {
                if (_pendingDeliveryScheduleId != selectedScheduleId)
                {
                    Reject("Batch đang tiếp tục phải dùng đúng đợt giao đã chọn ở lần quét đầu.");
                    return;
                }
                if (_pendingPackQty > 0m) packQty = _pendingPackQty;
            }

            decimal batchTotalForMessage = _pendingBatchTotalQty;
            _busy = true;
            _txtQr.Enabled = false;
            _qty.Enabled = false;
            Cursor = Cursors.WaitCursor;
            int boxesProcessed = 0;
            decimal receivedThisAttempt = 0m;
            long lastReceiptId = 0;
            long lastTransactionId = 0;
            string labelMessage = string.Empty;
            bool labelCompleted = true;
            bool labelMissing = false;
            try
            {
                string receiptNo = _pendingReceiptNo;
                string lotNo = Convert.ToString(lot["LotNo"]) + " #" + Convert.ToString(lot["TemNo"]);

                // One supplier QR is one physical carton. A single receipt request may
                // create one internal HU for a partial receipt, but must never loop and
                // create multiple HUs from the same supplier QR.
                ComponentReceiptResult result = _receiving.Receive(new ComponentReceiptRequest
                {
                    SiteCode = _siteCode,
                    ReceiptNo = receiptNo,
                    QrPayload = payload,
                    Quantity = _pendingBatchTotalQty,
                    TargetSlotId = Convert.ToInt32(_slot.EditValue),
                    DeliveryScheduleId = _pendingDeliveryScheduleId,
                    IdempotencyKey = _pendingKey
                });

                if (result.ReceivedQty != _pendingBatchTotalQty)
                    throw new InvalidOperationException(string.Format(
                        "Receipt trả về {0:N3}, khác số lượng yêu cầu {1:N3}. Đã giữ khóa chống trùng; không tự tạo HU thứ hai từ cùng QR.",
                        result.ReceivedQty, _pendingBatchTotalQty));

                boxesProcessed = 1;
                receivedThisAttempt = result.ReceivedQty;
                lastReceiptId = result.ComponentReceiptId;
                lastTransactionId = result.InventoryTransactionId;
                _lastReceivedHuQr = result.ReceivedHandlingUnitQr;
                _reprintLastHu.Enabled = !string.IsNullOrWhiteSpace(_lastReceivedHuQr);

                if (result.ReceivedLabelPrintId.HasValue)
                {
                    try
                    {
                        labelCompleted = PrintPendingReceiptLabel(result, lotNo);
                        if (!labelCompleted)
                            labelMessage = " Tem HU " + result.ReceivedHandlingUnitQr
                                + " chưa in xong; quét lại đúng QR tem nguồn để tiếp tục đối soát/in lại.";
                    }
                    catch (Exception printEx)
                    {
                        labelCompleted = false;
                        labelMessage = " Đã nhận đúng một thùng HU " + result.ReceivedHandlingUnitQr
                            + " nhưng tem chưa in xong: " + printEx.Message
                            + ". Quét lại đúng QR tem nguồn để tiếp tục đối soát/in lại.";
                    }
                }
                else
                {
                    labelMissing = true;
                    labelMessage = " HU " + result.ReceivedHandlingUnitQr
                        + " chưa có yêu cầu tem gốc; cần đối soát và in lại HU này.";
                }

                // Nhận một phần: tem vừa quét đã hủy (migration 338), không thể quét lại nên luôn đóng batch.
                bool partialReceipt = !string.IsNullOrWhiteSpace(result.ReceivedHandlingUnitQr)
                    && !string.Equals(result.ReceivedHandlingUnitQr, payload, StringComparison.OrdinalIgnoreCase);
                if (partialReceipt && !labelCompleted)
                    labelMessage = " Tem phần đã nhận " + result.ReceivedHandlingUnitQr + " chưa in xong; dùng nút in lại tem vừa nhận.";

                if (labelCompleted || partialReceipt)
                {
                    _pendingPayload = null;
                    _pendingKey = null;
                    _pendingReceiptNo = null;
                    _pendingDeliveryScheduleId = null;
                    _pendingBatchTotalQty = 0m;
                    _pendingQtyRemaining = 0m;
                    _pendingPackQty = 0m;
                }

                LoadLots(payload);
                SetStatus(string.Format("✔ Đã xử lý {0} QR HU / {1} thùng, nhận {2:N3}. Phiếu #{3}, giao dịch kho #{4}.{5}",
                    boxesProcessed, boxesProcessed, receivedThisAttempt, lastReceiptId, lastTransactionId, labelMessage),
                    labelCompleted && !labelMissing ? Kind.Success : Kind.Warning);
                _txtQr.EditValue = null;
                if (partialReceipt) PrintOutstandingTag(result.ComponentLotId);
            }
            catch (Exception ex)
            {
                SystemSounds.Hand.Play();
                // 62910 = trigger PoOpenGuard từ chối, cả transaction đã rollback: không có chứng từ nào để phát lại.
                // Đóng batch để quét được tem khác. Lỗi khác (timeout, mất kết nối...) vẫn giữ khóa chống trùng.
                var sqlError = ex as System.Data.SqlClient.SqlException;
                if (boxesProcessed == 0 && sqlError != null && sqlError.Number == 62910)
                {
                    _pendingPayload = null;
                    _pendingKey = null;
                    _pendingReceiptNo = null;
                    _pendingDeliveryScheduleId = null;
                    _pendingBatchTotalQty = 0m;
                    _pendingQtyRemaining = 0m;
                    _pendingPackQty = 0m;
                }
                try { LoadLots(payload); } catch { }
                string partial = boxesProcessed > 0
                    ? string.Format("Lượt này đã xử lý {0} thùng, nhận {1:N3}. ", boxesProcessed, receivedThisAttempt)
                    : string.Empty;
                SetStatus("✘ " + partial + ex.Message
                    + (_pendingQtyRemaining > 0m ? " Quét lại cùng QR để tiếp tục batch." : string.Empty), Kind.Error);
                XtraMessageBox.Show(this, partial + ex.Message, "Không thể nhận linh kiện",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally
            {
                Cursor = Cursors.Default;
                _txtQr.Enabled = true;
                _qty.Enabled = string.IsNullOrWhiteSpace(_pendingPayload);
                _busy = false;
                _txtQr.Focus();
                _txtQr.SelectAll();
            }
        }

        private void PrintOutstandingTag(long componentLotId)
        {
            const string reminder = "Tem cũ đã hủy. Phần còn thiếu có tem MỚI: in và gửi nhà cung cấp để dán khi giao bù.";
            try
            {
                XtraMessageBox.Show(this, reminder, "Tem cho phần còn thiếu", MessageBoxButtons.OK, MessageBoxIcon.Information);
                string message = ComponentPoLabelFlow.PrintSupplierSet(this, _purchaseOrderId, _purchaseOrderNo, componentLotId);
                if (!string.IsNullOrWhiteSpace(message)) SetStatus(message, Kind.Info);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message + "\r\nIn lại từ hồ sơ PO, tab Tem đã phát hành.", "Chưa in được tem phần còn thiếu",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private bool PrintPendingReceiptLabel(ComponentReceiptResult result, string lotNo)
        {
            if (!result.ReceivedLabelPrintId.HasValue) return true;
            DataTable labels = _labelRepository.GetHandlingUnitLabels(_siteCode, result.ReceivedHandlingUnitQr);
            if (labels == null || labels.Rows.Count != 1)
                throw new InvalidOperationException("Không lấy được đúng một bộ dữ liệu tem cho HU nhận " + result.ReceivedHandlingUnitQr + ".");
            DataTable history = HandlingUnitLabelService.LabelPrintHistory(result.ReceivedHandlingUnitQr);
            DataRow original = history.Rows.Cast<DataRow>().FirstOrDefault(row =>
                Convert.ToInt64(row["LabelPrintId"]) == result.ReceivedLabelPrintId.Value);
            string status = original == null ? string.Empty : Convert.ToString(original["PrintStatus"]);
            if (string.Equals(status, "PRINTED", StringComparison.OrdinalIgnoreCase))
                return true;
            if (string.Equals(status, "REQUESTED", StringComparison.OrdinalIgnoreCase))
                return ComponentTemLabelPrinter.PrintPendingCartons(this, labels,
                    new System.Collections.Generic.List<long> { result.ReceivedLabelPrintId.Value },
                    "Tem HU nhận linh kiện — " + lotNo);
            return ComponentTemLabelPrinter.PrintCartons(this, labels,
                "In lại tem HU nhận linh kiện — " + lotNo);
        }

        private void ReprintLastReceivedHu()
        {
            if (!_canReceive || string.IsNullOrWhiteSpace(_lastReceivedHuQr))
                return;
            try
            {
                DataTable labels = _labelRepository.GetHandlingUnitLabels(_siteCode, _lastReceivedHuQr);
                if (labels == null || labels.Rows.Count != 1)
                    throw new InvalidOperationException("Không lấy được dữ liệu tem HU " + _lastReceivedHuQr + ".");
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(_lastReceivedHuQr);
                DataRow latest = history.Rows.Count > 0 ? history.Rows[0] : null;
                string status = latest == null ? string.Empty : Convert.ToString(latest["PrintStatus"]);
                bool printed;
                if (string.Equals(status, "REQUESTED", StringComparison.OrdinalIgnoreCase))
                {
                    long printId = Convert.ToInt64(latest["LabelPrintId"]);
                    printed = ComponentTemLabelPrinter.PrintPendingCartons(this, labels,
                        new System.Collections.Generic.List<long> { printId }, "In tem HU " + _lastReceivedHuQr);
                }
                else
                {
                    printed = ComponentTemLabelPrinter.PrintCartons(this, labels,
                        "In lại tem HU " + _lastReceivedHuQr);
                }
                SetStatus(printed ? "✔ Đã in tem HU " + _lastReceivedHuQr + "."
                                  : "Tem HU " + _lastReceivedHuQr + " chưa in thành công; có thể thử lại.",
                    printed ? Kind.Success : Kind.Warning);
            }
            catch (Exception ex)
            {
                SetStatus("Không hoàn tất in lại tem HU: " + ex.Message, Kind.Error);
                XtraMessageBox.Show(this, ex.Message, "In lại tem HU", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private DataRow FindLot(string payload, out string canonicalPayload, out string error)
        {
            canonicalPayload = null;
            error = "QR không thuộc yêu cầu " + _purchaseOrderNo + ".";
            if (_lots == null) { error = "Danh sách LOT của PO " + _purchaseOrderNo + " chưa được tải."; return null; }

            // Exact match remains the primary/backward-compatible route for already-issued PO labels.
            foreach (DataRow row in _lots.Rows)
            {
                string storedQr = Convert.ToString(row["QrPayload"]);
                if (string.Equals(storedQr, payload, StringComparison.OrdinalIgnoreCase))
                {
                    canonicalPayload = storedQr;
                    return row;
                }
            }

            FvnLabelSnapshot snapshot;
            string decodeError;
            if (!FvnLabelCodec.TryDecode(payload, out snapshot, out decodeError))
            {
                if (payload.StartsWith(FvnLabelCodec.CompactComponentPrefix, StringComparison.Ordinal))
                {
                    string[] fields = payload.Split('|');
                    if (fields.Length == 7 && fields[1].Length != 26 && fields[1].Length != 36)
                    {
                        error = "LabelId trong QR FVN3C có " + fields[1].Length + " ký tự; chuẩn nhận chỉ chấp nhận ULID 26 hoặc UUID 36 ký tự. " +
                            "QR có thể bị cắt hoặc tem được phát hành sai; hãy đối chiếu LabelId trên HU của PO " + _purchaseOrderNo + " và in lại tem gốc. Chi tiết: " + decodeError;
                        return null;
                    }
                }
                error = "QR không hợp lệ theo FVN v3 (PO " + _purchaseOrderNo + "): " + decodeError;
                return null;
            }

            if (snapshot.LabelCategory != FvnLabelCodec.CategoryComponent || snapshot.LabelType != FvnLabelCodec.TypeCarton ||
                snapshot.Contents == null || snapshot.Contents.Count != 1)
            {
                error = "QR không phải tem COMPONENT/CARTON một LOT dùng cho nhận PO " + _purchaseOrderNo + ".";
                return null;
            }
            if (!string.Equals(snapshot.Site, _siteCode, StringComparison.OrdinalIgnoreCase))
            {
                error = "Site trong QR (" + snapshot.Site + ") không khớp Site của PO " + _purchaseOrderNo + " (" + _siteCode + ").";
                return null;
            }

            FvnLabelContent content = snapshot.Contents[0];
            DataRow samePartLot = null;
            foreach (DataRow row in _lots.Rows)
            {
                if (!string.Equals(Convert.ToString(row["SiteCode"]), snapshot.Site, StringComparison.OrdinalIgnoreCase) ||
                    !string.Equals(Convert.ToString(row["PartNo"]), snapshot.PartNo, StringComparison.OrdinalIgnoreCase) ||
                    !string.Equals(Convert.ToString(row["LotNo"]), content.LotNo, StringComparison.OrdinalIgnoreCase))
                    continue;

                samePartLot = row;
                string componentLabelId = Convert.ToString(row["LabelId"]);
                string huLabelId = Convert.ToString(row["HandlingUnitLabelId"]);
                if (row["HandlingUnitId"] == DBNull.Value || componentLabelId.Length == 0 || huLabelId.Length == 0)
                    continue;
                if (!string.Equals(snapshot.LabelId, componentLabelId, StringComparison.Ordinal) ||
                    !string.Equals(snapshot.LabelId, huLabelId, StringComparison.Ordinal))
                    continue;
                if (content.Quantity != Convert.ToDecimal(row["IssuedQty"])) continue;
                string unit = Convert.ToString(row["UnitCode"]);
                if (!string.IsNullOrWhiteSpace(unit) && !string.Equals(content.Uom, unit, StringComparison.OrdinalIgnoreCase)) continue;
                string storedQr = Convert.ToString(row["QrPayload"]);
                string huQr = Convert.ToString(row["HandlingUnitQrPayload"]);
                if (storedQr.Length == 0 || !string.Equals(storedQr, huQr, StringComparison.Ordinal))
                {
                    error = "Dữ liệu QR giữa ComponentLot và HU của PO " + _purchaseOrderNo + " không khớp; cần đối soát LabelId/HU trước khi nhận.";
                    return null;
                }

                // The compact payload was semantically verified against this PO line, LOT, quantity,
                // and both persisted LabelIds. Pass the canonical DB payload to the receipt SP.
                canonicalPayload = storedQr;
                return row;
            }

            if (samePartLot != null)
            {
                error = "QR có đúng PO/Part/LOT " + snapshot.PartNo + " / " + content.LotNo +
                    " nhưng LabelId không khớp HU/tem của PO. LabelId quét=" + snapshot.LabelId +
                    ", ComponentLot=" + Convert.ToString(samePartLot["LabelId"]) +
                    ", HU=" + Convert.ToString(samePartLot["HandlingUnitLabelId"]) + ". Không nhận nhầm tem khác.";
                return null;
            }

            error = "QR hợp lệ nhưng không tìm thấy dòng thuộc PO " + _purchaseOrderNo + " khớp Site=" + snapshot.Site +
                ", PartNo=" + snapshot.PartNo + ", LotNo=" + content.LotNo + ".";
            return null;
        }

        private void SuggestPackQty(DataRow lot = null)
        {
            if (lot == null) lot = _view.GetFocusedDataRow();
            if (lot == null || lot.RowState == DataRowState.Deleted) return;

            decimal issued = lot["IssuedQty"] == DBNull.Value ? 0m : Convert.ToDecimal(lot["IssuedQty"]);
            decimal received = lot["ReceivedQty"] == DBNull.Value ? 0m : Convert.ToDecimal(lot["ReceivedQty"]);
            decimal remaining = Math.Max(0m, issued - received);
            decimal packQty = lot.Table.Columns.Contains("PackQty") && lot["PackQty"] != DBNull.Value
                ? Convert.ToDecimal(lot["PackQty"]) : 0m;

            if (remaining <= 0m)
            {
                _qty.Value = 0m;
                return;
            }

            if (packQty > 0m)
            {
                _qty.Value = Math.Min(packQty, remaining);
                _qty.ToolTip = string.Format("Theo quy cách: {0:N3} / thùng. Thùng cuối tự lấy phần còn lại {1:N3}; có thể sửa số lượng.",
                    packQty, remaining);
            }
            else
            {
                _qty.Value = 0m;
                _qty.ToolTip = "Chưa có quy cách đóng gói. Nhập số lượng từng thùng; 0 = nhận hết phần còn lại.";
            }
        }

        private void Reject(string message)
        {
            SystemSounds.Beep.Play();
            SetStatus("✘ " + message, Kind.Error);
            _txtQr.Focus();
            _txtQr.SelectAll();
        }

        private void SetStatus(string text, Kind kind)
        {
            Color back, fore;
            switch (kind)
            {
                case Kind.Success: back = Color.FromArgb(214, 241, 220); fore = Color.FromArgb(18, 94, 38); break;
                case Kind.Error:   back = Color.FromArgb(251, 221, 221); fore = Color.FromArgb(150, 20, 20); break;
                case Kind.Warning: back = Color.FromArgb(255, 241, 204); fore = Color.FromArgb(120, 76, 0); break;
                default:           back = Color.FromArgb(230, 238, 249); fore = Color.FromArgb(30, 60, 110); break;
            }
            _bannerPanel.Appearance.BackColor = back;
            _bannerPanel.Appearance.Options.UseBackColor = true;
            _banner.Appearance.ForeColor = fore;
            _banner.Appearance.Options.UseForeColor = true;
            _banner.Text = text;
        }
    }
}
