using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Security;
using PCTP.Shared.Labels;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// GHÉP LOT THỦ CÔNG LINH KIỆN (tương tự FormGhepLotThuCong của Giao hàng):
    ///  - Một ô quét QR thùng. Mỗi lần quét thêm MỘT LOT vào TEM ĐANG GHÉP; quét 2, 3... LOT rồi bấm KẾT THÚC TEM (F2).
    ///  - Mỗi tem một dòng ở lưới trên; các LOT của tem ở lưới dưới, cột "SL lấy" sửa được (không vượt SL còn tại PART của thùng).
    ///  - Cùng mã linh kiện; cùng LOT chỉ ghép khi mọi thùng đều là thùng lẻ và tổng không vượt quy cách.
    ///  - Luôn theo FIFO LOT, không bỏ qua LOT cũ còn tồn.
    ///  - LƯU &amp; IN: mỗi tem được tích lưu thành chứng từ MES.FVN_ComponentLotCombine (QR FVNG|id) rồi in một tem ghép.
    ///    Ở màn hình "Xuất linh kiện sản xuất" quét QR tem ghép = đưa tất cả thùng của tem vào phiếu xuất một lần.
    /// Không chuyển kho, không đổi thùng.
    /// </summary>
    public sealed class FormGhepLotLinhKienThuCong : XtraForm
    {
        private readonly IComponentDemandService _service;
        private readonly string _site;
        private readonly HashSet<string> _allowedParts;   // null = mọi mã; có giá trị = chỉ mã thuộc phiếu yêu cầu đang mở
        private readonly DataTable _temTable;
        private readonly DataTable _lineTable;
        private readonly DataView _lineData;

        private TextEdit _txtQr;
        private LabelControl _lblCurrent;
        private LabelControl _lblStatus;
        private GridControl _temGrid;
        private GridView _temView;
        private GridControl _lineGrid;
        private GridView _lineView;
        private SimpleButton _btnClose;
        private SimpleButton _btnReopen;
        private SimpleButton _btnSave;

        private int _temSeq;
        private int _currentTemId;

        public FormGhepLotLinhKienThuCong(IComponentDemandService service, string siteCode, IEnumerable<string> allowedParts = null)
        {
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _site = (siteCode ?? string.Empty).Trim();
            if (_site.Length == 0) throw new ArgumentException("Thiếu Site.", nameof(siteCode));
            _allowedParts = allowedParts == null ? null
                : new HashSet<string>(allowedParts.Where(x => !string.IsNullOrWhiteSpace(x)).Select(x => x.Trim()), StringComparer.OrdinalIgnoreCase);
            if (_allowedParts != null && _allowedParts.Count == 0) _allowedParts = null;

            _temTable = new DataTable("GhepLotLinhKienTem");
            _temTable.Columns.Add("TEMID", typeof(int));
            _temTable.Columns.Add("IN", typeof(bool));
            _temTable.Columns.Add("PARTNO", typeof(string));
            _temTable.Columns.Add("SOLOT", typeof(int));
            _temTable.Columns.Add("TONGSL", typeof(decimal));
            _temTable.Columns.Add("TRANGTHAI", typeof(string));
            _temTable.Columns.Add("LOTGHEP", typeof(string));
            _temTable.Columns.Add("COMBINENO", typeof(string));
            _temTable.Columns.Add("COMBINEQR", typeof(string));
            _temTable.Columns.Add("OPEN", typeof(bool));
            _temTable.Columns.Add("KEY", typeof(string));

            _lineTable = new DataTable("GhepLotLinhKienLine");
            _lineTable.Columns.Add("TEMID", typeof(int));
            _lineTable.Columns.Add("QR", typeof(string));
            _lineTable.Columns.Add("CONTAINER", typeof(string));
            _lineTable.Columns.Add("LOT", typeof(string));
            _lineTable.Columns.Add("PARTNO", typeof(string));
            _lineTable.Columns.Add("CONLAI", typeof(decimal));
            _lineTable.Columns.Add("SL", typeof(decimal));
            _lineData = new DataView(_lineTable) { RowFilter = "TEMID = 0" };
            InitializeUi();
        }

        private void InitializeUi()
        {
            Text = "GHÉP LOT THỦ CÔNG — LINH KIỆN";
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(1050, 680);
            Size = new Size(1380, 860);
            Font = new Font("Tahoma", 9F);
            KeyPreview = true;

            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10, 10, 10, 14), ColumnCount = 1, RowCount = 4 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 112));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 66));
            Controls.Add(root);

            var scanGroup = Group("QUÉT QR THÙNG LINH KIỆN — MỖI LẦN QUÉT THÊM MỘT LOT VÀO TEM ĐANG GHÉP");
            var scan = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(8, 4, 8, 4), ColumnCount = 4, RowCount = 2 };
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 110));
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 190));
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 130));
            scan.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));
            scan.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            _txtQr = new TextEdit { Dock = DockStyle.Fill, Font = new Font("Tahoma", 11F, FontStyle.Bold) };
            _txtQr.Properties.NullValuePrompt = "Quét QR thùng (FVN1|LOT|TEM hoặc FVN-HU:...) của LOT cần ghép rồi nhấn Enter...";
            _txtQr.Properties.NullValuePromptShowForEmptyValue = true;
            _txtQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true; e.SuppressKeyPress = true;
                ReadLot();
            };
            var btnRead = new SimpleButton { Text = "ĐỌC LOT", Dock = DockStyle.Fill };
            btnRead.Click += (s, e) => ReadLot();
            _btnClose = new SimpleButton { Text = "KẾT THÚC TEM (F2)", Dock = DockStyle.Fill, Enabled = false };
            _btnClose.Click += (s, e) => CloseCurrentTem();
            _btnReopen = new SimpleButton { Text = "MỞ LẠI TEM", Dock = DockStyle.Fill, Enabled = false };
            _btnReopen.Click += (s, e) => ReopenFocusedTem();
            _lblCurrent = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None };
            _lblCurrent.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            scan.Controls.Add(_txtQr, 0, 0);
            scan.Controls.Add(btnRead, 1, 0);
            scan.Controls.Add(_btnClose, 2, 0);
            scan.Controls.Add(_btnReopen, 3, 0);
            scan.Controls.Add(_lblCurrent, 0, 1);
            scan.SetColumnSpan(_lblCurrent, 4);
            scanGroup.Controls.Add(scan);
            root.Controls.Add(scanGroup, 0, 0);

            var temGroup = Group("DANH SÁCH TEM GHÉP — TÍCH \"LƯU && IN\" Ở CÁC TEM CẦN LẬP");
            _temGrid = new GridControl { Dock = DockStyle.Fill, DataSource = _temTable };
            _temView = FvnGridLocalizer.Attach(new GridView(_temGrid));
            Configure(_temGrid, _temView);
            _temView.OptionsView.ColumnAutoWidth = true;
            var check = new RepositoryItemCheckEdit();
            check.EditValueChanged += (s, e) => _temView.PostEditor();
            _temGrid.RepositoryItems.Add(check);
            AddColumn(_temView, "IN", "Lưu & in", 75, check);
            AddColumn(_temView, "TEMID", "Tem", 55);
            AddColumn(_temView, "COMBINENO", "Số tem ghép", 110);
            AddColumn(_temView, "PARTNO", "Mã linh kiện", 160);
            AddColumn(_temView, "SOLOT", "Số LOT", 65);
            AddColumn(_temView, "TONGSL", "Tổng SL", 90);
            AddColumn(_temView, "TRANGTHAI", "Trạng thái", 420);
            AddColumn(_temView, "LOTGHEP", "LOT ghép (LOT-SL)", 520);
            _temView.FocusedRowChanged += (s, e) => OnFocusedTemChanged();
            _temView.ShowingEditor += (s, e) =>
            {
                DataRow row = _temView.GetFocusedDataRow();
                if (row == null || Saved(row)) e.Cancel = true;
            };
            _temView.ValidatingEditor += (s, e) =>
            {
                if (_temView.FocusedColumn == null || _temView.FocusedColumn.FieldName != "IN") return;
                if (!(e.Value is bool) || !(bool)e.Value) return;
                DataRow row = _temView.GetFocusedDataRow();
                string reason = row == null ? "Không xác định tem." : BlockReason(row, true);
                if (reason != null) { e.Valid = false; e.ErrorText = reason; }
            };
            _temView.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                DataRow row = _temView.GetDataRow(e.RowHandle);
                if (row == null) return;
                if (Saved(row)) e.Appearance.BackColor = Color.FromArgb(220, 235, 252);
                else if (Convert.ToBoolean(row["OPEN"])) e.Appearance.BackColor = Color.FromArgb(255, 248, 205);
                else if (Txt(row, "TRANGTHAI").StartsWith("Lỗi", StringComparison.Ordinal)) e.Appearance.BackColor = Color.FromArgb(255, 225, 225);
                else if (Convert.ToBoolean(row["IN"])) e.Appearance.BackColor = Color.FromArgb(225, 245, 225);
            };
            temGroup.Controls.Add(_temGrid);
            root.Controls.Add(temGroup, 0, 1);

            var lineGroup = Group("CÁC LOT CỦA TEM ĐANG CHỌN — SỬA \"SL LẤY\" (KHÔNG VƯỢT SL CÒN TẠI PART CỦA THÙNG)");
            _lineGrid = new GridControl { Dock = DockStyle.Fill, DataSource = _lineData };
            _lineView = FvnGridLocalizer.Attach(new GridView(_lineGrid));
            Configure(_lineGrid, _lineView);
            var spin = new RepositoryItemSpinEdit { MinValue = 0, MaxValue = 100000000, Increment = 1 };
            _lineGrid.RepositoryItems.Add(spin);
            AddColumn(_lineView, "LOT", "LOT-Tem", 240);
            AddColumn(_lineView, "CONTAINER", "Mã thùng", 160);
            AddColumn(_lineView, "PARTNO", "Mã linh kiện", 160);
            AddColumn(_lineView, "CONLAI", "Còn tại PART", 110);
            AddColumn(_lineView, "SL", "SL lấy (sửa)", 120, spin);
            _lineView.ShowingEditor += (s, e) =>
            {
                DataRow line = _lineView.GetFocusedDataRow();
                DataRow tem = line == null ? null : FindTem(Int(line, "TEMID"));
                if (tem == null || Saved(tem)) e.Cancel = true;
            };
            _lineView.ValidatingEditor += (s, e) =>
            {
                if (_lineView.FocusedColumn == null || _lineView.FocusedColumn.FieldName != "SL") return;
                DataRow row = _lineView.GetFocusedDataRow();
                if (row == null) return;
                decimal qty = e.Value == null || e.Value == DBNull.Value ? 0M : Convert.ToDecimal(e.Value);
                decimal max = Dec(row, "CONLAI");
                if (qty <= 0M || qty > max) { e.Valid = false; e.ErrorText = "SL lấy phải > 0 và không vượt SL còn tại PART (" + max.ToString("N3") + ")."; }
            };
            _lineView.CellValueChanged += (s, e) =>
            {
                DataRow row = _lineView.GetDataRow(e.RowHandle);
                if (row != null) RecomputeTem(Int(row, "TEMID"), false);
            };
            lineGroup.Controls.Add(_lineGrid);
            root.Controls.Add(lineGroup, 0, 2);

            var footer = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 900));
            _lblStatus = new LabelControl
            {
                Dock = DockStyle.Fill,
                AutoSizeMode = LabelAutoSizeMode.None,
                Text = "Quét QR từng LOT; KẾT THÚC TEM khi đủ LOT; tích \"Lưu && in\" rồi bấm LƯU && IN."
            };
            _lblStatus.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            footer.Controls.Add(_lblStatus, 0, 0);
            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false, Padding = new Padding(0, 6, 0, 6) };
            _btnSave = new SimpleButton { Text = "LƯU && IN TEM GHÉP", Width = 170, Height = 36 };
            var btnReprint = new SimpleButton { Text = "IN LẠI TEM GHÉP", Width = 140, Height = 36 };
            var btnHistory = new SimpleButton { Text = "LỊCH SỬ TEM", Width = 110, Height = 36 };
            var btnVoid = new SimpleButton { Text = "HỦY TEM GHÉP", Width = 120, Height = 36 };
            var btnRemoveTem = new SimpleButton { Text = "XÓA TEM", Width = 90, Height = 36 };
            var btnRemoveLot = new SimpleButton { Text = "XÓA LOT", Width = 90, Height = 36 };
            var btnExit = new SimpleButton { Text = "ĐÓNG", Width = 80, Height = 36 };
            bool canConfirm = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            _btnSave.Enabled = canConfirm;
            btnVoid.Enabled = canConfirm;
            _btnSave.Click += (s, e) => SaveAndPrint();
            btnReprint.Click += (s, e) => ReprintCombine();
            btnHistory.Click += (s, e) =>
            {
                using (var history = new FormHandlingUnitLabelHistory()) history.ShowDialog(this);
            };
            btnVoid.Click += (s, e) => VoidCombine();
            btnRemoveTem.Click += (s, e) => RemoveFocusedTem();
            btnRemoveLot.Click += (s, e) => RemoveFocusedLine();
            btnExit.Click += (s, e) => Close();
            actions.Controls.Add(btnExit);
            // Ngừng tạo tem FVNG| mới (migration 363); màn này chỉ còn xử lý tem ghép cũ.
            actions.Controls.Add(btnReprint);
            actions.Controls.Add(btnHistory);
            actions.Controls.Add(btnVoid);
            actions.Controls.Add(btnRemoveTem);
            actions.Controls.Add(btnRemoveLot);
            footer.Controls.Add(actions, 1, 0);
            root.Controls.Add(footer, 0, 3);
            UpdateButtons();
            Shown += (s, e) => _txtQr.Focus();
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            if (keyData == Keys.F2) { CloseCurrentTem(); return true; }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        private static GroupControl Group(string title)
        {
            var g = new GroupControl { Text = title, Dock = DockStyle.Fill };
            g.AppearanceCaption.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            g.AppearanceCaption.Options.UseFont = true;
            return g;
        }

        private static void Configure(GridControl grid, GridView view)
        {
            grid.MainView = view;
            view.OptionsBehavior.AutoPopulateColumns = false;
            view.OptionsBehavior.Editable = true;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ColumnAutoWidth = false;
        }

        private static void AddColumn(GridView view, string field, string caption, int width, RepositoryItem editor = null)
        {
            var c = new GridColumn { FieldName = field, Caption = caption, Visible = true, VisibleIndex = view.Columns.Count, Width = width };
            c.OptionsColumn.AllowEdit = editor != null;
            c.OptionsColumn.ReadOnly = editor == null;
            if (editor != null) c.ColumnEdit = editor;
            if (field == "TONGSL" || field == "CONLAI" || field == "SL")
            {
                c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                c.DisplayFormat.FormatString = "#,##0.###";
            }
            view.Columns.Add(c);
        }

        // ------------------------------------------------------------------ quét LOT

        private void ReadLot()
        {
            string raw = (_txtQr.Text ?? string.Empty).Trim();
            try
            {
                if (raw.Length == 0) throw new InvalidOperationException("Vui lòng quét QR thùng trước khi đọc LOT.");
                if (ComponentTemSplitCombineRules.IsCombineQr(raw))
                    throw new InvalidOperationException("Đây là tem ghép LOT. Hãy quét QR từng thùng của các LOT cần ghép.");
                if (!WarehouseVoucherRules.IsHandlingUnitQr(raw))
                    throw new InvalidOperationException("QR không hợp lệ. Quét QR thùng (" + WarehouseVoucherRules.QrFormatHint + ").");

                DataTable hu = _service.GetHandlingUnitForIssue(_site, raw);
                if (hu == null || hu.Rows.Count == 0) throw new InvalidOperationException("Không tìm thấy thùng còn khả dụng tại 20-PART.");
                DataRow c = hu.Rows[0];
                string part = Txt(c, "PartNo");
                string lot = Txt(c, "LotNo");
                if (_allowedParts != null && !_allowedParts.Contains(part))
                    throw new InvalidOperationException("Linh kiện " + part + " không thuộc phiếu yêu cầu đang mở.");
                decimal remaining = Math.Min(Dec(c, "PartNotIssuedQty"), Dec(c, "AvailableQty"));
                if (remaining <= 0M) throw new InvalidOperationException("Thùng không còn số lượng khả dụng tại PART.");

                AddLotToCurrentTem(raw, Txt(c, "ContainerCode"), lot, LotTem(raw, lot), part, remaining);
                _txtQr.EditValue = null;
            }
            catch (Exception ex)
            {
                _lblStatus.Text = "Không đạt kiểm tra — LOT chưa được thêm vào tem.";
                XtraMessageBox.Show(this, ex.Message, "Không thể đọc LOT", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                _txtQr.SelectAll();
            }
            finally { _txtQr.Focus(); }
        }

        private void AddLotToCurrentTem(string qr, string container, string lotNo, string lotTem, string part, decimal remaining)
        {
            DataRow tem = FindTem(_currentTemId);
            List<DataRow> lines = tem == null ? new List<DataRow>() : Lines(_currentTemId);
            if (lines.Count > 0)
            {
                if (!string.Equals(Txt(lines[0], "PARTNO"), part, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Tem đang ghép là mã " + Txt(lines[0], "PARTNO") + ", LOT vừa quét thuộc mã " + part +
                        ". Bấm KẾT THÚC TEM (F2) rồi quét lại để bắt đầu tem mới.");
                if (lines.Any(l => string.Equals(Txt(l, "QR"), qr, StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException("Thùng này đã có trong tem đang ghép.");
                List<DataRow> sameLot = lines.Where(l => string.Equals(Txt(l, "LOT"), lotNo, StringComparison.OrdinalIgnoreCase)).ToList();
                if (sameLot.Count > 0)
                {
                    decimal pack = PackQty(part);
                    string sameLotProblem = CartonMergeRules.CheckSameLot(lotNo, pack > 0M ? (decimal?)pack : null,
                        sameLot.Select(l => Dec(l, "CONLAI")).Concat(new[] { remaining }));
                    if (sameLotProblem != null) throw new InvalidOperationException(sameLotProblem);
                    if (sameLot.Sum(l => Dec(l, "SL")) + remaining > pack)
                        throw new InvalidOperationException("Tổng các thùng lẻ cùng LOT vượt quy cách đóng gói " + pack.ToString("0.######", CultureInfo.InvariantCulture) + ".");
                }
                if (lines.Count >= ComponentTemSplitCombineRules.MaxCombineLots)
                    throw new InvalidOperationException("Một tem ghép tối đa " + ComponentTemSplitCombineRules.MaxCombineLots + " thùng. Bấm KẾT THÚC TEM (F2).");
            }

            if (tem == null)
            {
                _temSeq++;
                _currentTemId = _temSeq;
                tem = _temTable.NewRow();
                tem["TEMID"] = _currentTemId;
                tem["IN"] = false;
                tem["PARTNO"] = part;
                tem["SOLOT"] = 0;
                tem["TONGSL"] = 0M;
                tem["TRANGTHAI"] = string.Empty;
                tem["LOTGHEP"] = string.Empty;
                tem["COMBINENO"] = string.Empty;
                tem["COMBINEQR"] = string.Empty;
                tem["OPEN"] = true;
                tem["KEY"] = "GHEP-" + Guid.NewGuid().ToString("N");
                _temTable.Rows.Add(tem);
            }

            DataRow line = _lineTable.NewRow();
            line["TEMID"] = _currentTemId;
            line["QR"] = qr;
            line["CONTAINER"] = container;
            line["LOT"] = lotNo;
            line["PARTNO"] = part;
            line["CONLAI"] = remaining;
            line["SL"] = remaining;   // mặc định lấy cả phần còn lại của thùng; sửa ở lưới dưới nếu chỉ lấy một phần
            _lineTable.Rows.Add(line);
            RecomputeTem(_currentTemId, false);
            FocusTem(_currentTemId);
            _lblStatus.Text = "Đã thêm " + lotTem + " vào tem #" + _currentTemId + ". Quét tiếp thùng theo FIFO hoặc bấm KẾT THÚC TEM (F2).";
        }

        // ------------------------------------------------------------------ tem

        private DataRow FindTem(int temId)
        {
            if (temId <= 0) return null;
            DataRow[] rows = _temTable.Select("TEMID = " + temId.ToString(CultureInfo.InvariantCulture));
            return rows.Length == 0 ? null : rows[0];
        }

        private List<DataRow> Lines(int temId)
        {
            return _lineTable.Select("TEMID = " + temId.ToString(CultureInfo.InvariantCulture)).ToList();
        }

        private static bool Saved(DataRow tem) { return Txt(tem, "COMBINEQR").Length > 0; }

        private void FocusTem(int temId)
        {
            for (int i = 0; i < _temView.DataRowCount; i++)
            {
                DataRow row = _temView.GetDataRow(i);
                if (row != null && Int(row, "TEMID") == temId) { _temView.FocusedRowHandle = i; break; }
            }
            OnFocusedTemChanged();
        }

        private void OnFocusedTemChanged()
        {
            DataRow row = _temView.GetFocusedDataRow();
            _lineData.RowFilter = "TEMID = " + (row == null ? 0 : Int(row, "TEMID")).ToString(CultureInfo.InvariantCulture);
            UpdateButtons();
        }

        /// <summary>Tính lại số LOT, tổng SL, chuỗi LOT và trạng thái. <paramref name="checkFifo"/> = có đọc FIFO từ CSDL.</summary>
        private void RecomputeTem(int temId, bool checkFifo)
        {
            DataRow tem = FindTem(temId);
            if (tem == null || Saved(tem)) return;
            List<DataRow> lines = Lines(temId);
            tem["SOLOT"] = lines.Count;
            tem["TONGSL"] = lines.Sum(l => Dec(l, "SL"));
            tem["LOTGHEP"] = ComponentLotAllocationPlanner.BuildLotChain(lines.Select(l => new KeyValuePair<string, decimal>(Txt(l, "LOT"), Dec(l, "SL"))));
            if (Convert.ToBoolean(tem["OPEN"]))
            {
                tem["TRANGTHAI"] = "Đang ghép — " + lines.Count + " thùng" +
                    (lines.Count < ComponentTemSplitCombineRules.MinCombineLots ? " (cần ít nhất " + ComponentTemSplitCombineRules.MinCombineLots + " thùng)" : string.Empty);
                tem["IN"] = false;
            }
            else
            {
                string error = Evaluate(temId, checkFifo);
                tem["TRANGTHAI"] = error == null ? "Hợp lệ — chưa lưu" : "Lỗi: " + error;
                if (error != null) tem["IN"] = false;
            }
            UpdateButtons();
        }

        private string Evaluate(int temId, bool checkFifo)
        {
            List<DataRow> lines = Lines(temId);
            decimal pack = PackQty(Txt(lines.FirstOrDefault(), "PARTNO"));
            string error = ComponentTemSplitCombineRules.ValidateCombine(
                lines.Select(l => Txt(l, "PARTNO")).ToList(), lines.Select(l => Txt(l, "LOT")).ToList(),
                lines.Select(l => Txt(l, "QR")).ToList(), lines.Select(l => Dec(l, "SL")).ToList(),
                lines.Select(l => Dec(l, "CONLAI")).ToList(), pack > 0M ? (decimal?)pack : null);
            if (error != null) return error;
            DataRow over = lines.FirstOrDefault(l => Dec(l, "SL") > Dec(l, "CONLAI"));
            if (over != null) return "LOT " + Txt(over, "LOT") + " lấy vượt SL còn tại PART (" + Dec(over, "CONLAI").ToString("N3") + ").";
            return checkFifo ? CheckFifo(lines) : null;
        }

        private decimal PackQty(string partNo)
        {
            if (string.IsNullOrWhiteSpace(partNo)) return 0M;
            using (var cn = new SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(@"SELECT MAX(PackQty) FROM MES.FVN_ComponentPackSpec
WHERE SiteCode=@Site AND PartNo=@Part AND IsActive=1", cn))
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = _site;
                cmd.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = partNo.Trim();
                cn.Open();
                object value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? 0M : Convert.ToDecimal(value, CultureInfo.InvariantCulture);
            }
        }

        /// <summary>Mã bắt buộc FIFO: các LOT ghép phải là các LOT nhập trước (cùng quy tắc chặn khi xuất).</summary>
        private string CheckFifo(IList<DataRow> lines)
        {
            if (lines.Count == 0) return null;
            DataTable candidates = _service.GetHandlingUnitIssueCandidates(_site, Txt(lines[0], "PARTNO"));
            if (candidates == null) return null;
            // Ghép thủ công luôn theo FIFO LOT, không phụ thuộc cờ cấu hình của mã hàng.
            List<ComponentTemRef> ordered = candidates.Rows.Cast<DataRow>().Select(r => new ComponentTemRef
            {
                QrPayload = Txt(r, "QrPayload"),
                LotNo = Txt(r, "LotNo"),
                ContainerCode = Txt(r, "ContainerCode")
            }).ToList();
            ComponentTemRef bad = ComponentTemSplitCombineRules.FindFifoViolation(ordered,
                lines.Select(l => new ComponentTemRef { QrPayload = Txt(l, "QR"), LotNo = Txt(l, "LOT") }).ToList());
            return bad == null ? null
                : "Sai FIFO: LOT " + bad.LotNo + " (thùng " + bad.ContainerCode + ") có ngày LOT cũ hơn nhưng chưa được ghép.";
        }

        private string BlockReason(DataRow tem, bool checkFifo)
        {
            if (Saved(tem)) return "Tem #" + tem["TEMID"] + " đã lưu (" + Txt(tem, "COMBINENO") + "). Dùng IN LẠI TEM GHÉP.";
            if (Convert.ToBoolean(tem["OPEN"])) return "Tem #" + tem["TEMID"] + " đang ghép. Bấm KẾT THÚC TEM (F2) trước.";
            return Evaluate(Int(tem, "TEMID"), checkFifo);
        }

        private void CloseCurrentTem()
        {
            DataRow tem = FindTem(_currentTemId);
            if (tem == null) { _lblStatus.Text = "Chưa có tem đang ghép."; _txtQr.Focus(); return; }
            int temId = _currentTemId;
            if (Lines(temId).Count < ComponentTemSplitCombineRules.MinCombineLots)
            {
                if (XtraMessageBox.Show(this, "Tem #" + temId + " chưa đủ " + ComponentTemSplitCombineRules.MinCombineLots + " thùng. Xóa tem này?",
                        "Kết thúc tem", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes)
                    DeleteTem(temId);
                _txtQr.Focus();
                return;
            }
            tem["OPEN"] = false;
            _currentTemId = 0;
            try
            {
                UseWaitCursor = true;
                RecomputeTem(temId, true);
            }
            catch (Exception ex) { tem["TRANGTHAI"] = "Lỗi: không kiểm tra được FIFO — " + ex.Message; }
            finally { UseWaitCursor = false; }
            if (Txt(tem, "TRANGTHAI").StartsWith("Hợp lệ", StringComparison.Ordinal)) tem["IN"] = true;
            _lblStatus.Text = "Đã kết thúc tem #" + temId + ": " + Txt(tem, "TRANGTHAI");
            UpdateButtons();
            _txtQr.Focus();
        }

        private void ReopenFocusedTem()
        {
            DataRow tem = _temView.GetFocusedDataRow();
            if (tem == null || Saved(tem)) return;
            if (_currentTemId != 0) { _lblStatus.Text = "Đang có tem #" + _currentTemId + " đang ghép. Kết thúc tem đó trước."; return; }
            tem["OPEN"] = true;
            tem["IN"] = false;
            _currentTemId = Int(tem, "TEMID");
            RecomputeTem(_currentTemId, false);
            _txtQr.Focus();
        }

        private void DeleteTem(int temId)
        {
            foreach (DataRow l in Lines(temId)) _lineTable.Rows.Remove(l);
            DataRow tem = FindTem(temId);
            if (tem != null) _temTable.Rows.Remove(tem);
            if (_currentTemId == temId) _currentTemId = 0;
            OnFocusedTemChanged();
        }

        private void RemoveFocusedTem()
        {
            DataRow tem = _temView.GetFocusedDataRow();
            if (tem == null) return;
            if (Saved(tem)) { _lblStatus.Text = "Tem đã lưu: dùng HỦY TEM GHÉP để hủy trong hệ thống."; return; }
            DeleteTem(Int(tem, "TEMID"));
        }

        private void RemoveFocusedLine()
        {
            DataRow line = _lineView.GetFocusedDataRow();
            if (line == null) return;
            int temId = Int(line, "TEMID");
            DataRow tem = FindTem(temId);
            if (tem != null && Saved(tem)) { _lblStatus.Text = "Tem đã lưu, không xóa LOT được."; return; }
            _lineTable.Rows.Remove(line);
            if (Lines(temId).Count == 0) DeleteTem(temId);
            else RecomputeTem(temId, false);
        }

        private void UpdateButtons()
        {
            if (_btnClose == null || _temView == null) return;
            _btnClose.Enabled = _currentTemId != 0;
            DataRow focused = _temView.GetFocusedDataRow();
            _btnReopen.Enabled = _currentTemId == 0 && focused != null && !Convert.ToBoolean(focused["OPEN"]) && !Saved(focused);
            DataRow current = FindTem(_currentTemId);
            _lblCurrent.Text = current == null
                ? "Chưa có tem đang ghép. Quét QR thùng của LOT đầu tiên để bắt đầu tem mới."
                : "Tem đang ghép #" + _currentTemId + " — mã " + Txt(current, "PARTNO") + " — " + Int(current, "SOLOT") + " LOT — tổng SL " +
                  Dec(current, "TONGSL").ToString("N3") + ". Quét tiếp hoặc bấm KẾT THÚC TEM (F2).";
        }

        // ------------------------------------------------------------------ lưu, in, hủy

        private void SaveAndPrint()
        {
            _lineView.CloseEditor(); _lineView.UpdateCurrentRow();
            _temView.CloseEditor(); _temView.UpdateCurrentRow();
            List<DataRow> picked = _temTable.AsEnumerable().Where(r => Convert.ToBoolean(r["IN"]) && !Saved(r)).ToList();
            if (picked.Count == 0)
            {
                XtraMessageBox.Show(this, "Chưa có tem nào được tích \"Lưu & in\". Kết thúc tem hợp lệ rồi tích chọn.", Text,
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            var printed = new List<DataTable>();
            int ok = 0, failed = 0;
            UseWaitCursor = true;
            try
            {
                foreach (DataRow tem in picked)
                {
                    try
                    {
                        string reason = BlockReason(tem, true);
                        if (reason != null) throw new InvalidOperationException(reason);
                        List<KeyValuePair<string, decimal>> lines = Lines(Int(tem, "TEMID"))
                            .Select(l => new KeyValuePair<string, decimal>(Txt(l, "QR"), Dec(l, "SL"))).ToList();
                        DataTable result = _service.CreateLotCombine(_site, lines, Environment.UserName, StableKey(tem, lines));
                        if (result == null || result.Rows.Count == 0) throw new InvalidOperationException("Không nhận được tem ghép từ CSDL.");
                        DataRow h = result.Rows[0];
                        tem["COMBINEQR"] = Txt(h, "CombineQrPayload");
                        tem["COMBINENO"] = Txt(h, "CombineNo");
                        tem["LOTGHEP"] = Txt(h, "LotChain");
                        tem["TRANGTHAI"] = "Đã lưu " + Txt(h, "CombineNo") + " — quét QR " + Txt(h, "CombineQrPayload") + " ở màn hình xuất linh kiện.";
                        tem["IN"] = false;
                        printed.Add(result);
                        ok++;
                    }
                    catch (Exception ex)
                    {
                        tem["TRANGTHAI"] = "Lỗi: " + ex.Message;
                        tem["IN"] = false;
                        failed++;
                    }
                }
            }
            finally { UseWaitCursor = false; }
            _lblStatus.Text = "Đã lưu " + ok + "/" + picked.Count + " tem ghép" + (failed > 0 ? "; " + failed + " tem lỗi." : ".");
            if (printed.Count > 0) PrintSafe(printed);
        }

        /// <summary>Khóa idempotency: cố định theo tem + nội dung dòng (sửa SL sau khi lỗi lưu tạo khóa mới, bấm lại không lập tem đôi).</summary>
        private static string StableKey(DataRow tem, IEnumerable<KeyValuePair<string, decimal>> lines)
        {
            string raw = Txt(tem, "KEY") + "|" + string.Join("|", lines.Select(l => l.Key + "=" + ComponentTemSplitCombineRules.FormatQty(l.Value)));
            using (SHA256 sha = SHA256.Create())
                return "COMBINE-" + BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(raw))).Replace("-", string.Empty);
        }

        private string AskCombineQr(string title)
        {
            DataRow focused = _temView.GetFocusedDataRow();
            string preset = focused != null && Saved(focused) ? Txt(focused, "COMBINEQR") : string.Empty;
            string qr = Convert.ToString(XtraInputBox.Show(title, "Quét / nhập QR tem ghép (FVNG|...):", preset));
            qr = (qr ?? string.Empty).Trim();
            if (qr.Length == 0) return null;
            if (!ComponentTemSplitCombineRules.IsCombineQr(qr)) { _lblStatus.Text = "QR tem ghép không hợp lệ."; return null; }
            return ComponentTemSplitCombineRules.NormalizeCombineQr(qr);
        }

        private void ReprintCombine()
        {
            string qr = AskCombineQr("In lại tem ghép LOT");
            if (qr == null) return;
            try
            {
                DataTable data = _service.GetLotCombine(_site, qr);
                if (data == null || data.Rows.Count == 0) throw new InvalidOperationException("Không tìm thấy tem ghép.");
                if (Txt(data.Rows[0], "Status") == "VOID") throw new InvalidOperationException("Tem ghép đã bị hủy, không in lại.");
                PrintSafe(new List<DataTable> { data }, true);
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.Message, "In lại tem ghép", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void VoidCombine()
        {
            string qr = AskCombineQr("Hủy tem ghép LOT");
            if (qr == null) return;
            string reason = Convert.ToString(XtraInputBox.Show("Lý do hủy tem ghép", "Lý do:", "Lập sai tem ghép"));
            if (string.IsNullOrWhiteSpace(reason)) return;
            if (XtraMessageBox.Show(this, "Hủy tem ghép " + qr + "? Thùng được giải phóng, tem ghép đã in không dùng được nữa.",
                    "Xác nhận hủy", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _service.VoidLotCombine(_site, qr, reason.Trim(), Environment.UserName);
                foreach (DataRow tem in _temTable.Rows)
                    if (string.Equals(Txt(tem, "COMBINEQR"), qr, StringComparison.OrdinalIgnoreCase))
                        tem["TRANGTHAI"] = "Đã hủy " + Txt(tem, "COMBINENO") + ".";
                _lblStatus.Text = "Đã hủy tem ghép " + qr + ".";
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.Message, "Hủy tem ghép", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void PrintSafe(IList<DataTable> combines, bool forceReprint = false)
        {
            try { ComponentTemLabelPrinter.PrintCombines(this, combines, "Tem ghép LOT linh kiện", forceReprint); }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Tem ghép đã lưu nhưng chưa in được: " + ex.Message + "\r\nDùng IN LẠI TEM GHÉP để in lại.",
                    "In tem ghép", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        // ------------------------------------------------------------------ tiện ích

        private static string LotTem(string qr, string lotNo)
        {
            string lot, error; int tem;
            if (PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.TryParse(qr, true, out lot, out tem, out error))
                return PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.HumanText(lot, tem);
            return lotNo ?? string.Empty;
        }

        private static string Txt(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]).Trim();
        }

        private static decimal Dec(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0M : Convert.ToDecimal(row[name]);
        }

        private static int Int(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0 : Convert.ToInt32(row[name]);
        }
    }
}