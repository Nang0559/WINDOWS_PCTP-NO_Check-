using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Runtime.Versioning;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraReports.UI;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Modules.MesPlanning;
using PCTP.Shared.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Labels;
using PCTP.Shared.MesControls;
using PCTP.Shared.Models;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>
    /// TÁCH LOT / IN LẠI TEM GỐC của Giao hàng (thay UF_TACHLOT). Quét QR tem gốc "LOT+SL:ITEM:NGAYSX:SL", chia SL thành 2 hoặc 3 tem
    /// (tổng phải bằng đúng SL tem gốc) hoặc in lại nguyên tem. Dữ liệu in đi qua dbo.usp_FVN_Delivery_StageTachLotPrint →
    /// dbo.usp_FVN_Report_SplitLotLabel (migration 289): staging theo Site + máy, có nhật ký; không dùng B7R2_FCC / TMPLOTTACH.
    /// Form KHÔNG đổi tồn kho: tem con có cùng LOT gốc (khóa tồn không đổi), chỉ khác hậu tố SL.
    /// Cần thiết khi tự ghép LOT theo FIFO ném 61700 (tem cũ nhất không vừa SL cần lấy → phải tách tem rồi quét lại).
    /// </summary>
    [SupportedOSPlatform("windows")]
    public sealed class FormTachLotGiaoHang : XtraForm
    {
        private sealed class SourceRow
        {
            public TachLotSource Source;
            public int Part1, Part2, Part3;
            /// <summary>QR thùng thành phẩm (FVN-HU:...). Khác null => TÁCH THÙNG THẬT (tạo HU + QR mới), không in tem con tạm.</summary>
            public string HuQr;
            /// <summary>Thùng ghép nhiều LOT (migration 311): tách theo LOT qua chứng từ HU chung, mỗi LOT giao thành một HU mới.</summary>
            public bool MultiLot;
            public string SplitKey = Guid.NewGuid().ToString("N");
            /// <summary>Các QR sau khi đã tách thật (thùng gốc + thùng mới); có giá trị thì chỉ in lại, không tách lần nữa.</summary>
            public List<string> SplitQrs;
            /// <summary>Chứng từ tách đã in tem xong nhưng ghi sổ lỗi: lần bấm sau chỉ ghi sổ lại, không in lại, không lập chứng từ mới.</summary>
            public long PendingOperationId;
            public List<string> PendingQrs;
        }

        private readonly TextBox _scan = new TextBox { Dock = DockStyle.Fill, Font = new Font("Tahoma", 12F, FontStyle.Bold) };
        private readonly ListView _list = new ListView
        {
            Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, GridLines = true, HideSelection = false, MultiSelect = false
        };
        private readonly RadioButton _two = new RadioButton { Text = "Tách thành 2 tem", Checked = true, AutoSize = true };
        private readonly RadioButton _three = new RadioButton { Text = "Tách thành 3 tem", AutoSize = true };
        private readonly TextBox _q1 = QtyBox();
        private readonly TextBox _q2 = QtyBox();
        private readonly TextBox _q3 = QtyBox();
        private readonly Label _status = new Label { Dock = DockStyle.Bottom, Height = 28, Padding = new Padding(8, 6, 0, 0) };
        private bool _busy;
        private readonly bool _handlingUnitOnly;

        public FormTachLotGiaoHang() : this(false) { }

        /// <summary>Điểm vào kiến trúc HU: chỉ chấp nhận QR HU thành phẩm, không chạy staging tem LOT rời cũ.</summary>
        public FormTachLotGiaoHang(bool handlingUnitOnly)
        {
            _handlingUnitOnly = handlingUnitOnly;
            Text = handlingUnitOnly ? "Tách HU thành phẩm / In tem mới" : "Tách LOT / In tem Ghép LOT";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1200, 680);
            BuildUi();
            SetStatus(handlingUnitOnly ? "Quét QR HU thành phẩm đang ở trạng thái được phép tách. Hệ thống tạo tem HU mới và ghi nhận vòng đời." : "Quét QR tem gốc (4 phần: LOT+SL:MÃ HÀNG:NGÀY SX:SL).", false);
        }

        private static TextBox QtyBox()
        {
            return new TextBox { Dock = DockStyle.Top, Font = new Font("Tahoma", 13F, FontStyle.Bold), TextAlign = HorizontalAlignment.Center, Height = 34 };
        }

        private void BuildUi()
        {
            _list.Columns.Add(new ColumnHeader { Name = "Seq", Text = "Seq", Width = 50 });
            _list.Columns.Add(new ColumnHeader { Name = "LotNo", Text = "LotNo", Width = 230 });
            _list.Columns.Add(new ColumnHeader { Name = "ItemCode", Text = "ItemCode", Width = 190 });
            _list.Columns.Add(new ColumnHeader { Name = "ProductionDate", Text = "ProductionDate", Width = 110 });
            _list.Columns.Add(new ColumnHeader { Name = "OriginalQty", Text = "OriginalQty", Width = 100 });
            _list.Columns.Add(new ColumnHeader { Name = "Part1Qty", Text = "Part1Qty", Width = 90 });
            _list.Columns.Add(new ColumnHeader { Name = "Part2Qty", Text = "Part2Qty", Width = 90 });
            _list.Columns.Add(new ColumnHeader { Name = "Part3Qty", Text = "Part3Qty", Width = 90 });
            FvnGridLocalizer.Attach(_list);
            _list.SelectedIndexChanged += (s, e) => LoadSelected();

            var scanRow = new TableLayoutPanel { Dock = DockStyle.Top, Height = 44, ColumnCount = 2, Padding = new Padding(8, 6, 8, 0) };
            scanRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 140));
            scanRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            scanRow.Controls.Add(new Label { Text = "QR TEM GỐC", Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft, Font = new Font("Tahoma", 9F, FontStyle.Bold) }, 0, 0);
            scanRow.Controls.Add(_scan, 1, 0);
            _scan.KeyDown += ScanKeyDown;

            var mode = new GroupBox { Text = "HÌNH THỨC TÁCH", Dock = DockStyle.Fill, Padding = new Padding(8) };
            _two.Location = new Point(14, 28); _three.Location = new Point(14, 58);
            mode.Controls.Add(_two); mode.Controls.Add(_three);
            _two.CheckedChanged += (s, e) => ModeChanged(s);
            _three.CheckedChanged += (s, e) => ModeChanged(s);

            var editor = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 1 };
            editor.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 200));
            for (int i = 0; i < 3; i++) editor.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 33.3F));
            editor.Controls.Add(mode, 0, 0);
            editor.Controls.Add(Card("TEM CON 1", _q1), 1, 0);
            editor.Controls.Add(Card("TEM CON 2 (tự động nếu tách 2)", _q2), 2, 0);
            editor.Controls.Add(Card("TEM CON 3 (phần còn lại)", _q3), 3, 0);
            _q3.ReadOnly = true;
            _q2.ReadOnly = true;
            _q1.KeyPress += DigitsOnly; _q2.KeyPress += DigitsOnly;
            _q1.TextChanged += (s, e) => Recalculate();
            _q2.TextChanged += (s, e) => Recalculate();

            var actions = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 52, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(8) };
            actions.Controls.Add(MakeButton("IN TEM", 140, (s, e) => Run(PrintSplit)));
            actions.Controls.Add(MakeButton("XÓA DÒNG", 110, (s, e) => DeleteSelected()));
            actions.Controls.Add(MakeButton("CẬP NHẬT SỐ LƯỢNG", 180, (s, e) => ApplyQuantities(true)));
            actions.Controls.Add(MakeButton("IN LẠI TEM GỐC", 160, (s, e) => Run(PrintReprint)));
            actions.Controls.Add(MakeButton("SỔ VÒNG ĐỜI HU", 150, (s, e) => Run(OpenLifecycle)));

            var bottom = new Panel { Dock = DockStyle.Bottom, Height = 170 };
            bottom.Controls.Add(editor);
            bottom.Controls.Add(actions);

            this.Controls.Add(_list);
            this.Controls.Add(bottom);
            this.Controls.Add(scanRow);
            this.Controls.Add(_status);
            Shown += (s, e) => _scan.Focus();
        }

        private static GroupBox Card(string title, TextBox box)
        {
            var group = new GroupBox { Text = title, Dock = DockStyle.Fill, Padding = new Padding(8) };
            group.Controls.Add(box);
            return group;
        }

        private static Button MakeButton(string text, int width, EventHandler click)
        {
            var b = new Button { Text = text, Width = width, Height = 36, Font = new Font("Tahoma", 9F, FontStyle.Bold) };
            b.Click += click;
            return b;
        }

        private int Parts { get { return _three.Checked ? 3 : 2; } }

        // ------------------------------------------------------------------ quét
        private void ScanKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode != Keys.Enter) return;
            e.Handled = true; e.SuppressKeyPress = true;
            string raw = _scan.Text.Trim();
            if (raw.Length == 0) return;
            try
            {
                if (_handlingUnitOnly)
                {
                    string qrGateError;
                    if (!PCTP.Shared.HuDomainProfile.For(PCTP.Shared.HuDomain.FinishedGood).AcceptsQr(raw, out qrGateError))
                        throw new FormatException(qrGateError);
                }
                if (FgCartonService.IsCartonQr(raw)) { AddCartonSource(raw); return; }
                if (_handlingUnitOnly)
                    throw new FormatException("Chức năng này chỉ xử lý QR HU thành phẩm đã được tạo và quản lý trong MES. Không nhận QR LOT rời theo quy trình cũ.");
                TachLotQrInfo info = QRCodeParser.ParseTachLotQr(raw);
                int qty;
                if (!int.TryParse(info.SlTemFccRaw, NumberStyles.None, CultureInfo.InvariantCulture, out qty) || qty < 1 || qty > TachLotRules.MaxQty)
                    throw new FormatException("Số lượng tem gốc phải từ 1 đến " + TachLotRules.MaxQty + ".");
                foreach (ListViewItem existing in _list.Items)
                {
                    TachLotSource s = ((SourceRow)existing.Tag).Source;
                    if (string.Equals(s.LotBase, info.LotNo, StringComparison.OrdinalIgnoreCase)
                        && string.Equals(s.ItemCode, info.ItemCode, StringComparison.OrdinalIgnoreCase) && s.Qty == qty)
                        throw new FormatException("Tem gốc này đã có trong danh sách (cùng LOT, mã hàng và số lượng).");
                }
                var row = new SourceRow { Source = new TachLotSource { LotBase = info.LotNo, ItemCode = info.ItemCode, NgaySx = info.NgaySX, Qty = qty } };
                var item = new ListViewItem((_list.Items.Count + 1).ToString(CultureInfo.InvariantCulture)) { Tag = row };
                for (int i = 0; i < 7; i++) item.SubItems.Add(string.Empty);
                _list.Items.Add(item);
                RefreshRow(item);
                item.Selected = true;
                _scan.Clear();
                SetStatus("Đã thêm tem gốc " + info.LotNo + " — SL " + qty + ". Nhập SL tem con 1 rồi bấm CẬP NHẬT SỐ LƯỢNG.", false);
            }
            catch (FormatException ex)
            {
                SetStatus(ex.Message, true);
                MessageBox.Show(ex.Message, "QR tách LOT không hợp lệ", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                _scan.SelectAll();
            }
            _scan.Focus();
        }

        /// <summary>Quét QR thùng FG: SL hiệu lực lấy từ DB (đã trừ các lần tách trước). Chỉ thùng tự do mới tách được.</summary>
        private void AddCartonSource(string raw)
        {
            string site = AppSettingsSiteContext.Default.SiteCode;
            DataRow carton = FgCartonService.GetCarton(site, raw);
            if (carton == null) throw new FormatException("QR thùng không có trong Site này.");
            if (!Convert.ToBoolean(carton["IsFree"]))
                throw new FormatException("Thùng không tách được: chưa SEALED, đã giao / bị claim, đang trong tem ghép chưa dùng hoặc chưa được kho nhận đủ.");
            int qty = Convert.ToInt32(Convert.ToDecimal(carton["EffectiveQty"]));
            if (qty < 2 || qty > TachLotRules.MaxQty)
                throw new FormatException("SL thùng phải từ 2 đến " + TachLotRules.MaxQty + " mới tách được.");
            foreach (ListViewItem existing in _list.Items)
                if (string.Equals(((SourceRow)existing.Tag).HuQr, raw.Trim(), StringComparison.OrdinalIgnoreCase))
                    throw new FormatException("Thùng này đã có trong danh sách.");
            string lot = Convert.ToString(carton["InternalLotNo"]);
            bool multiLot = carton.Table.Columns.Contains("LotCount") && carton["LotCount"] != DBNull.Value
                            && Convert.ToInt32(carton["LotCount"], CultureInfo.InvariantCulture) > 1;
            var row = new SourceRow
            {
                MultiLot = multiLot,
                HuQr = raw.Trim(),
                Source = new TachLotSource
                {
                    LotBase = lot,
                    ItemCode = Convert.ToString(carton["PartNo"]),
                    NgaySx = lot.Length >= 6 ? lot.Substring(4, 2) + "/" + lot.Substring(2, 2) + "/" + lot.Substring(0, 2) : string.Empty,
                    Qty = qty
                }
            };
            var item = new ListViewItem((_list.Items.Count + 1).ToString(CultureInfo.InvariantCulture)) { Tag = row };
            for (int i = 0; i < 7; i++) item.SubItems.Add(string.Empty);
            _list.Items.Add(item);
            RefreshRow(item);
            item.Selected = true;
            _scan.Clear();
            SetStatus(multiLot
                ? "Thùng ghép nhiều LOT " + lot + " — SL " + qty + ". Bấm IN TEM để chọn số lượng lấy theo từng LOT; mỗi LOT giao tạo một HU mới riêng, phần còn lại thành HU mới."
                : "Thùng " + lot + " — SL " + qty + ". Bấm IN TEM: tạo chứng từ tách, in tem MỚI cho mọi phần rồi mới khóa thùng gốc.", false);
            _scan.Focus();
        }

        // ------------------------------------------------------------------ chia số lượng
        private static void DigitsOnly(object sender, KeyPressEventArgs e)
        {
            if (!char.IsControl(e.KeyChar) && !char.IsDigit(e.KeyChar)) e.Handled = true;
        }

        private SourceRow Selected()
        {
            return _list.SelectedItems.Count == 0 ? null : (SourceRow)_list.SelectedItems[0].Tag;
        }

        private void ModeChanged(object sender)
        {
            RadioButton rb = sender as RadioButton;
            if (rb == null || !rb.Checked || _busy) return;
            _q2.ReadOnly = !_three.Checked;
            Recalculate();
        }

        private void Recalculate()
        {
            if (_busy) return;
            SourceRow row = Selected();
            if (row == null) return;
            int first;
            if (!int.TryParse(_q1.Text, NumberStyles.None, CultureInfo.InvariantCulture, out first)) first = 0;
            int second;
            int? secondOpt = _three.Checked && int.TryParse(_q2.Text, NumberStyles.None, CultureInfo.InvariantCulture, out second) ? second : (int?)null;
            int[] parts = TachLotRules.SplitQuantities(row.Source.Qty, Parts, first, secondOpt);
            _busy = true;
            try
            {
                if (parts == null) { _q2.Text = string.Empty; _q3.Text = string.Empty; return; }
                _q2.Text = parts[1].ToString(CultureInfo.InvariantCulture);
                _q3.Text = parts.Length > 2 ? parts[2].ToString(CultureInfo.InvariantCulture) : "0";
            }
            finally { _busy = false; }
        }

        private void ApplyQuantities(bool announce)
        {
            SourceRow row = Selected();
            if (row == null) { SetStatus("Chưa chọn tem gốc trong danh sách.", true); return; }
            int first;
            if (!int.TryParse(_q1.Text, NumberStyles.None, CultureInfo.InvariantCulture, out first))
            {
                SetStatus("Nhập số lượng tem con 1.", true);
                return;
            }
            int second;
            int? secondOpt = _three.Checked && int.TryParse(_q2.Text, NumberStyles.None, CultureInfo.InvariantCulture, out second) ? second : (int?)null;
            int[] parts = TachLotRules.SplitQuantities(row.Source.Qty, Parts, first, secondOpt);
            string error = parts == null ? "Số lượng tem con 1 không được vượt số lượng tem gốc (" + row.Source.Qty + ")." : TachLotRules.ValidateSplit(row.Source.Qty, parts);
            if (error != null) { SetStatus(error, true); if (announce) MessageBox.Show(error, "Số lượng tách không hợp lệ", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
            row.Part1 = parts[0]; row.Part2 = parts[1]; row.Part3 = parts.Length > 2 ? parts[2] : 0;
            RefreshRow(_list.SelectedItems[0]);
            if (announce) SetStatus("Đã cập nhật: " + string.Join(" + ", Array.ConvertAll(parts, p => p.ToString(CultureInfo.InvariantCulture))) + " = " + row.Source.Qty + ".", false);
        }

        private void LoadSelected()
        {
            SourceRow row = Selected();
            _busy = true;
            try
            {
                if (row == null) { _q1.Text = _q2.Text = _q3.Text = string.Empty; return; }
                _q1.Text = row.Part1 > 0 ? row.Part1.ToString(CultureInfo.InvariantCulture) : string.Empty;
                _q2.Text = row.Part2 > 0 ? row.Part2.ToString(CultureInfo.InvariantCulture) : string.Empty;
                _q3.Text = row.Part3 > 0 ? row.Part3.ToString(CultureInfo.InvariantCulture) : string.Empty;
            }
            finally { _busy = false; }
        }

        private static void RefreshRow(ListViewItem item)
        {
            SourceRow row = (SourceRow)item.Tag;
            item.SubItems[1].Text = row.Source.LotBase;
            item.SubItems[2].Text = row.Source.ItemCode;
            item.SubItems[3].Text = row.Source.NgaySx;
            item.SubItems[4].Text = row.Source.Qty.ToString(CultureInfo.InvariantCulture);
            item.SubItems[5].Text = row.Part1.ToString(CultureInfo.InvariantCulture);
            item.SubItems[6].Text = row.Part2.ToString(CultureInfo.InvariantCulture);
            item.SubItems[7].Text = row.Part3.ToString(CultureInfo.InvariantCulture);
        }

        private void DeleteSelected()
        {
            if (_list.SelectedItems.Count == 0) { SetStatus("Chưa chọn dòng nào để xóa.", true); return; }
            ListViewItem item = _list.SelectedItems[0];
            if (MessageBox.Show("Xóa tem gốc " + item.SubItems[1].Text + " khỏi danh sách?", "Xác nhận", MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return;
            _list.Items.Remove(item);
            for (int i = 0; i < _list.Items.Count; i++) _list.Items[i].SubItems[0].Text = (i + 1).ToString(CultureInfo.InvariantCulture);
        }

        // ------------------------------------------------------------------ in
        private void Run(Action action)
        {
            try { action(); }
            catch (Exception ex)
            {
                SetStatus(ex.GetBaseException().Message, true);
                MessageBox.Show(ex.GetBaseException().Message, "Thao tác không thành công", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private void PrintSplit()
        {
            if (_list.Items.Count == 0) throw new InvalidOperationException("Chưa có tem gốc nào. Quét QR tem gốc trước.");
            ApplyQuantities(false);   // lấy số đang nhập cho dòng đang chọn (nếu hợp lệ)
            var lines = new List<TachLotLine>();
            foreach (ListViewItem item in _list.Items)
            {
                SourceRow row = (SourceRow)item.Tag;
                if (row.HuQr != null) continue;   // thùng thật xử lý ở PrintCartons
                var parts = new List<int> { row.Part1, row.Part2 };
                if (_three.Checked) parts.Add(row.Part3);
                string error = TachLotRules.ValidateSplit(row.Source.Qty, parts);
                if (error != null)
                    throw new InvalidOperationException("Tem gốc dòng " + item.SubItems[0].Text + " (" + row.Source.LotBase + "): " + error
                        + " Nhập SL tem con và bấm CẬP NHẬT SỐ LƯỢNG.");
                foreach (TachLotLine l in TachLotRules.BuildSplit(lines.Count + 1, row.Source, parts)) lines.Add(l);
            }
            PrintCartons();
            if (lines.Count > 0) Print(lines, "tách LOT");
        }

        /// <summary>
        /// Tách thùng thật qua chứng từ HU chung (MES.FVN_HandlingUnitOperation): MỌI phần là HU mới có QR mới, thùng gốc bị khóa (RETIRED)
        /// khi chứng từ được ghi sổ, và chỉ ghi sổ sau khi tem mới đã in xong. Đã tách xong thì bấm IN TEM lần nữa chỉ in lại (REPRINT).
        /// </summary>
        private void PrintCartons()
        {
            string site = AppSettingsSiteContext.Default.SiteCode;
            var qrs = new List<string>();
            int splitNow = 0;
            foreach (ListViewItem item in _list.Items)
            {
                SourceRow row = (SourceRow)item.Tag;
                if (row.HuQr == null) continue;
                if (row.SplitQrs == null)
                {
                    if (row.MultiLot)
                    {
                        row.SplitQrs = SplitMultiLotThroughHuOperation(site, row);
                        splitNow += row.SplitQrs.Count;
                        continue;
                    }
                    var parts = new List<int> { row.Part1, row.Part2 };
                    if (_three.Checked) parts.Add(row.Part3);
                    string error = TachLotRules.ValidateSplit(row.Source.Qty, parts);
                    if (error != null)
                        throw new InvalidOperationException("Thùng dòng " + item.SubItems[0].Text + " (" + row.Source.LotBase + "): " + error
                            + " Nhập SL tem con và bấm CẬP NHẬT SỐ LƯỢNG.");
                    row.SplitQrs = SplitThroughHuOperation(site, row, parts);
                    splitNow += row.SplitQrs.Count;   // tem mới đã in trong chứng từ: không in lại
                    continue;
                }
                qrs.AddRange(row.SplitQrs);
            }
            if (qrs.Count == 0)
            {
                if (splitNow > 0) SetStatus("Đã tách thùng: " + splitNow + " thùng mới đã in tem; thùng gốc đã khóa.", false);
                return;
            }
            PrintCartonLabels(site, qrs, "in lại tem thùng đã tách");
        }

        /// <summary>
        /// Tách HU nhiều LOT theo số lượng giao của từng LOT: phần giao và phần còn lại đều là HU mới.
        /// Tem mới phải in/xác nhận trước khi ghi sổ; nếu ghi sổ lỗi thì lần bấm sau chỉ POST lại, không in hoặc lập chứng từ mới.
        /// </summary>
        private List<string> SplitMultiLotThroughHuOperation(string site, SourceRow row)
        {
            if (row.PendingOperationId > 0)
            {
                HandlingUnitOperationService.Post(row.PendingOperationId);
                List<string> pending = row.PendingQrs ?? new List<string>();
                row.PendingOperationId = 0; row.PendingQrs = null;
                return pending;
            }

            DataTable lots = HandlingUnitOperationService.LoadLotContents(site, row.HuQr);
            if (lots == null || lots.Rows.Count < 2)
                throw new InvalidOperationException("Không đọc được ít nhất hai LOT của HU ghép " + row.HuQr + ".");

            // Mỗi LOT lấy đi thành một HU giao riêng (hỗ trợ cả khách Pairing=LOT);
            // phần còn lại là một HU mới, có thể vẫn mang nhiều LOT.
            var parts = new List<IDictionary<long, decimal>>();
            var remainder = new Dictionary<long, decimal>();
            foreach (DataRow lot in lots.Rows)
            {
                long lotId = Convert.ToInt64(lot["MaterialLotId"], CultureInfo.InvariantCulture);
                string lotNo = Convert.ToString(lot["LotNo"], CultureInfo.InvariantCulture);
                decimal packed = Convert.ToDecimal(lot["PackedQty"], CultureInfo.InvariantCulture);
                string input = XtraInputBox.Show(
                    "LOT " + lotNo + " có " + packed.ToString("#,##0.######", CultureInfo.CurrentCulture)
                    + ". Nhập số lượng lấy để giao (0 đến " + packed.ToString("#,##0.######", CultureInfo.CurrentCulture) + "):",
                    "Tách HU nhiều LOT theo LOT", "0");
                if (input == null) throw new OperationCanceledException("Đã hủy thao tác tách HU nhiều LOT.");
                decimal take;
                if (!decimal.TryParse(input.Trim(), NumberStyles.Number, CultureInfo.CurrentCulture, out take)
                    && !decimal.TryParse(input.Trim(), NumberStyles.Number, CultureInfo.InvariantCulture, out take))
                    throw new InvalidOperationException("Số lượng lấy của LOT " + lotNo + " không hợp lệ.");
                if (take < 0m || take > packed)
                    throw new InvalidOperationException("Số lượng lấy của LOT " + lotNo + " phải từ 0 đến " + packed.ToString(CultureInfo.InvariantCulture) + ".");
                if (take > 0m) parts.Add(new Dictionary<long, decimal> { { lotId, take } });
                decimal rest = packed - take;
                if (rest > 0m) remainder.Add(lotId, rest);
            }

            if (parts.Count == 0)
                throw new InvalidOperationException("Không có LOT nào được chọn để giao; HU nguồn được giữ nguyên.");
            if (remainder.Count > 0) parts.Add(remainder);
            if (parts.Count < 2)
                throw new InvalidOperationException("Không tạo được ít nhất hai HU đầu ra; HU nguồn được giữ nguyên.");
            if (parts.Count > HandlingUnitOperationService.MaxSplitParts)
                throw new InvalidOperationException("Số HU đầu ra vượt giới hạn " + HandlingUnitOperationService.MaxSplitParts
                    + ". Hãy giảm số LOT lấy trong một lần tách hoặc chia thành nhiều đợt.");
            string template = TachLotPrintService.IsYmvnPart(site, row.Source.ItemCode) ? "GHEPLOT_YMVN" : "GHEPLOT";
            HandlingUnitOperationDraft draft;
            try
            {
                draft = HandlingUnitOperationService.DraftSplitByLot(
                    site, row.HuQr, parts, "Giao hàng một phần HU nhiều LOT: tách theo từng LOT",
                    row.SplitKey, template, LabelLayoutStore.GetVersion(template));
            }
            catch
            {
                // DraftSplitByLot tự hủy DRAFT nếu lỗi sau khi tạo; retry phải dùng khóa mới.
                row.SplitKey = Guid.NewGuid().ToString("N");
                throw;
            }
            if (draft.Outputs.Count != 2)
            {
                AbandonDraft(row, draft.OperationId, "Chứng từ tách HU nhiều LOT không có đúng 2 HU đầu ra.");
                throw new InvalidOperationException("Chứng từ tách HU nhiều LOT không có đúng 2 HU đầu ra.");
            }

            List<string> qrs = draft.OutputQrs.ToList();
            bool printed;
            try { printed = PrintPendingHuLabels(site, draft, template); }
            catch
            {
                AbandonDraft(row, draft.OperationId, "Lỗi in tem HU nhiều LOT; hủy chứng từ, HU nguồn giữ nguyên.");
                throw;
            }
            if (!printed)
            {
                AbandonDraft(row, draft.OperationId, "Tem HU nhiều LOT chưa in xong; hủy chứng từ, HU nguồn giữ nguyên.");
                throw new InvalidOperationException("Chưa in xong tem HU nhiều LOT; chứng từ đã hủy và HU nguồn giữ nguyên.");
            }

            row.PendingOperationId = draft.OperationId;
            row.PendingQrs = qrs;
            HandlingUnitOperationService.Post(draft.OperationId);
            row.PendingOperationId = 0; row.PendingQrs = null;
            return qrs;
        }

        /// <summary>
        /// Lập chứng từ SPLIT DRAFT (tem mới ở trạng thái chờ in) → in tem → xác nhận in xong → ghi sổ. Không in được thì hủy chứng từ,
        /// thùng gốc giữ nguyên. Trả về QR các thùng mới.
        /// </summary>
        private List<string> SplitThroughHuOperation(string site, SourceRow row, IList<int> parts)
        {
            if (row.PendingOperationId > 0)
            {
                HandlingUnitOperationService.Post(row.PendingOperationId);
                List<string> done = row.PendingQrs ?? new List<string>();
                row.PendingOperationId = 0; row.PendingQrs = null;
                return done;
            }

            string template = TachLotPrintService.IsYmvnPart(site, row.Source.ItemCode) ? "GHEPLOT_YMVN" : "GHEPLOT";
            HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftSplit(
                site, row.HuQr, parts.Select(p => (decimal)p).ToList(), "Giao thiếu thùng: tách thùng khi giao hàng",
                row.SplitKey, template, LabelLayoutStore.GetVersion(template));
            if (draft.Outputs.Count != parts.Count)
            {
                AbandonDraft(row, draft.OperationId, "Chứng từ tách không đủ số thùng mới.");
                throw new InvalidOperationException("Chứng từ tách không đủ " + parts.Count + " thùng mới.");
            }
            List<string> qrs = draft.OutputQrs.ToList();

            bool printed;
            try { printed = PrintPendingHuLabels(site, draft, template); }
            catch
            {
                AbandonDraft(row, draft.OperationId, "Lỗi khi in tem mới; hủy chứng từ tách, thùng gốc giữ nguyên.");
                throw;
            }
            if (!printed)
            {
                AbandonDraft(row, draft.OperationId, "Tem mới chưa in xong; hủy chứng từ tách, thùng gốc giữ nguyên.");
                throw new InvalidOperationException("Chưa in xong tem mới: đã hủy chứng từ, thùng gốc giữ nguyên.");
            }

            row.PendingOperationId = draft.OperationId; row.PendingQrs = qrs;
            HandlingUnitOperationService.Post(draft.OperationId);
            row.PendingOperationId = 0; row.PendingQrs = null;
            return qrs;
        }

        /// <summary>Hủy chứng từ DRAFT và đổi khóa chống gửi lặp để lần sau lập chứng từ mới.</summary>
        private static void AbandonDraft(SourceRow row, long operationId, string reason)
        {
            try { HandlingUnitOperationService.Cancel(operationId, reason); }
            catch { /* chứng từ có thể đã terminal; quản trị đối soát */ }
            row.SplitKey = Guid.NewGuid().ToString("N");
        }

        /// <summary>
        /// In các tem đang chờ (ORIGINAL, REQUESTED) do chứng từ tách tạo sẵn, không tạo yêu cầu in thứ hai. true khi người vận hành xác nhận
        /// đã in đủ. Tem đã PRINTED ở lần thử trước (cùng khóa) không in lại.
        /// </summary>
        private static bool PrintPendingHuLabels(string site, HandlingUnitOperationDraft draft, string template)
        {
            List<HandlingUnitOperationOutput> toPrint = draft.Outputs.Where(o => o.PendingPrintId.HasValue).ToList();
            if (toPrint.Count == 0) return true;

            IList<string> qrs = toPrint.Select(o => o.QrPayload).ToList();
            DataTable data = FgCartonService.LabelData(site, qrs);
            if (data == null || data.Rows.Count != toPrint.Count)
                throw new InvalidOperationException("Chỉ đọc được " + (data == null ? 0 : data.Rows.Count) + "/" + toPrint.Count + " tem thùng mới; kiểm tra QR thùng.");
            string version = LabelLayoutStore.GetVersion(template);
            for (int i = 0; i < toPrint.Count; i++)
            {
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(toPrint[i].QrPayload);
                DataRow pending = history.Rows.Cast<DataRow>().FirstOrDefault(r => history.Columns.Contains("LabelPrintId")
                    && Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture) == toPrint[i].PendingPrintId.Value);
                if (pending == null
                    || !string.Equals(Convert.ToString(pending["PrintStatus"]), "REQUESTED", StringComparison.OrdinalIgnoreCase)
                    || !string.Equals(Convert.ToString(pending["LabelTemplateCode"]), template, StringComparison.OrdinalIgnoreCase)
                    || !string.Equals(Convert.ToString(pending["LabelTemplateVersion"]), version, StringComparison.Ordinal))
                    throw new InvalidOperationException("Yêu cầu in tem của thùng " + toPrint[i].QrPayload
                        + " không còn REQUESTED hoặc đã đổi mẫu / phiên bản mẫu tem.");
            }

            var printIds = toPrint.Select(o => o.PendingPrintId.Value).ToList();
            try
            {
                bool previewed = false;
                using (XtraReport report = BuildReport(site, BuildLines(data), data))
                {
                    var tool = new ReportPrintTool(report);
                    tool.PrintingSystem.EndPrint += (s, e) => previewed = true;
                    tool.ShowPreviewDialog();
                }
                if (!previewed)
                {
                    CompleteHuPrints(printIds, "CANCELLED", null, Environment.MachineName, null);
                    return false;
                }
                bool confirmed = XtraMessageBox.Show("Máy in đã in đủ " + toPrint.Count + " tem thùng mới và QR đọc được chưa?",
                    "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (confirmed)
                    CompleteHuPrints(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName, null);
                else
                    CompleteHuPrints(printIds, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận tem in thiếu hoặc QR không đọc được.");
                return confirmed;
            }
            catch (Exception ex)
            {
                try { CompleteHuPrints(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* giữ nguyên trạng thái để quản trị đối soát */ }
                throw new InvalidOperationException("Không hoàn tất in tem thùng mới: " + ex.Message, ex);
            }
        }

        /// <summary>Dựng và mở xem trước tem các thùng theo QR (tem thùng thật, QR = QR thùng). Dùng chung với luồng IN ghép LOT.</summary>
        internal static int PreviewCartonLabels(IList<string> qrs)
        {
            string site = AppSettingsSiteContext.Default.SiteCode;
            DataTable data = FgCartonService.LabelData(site, qrs);
            var lines = new List<TachLotLine>();
            int stt = 0;
            foreach (DataRow r in data.Rows)
                lines.Add(new TachLotLine
                {
                    Stt = ++stt,
                    PartNo = Convert.ToString(r["ItemCode"]),
                    LotFull = Convert.ToString(r["ItemLotCode"]),
                    Qty = Convert.ToInt32(Convert.ToDecimal(r["Quantity9"])),
                    SourceLotNo = string.Empty,
                    SourceQty = 0
                });
            PrintHandlingUnitLabels(site, qrs, data, "tách thùng thật");
            return lines.Count;
        }

        private void PrintCartonLabels(string site, IList<string> qrs, string what)
        {
            DataTable data = FgCartonService.LabelData(site, qrs);
            var lines = new List<TachLotLine>();
            int stt = 0;
            foreach (DataRow r in data.Rows)
                lines.Add(new TachLotLine
                {
                    Stt = ++stt,
                    PartNo = Convert.ToString(r["ItemCode"]),
                    LotFull = Convert.ToString(r["ItemLotCode"]),
                    Qty = Convert.ToInt32(Convert.ToDecimal(r["Quantity9"])),
                    SourceLotNo = string.Empty,
                    SourceQty = 0
                });
            PrintHandlingUnitLabels(site, qrs, data, what);
            SetStatus("Đã xử lý " + lines.Count + " tem thùng (" + what + ").", false);
        }

        private void PrintReprint()
        {
            ListViewItem item = _list.SelectedItems.Count > 0 ? _list.SelectedItems[0] : (_list.Items.Count == 1 ? _list.Items[0] : null);
            if (item == null) throw new InvalidOperationException("Vui lòng quét và chọn một tem gốc trong danh sách để in lại.");
            SourceRow picked = (SourceRow)item.Tag;
            if (picked.HuQr != null)   // thùng thật: in lại tem với SL hiệu lực hiện tại, không đổi dữ liệu
            {
                PrintCartonLabels(AppSettingsSiteContext.Default.SiteCode, new List<string> { picked.HuQr }, "in lại tem thùng");
                return;
            }
            Print(TachLotRules.BuildReprint(1, ((SourceRow)item.Tag).Source), "in lại tem gốc");
        }

        private void Print(IList<TachLotLine> lines, string what)
        {
            string site = AppSettingsSiteContext.Default.SiteCode;
            DataTable data = TachLotPrintService.StageAndLoad(site, Environment.MachineName, lines);
            XtraReport report = BuildReport(site, lines, data);
            new ReportPrintTool(report).ShowPreviewDialog();
            SetStatus("Đã dựng " + lines.Count + " tem (" + what + ").", false);
        }

        private static void PrintHandlingUnitLabels(string site, IList<string> qrs, DataTable data, string purposeText)
        {
            if (data == null || data.Rows.Count == 0) throw new InvalidOperationException("Không có dữ liệu tem HU để in.");
            if (!data.Columns.Contains("QRCODE")) throw new InvalidOperationException("Dataset tem HU thiếu cột QRCODE.");
            bool ymvn = TachLotPrintService.IsYmvnPart(site, Convert.ToString(data.Rows[0]["ItemCode"]));
            string templateCode = ymvn ? "GHEPLOT_YMVN" : "GHEPLOT";

            var rows = new List<Tuple<string, long?, bool>>();
            bool hasPriorPrint = false;
            foreach (DataRow row in data.Rows)
            {
                string qr = Convert.ToString(row["QRCODE"]);
                if (string.IsNullOrWhiteSpace(qr)) throw new InvalidOperationException("Dataset có dòng thiếu QR HU.");
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(qr);
                long? prior = null;
                if (history.Columns.Contains("LabelPrintId") && history.Columns.Contains("PrintStatus"))
                    foreach (DataRow h in history.Rows)
                        if (string.Equals(Convert.ToString(h["PrintStatus"]), "PRINTED", StringComparison.OrdinalIgnoreCase))
                        {
                            prior = Convert.ToInt64(h["LabelPrintId"], CultureInfo.InvariantCulture);
                            break;
                        }
                bool needsReprint = prior.HasValue || HandlingUnitLabelService.NeedsReprint(history);
                if (needsReprint) hasPriorPrint = true;
                rows.Add(Tuple.Create(qr, prior, needsReprint));
            }

            string reason = null;
            string disposition = null;
            if (hasPriorPrint)
            {
                reason = XtraInputBox.Show(
                    "Mã lý do cho các tem đã in: DAMAGED / FADED / UNREADABLE / LOST / PRINT_ERROR / OTHER",
                    "In lại tem thùng", "DAMAGED");
                if (string.IsNullOrWhiteSpace(reason)) return;
                reason = reason.Trim().ToUpperInvariant();
                if (!new[] { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" }.Contains(reason))
                    throw new InvalidOperationException("Mã lý do in lại không hợp lệ.");
                disposition = XtraInputBox.Show(
                    "Cách xử lý tem cũ: REMOVED / DESTROYED / LOST / NOT_PRESENT / LEGACY_UNKNOWN (chỉ tem legacy)",
                    "Xử lý tem cũ", "REMOVED");
                if (string.IsNullOrWhiteSpace(disposition)) return;
                disposition = disposition.Trim().ToUpperInvariant();
                if (!new[] { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" }.Contains(disposition))
                    throw new InvalidOperationException("Cách xử lý tem cũ không hợp lệ.");
            }

            var printIds = new List<long>();
            try
            {
                foreach (Tuple<string, long?, bool> item in rows)
                {
                    bool reprint = item.Item3;
                    DataTable request = HandlingUnitLabelService.RequestLabelPrint(
                        item.Item1, reprint ? "REPRINT" : "ORIGINAL", reprint ? reason : null,
                        reprint ? disposition : null, item.Item2, templateCode,
                        LabelLayoutStore.GetVersion(templateCode), 1,
                        "FG-HU-LABEL-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1) throw new InvalidOperationException("Không nhận được yêu cầu in cho QR " + item.Item1 + ".");
                    printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                using (XtraReport report = BuildReport(site, BuildLines(data), data))
                {
                    bool printed = false;
                    var tool = new ReportPrintTool(report);
                    tool.PrintingSystem.EndPrint += (s, e) => printed = true;
                    tool.ShowPreviewDialog();
                    if (printed)
                    {
                        string printer = HandlingUnitLabelService.GetDefaultPrinterName();
                        CompleteHuPrints(printIds, "PRINTED", printer, Environment.MachineName, null);
                    }
                    else
                        CompleteHuPrints(printIds, "CANCELLED", null, Environment.MachineName, null);
                }
            }
            catch (Exception ex)
            {
                try { CompleteHuPrints(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* giữ nguyên kết quả đã terminal hoặc yêu cầu REQUESTED để quản trị đối soát */ }
                throw new InvalidOperationException("Không hoàn tất in tem HU (" + purposeText + "): " + ex.Message, ex);
            }
        }

        private static List<TachLotLine> BuildLines(DataTable data)
        {
            var lines = new List<TachLotLine>();
            int stt = 0;
            foreach (DataRow row in data.Rows)
                lines.Add(new TachLotLine
                {
                    Stt = ++stt,
                    PartNo = Convert.ToString(row["ItemCode"]),
                    LotFull = Convert.ToString(row["ItemLotCode"]),
                    Qty = Convert.ToInt32(Convert.ToDecimal(row["Quantity9"])),
                    SourceLotNo = string.Empty,
                    SourceQty = 0
                });
            return lines;
        }

        private static void CompleteHuPrints(IEnumerable<long> ids, string status, string printer, string workstation, string failure)
        {
            foreach (long id in ids)
                HandlingUnitLabelService.CompleteLabelPrint(id, status, printer, workstation, failure);
        }

        /// <summary>Khách YMVN: mẫu GHEPLOT_YMVN, Gear điền vào cột Model (giống FormGhepLotThuCong); khách khác: mẫu GHEPLOT.</summary>
        private static XtraReport BuildReport(string site, IList<TachLotLine> lines, DataTable data)
        {
            // Thùng ghép nhiều LOT: ItemLotCode là chuỗi "LOT-SL,LOT-SL" (migration 311) -> dùng bộ dựng tem ghép (đọc Gear từ chuỗi).
            int chained = data.Rows.Cast<DataRow>().Count(r => Convert.ToString(r["ItemLotCode"]).IndexOf(',') >= 0);
            if (chained > 0)
            {
                if (chained != data.Rows.Count)
                    throw new InvalidOperationException("Không in chung tem thùng nhiều LOT với tem thùng một LOT. Hãy in riêng.");
                return TachLotPrintService.BuildMergeLabelReport(site, data);
            }
            var ymvn = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            int ymvnCount = 0;
            foreach (TachLotLine l in lines)
            {
                bool flag;
                if (!ymvn.TryGetValue(l.PartNo, out flag)) { flag = TachLotPrintService.IsYmvnPart(site, l.PartNo); ymvn[l.PartNo] = flag; }
                if (flag) ymvnCount++;
            }
            if (ymvnCount == 0) return LabelReportService.CreateReport("GHEPLOT", data);
            if (ymvnCount != lines.Count)
                throw new InvalidOperationException("Các tem đang lẫn hàng YMVN (có Gear) và hàng khách khác. Hãy in riêng từng loại.");
            if (!data.Columns.Contains("Model") || !data.Columns.Contains("ItemLotCode"))
                throw new InvalidOperationException("Dữ liệu in thiếu cột Model/ItemLotCode nên không điền được Gear.");

            foreach (DataRow row in data.Rows)
            {
                string lotFull = Convert.ToString(row["ItemLotCode"]).Trim();
                string lotBase = lotFull.Length > 4 ? lotFull.Substring(0, lotFull.Length - 4) : lotFull;
                string gearPart = PCTP.Common.LotNoLayoutAmbient.GetGearCode(lotBase);
                int gearCode;
                if (gearPart.Length != 1 || !char.IsDigit(gearPart[0]))
                    throw new InvalidOperationException("Không đọc được mã Gear từ LOT '" + lotBase + "'.");
                gearCode = gearPart[0] - '0';
                row["Model"] = TachLotPrintService.GearName(gearCode);
            }
            return LabelReportService.CreateReport("GHEPLOT_YMVN", data);
        }

        private void OpenLifecycle()
        {
            string site = AppSettingsSiteContext.Default.SiteCode;
            using (var form = new FormFgHuLifecycle(site))
                form.ShowDialog(this);
        }

        private void SetStatus(string text, bool error)
        {
            _status.Text = text;
            _status.ForeColor = error ? Color.Firebrick : SystemColors.ControlText;
        }
    }

    /// <summary>Sổ vòng đời HU thành phẩm theo Site, gồm trạng thái hiện tại, sự kiện và lineage SPLIT/MERGE.</summary>
    [SupportedOSPlatform("windows")]
    public sealed class FormFgHuLifecycle : XtraForm
    {
        private readonly string _site;
        private readonly GridControl _huGrid = new GridControl();
        private readonly GridControl _eventGrid = new GridControl();
        private readonly GridView _huView;
        private readonly GridView _eventView;
        private readonly LabelControl _summary = new LabelControl();
        private DataTable _huRows;
        private DataTable _events;
        private DataTable _lineage;

        public FormFgHuLifecycle(string site)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Thiếu Site.", nameof(site));
            _site = site.Trim();
            _huView = FvnGridLocalizer.Attach(new GridView(_huGrid));
            _eventView = FvnGridLocalizer.Attach(new GridView(_eventGrid));

            Text = "VÒNG ĐỜI THÙNG THÀNH PHẨM — " + _site;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1050, 650);

            Configure(_huGrid, _huView);
            Configure(_eventGrid, _eventView);

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(4) };
            var refresh = new SimpleButton { Text = "LÀM MỚI", Width = 110, Height = 30 };
            refresh.Click += (s, e) => Reload();
            var history = new SimpleButton { Text = "LỊCH SỬ IN TEM HU ĐANG CHỌN", Width = 240, Height = 30 };
            history.Click += (s, e) => OpenSelectedPrintHistory();
            var allEvents = new SimpleButton { Text = "HIỆN TẤT CẢ SỰ KIỆN", Width = 175, Height = 30 };
            allEvents.Click += (s, e) =>
            {
                if (_events != null) _events.DefaultView.RowFilter = string.Empty;
                _summary.Text = "Đang xem toàn bộ sự kiện vòng đời HU thành phẩm tại Site " + _site + ".";
            };
            var close = new SimpleButton { Text = "ĐÓNG", Width = 100, Height = 30 };
            close.Click += (s, e) => Close();
            bar.Controls.Add(refresh);
            bar.Controls.Add(history);
            bar.Controls.Add(allEvents);
            bar.Controls.Add(close);

            // SplitContainer chưa có kích thước thực khi dựng form; gán SplitterDistance=300
            // tại đây có thể vượt Height mặc định và ném ArgumentOutOfRangeException.
            // Khởi tạo với khoảng cách mặc định hợp lệ, sau khi form hiển thị mới đặt kích thước.
            var split = new SplitContainer
            {
                Dock = DockStyle.Fill,
                Orientation = Orientation.Horizontal,
                Panel1MinSize = 0,
                Panel2MinSize = 0
            };
            split.Panel1.Controls.Add(_huGrid);
            split.Panel2.Controls.Add(_eventGrid);

            _summary.Dock = DockStyle.Bottom;
            _summary.Height = 36;
            _summary.Padding = new Padding(8, 4, 4, 4);
            _summary.Text = "Chọn một HU để xem các sự kiện của toàn bộ lineage. Mỗi lần tách/ghép tạo HU mới; QR cũ được giữ trong lịch sử.";

            this.Controls.Add(split);
            this.Controls.Add(_summary);
            this.Controls.Add(bar);
            _huView.FocusedRowChanged += (s, e) => FilterEventsForSelectedHu();
            _huView.DoubleClick += (s, e) => OpenSelectedPrintHistory();
            Shown += (s, e) =>
            {
                // Lúc Shown, Dock layout đã cấp kích thước thực cho SplitContainer.
                // Giữ tối thiểu 140 px cho mỗi vùng và đặt vùng HU phía trên khoảng 300 px.
                BeginInvoke((MethodInvoker)(() =>
                {
                    int minPane = 140;
                    int maxDistance = split.Height - split.SplitterWidth - minPane;
                    if (maxDistance < minPane) return;
                    split.SplitterDistance = Math.Max(minPane, Math.Min(300, maxDistance));
                    split.Panel1MinSize = minPane;
                    split.Panel2MinSize = minPane;
                }));
                Reload();
            };
        }

        private static void Configure(GridControl grid, GridView view)
        {
            grid.Dock = DockStyle.Fill;
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.GridControl = grid;
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ShowAutoFilterRow = true;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
            view.OptionsFind.AlwaysVisible = true;
            view.OptionsFind.FindNullPrompt = "Nhập nội dung cần tìm...";
        }

        private void Reload()
        {
            try
            {
                DataSet data = FgDeliveryHuMergeService.LoadLifecycle(_site);
                if (data == null || data.Tables.Count != 3)
                    throw new InvalidOperationException("Thiếu dữ liệu sổ HU, sự kiện hoặc lineage.");
                _huRows = data.Tables[0];
                _events = data.Tables[1];
                _lineage = data.Tables[2];
                _huGrid.DataSource = _huRows;
                _eventGrid.DataSource = _events;
                FvnGridLocalizer.Apply(_huView);
                FvnGridLocalizer.Apply(_eventView);
                _summary.Text = "Site " + _site + " | " + _huRows.Rows.Count + " HU thành phẩm | "
                    + _events.Rows.Count + " sự kiện | " + _lineage.Rows.Count + " liên kết lineage.";
                if (_huView.RowCount > 0)
                {
                    _huView.FocusedRowHandle = 0;
                    FilterEventsForSelectedHu();
                }
                else if (_events != null) _events.DefaultView.RowFilter = string.Empty;
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không tải được sổ vòng đời HU thành phẩm: " + ex.GetBaseException().Message,
                    Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void FilterEventsForSelectedHu()
        {
            if (_events == null || !_events.Columns.Contains("HandlingUnitId")) return;
            int row = _huView.FocusedRowHandle;
            if (row < 0)
            {
                _events.DefaultView.RowFilter = string.Empty;
                return;
            }
            object selected = _huView.GetRowCellValue(row, "HandlingUnitId");
            if (selected == null || selected == DBNull.Value) return;
            long selectedId = Convert.ToInt64(selected, CultureInfo.InvariantCulture);
            var related = new HashSet<long> { selectedId };
            bool changed;
            do
            {
                changed = false;
                if (_lineage == null) break;
                foreach (DataRow edge in _lineage.Rows)
                {
                    if (edge.IsNull("SourceHandlingUnitId") || edge.IsNull("OutputHandlingUnitId")) continue;
                    long source = Convert.ToInt64(edge["SourceHandlingUnitId"], CultureInfo.InvariantCulture);
                    long output = Convert.ToInt64(edge["OutputHandlingUnitId"], CultureInfo.InvariantCulture);
                    if (related.Contains(source) && related.Add(output)) changed = true;
                    if (related.Contains(output) && related.Add(source)) changed = true;
                }
            } while (changed);

            string ids = string.Join(",", related.OrderBy(x => x).Select(x => x.ToString(CultureInfo.InvariantCulture)));
            _events.DefaultView.RowFilter = ids.Length == 0 ? string.Empty : "[HandlingUnitId] IN (" + ids + ")";
            string qr = Convert.ToString(_huView.GetRowCellValue(row, "QrPayload"));
            _summary.Text = "HU " + selectedId + " | QR " + qr + " | " + related.Count
                + " HU trong lineage | " + _events.DefaultView.Count + " sự kiện liên quan.";
        }

        private void OpenSelectedPrintHistory()
        {
            int row = _huView.FocusedRowHandle;
            if (row < 0) return;
            string qr = Convert.ToString(_huView.GetRowCellValue(row, "QrPayload"));
            if (string.IsNullOrWhiteSpace(qr))
            {
                XtraMessageBox.Show(this, "HU đang chọn không có QR hợp lệ.", Text,
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            try
            {
                using (var form = new FormHandlingUnitLabelHistory(qr.Trim()))
                    form.ShowDialog(this);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không mở được lịch sử in tem HU: " + ex.GetBaseException().Message,
                    "Lịch sử in tem", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
