using System;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// GHÉP BÙ THÙNG LẺ (tab "6. Tách / ghép thùng" của hồ sơ PO linh kiện; SQL: migration 361).
    /// Thùng đang chọn ở lưới = LOT 1 (thùng lẻ, SL &lt; quy cách đóng gói): luôn lấy HẾT số lượng.
    /// Danh sách bên dưới là các thùng LOT 2 khả dụng THEO FIFO (cùng mã hàng, KHÁC LOT, IN_STOCK, còn nguyên tại 20-PART, không bị kế hoạch giữ).
    /// Chọn 1 thùng LOT 2, nhập SL lấy: SL LOT 1 + SL LOT 2 &lt;= quy cách đóng gói. Bấm GHÉP &amp; IN TEM: một chứng từ MERGE duy nhất -
    /// in tem ghép MỚI (và tem MỚI cho phần dư của LOT 2 nếu không dùng hết thùng), tem LOT 1 + LOT 2 bị khóa (RETIRED) sau khi in xong.
    /// Thùng tròn quy cách và hai thùng cùng LOT không được ghép (SQL từ chối). Không ghi tồn kho.
    /// </summary>
    public sealed class FormComponentHuTopUp : XtraForm
    {
        private readonly IComponentDemandService _service;
        private readonly string _site;
        private readonly string _hostQr;

        private DataTable _donors = new DataTable();
        private decimal _hostQty;
        private decimal _pack;
        private bool _canTopUp;
        private bool _busy;
        private string _attemptKey = NewKey();

        private LabelControl _lblHost;
        private GridControl _grid;
        private GridView _view;
        private LabelControl _lblPair;
        private SpinEdit _spinTake;
        private LabelControl _lblPreview;
        private LabelControl _lblStatus;
        private SimpleButton _btnMerge;

        /// <summary>true khi đã ghép xong (màn hình gọi tải lại danh sách).</summary>
        public bool Changed { get; private set; }

        public FormComponentHuTopUp(IComponentDemandService service, string siteCode, string hostQr)
        {
            if (service == null) throw new ArgumentNullException("service");
            _service = service;
            _site = (siteCode ?? string.Empty).Trim();
            _hostQr = (hostQr ?? string.Empty).Trim();
            if (_site.Length == 0) throw new ArgumentException("Thiếu Site.", "siteCode");
            if (_hostQr.Length == 0) throw new ArgumentException("Thiếu QR thùng LOT 1.", "hostQr");
            InitializeUi();
            Shown += delegate { LoadPlan(); };
        }

        private static string NewKey()
        {
            return "POHU-TOPUP-" + Guid.NewGuid().ToString("N");
        }

        private void InitializeUi()
        {
            Text = "GHÉP BÙ THÙNG LẺ (LOT 1 + LOT 2 THEO FIFO)";
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(980, 640);
            Size = new Size(1180, 740);
            Font = new Font("Tahoma", 9F);

            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 1, RowCount = 4 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 92));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 168));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
            Controls.Add(root);

            GroupControl hostGroup = Group("LOT 1 - THÙNG ĐANG CHỌN (lấy HẾT số lượng)");
            _lblHost = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None, Text = "Đang tải..." };
            _lblHost.Appearance.Font = new Font("Tahoma", 10F, FontStyle.Bold);
            hostGroup.Controls.Add(_lblHost);
            root.Controls.Add(hostGroup, 0, 0);

            GroupControl gridGroup = Group("LOT KkHẢ DỤNG THEO FIFO - CHỌN 1 THÙNG LOT 2 (cùng mã hàng, khác LOT)".Replace("KkHẢ", "KHẢ"));
            _grid = new GridControl { Dock = DockStyle.Fill };
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.MainView = _view;
            _view.OptionsBehavior.AutoPopulateColumns = false;
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.OptionsSelection.MultiSelect = false;
            AddColumn("FifoRank", "FIFO", 60, false);
            AddColumn("LotNo", "LOT khả dụng", 230, false);
            AddColumn("ContainerCode", "Mã thùng", 200, false);
            AddColumn("DonorQty", "SL thùng", 110, true);
            AddColumn("MaxTakeQty", "SL tối đa lấy", 120, true);
            AddColumn("FifoDate", "Ngày FIFO", 110, false);
            AddColumn("QrPayload", "QR thùng", 320, false);
            _view.FocusedRowChanged += delegate { RefreshPair(); };
            gridGroup.Controls.Add(_grid);
            root.Controls.Add(gridGroup, 0, 1);

            GroupControl mergeGroup = Group("GHÉP: LOT 1 lấy hết + LOT 2 lấy một phần (tổng không vượt quy cách đóng gói)");
            var merge = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3, RowCount = 2, Padding = new Padding(8, 4, 8, 4) };
            merge.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 190));
            merge.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 170));
            merge.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            merge.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
            merge.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            _lblPair = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None, Text = "Chọn một thùng LOT 2 ở danh sách." };
            merge.Controls.Add(_lblPair, 0, 0);
            merge.SetColumnSpan(_lblPair, 3);
            var lblTake = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None, Text = "SL lấy từ LOT 2:" };
            lblTake.Appearance.Font = new Font("Tahoma", 10F, FontStyle.Bold);
            merge.Controls.Add(lblTake, 0, 1);
            _spinTake = new SpinEdit { Dock = DockStyle.Top, Font = new Font("Tahoma", 11F, FontStyle.Bold) };
            _spinTake.Properties.IsFloatValue = true;
            _spinTake.Properties.Increment = 1M;
            _spinTake.Properties.MinValue = 0M;
            _spinTake.Properties.MaxValue = 100000000M;
            _spinTake.Properties.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
            _spinTake.Properties.DisplayFormat.FormatString = "#,##0.###";
            _spinTake.EditValueChanged += delegate { RefreshPreview(); };
            merge.Controls.Add(_spinTake, 1, 1);
            _lblPreview = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None, Text = string.Empty };
            _lblPreview.Appearance.Font = new Font("Tahoma", 9.5F, FontStyle.Bold);
            merge.Controls.Add(_lblPreview, 2, 1);
            mergeGroup.Controls.Add(merge);
            root.Controls.Add(mergeGroup, 0, 2);

            var footer = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            footer.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 330));
            _lblStatus = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None, Text = "Chọn thùng LOT 2, nhập SL lấy rồi bấm GHÉP & IN TEM." };
            _lblStatus.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            footer.Controls.Add(_lblStatus, 0, 0);
            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false, Padding = new Padding(0, 6, 0, 6) };
            var btnClose = new SimpleButton { Text = "ĐÓNG", Width = 90, Height = 36 };
            _btnMerge = new SimpleButton { Text = "GHÉP & IN TEM", Width = 190, Height = 36, Enabled = false };
            btnClose.Click += delegate { Close(); };
            _btnMerge.Click += delegate { ExecuteMerge(); };
            actions.Controls.Add(btnClose);
            actions.Controls.Add(_btnMerge);
            footer.Controls.Add(actions, 1, 0);
            root.Controls.Add(footer, 0, 3);
        }

        private static GroupControl Group(string title)
        {
            var g = new GroupControl { Text = title, Dock = DockStyle.Fill };
            g.AppearanceCaption.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            g.AppearanceCaption.Options.UseFont = true;
            return g;
        }

        private void AddColumn(string field, string caption, int width, bool numeric)
        {
            var c = new GridColumn { FieldName = field, Caption = caption, Visible = true, VisibleIndex = _view.Columns.Count, Width = width };
            c.OptionsColumn.AllowEdit = false;
            c.OptionsColumn.ReadOnly = true;
            if (numeric)
            {
                c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                c.DisplayFormat.FormatString = "#,##0.###";
            }
            else if (field == "FifoDate")
            {
                c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                c.DisplayFormat.FormatString = "dd/MM/yyyy";
            }
            _view.Columns.Add(c);
        }

        // ------------------------------------------------------------------ tải thùng LOT 1 + danh sách LOT 2 theo FIFO

        private void LoadPlan()
        {
            try
            {
                DataSet ds = HandlingUnitOperationService.LoadTopUpPlan(_site, _hostQr, null, null);
                DataTable host = ds.Tables.Count > 0 ? ds.Tables[0] : null;
                if (host == null || host.Rows.Count != 1) throw new InvalidOperationException("Không đọc được thông tin thùng LOT 1.");
                DataRow h = host.Rows[0];
                _hostQty = Dec(h, "HostQty");
                _pack = Dec(h, "PackQty");
                _canTopUp = h["CanTopUp"] != DBNull.Value && Convert.ToBoolean(h["CanTopUp"], CultureInfo.InvariantCulture);
                _lblHost.Text = "Mã hàng: " + Txt(h, "PartNo") + "    |    LOT 1: " + Txt(h, "LotNo") + "    |    Thùng: " + Txt(h, "HostContainerCode")
                    + "\r\nSL LOT 1: " + Fmt(_hostQty) + "    |    Quy cách đóng gói: " + (_pack > 0M ? Fmt(_pack) : "(chưa có)")
                    + "    |    Còn trống: " + (_pack > 0M ? Fmt(Math.Max(0M, _pack - _hostQty)) : "-");
                if (!_canTopUp)
                {
                    _lblStatus.Text = "Không ghép được: " + Txt(h, "Reason");
                    XtraMessageBox.Show(this, Txt(h, "Reason"), "Ghép bù thùng lẻ", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                _donors = ds.Tables.Count > 1 ? ds.Tables[1] : new DataTable();
                _grid.DataSource = _donors;
                if (_donors.Rows.Count == 0)
                {
                    _lblStatus.Text = "Không có thùng LOT khác khả dụng để ghép (cùng mã hàng, khác LOT, IN_STOCK, còn nguyên tại 20-PART, không bị kế hoạch giữ).";
                    return;
                }
                _view.FocusedRowHandle = 0;
                RefreshPair();
            }
            catch (Exception ex)
            {
                _canTopUp = false;
                _lblStatus.Text = "Không tải được dữ liệu ghép.";
                XtraMessageBox.Show(this, ex.Message, "Ghép bù thùng lẻ", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private DataRow Donor()
        {
            return _view == null ? null : _view.GetFocusedDataRow();
        }

        /// <summary>Chọn thùng LOT 2: đặt mặc định SL lấy = tối đa được phép (min(SL thùng LOT 2, quy cách - SL LOT 1)).</summary>
        private void RefreshPair()
        {
            DataRow d = Donor();
            if (!_canTopUp || d == null)
            {
                _btnMerge.Enabled = false;
                return;
            }
            decimal max = Dec(d, "MaxTakeQty");
            _lblPair.Text = "LOT 1: " + Fmt(_hostQty) + " (lấy hết)    +    LOT 2: " + Txt(d, "LotNo") + " - thùng " + Txt(d, "ContainerCode")
                + " (SL thùng " + Fmt(Dec(d, "DonorQty")) + ", lấy tối đa " + Fmt(max) + ")";
            _spinTake.Properties.MaxValue = max;
            _spinTake.Value = max;
            RefreshPreview();
        }

        private void RefreshPreview()
        {
            DataRow d = Donor();
            if (!_canTopUp || d == null) { _btnMerge.Enabled = false; return; }
            decimal max = Dec(d, "MaxTakeQty");
            decimal donorQty = Dec(d, "DonorQty");
            decimal take = _spinTake.Value;
            string error = TakeError(take, max);
            if (error != null)
            {
                _lblPreview.Appearance.ForeColor = Color.Firebrick;
                _lblPreview.Text = error;
                _btnMerge.Enabled = false;
                return;
            }
            decimal remainder = donorQty - take;
            _lblPreview.Appearance.ForeColor = Color.DarkGreen;
            _lblPreview.Text = "TEM GHÉP MỚI: LOT 1 " + Fmt(_hostQty) + " + LOT 2 " + Fmt(take) + " = " + Fmt(_hostQty + take) + " / quy cách " + Fmt(_pack) + "\r\n"
                + (remainder > 0M ? "Phần dư LOT 2: " + Fmt(remainder) + " -> in TEM MỚI (STT kế tiếp)" : "Dùng hết thùng LOT 2: không có tem dư")
                + ". Tem LOT 1 và tem LOT 2 sẽ bị khóa sau khi in xong.";
            _btnMerge.Enabled = !_busy;
        }

        private string TakeError(decimal take, decimal max)
        {
            if (take <= 0M) return "Nhập SL lấy từ LOT 2 (lớn hơn 0, tối đa " + Fmt(max) + ").";
            if (take > max) return "SL lấy vượt mức cho phép (tối đa " + Fmt(max) + "; LOT 1 + LOT 2 không vượt quy cách " + Fmt(_pack) + ").";
            if (_hostQty + take > _pack) return "Tổng LOT 1 + LOT 2 vượt quy cách đóng gói " + Fmt(_pack) + ".";
            return null;
        }

        // ------------------------------------------------------------------ ghép và in

        private void ExecuteMerge()
        {
            if (_busy) return;
            DataRow d = Donor();
            if (!_canTopUp || d == null) return;
            decimal take = _spinTake.Value;
            string error = TakeError(take, Dec(d, "MaxTakeQty"));
            if (error != null) { XtraMessageBox.Show(this, error, "Ghép bù thùng lẻ", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }

            decimal remainder = Dec(d, "DonorQty") - take;
            string summary = "LOT 1 " + Fmt(_hostQty) + " + LOT 2 (" + Txt(d, "LotNo") + ") " + Fmt(take) + " = " + Fmt(_hostQty + take)
                + (remainder > 0M ? "\r\nPhần dư LOT 2: " + Fmt(remainder) + " (tem mới)" : "\r\nDùng hết thùng LOT 2");
            if (XtraMessageBox.Show(this, "Ghép bù thùng lẻ (in tem MỚI; tem LOT 1 và tem LOT 2 bị khóa sau khi in xong, không dùng lại QR cũ):\r\n" + summary
                    + "\r\n\r\nTồn kho và LOT không thay đổi. Tiếp tục?", "Xác nhận ghép thùng", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                return;
            string reason = Convert.ToString(XtraInputBox.Show("Lý do ghép (bắt buộc):", "Ghép bù thùng lẻ", "Ghép bù thùng lẻ theo quy cách đóng gói"));
            if (string.IsNullOrWhiteSpace(reason)) return;

            _busy = true;
            _btnMerge.Enabled = false;
            UseWaitCursor = true;
            try
            {
                string template = ComponentLabelCatalog.CartonCode;
                HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftMergeTopUp(_site, _hostQr, Txt(d, "QrPayload"), take, reason.Trim(),
                    _attemptKey, template, PCTP.Shared.Labels.LabelLayoutStore.GetVersion(template));
                bool posted = ComponentTemLabelPrinter.PrintAndPostDraft(this, _service, _site, draft, "Tem ghép thùng linh kiện",
                    "Tem mới chưa in xong; hủy chứng từ, các thùng nguồn giữ nguyên.");
                if (!posted)
                {
                    _attemptKey = NewKey();   // chứng từ đã hủy: lần sau phải dùng khóa mới
                    _lblStatus.Text = "Chưa ghép: tem mới chưa in xong, các thùng nguồn giữ nguyên.";
                    return;
                }
                Changed = true;
                string qrs = string.Join("; ", draft.OutputQrs);
                XtraMessageBox.Show(this, "Đã ghép thùng thành công.\r\nQR mới: " + qrs, "Ghép bù thùng lẻ", MessageBoxButtons.OK, MessageBoxIcon.Information);
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex)
            {
                if (ex.Message.IndexOf("còn DRAFT", StringComparison.OrdinalIgnoreCase) >= 0) _attemptKey = NewKey();
                _lblStatus.Text = "Lỗi: " + ex.Message;
                XtraMessageBox.Show(this, ex.Message, "Ghép bù thùng lẻ", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally
            {
                UseWaitCursor = false;
                _busy = false;
                if (!IsDisposed && !Changed) RefreshPreview();
            }
        }

        private static string Fmt(decimal value)
        {
            return value.ToString("#,##0.###", CultureInfo.CurrentCulture);
        }

        private static string Txt(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name], CultureInfo.InvariantCulture).Trim();
        }

        private static decimal Dec(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0M : Convert.ToDecimal(row[name], CultureInfo.InvariantCulture);
        }
    }
}