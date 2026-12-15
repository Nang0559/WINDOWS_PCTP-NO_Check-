using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.KhoCore.Models;
using PCTP.Modules.KhoVatLy.Application.Interfaces;
using PCTP.Modules.XuLyHangLoi.Models;
using PCTP.Modules.XuLyHangLoi.Repository;
using PCTP.Modules.XuLyHangLoi.Services;
using PCTP.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using PCTP.Shared.Lookup;

using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoVatLy
{
    /// <summary>
    /// Chọn nhanh 1 hoặc nhiều Slot/LOT đang chứa hàng để THÊM DÒNG vào form tạo phiếu
    /// (FormTaoPhieuTraNoiBo). Form này KHÔNG tự tạo phiếu / phiếu xử lý nữa — chỉ là bước
    /// tắt thay cho việc chọn từng dòng trong lookup; mọi nhập liệu header (Phòng ban,
    /// BP phát hiện lỗi, Lý do, Số phiếu...), kiểm tra hợp lệ và lưu đều do form tạo phiếu làm,
    /// nên phiếu tạo từ Slot luôn cùng định dạng với phiếu tạo thủ công.
    ///
    /// Kết quả: <see cref="KetQua"/> (SlotLotId + Số lượng + Lý do NG) khi DialogResult = OK.
    ///
    /// Hai cách mở:
    ///  - THEO TIÊU CHÍ (<see cref="StockLookupCriteria"/> từ form mẹ, không rỗng): form con KHÔNG có ô tra cứu
    ///    riêng, nhận thẳng mã / LOT / QR và khoảng ngày (kèm kiểu ngày) mà người dùng đã nhập ở form mẹ.
    ///  - Không có tiêu chí: giữ ô tra cứu riêng (có thêm lọc ngày nếu truyền repo).
    ///
    /// Chế độ TRA CỨU (<see cref="TraCuuTheoLot"/>): dùng cho phiếu KHÁCH TRẢ — khách báo lỗi
    /// 1 mã hàng thì luôn kèm LotNo lỗi; form liệt kê toàn bộ Slot trong nhà máy còn tồn đúng
    /// mã hàng + LOT đó để có hướng xử lý. Chỉ xem, không thêm dòng vào phiếu.
    /// </summary>
    public partial class FormChonSlotNoiBo : XtraForm
    {
        private readonly ISlotService _slotSvc;
        private readonly HashSet<int> _daCo;

        // Chế độ tra cứu theo LOT (phiếu khách trả): danh sách (Mã hàng, LotNo) cần tìm trong Slot.
        private readonly bool _chiXem;

        // Tiêu chí nhận từ form mẹ (null/rỗng → dùng ô tra cứu riêng).
        private readonly StockLookupCriteria _criteria;
        private readonly INoiBoLookupRepository _lookupRepo;
        private readonly bool _theoTieuChi;
        private string _tomTatLoc = string.Empty;
        private readonly List<KeyValuePair<string, string>> _keys;
        private string _tomTat = string.Empty;
        private GridColumn _colSlLoi;
        private GridColumn _colLyDo;

        private GridControl _grid;
        private GridView _gridView;
        private StockLookupControl _stockLookup;
        private LabelControl _lblInfo;
        private SimpleButton _btnThem;
        private SimpleButton _btnRefresh;
        private SimpleButton _btnCancel;
        private RepositoryItemSpinEdit _repoSoLuong;
        private List<SlotLotViewInfo> _loadedRows = new List<SlotLotViewInfo>();

        /// <summary>Các dòng đã chọn (hợp lệ) — chỉ có giá trị khi DialogResult = OK.</summary>
        public List<SlotNguonChon> KetQua { get; private set; } = new List<SlotNguonChon>();

        /// <param name="slotSvc">Nguồn dữ liệu Slot/LOT (cùng nguồn với lookup của form tạo phiếu).</param>
        /// <param name="slotLotIdDaCo">SlotLotId đã có trong phiếu — ẩn khỏi danh sách để không chọn trùng.</param>
        public FormChonSlotNoiBo(ISlotService slotSvc, IEnumerable<int> slotLotIdDaCo = null)
            : this(slotSvc, slotLotIdDaCo, null, null)
        {
        }

        /// <param name="criteria">Tiêu chí tra cứu từ form mẹ. Không rỗng → nhận thẳng, bỏ ô tra cứu của form con.</param>
        /// <param name="lookupRepo">Nguồn dữ liệu để lọc theo ngày xuất hàng / ngày lập phiếu xử lý (không cần cho ngày sản xuất).</param>
        public FormChonSlotNoiBo(
            ISlotService slotSvc,
            IEnumerable<int> slotLotIdDaCo,
            StockLookupCriteria criteria,
            INoiBoLookupRepository lookupRepo)
        {
            _slotSvc = slotSvc ?? throw new ArgumentNullException(nameof(slotSvc));
            _daCo = new HashSet<int>(slotLotIdDaCo ?? Enumerable.Empty<int>());
            _lookupRepo = lookupRepo;
            _criteria = criteria;
            _theoTieuChi = criteria != null && !criteria.IsEmpty;

            InitializeComponent();
            BuildUI();
            LoadData();
        }

        private FormChonSlotNoiBo(ISlotService slotSvc, List<KeyValuePair<string, string>> keys)
        {
            _slotSvc = slotSvc ?? throw new ArgumentNullException(nameof(slotSvc));
            _daCo = new HashSet<int>();
            _chiXem = true;
            _keys = keys ?? new List<KeyValuePair<string, string>>();

            InitializeComponent();
            BuildUI();
            LoadData();
        }

        /// <summary>
        /// Tra cứu (chỉ xem): liệt kê mọi Slot còn tồn khớp (Mã hàng, LotNo) — dùng cho phiếu khách trả.
        /// </summary>
        public static FormChonSlotNoiBo TraCuuTheoLot(ISlotService slotSvc,
            IEnumerable<KeyValuePair<string, string>> keys)
        {
            var list = (keys ?? Enumerable.Empty<KeyValuePair<string, string>>())
                .Where(k => !string.IsNullOrWhiteSpace(k.Value))
                .GroupBy(k => ((k.Key ?? "").Trim() + "|" + k.Value.Trim()).ToUpperInvariant())
                .Select(g => new KeyValuePair<string, string>((g.First().Key ?? "").Trim(), g.First().Value.Trim()))
                .ToList();

            return new FormChonSlotNoiBo(slotSvc, list);
        }

        // ════════════════════════════════════════════════════════════════
        // UI
        // ════════════════════════════════════════════════════════════════
        private void BuildUI()
        {
            Text = _chiXem
                ? "Tra cứu tồn theo LOT trong Slot (phiếu khách trả)"
                : "Chọn nhanh từ Slot — thêm dòng vào phiếu";
            Size = new Size(1050, 600);
            StartPosition = FormStartPosition.CenterParent;

            var main = new TableLayoutPanel { Dock = DockStyle.Fill, RowCount = 4, ColumnCount = 1, Padding = new Padding(10) };
            // Theo tiêu chí: chỉ 1 dòng tóm tắt; ô tra cứu riêng (có lọc ngày nếu có repo) cao hơn.
            bool lookupRiengCoNgay = !_theoTieuChi && !_chiXem && _lookupRepo != null;
            main.RowStyles.Add(new RowStyle(SizeType.Absolute,
                _theoTieuChi ? 48 : (lookupRiengCoNgay ? 142 : 86)));   // shared stock search
            main.RowStyles.Add(new RowStyle(SizeType.Percent, 100));   // grid
            main.RowStyles.Add(new RowStyle(SizeType.Absolute, 28));   // info
            main.RowStyles.Add(new RowStyle(SizeType.Absolute, 50));   // buttons

            // ── Row 0: Search ──────────────────────────────────────────
            var searchPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2 };
            searchPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            searchPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 110));

            if (_theoTieuChi)
            {
                // Nhận thẳng tiêu chí từ form mẹ: không có ô chọn tra cứu ở đây.
                var lblTieuChi = new LabelControl
                {
                    Dock = DockStyle.Fill,
                    AutoSizeMode = LabelAutoSizeMode.None,
                    Text = "Tiêu chí từ form tạo phiếu:  " + _criteria.Describe(),
                    Appearance = { Font = new Font("Tahoma", 9.5F, FontStyle.Bold), ForeColor = Color.SteelBlue }
                };
                lblTieuChi.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
                searchPanel.Controls.Add(lblTieuChi, 0, 0);
            }
            else
            {
                _stockLookup = new StockLookupControl { Dock = DockStyle.Fill };
                _stockLookup.SetLotQrPlaceholder("Nhập LOT / QR / Kho / Rack / TemCode...");
                if (lookupRiengCoNgay)
                    _stockLookup.ShowDateRange = true;
                _stockLookup.SearchRequested += (s, e) => HandleStockSearch();
                _stockLookup.SelectionCleared += (s, e) => ApplyCriteria(null);
                searchPanel.Controls.Add(_stockLookup, 0, 0);
            }

            _btnRefresh = new SimpleButton { Text = "🔄 Làm mới", Dock = DockStyle.Fill };
            _btnRefresh.Click += (s, e) => { if (_stockLookup != null) _stockLookup.ClearInput(); LoadData(); };
            searchPanel.Controls.Add(_btnRefresh, 1, 0);

            main.Controls.Add(searchPanel, 0, 0);

            // ── Row 1: Grid Slot/Lot (tick chọn nhiều dòng, sửa SL + Lý do NG ngay trên lưới) ──
            _grid = new GridControl { Dock = DockStyle.Fill };
            _gridView = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.MainView = _gridView;
            _grid.ViewCollection.Add(_gridView);

            _gridView.OptionsBehavior.Editable = !_chiXem;
            _gridView.OptionsView.ShowGroupPanel = false;
            if (!_chiXem)
            {
                _gridView.OptionsSelection.MultiSelect = true;
                _gridView.OptionsSelection.MultiSelectMode = GridMultiSelectMode.CheckBoxRowSelect;
                _gridView.OptionsSelection.CheckBoxSelectorColumnWidth = 30;
            }
            _gridView.SelectionChanged += (s, e) => CapNhatThongTin();
            _gridView.ShownEditor += GridView_ShownEditor;
            _gridView.CellValueChanged += GridView_CellValueChanged;
            _gridView.DoubleClick += GridView_DoubleClick;

            _repoSoLuong = new RepositoryItemSpinEdit { IsFloatValue = false, MinValue = 1, MaxValue = int.MaxValue };
            _grid.RepositoryItems.Add(_repoSoLuong);

            GridColumn Cot(string field, string caption, int width, int index, bool edit = false)
            {
                var c = new GridColumn { FieldName = field, Caption = caption, Width = width, VisibleIndex = index };
                c.OptionsColumn.AllowEdit = edit;
                _gridView.Columns.Add(c);
                return c;
            }

            Cot("WarehouseName", "Kho", 110, 0);
            Cot("RackName", "Rack", 100, 1);
            Cot("SlotNumber", "Slot", 55, 2);
            Cot("ItemCode", "Mã hàng", 130, 3);
            Cot("LotNo", "LotNo", 200, 4);
            var colQty = Cot("Quantity", "SL tồn", 75, 5);
            colQty.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
            colQty.DisplayFormat.FormatString = "n0";
            Cot("TemCode", "TemCode", 130, 6);

            var colSl = Cot("SoLuongLoi", "SL lỗi", 80, 7, edit: true);
            colSl.ColumnEdit = _repoSoLuong;
            var colLy = Cot("LyDoNg", "Lý do NG", 200, 8, edit: true);
            _colSlLoi = colSl;
            _colLyDo = colLy;
            if (_chiXem) { colSl.Visible = false; colLy.Visible = false; }

            main.Controls.Add(_grid, 0, 1);

            // ── Row 2: Info ────────────────────────────────────────────
            _lblInfo = new LabelControl
            {
                Dock = DockStyle.Fill,
                AutoSizeMode = LabelAutoSizeMode.None,
                Text = "Tick các dòng Slot/LOT cần đưa vào phiếu (sửa SL lỗi / Lý do NG ngay trên lưới).",
                Appearance = { Font = new Font("Tahoma", 9, FontStyle.Bold), ForeColor = Color.DarkSlateGray }
            };
            main.Controls.Add(_lblInfo, 0, 2);

            // ── Row 3: Buttons ─────────────────────────────────────────
            var btnPanel = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(5) };

            _btnCancel = new SimpleButton { Text = _chiXem ? "Đóng" : "Hủy", Width = 100, Height = 36 };
            _btnCancel.Click += (s, e) => { DialogResult = DialogResult.Cancel; Close(); };

            _btnThem = new SimpleButton
            {
                Text = "➕ Thêm vào phiếu",
                Width = 200,
                Height = 36,
                Enabled = false
            };
            _btnThem.Appearance.BackColor = Color.SeaGreen;
            _btnThem.Appearance.ForeColor = Color.White;
            _btnThem.Appearance.Font = new Font("Tahoma", 9.5F, FontStyle.Bold);
            _btnThem.Click += BtnThem_Click;

            btnPanel.Controls.Add(_btnCancel);
            if (!_chiXem) btnPanel.Controls.Add(_btnThem);
            main.Controls.Add(btnPanel, 0, 3);

            Controls.Add(main);
        }

        // ════════════════════════════════════════════════════════════════
        // Load / Filter
        // ════════════════════════════════════════════════════════════════
        private void LoadData()
        {
            // Cùng tiêu chí với lookup của FormTaoPhieuTraNoiBo: chỉ Slot/LOT còn tồn (> 0),
            // và bỏ những SlotLot đã có trong phiếu.
            _loadedRows = (_slotSvc.GetAllActiveSlotLots() ?? new List<SlotLotViewInfo>())
                .Where(x => x.Quantity > 0 && !_daCo.Contains(x.SlotLotId))
                .ToList();

            BindItemSuggestions(_chiXem ? LocTheoLot(_loadedRows) : _loadedRows);
            ApplyCriteria(_theoTieuChi ? _criteria : null);
        }

        // Tra cứu: giữ Slot/LOT khớp (Mã hàng + LotNo) với từng dòng phiếu; báo LOT không còn tồn.
        private List<SlotLotViewInfo> LocTheoLot(List<SlotLotViewInfo> all)
        {
            var kq = new List<SlotLotViewInfo>();
            var khongCon = new List<string>();

            foreach (var k in _keys)
            {
                var hit = all.Where(x =>
                        (string.IsNullOrWhiteSpace(k.Key)
                            || string.Equals(x.ItemCode?.Trim(), k.Key, StringComparison.OrdinalIgnoreCase))
                        && QrItemParser.LotKhop(x.LotNo, k.Value))
                    .ToList();

                if (hit.Count == 0) khongCon.Add($"{k.Key} / {k.Value}");
                kq.AddRange(hit);
            }

            kq = kq.GroupBy(x => x.SlotLotId).Select(g => g.First())
                   .OrderBy(x => x.ItemCode).ThenBy(x => x.LotNo)
                   .ThenBy(x => x.WarehouseName).ThenBy(x => x.RackName).ThenBy(x => x.SlotNumber)
                   .ToList();

            int slots = kq.Select(x => x.SlotId).Distinct().Count();
            _tomTat = kq.Count == 0
                ? "Không còn tồn trong Slot nào."
                : $"Còn {kq.Sum(x => x.Quantity):n0} tại {slots} slot ({kq.Count} dòng).";
            if (khongCon.Count > 0)
                _tomTat += "  Hết hàng: " + string.Join("; ", khongCon);

            return kq;
        }

        private void BindItemSuggestions(IEnumerable<SlotLotViewInfo> rows)
        {
            if (_stockLookup == null) return; // theo tiêu chí: không có ô tra cứu riêng

            var items = new DataTable();
            items.Columns.Add("ItemCode", typeof(string));

            foreach (string code in (rows ?? Enumerable.Empty<SlotLotViewInfo>())
                .Select(x => (x.ItemCode ?? string.Empty).Trim())
                .Where(x => x.Length > 0)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
            {
                items.Rows.Add(code);
            }

            _stockLookup.SetItemSuggestions(items, "ItemCode", null);
        }

        // Ô tra cứu riêng (không theo tiêu chí): chụp tiêu chí rồi áp dụng chung một đường.
        private void HandleStockSearch()
        {
            var c = _stockLookup.GetCriteria();

            if (c.IsItemSearch && c.HasText && string.IsNullOrWhiteSpace(c.ItemCode))
            {
                string hit = _loadedRows
                    .Select(x => (x.ItemCode ?? string.Empty).Trim())
                    .FirstOrDefault(x => string.Equals(x, c.Text, StringComparison.OrdinalIgnoreCase));

                if (string.IsNullOrWhiteSpace(hit))
                {
                    XtraMessageBox.Show(this, "Hãy chọn mã hàng trong popup đề xuất.", Text,
                        MessageBoxButtons.OK, MessageBoxIcon.Information);
                    _stockLookup.FocusInput();
                    return;
                }

                c.ItemCode = hit;
            }

            ApplyCriteria(c);
        }

        /// <summary>
        /// Điểm áp dụng DUY NHẤT cho mọi kiểu tra cứu (ô riêng hoặc tiêu chí từ form mẹ):
        /// phạm vi (tra cứu theo LOT của phiếu khách trả, nếu có) → mã/LOT/QR → khoảng ngày.
        /// criteria = null → hiện toàn bộ phạm vi.
        /// </summary>
        private void ApplyCriteria(StockLookupCriteria criteria)
        {
            var scope = _chiXem ? LocTheoLot(_loadedRows) : _loadedRows;
            var filtered = LocTheoTieuChi(scope, criteria, out _tomTatLoc);

            _grid.DataSource = ToDataTable(filtered);
            _gridView.ClearSelection();
            _gridView.BestFitColumns();

            if (_gridView.DataRowCount == 1 && criteria != null && !criteria.IsEmpty)
                _gridView.FocusedRowHandle = 0;

            CapNhatThongTin();
        }

        private List<SlotLotViewInfo> LocTheoTieuChi(
            List<SlotLotViewInfo> scope, StockLookupCriteria c, out string info)
        {
            info = string.Empty;

            if (c == null || c.IsEmpty)
                return scope.ToList();

            Func<string, string, bool> dateOk;

            try
            {
                dateOk = StockLookupFilter.CreateDateMatcher(c, _lookupRepo);
            }
            catch (Exception ex)
            {
                info = "Không lọc được theo ngày: " + ex.Message;
                return new List<SlotLotViewInfo>();
            }

            IEnumerable<SlotLotViewInfo> q = scope;
            string text = (c.Text ?? string.Empty).Trim();

            if (c.HasText)
            {
                if (c.IsItemSearch)
                {
                    string code = c.EffectiveItemCode;
                    q = q.Where(x => string.Equals(
                        (x.ItemCode ?? string.Empty).Trim(), code, StringComparison.OrdinalIgnoreCase));
                }
                else
                {
                    // QR (4 hoặc 6 trường) → khớp Mã hàng + khóa LOT chuẩn; còn lại tìm theo chữ.
                    QRCodeInfo qr = null;
                    if (text.IndexOf(':') >= 0)
                    {
                        try { qr = QRCodeParser.ParseQRCode(text.ToUpperInvariant()); }
                        catch (FormatException) { /* QR sai định dạng: tìm theo chữ thường. */ }
                    }

                    if (qr != null)
                    {
                        q = q.Where(x =>
                            string.Equals((x.ItemCode ?? string.Empty).Trim(), qr.ItemCode,
                                StringComparison.OrdinalIgnoreCase)
                            && LotCodeHelper.AreLotKeysEquivalent(x.LotNo, qr.LotNo));
                    }
                    else
                    {
                        q = q.Where(x =>
                            ContainsText(x.ItemCode, text) ||
                            ContainsText(x.LotNo, text) ||
                            ContainsText(x.WarehouseName, text) ||
                            ContainsText(x.RackName, text) ||
                            ContainsText(x.TemCode, text));
                    }
                }
            }

            var list = q.Where(x => dateOk(x.ItemCode, x.LotNo)).ToList();

            info = list.Count == 0
                ? "Không có Slot nào khớp: " + c.Describe()
                : string.Format("{0}: {1:n0} sản phẩm tại {2:n0} slot ({3:n0} dòng).",
                    c.Describe(),
                    list.Sum(x => x.Quantity),
                    list.Select(x => x.SlotId).Distinct().Count(),
                    list.Count);

            return list;
        }

        private static bool ContainsText(string value, string keyword)
        {
            return !string.IsNullOrEmpty(value) &&
                value.IndexOf(keyword, StringComparison.OrdinalIgnoreCase) >= 0;
        }

        // ════════════════════════════════════════════════════════════════
        // Grid events
        // ════════════════════════════════════════════════════════════════
        // Giới hạn SL lỗi theo tồn của đúng dòng đang sửa (giống FormTaoPhieuTraNoiBo).
        private void GridView_ShownEditor(object sender, EventArgs e)
        {
            if (_gridView.FocusedColumn?.FieldName != "SoLuongLoi") return;
            var row = _gridView.GetFocusedDataRow();
            if (row == null) return;

            if (_gridView.ActiveEditor is SpinEdit spin)
                spin.Properties.MaxValue = Convert.ToInt32(row["Quantity"]);
        }

        // Sửa SL / Lý do trên 1 dòng → tự tick dòng đó để khỏi quên.
        private void GridView_CellValueChanged(object sender, DevExpress.XtraGrid.Views.Base.CellValueChangedEventArgs e)
        {
            if (e.Column.FieldName != "SoLuongLoi" && e.Column.FieldName != "LyDoNg") return;
            if (!_gridView.IsRowSelected(e.RowHandle))
                _gridView.SelectRow(e.RowHandle);
        }

        // Double-click vào cột thông tin → tick / bỏ tick dòng.
        private void GridView_DoubleClick(object sender, EventArgs e)
        {
            var pt = _grid.PointToClient(Control.MousePosition);
            var hit = _gridView.CalcHitInfo(pt);
            if (!hit.InRow) return;
            if (hit.InRowCell && hit.Column != null && hit.Column.OptionsColumn.AllowEdit) return;

            if (_gridView.IsRowSelected(hit.RowHandle)) _gridView.UnselectRow(hit.RowHandle);
            else _gridView.SelectRow(hit.RowHandle);
        }

        private void CapNhatThongTin()
        {
            if (_chiXem)
            {
                _lblInfo.Text = string.IsNullOrEmpty(_tomTatLoc) ? _tomTat : _tomTatLoc;
                return;
            }

            int n = _gridView.GetSelectedRows().Count(h => h >= 0);
            _btnThem.Enabled = n > 0;

            string tail = n == 0
                ? "Tick các dòng Slot/LOT cần đưa vào phiếu (sửa SL lỗi / Lý do NG ngay trên lưới)."
                : $"Đã chọn {n} dòng.";

            _lblInfo.Text = string.IsNullOrEmpty(_tomTatLoc) ? tail : _tomTatLoc + "  |  " + tail;
        }

        // ════════════════════════════════════════════════════════════════
        // Thêm vào phiếu
        // ════════════════════════════════════════════════════════════════
        private void BtnThem_Click(object sender, EventArgs e)
        {
            _gridView.CloseEditor();
            _gridView.UpdateCurrentRow();

            var chon = new List<SlotNguonChon>();

            foreach (int handle in _gridView.GetSelectedRows().Where(h => h >= 0))
            {
                var row = _gridView.GetDataRow(handle);
                if (row == null) continue;

                int ton = Convert.ToInt32(row["Quantity"]);
                int sl = row["SoLuongLoi"] == DBNull.Value ? 0 : Convert.ToInt32(row["SoLuongLoi"]);
                string desc = $"{row["ItemCode"]} / LOT {row["LotNo"]}";

                if (sl <= 0 || sl > ton)
                {
                    XtraMessageBox.Show($"{desc}: SL lỗi phải trong khoảng 1 - {ton}.", "Thông báo",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    _gridView.FocusedRowHandle = handle;
                    _gridView.FocusedColumn = _gridView.Columns["SoLuongLoi"];
                    return;
                }

                chon.Add(new SlotNguonChon
                {
                    SlotLotId = Convert.ToInt32(row["SlotLotId"]),
                    SoLuong = sl,
                    LyDoNg = (row["LyDoNg"] as string ?? string.Empty).Trim()
                });
            }

            if (chon.Count == 0)
            {
                XtraMessageBox.Show("Vui lòng tick ít nhất 1 dòng Slot/LOT.", "Thông báo",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            KetQua = chon;
            DialogResult = DialogResult.OK;
            Close();
        }

        private static DataTable ToDataTable(List<SlotLotViewInfo> list)
        {
            var dt = new DataTable();
            dt.Columns.Add("SlotId", typeof(int));
            dt.Columns.Add("SlotLotId", typeof(int));
            dt.Columns.Add("WarehouseName", typeof(string));
            dt.Columns.Add("RackName", typeof(string));
            dt.Columns.Add("SlotNumber", typeof(int));
            dt.Columns.Add("ItemCode", typeof(string));
            dt.Columns.Add("LotNo", typeof(string));
            dt.Columns.Add("Quantity", typeof(int));
            dt.Columns.Add("TemCode", typeof(string));
            dt.Columns.Add("SoLuongLoi", typeof(int));
            dt.Columns.Add("LyDoNg", typeof(string));

            foreach (var x in list)
                dt.Rows.Add(x.SlotId, x.SlotLotId, x.WarehouseName, x.RackName,
                            x.SlotNumber, x.ItemCode, x.LotNo, x.Quantity, x.TemCode,
                            x.Quantity, string.Empty); // mặc định SL lỗi = toàn bộ tồn (giống chọn Slot trong lookup)
            return dt;
        }
    }
}
