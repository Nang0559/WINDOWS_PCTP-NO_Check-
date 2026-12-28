using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Security;
using PCTP.Infrastructure.Security;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// TÁCH TEM LINH KIỆN (tương tự "IN TÁCH LOT" của Giao hàng): quét QR thùng, chọn tách 2 hoặc 3 phần, nhập SL phần 1 (và phần 2
    /// khi tách 3), phần cuối tự nhận phần còn lại; tổng các phần = SL thùng. Bấm TÁCH &amp; IN: MỌI phần đều là thùng mới có tem mới (chứng từ HU chung);
    /// thùng gốc bị khóa (RETIRED) sau khi tem mới đã in xong, không đổi tồn kho.
    /// Thùng NHIỀU LOT (HU sau ghép) tách theo từng dòng LOT: nút CHIA THEO LOT nhập SL lấy của mỗi LOT cho phần 1, phần còn lại
    /// của từng LOT sang phần 2; chứng từ lập bằng DraftSplitByLot nên mỗi HU mới ghi đúng SL từng LOT, không gán cả thùng cho một LOT.
    /// </summary>
    public sealed class FormTachTemLinhKien : XtraForm
    {
        private readonly IComponentDemandService _service;
        private readonly string _site;
        private readonly DataTable _rows = BuildTable();

        private TextEdit _txtQr;
        private GridControl _grid;
        private GridView _view;
        private LabelControl _lblStatus;
        private SimpleButton _btnSplit;

        /// <summary>QR của các tem vừa được tạo / thay đổi (để màn hình gọi tải lại nếu cần).</summary>
        public bool Changed { get; private set; }

        public FormTachTemLinhKien(IComponentDemandService service, string siteCode)
            : this(service, siteCode, null)
        {
        }

        public FormTachTemLinhKien(IComponentDemandService service, string siteCode, string initialQr)
        {
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _site = (siteCode ?? string.Empty).Trim();
            if (_site.Length == 0) throw new ArgumentException("Thiếu Site.", nameof(siteCode));
            InitializeUi();
            if (!string.IsNullOrWhiteSpace(initialQr))
            {
                _txtQr.Text = initialQr.Trim();
                Shown += (s, e) => ReadCarton();
            }
        }

        private static DataTable BuildTable()
        {
            var t = new DataTable("TachTem");
            t.Columns.Add("STT", typeof(int));
            t.Columns.Add("QrPayload", typeof(string));
            t.Columns.Add("ContainerCode", typeof(string));
            t.Columns.Add("LotTem", typeof(string));
            t.Columns.Add("PartNo", typeof(string));
            t.Columns.Add("PartDescription", typeof(string));
            t.Columns.Add("Total", typeof(decimal));
            t.Columns.Add("Parts", typeof(int));
            t.Columns.Add("Qty1", typeof(decimal));
            t.Columns.Add("Qty2", typeof(decimal));
            t.Columns.Add("Qty3", typeof(decimal));
            t.Columns.Add("State", typeof(string));      // NEW / DONE / ERR
            t.Columns.Add("Message", typeof(string));
            t.Columns.Add("NewQrs", typeof(string));     // QR tem gốc + tem con sau khi tách, ngăn bởi ';'
            t.Columns.Add("Key", typeof(string));        // khóa idempotency cố định của dòng: bấm lại sau lỗi mạng không tách đôi
            t.Columns.Add("LotCount", typeof(int));      // số dòng LOT trong thùng; > 1 = thùng nhiều LOT, tách theo LotPlan
            t.Columns.Add("LotDetail", typeof(string));  // "LOTA=20; LOTB=30": SL từng LOT của thùng nguồn
            t.Columns.Add("LotPlan", typeof(string));    // thùng nhiều LOT: "MaterialLotId=SL;..." phần 1 lấy từ mỗi LOT (phần 2 = còn lại)
            return t;
        }

        private void InitializeUi()
        {
            Text = "TÁCH TEM LINH KIỆN";
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(1000, 640);
            Size = new Size(1320, 820);
            Font = new Font("Tahoma", 9F);

            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 1, RowCount = 3 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 92));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
            Controls.Add(root);

            var scanGroup = Group("QUÉT QR THÙNG CẦN TÁCH (QR FVN v3 compact/reference, labelCategory COMPONENT) — CHỈ THÙNG CÒN NGUYÊN TẠI 20-PART (THÙNG NHIỀU LOT: TÁCH THEO TỪNG LOT)");
            var scan = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, Padding = new Padding(8, 4, 8, 4) };
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            scan.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120));
            _txtQr = new TextEdit { Dock = DockStyle.Fill, Font = new Font("Tahoma", 11F, FontStyle.Bold) };
            _txtQr.Properties.NullValuePrompt = "Quét QR thùng rồi nhấn Enter...";
            _txtQr.Properties.NullValuePromptShowForEmptyValue = true;
            _txtQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true; e.SuppressKeyPress = true;
                ReadCarton();
            };
            var btnRead = new SimpleButton { Text = "ĐỌC THÙNG", Dock = DockStyle.Fill };
            btnRead.Click += (s, e) => ReadCarton();
            scan.Controls.Add(_txtQr, 0, 0);
            scan.Controls.Add(btnRead, 1, 0);
            scanGroup.Controls.Add(scan);
            root.Controls.Add(scanGroup, 0, 0);

            var gridGroup = Group("DANH SÁCH THÙNG — CHỌN SỐ PHẦN (2/3), SỬA \"SL PHẦN 1\" (VÀ \"SL PHẦN 2\" KHI TÁCH 3); PHẦN CUỐI TỰ NHẬN PHẦN CÒN LẠI");
            _grid = new GridControl { Dock = DockStyle.Fill, DataSource = _rows };
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.MainView = _view;
            _view.OptionsBehavior.AutoPopulateColumns = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;

            var partsEdit = new RepositoryItemComboBox();
            partsEdit.Items.AddRange(new object[] { 2, 3 });
            partsEdit.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            var qtyEdit = new RepositoryItemSpinEdit { MinValue = 0, MaxValue = 100000000, Increment = 1 };
            _grid.RepositoryItems.Add(partsEdit);
            _grid.RepositoryItems.Add(qtyEdit);

            AddColumn("STT", "#", 45);
            AddColumn("ContainerCode", "Mã thùng", 150);
            AddColumn("LotTem", "LOT-Tem", 200);
            AddColumn("LotDetail", "Chi tiết LOT trong thùng", 220);
            AddColumn("PartNo", "Mã linh kiện", 150);
            AddColumn("PartDescription", "Mô tả", 180);
            AddColumn("Total", "SL thùng", 90);
            AddColumn("Parts", "Số phần", 80, partsEdit);
            AddColumn("Qty1", "SL phần 1 (tem mới)", 150, qtyEdit);
            AddColumn("Qty2", "SL phần 2", 100, qtyEdit);
            AddColumn("Qty3", "SL phần 3", 100);
            AddColumn("Message", "Trạng thái", 360);
            AddColumn("NewQrs", "QR sau khi tách", 360);

            _view.ShowingEditor += (s, e) =>
            {
                DataRow row = _view.GetFocusedDataRow();
                string field = _view.FocusedColumn == null ? string.Empty : _view.FocusedColumn.FieldName;
                if (row == null || Txt(row, "State") == "DONE") { e.Cancel = true; return; }
                if (field == "Qty2" && Int(row, "Parts") != 3) e.Cancel = true;   // tách 2: phần 2 luôn là phần còn lại
                if (Int(row, "LotCount") > 1) e.Cancel = true;                    // thùng nhiều LOT: chỉ chia bằng nút CHIA THEO LOT
            };
            _view.CellValueChanged += (s, e) =>
            {
                DataRow row = _view.GetDataRow(e.RowHandle);
                if (row == null || e.Column == null || Int(row, "LotCount") > 1) return;
                Recalculate(row, e.Column.FieldName == "Qty2");
            };
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                DataRow row = _view.GetDataRow(e.RowHandle);
                if (row == null) return;
                string st = Txt(row, "State");
                if (st == "DONE") e.Appearance.BackColor = Color.FromArgb(225, 245, 225);
                else if (st == "ERR") e.Appearance.BackColor = Color.FromArgb(255, 225, 225);
            };
            gridGroup.Controls.Add(_grid);
            root.Controls.Add(gridGroup, 0, 1);

            var footer = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 810));
            _lblStatus = new LabelControl
            {
                Dock = DockStyle.Fill,
                AutoSizeMode = LabelAutoSizeMode.None,
                Text = "Quét QR thùng; chỉnh số lượng; bấm TÁCH & IN TEM."
            };
            _lblStatus.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            _lblStatus.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            _lblStatus.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _lblStatus.Appearance.Options.UseTextOptions = true;
            footer.Controls.Add(_lblStatus, 0, 0);
            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false, Padding = new Padding(0, 6, 0, 6) };
            var btnClose = new SimpleButton { Text = "ĐÓNG", Width = 86, Height = 36, Margin = new Padding(3, 0, 0, 0) };
            _btnSplit = new SimpleButton { Text = "TÁCH & IN TEM", Width = 142, Height = 36, Margin = new Padding(3, 0, 3, 0) };
            var btnReprintNew = new SimpleButton { Text = "IN LẠI TEM ĐÃ TÁCH", Width = 156, Height = 36, Margin = new Padding(3, 0, 3, 0) };
            var btnReprint = new SimpleButton { Text = "IN LẠI TEM GỐC", Width = 128, Height = 36, Margin = new Padding(3, 0, 3, 0) };
            var btnRemove = new SimpleButton { Text = "XÓA DÒNG", Width = 96, Height = 36, Margin = new Padding(3, 0, 3, 0) };
            var btnByLot = new SimpleButton { Text = "CHIA THEO LOT", Width = 126, Height = 36, Margin = new Padding(3, 0, 3, 0) };
            btnByLot.Click += (s, e) => PlanMultiLotSplit();
            btnClose.Click += (s, e) => Close();
            _btnSplit.Click += (s, e) => SplitAll();
            btnReprintNew.Click += (s, e) => ReprintSplit();
            btnReprint.Click += (s, e) => ReprintSource();
            btnRemove.Click += (s, e) => RemoveRow();
            _btnSplit.Enabled = UserSession.Current != null && UserSession.Current.HasPermission("HU.COMPONENT", "VIEW") && UserSession.Current.HasPermission("HU.COMPONENT.SPLIT", "CREATE") && UserSession.Current.HasPermission("HU.COMPONENT", "PRINT") && UserSession.Current.HasDataScope("HU.COMPONENT", "SITE", _site, _site) && UserSession.Current.HasDataScope("HU.COMPONENT.SPLIT", "SITE", _site, _site);
            actions.Controls.Add(btnClose);
            actions.Controls.Add(_btnSplit);
            actions.Controls.Add(btnReprintNew);
            actions.Controls.Add(btnReprint);
            actions.Controls.Add(btnRemove);
            actions.Controls.Add(btnByLot);
            footer.Controls.Add(actions, 1, 0);
            root.Controls.Add(footer, 0, 2);

            Shown += (s, e) => _txtQr.Focus();
        }

        private void AddColumn(string field, string caption, int width, RepositoryItem editor = null)
        {
            var c = new GridColumn { FieldName = field, Caption = caption, Visible = true, VisibleIndex = _view.Columns.Count, Width = width };
            c.OptionsColumn.AllowEdit = editor != null;
            c.OptionsColumn.ReadOnly = editor == null;
            if (editor != null) c.ColumnEdit = editor;
            if (field == "Total" || field.StartsWith("Qty", StringComparison.Ordinal))
            {
                c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                c.DisplayFormat.FormatString = "#,##0.###";
            }
            _view.Columns.Add(c);
        }

        private static GroupControl Group(string title)
        {
            var g = new GroupControl { Text = title, Dock = DockStyle.Fill };
            g.AppearanceCaption.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            g.AppearanceCaption.Options.UseFont = true;
            return g;
        }

        // ------------------------------------------------------------------ đọc thùng

        private void ReadCarton()
        {
            string qr = (_txtQr.Text ?? string.Empty).Trim();
            try
            {
                if (qr.Length == 0) return;
                AuthorizationGuard.DemandScope("HU.COMPONENT", "SITE", _site, _site);
                PCTP.Shared.HuDomainProfile.For(PCTP.Shared.HuDomain.Component).RequireQr(qr);
                if (!WarehouseVoucherRules.IsHandlingUnitQr(qr))
                    throw new InvalidOperationException("QR không hợp lệ. Quét QR thùng (" + WarehouseVoucherRules.QrFormatHint + ").");
                if (_rows.Rows.Cast<DataRow>().Any(r => Txt(r, "State") != "DONE" &&
                        string.Equals(Txt(r, "QrPayload"), qr, StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException("Thùng này đã có trong danh sách.");

                DataTable data = _service.GetHandlingUnitLabels(_site, new List<string> { qr });
                if (data == null || data.Rows.Count == 0) throw new InvalidOperationException("Không tìm thấy thùng trong Site " + _site + ".");
                // Thùng nhiều LOT trả một dòng cho mỗi LOT của cùng một QR; mọi dòng phải cùng mã linh kiện, cùng trạng thái, còn nguyên.
                DataRow d = data.Rows[0];
                if (data.Rows.Cast<DataRow>().Any(r => !string.Equals(Txt(r, "QrPayload"), Txt(d, "QrPayload"), StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException("Mã QR trả về nhiều thùng khác nhau; quét từng thùng một.");
                if (data.Rows.Cast<DataRow>().Any(r => !string.Equals(Txt(r, "PartNo"), Txt(d, "PartNo"), StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException("Thùng chứa nhiều mã linh kiện, không tách được.");
                decimal total = data.Rows.Cast<DataRow>().Sum(r => Dec(r, "PartNotIssuedQty"));
                if (Txt(d, "HandlingUnitStatus") != "SEALED")
                    throw new InvalidOperationException("Thùng ở trạng thái " + Txt(d, "HandlingUnitStatus") + " (đã tách/ghép hoặc chưa niêm phong), không tách được.");
                if (data.Rows.Cast<DataRow>().Any(r => Txt(r, "CartonMaterialState") != "PART_AVAILABLE" || Dec(r, "PartNotIssuedQty") <= 0M
                        || Dec(r, "PartNotIssuedQty") != Dec(r, "EffectivePackedQty")))
                    throw new InvalidOperationException("Chỉ tách được thùng còn nguyên tại 20-PART (chưa xuất một phần / chưa có WIP). Trạng thái: "
                        + Txt(d, "CartonMaterialState") + ", còn PART " + total.ToString("N3") + ".");

                int lotCount = data.Rows.Count;
                string lotDetail = string.Empty;
                if (lotCount > 1)
                {
                    // Chi tiết SL từng LOT lấy từ nội dung HU (nguồn chân lý của DraftSplitByLot), phải khớp số dòng và tổng của nhãn.
                    DataTable lots = HandlingUnitOperationService.LoadLotContents(_site, qr);
                    if (lots == null || lots.Rows.Count != lotCount
                        || lots.Rows.Cast<DataRow>().Sum(r => Dec(r, "PackedQty")) != total)
                        throw new InvalidOperationException("Chi tiết LOT của thùng nhiều LOT không khớp dữ liệu tem; không tách được.");
                    lotDetail = string.Join("; ", lots.Rows.Cast<DataRow>().Select(r => Txt(r, "LotNo") + "=" + ComponentTemSplitCombineRules.FormatQty(Dec(r, "PackedQty"))));
                }

                int temNo = d.Table.Columns.Contains("TemNo") && d["TemNo"] != DBNull.Value ? Convert.ToInt32(d["TemNo"]) : 0;
                DataRow row = _rows.NewRow();
                row["STT"] = _rows.Rows.Count + 1;
                row["QrPayload"] = Txt(d, "QrPayload");
                row["ContainerCode"] = Txt(d, "ContainerCode");
                row["LotTem"] = lotCount > 1
                    ? "Nhiều LOT (" + lotCount + ")"
                    : PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.HumanText(Txt(d, "LotNo"), temNo);
                row["LotCount"] = lotCount;
                row["LotDetail"] = lotDetail;
                row["LotPlan"] = string.Empty;
                row["PartNo"] = Txt(d, "PartNo");
                row["PartDescription"] = Txt(d, "PartDescription");
                row["Total"] = total;
                row["Parts"] = 2;
                row["Qty1"] = lotCount > 1 ? 0M : decimal.Floor(total / 2M);
                row["Qty2"] = 0M;
                row["Qty3"] = 0M;
                row["State"] = "NEW";
                row["Key"] = "TACH-" + Guid.NewGuid().ToString("N");
                _rows.Rows.Add(row);
                if (lotCount > 1)
                {
                    row["State"] = "ERR";
                    row["Message"] = "Thùng nhiều LOT: chọn dòng rồi bấm CHIA THEO LOT để nhập SL lấy của từng LOT.";
                }
                else Recalculate(row, false);
                _view.FocusedRowHandle = _view.GetRowHandle(_rows.Rows.IndexOf(row));
                _lblStatus.Text = "Đã đọc thùng " + Txt(row, "ContainerCode") + " — SL " + total.ToString("N3") + (lotCount > 1 ? ". Thùng nhiều LOT: bấm CHIA THEO LOT." : ". Chỉnh SL rồi bấm TÁCH & IN TEM.");
                _txtQr.EditValue = null;
            }
            catch (Exception ex)
            {
                _lblStatus.Text = "Không đọc được thùng.";
                XtraMessageBox.Show(this, ex.Message, "Tách tem linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                _txtQr.SelectAll();
            }
            finally { _txtQr.Focus(); }
        }

        /// <summary>2 phần: phần 2 = phần còn lại. 3 phần: phần 2 nhập được (mặc định dồn phần còn lại), phần 3 = phần còn lại cuối.</summary>
        private void Recalculate(DataRow row, bool secondEdited)
        {
            if (Txt(row, "State") == "DONE") return;
            int parts = Int(row, "Parts") == 3 ? 3 : 2;
            decimal total = Dec(row, "Total");
            decimal first = Math.Max(0M, Math.Min(Dec(row, "Qty1"), total));
            decimal? second = parts == 3 && (secondEdited || Dec(row, "Qty2") > 0M) ? Dec(row, "Qty2") : (decimal?)null;
            decimal[] q = ComponentTemSplitCombineRules.SplitQuantities(total, parts, first, second);
            if (q == null) return;
            SetIfChanged(row, "Parts", parts);
            SetIfChanged(row, "Qty1", q[0]);
            SetIfChanged(row, "Qty2", q[1]);
            SetIfChanged(row, "Qty3", parts == 3 ? q[2] : 0M);
            string error = ComponentTemSplitCombineRules.ValidateSplit(total, Parts(row));
            SetIfChanged(row, "State", error == null ? "NEW" : "ERR");
            SetIfChanged(row, "Message", error ?? "Sẵn sàng tách " + parts + " phần.");
        }

        private static void SetIfChanged(DataRow row, string column, object value)
        {
            if (!Equals(row[column], value)) row[column] = value;
        }

        private static List<decimal> Parts(DataRow row)
        {
            var list = new List<decimal> { Dec(row, "Qty1"), Dec(row, "Qty2") };
            if (Int(row, "Parts") == 3) list.Add(Dec(row, "Qty3"));
            return list;
        }

        // ------------------------------------------------------------------ thùng nhiều LOT

        /// <summary>
        /// Thùng nhiều LOT: nhập SL lấy của TỪNG LOT cho phần 1; phần còn lại của mỗi LOT thuộc phần 2. Cả hai phần phải có số lượng,
        /// tổng từng LOT của hai phần luôn bằng SL LOT đó trong thùng nguồn (DraftSplitByLot kiểm lại ở máy chủ).
        /// </summary>
        private void PlanMultiLotSplit()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null || Int(row, "LotCount") <= 1 || Txt(row, "State") == "DONE")
            {
                _lblStatus.Text = "Chọn một thùng nhiều LOT chưa tách để chia theo LOT.";
                return;
            }
            try
            {
                DataTable lots = HandlingUnitOperationService.LoadLotContents(_site, Txt(row, "QrPayload"));
                if (lots == null || lots.Rows.Count < 2) throw new InvalidOperationException("Không đọc được ít nhất hai LOT của thùng.");
                var take = new List<KeyValuePair<long, decimal>>();
                decimal first = 0M, rest = 0M;
                foreach (DataRow lot in lots.Rows)
                {
                    long lotId = Convert.ToInt64(lot["MaterialLotId"], CultureInfo.InvariantCulture);
                    string lotNo = Txt(lot, "LotNo");
                    decimal packed = Dec(lot, "PackedQty");
                    string input = XtraInputBox.Show("LOT " + lotNo + " có " + ComponentTemSplitCombineRules.FormatQty(packed)
                        + ". Nhập SL đưa vào PHẦN 1 (0 đến " + ComponentTemSplitCombineRules.FormatQty(packed) + "); phần còn lại vào phần 2:",
                        "Chia thùng nhiều LOT theo LOT", "0");
                    if (input == null) return;
                    decimal q;
                    if (!decimal.TryParse(input.Trim(), NumberStyles.Number, CultureInfo.CurrentCulture, out q)
                        && !decimal.TryParse(input.Trim(), NumberStyles.Number, CultureInfo.InvariantCulture, out q))
                        throw new InvalidOperationException("SL của LOT " + lotNo + " không hợp lệ.");
                    if (q < 0M || q > packed)
                        throw new InvalidOperationException("SL của LOT " + lotNo + " phải từ 0 đến " + ComponentTemSplitCombineRules.FormatQty(packed) + ".");
                    if (q > 0M) take.Add(new KeyValuePair<long, decimal>(lotId, q));
                    first += q; rest += packed - q;
                }
                if (first <= 0M || rest <= 0M)
                    throw new InvalidOperationException("Cả hai phần đều phải có số lượng; không tạo tem con rỗng.");
                row["LotPlan"] = string.Join(";", take.Select(t => t.Key.ToString(CultureInfo.InvariantCulture) + "=" + ComponentTemSplitCombineRules.FormatQty(t.Value)));
                row["Parts"] = 2;
                row["Qty1"] = first;
                row["Qty2"] = rest;
                row["Qty3"] = 0M;
                row["State"] = "NEW";
                row["Message"] = "Sẵn sàng tách theo LOT: phần 1 = " + ComponentTemSplitCombineRules.FormatQty(first) + ", phần 2 = " + ComponentTemSplitCombineRules.FormatQty(rest) + ".";
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Chia thùng nhiều LOT", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        /// <summary>Lỗi của dòng (null = hợp lệ). Thùng nhiều LOT bắt buộc đã CHIA THEO LOT; thùng một LOT kiểm tổng các phần.</summary>
        private static string ValidateRow(DataRow row)
        {
            if (Int(row, "LotCount") > 1 && Txt(row, "LotPlan").Length == 0)
                return "Thùng nhiều LOT chưa chia theo LOT (bấm CHIA THEO LOT).";
            return ComponentTemSplitCombineRules.ValidateSplit(Dec(row, "Total"), Parts(row));
        }

        /// <summary>Hai phần {MaterialLotId -> SL} từ nội dung HU hiện tại và kế hoạch phần 1; phần 2 là phần còn lại của từng LOT.</summary>
        private List<IDictionary<long, decimal>> BuildLotParts(DataRow row)
        {
            DataTable lots = HandlingUnitOperationService.LoadLotContents(_site, Txt(row, "QrPayload"));
            var plan = new Dictionary<long, decimal>();
            foreach (string token in Txt(row, "LotPlan").Split(new[] { ';' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string[] kv = token.Split('=');
                plan[long.Parse(kv[0], CultureInfo.InvariantCulture)] = decimal.Parse(kv[1], CultureInfo.InvariantCulture);
            }
            var first = new Dictionary<long, decimal>();
            var second = new Dictionary<long, decimal>();
            foreach (DataRow lot in lots.Rows)
            {
                long id = Convert.ToInt64(lot["MaterialLotId"], CultureInfo.InvariantCulture);
                decimal packed = Dec(lot, "PackedQty"), q = plan.ContainsKey(id) ? plan[id] : 0M;
                if (q < 0M || q > packed) throw new InvalidOperationException("Kế hoạch chia LOT không còn khớp nội dung thùng; đọc lại thùng.");
                if (q > 0M) first[id] = q;
                if (packed - q > 0M) second[id] = packed - q;
            }
            if (first.Count == 0 || second.Count == 0) throw new InvalidOperationException("Cả hai phần đều phải có số lượng.");
            if (plan.Keys.Any(k => lots.Rows.Cast<DataRow>().All(l => Convert.ToInt64(l["MaterialLotId"], CultureInfo.InvariantCulture) != k)))
                throw new InvalidOperationException("Kế hoạch chia có LOT không thuộc thùng; đọc lại thùng.");
            return new List<IDictionary<long, decimal>> { first, second };
        }

        // ------------------------------------------------------------------ tách và in

        private void SplitAll()
        {
            _view.CloseEditor();
            _view.UpdateCurrentRow();
            List<DataRow> todo = _rows.Rows.Cast<DataRow>().Where(r => Txt(r, "State") != "DONE").ToList();
            if (todo.Count == 0) { _lblStatus.Text = "Không có thùng nào chờ tách."; return; }
            DataRow invalid = todo.FirstOrDefault(r => ValidateRow(r) != null);
            if (invalid != null)
            {
                XtraMessageBox.Show(this, "Thùng " + Txt(invalid, "ContainerCode") + ": " +
                    ValidateRow(invalid), "Tách tem linh kiện",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            string summary = string.Join("\r\n", todo.Select(r => Txt(r, "ContainerCode") + ": " +
                string.Join(" + ", Parts(r).Select(x => x.ToString("#,##0.###", CultureInfo.CurrentCulture)))));
            if (XtraMessageBox.Show(this, "Tách " + todo.Count + " thùng (mọi phần là tem MỚI; tem thùng gốc bị khóa sau khi in xong, không dùng lại QR gốc):\r\n" + summary +
                    "\r\n\r\nTồn kho và LOT không thay đổi. Tiếp tục?", "Xác nhận tách tem", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                return;
            string reason = Convert.ToString(XtraInputBox.Show("Lý do tách tem", "Lý do lưu vào lịch sử tách / ghép thùng:", "Tách tem theo yêu cầu kho linh kiện"));
            if (string.IsNullOrWhiteSpace(reason)) return;

            int ok = 0, failed = 0;
            UseWaitCursor = true;
            _btnSplit.Enabled = false;
            try
            {
                foreach (DataRow row in todo)
                {
                    try
                    {
                        // Giai đoạn 4: tách qua chứng từ HU chung. Mọi phần đều là thùng MỚI; QR được cấp theo registry và bộ đếm tập trung; thùng gốc chỉ bị
                        // khóa (RETIRED) khi chứng từ được ghi sổ, và chỉ ghi sổ sau khi tem mới đã in xong (PRINTED).
                        List<decimal> parts = Parts(row);
                        string template = PCTP.Shared.Labels.FvnLabelCatalog.CartonCode;
                        string layoutVersion = PCTP.Shared.Labels.LabelLayoutStore.GetVersion(template);
                        // Thùng nhiều LOT: chia SL theo từng LOT (DraftSplitByLot); thùng một LOT: DraftSplit như cũ.
                        HandlingUnitOperationDraft draft = Int(row, "LotCount") > 1
                            ? HandlingUnitOperationService.DraftSplitByLot(
                                _site, Txt(row, "QrPayload"), BuildLotParts(row), reason.Trim(), Txt(row, "Key"), template, layoutVersion)
                            : HandlingUnitOperationService.DraftSplit(
                                _site, Txt(row, "QrPayload"), parts, reason.Trim(), Txt(row, "Key"), template, layoutVersion);
                        if (draft.Outputs.Count != parts.Count)
                            throw new InvalidOperationException("Chứng từ tách không đủ " + parts.Count + " thùng mới.");
                        List<string> qrs = draft.OutputQrs.ToList();
                        row["NewQrs"] = string.Join(";", qrs);

                        // Thử lại cùng khóa: tem đã PRINTED ở lần trước không in lại; chỉ in các tem còn REQUESTED.
                        List<HandlingUnitOperationOutput> toPrint = draft.Outputs.Where(o => o.PendingPrintId.HasValue).ToList();
                        bool printedOk = true;
                        if (toPrint.Count > 0)
                        {
                            DataTable labels = ComponentTemLabelPrinter.CollapseToOneRowPerHu(
                                _service.GetHandlingUnitLabels(_site, toPrint.Select(o => o.QrPayload).ToList()));
                            AuthorizationGuard.DemandActionAndScope("HU.COMPONENT", "PRINT", "SITE", _site, _site);
                            printedOk = labels != null && labels.Rows.Count == toPrint.Count &&
                                ComponentTemLabelPrinter.PrintPendingCartons(this, labels,
                                    toPrint.Select(o => o.PendingPrintId.Value).ToList(), "Tem tách linh kiện");
                        }
                        if (!printedOk)
                        {
                            HandlingUnitOperationService.Cancel(draft.OperationId, "Tem mới chưa in xong; hủy chứng từ tách, thùng gốc giữ nguyên.");
                            row["State"] = "ERR";
                            row["Message"] = "Chưa in xong tem mới: đã hủy chứng từ, thùng gốc giữ nguyên. Bấm TÁCH IN TEM để tách lại.";
                            // Chứng từ đã CANCELLED và các QR mới đã VOID: bỏ QR cũ và đổi khóa idempotency,
                            // nếu không lần bấm lại sẽ dùng lại chứng từ đã hủy ("Chỉ được thêm dòng khi chứng từ còn DRAFT").
                            row["NewQrs"] = string.Empty;
                            row["Key"] = "TACH-" + Guid.NewGuid().ToString("N");
                            failed++;
                            continue;
                        }
                        HandlingUnitOperationService.Post(draft.OperationId);
                        row["State"] = "DONE";
                        row["Message"] = "Đã tách " + qrs.Count + " tem mới; tem gốc đã khóa.";
                        ok++;
                        Changed = true;
                    }
                    catch (Exception ex)
                    {
                        row["State"] = "ERR";
                        row["Message"] = "Lỗi: " + ex.Message;
                        // Chứng từ của khóa này không còn DRAFT (đã hủy/ghi sổ ở lần trước): lần sau phải dùng khóa mới.
                        if (ex.Message.IndexOf("còn DRAFT", StringComparison.OrdinalIgnoreCase) >= 0)
                        {
                            row["NewQrs"] = string.Empty;
                            row["Key"] = "TACH-" + Guid.NewGuid().ToString("N");
                            row["Message"] = "Lỗi: chứng từ tách lần trước đã đóng. Bấm TÁCH IN TEM lần nữa để tách lại bằng chứng từ mới.";
                        }
                        failed++;
                    }
                }
            }
            finally
            {
                UseWaitCursor = false;
                _btnSplit.Enabled = UserSession.Current != null && UserSession.Current.HasPermission("HU.COMPONENT", "VIEW") && UserSession.Current.HasPermission("HU.COMPONENT.SPLIT", "CREATE") && UserSession.Current.HasPermission("HU.COMPONENT", "PRINT") && UserSession.Current.HasDataScope("HU.COMPONENT", "SITE", _site, _site) && UserSession.Current.HasDataScope("HU.COMPONENT.SPLIT", "SITE", _site, _site);
            }
            _lblStatus.Text = "Đã tách " + ok + "/" + todo.Count + " thùng" + (failed > 0 ? "; " + failed + " thùng lỗi (xem cột Trạng thái)." : ".");
        }

        private void ReprintSplit()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null || Txt(row, "State") != "DONE") { _lblStatus.Text = "Chọn dòng đã tách để in lại."; return; }
            PrintSafe(Txt(row, "NewQrs").Split(';').Where(x => x.Length > 0).ToList(), "Tem tách linh kiện");
        }

        /// <summary>In lại tem gốc (rách / không đọc được) với số lượng hiện có của thùng, không tách.</summary>
        private void ReprintSource()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row != null && (Txt(row, "State") == "DONE" || Txt(row, "NewQrs").Length > 0))
            {
                _lblStatus.Text = "Thùng gốc đã tách hoặc đang tách dở: không in lại tem gốc.";
                return;
            }
            string qr = row == null ? (_txtQr.Text ?? string.Empty).Trim() : Txt(row, "QrPayload");
            if (qr.Length == 0) { _lblStatus.Text = "Quét hoặc chọn một thùng để in lại tem gốc."; return; }
            PrintSafe(new List<string> { qr }, "In lại tem thùng linh kiện");
        }

        private void PrintSafe(IList<string> qrs, string title)
        {
            try { AuthorizationGuard.DemandActionAndScope("HU.COMPONENT","PRINT","SITE",_site,_site); ComponentTemLabelPrinter.PrintCartons(this, _service, _site, qrs, title); }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Đã tách xong nhưng chưa in được tem: " + ex.Message + "\r\nDùng IN LẠI TEM ĐÃ TÁCH để in lại.",
                    "In tem", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void RemoveRow()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) return;
            _rows.Rows.Remove(row);
            int i = 1;
            foreach (DataRow r in _rows.Rows) r["STT"] = i++;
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
