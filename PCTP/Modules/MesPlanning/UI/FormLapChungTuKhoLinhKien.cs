using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Drawing.Printing;
using System.Globalization;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Lập và ghi nhận MỘT chứng từ kho linh kiện tự khai báo (migration 196).
    /// Luồng: chọn loại + lý do → thêm dòng (NO_TRACK: danh sách mã NO_TRACK theo BOM của dòng kế hoạch Firm hiện sẵn trên lưới, chọn dòng rồi tạo chứng từ;
    /// cấp bổ sung / trả thừa: nhập mã + SL dự kiến) → QUÉT QR THÙNG (FVN v3) → tồn kho được ghi NGAY cho từng thùng →
    /// ghi chú giao bù cho dòng chưa đủ → IN chứng từ có chữ ký (chỉ in được sau khi đã có thao tác ghi nhận).
    /// </summary>
    public sealed class FormLapChungTuKhoLinhKien : XtraForm
    {
        private readonly IWarehouseVoucherRepository _repo;
        private readonly string _site;
        private long _voucherId;
        // Ngữ cảnh mở từ Control Tower: > 0 thì cây NO_TRACK chỉ hiện dòng kế hoạch này.
        private long _contextPlanLineId;
        private string _contextPlanNo = string.Empty;
        private string _voucherType;
        private string _voucherNo = string.Empty;
        private string _voucherStatus = "DRAFT";

        private readonly ComboBoxEdit _typeBox = new ComboBoxEdit();
        private readonly TextEdit _reason = new TextEdit();
        private readonly TextEdit _receiver = new TextEdit();
        private readonly TextEdit _note = new TextEdit();
        private readonly LookUpEdit _slot = new LookUpEdit();
        private readonly TextEdit _qty = new TextEdit();
        private readonly TextEdit _scan = new TextEdit();
        private readonly SimpleButton _create = new SimpleButton();
        private readonly SimpleButton _pickNoTrack = new SimpleButton();
        private readonly SimpleButton _reloadNoTrack = new SimpleButton();
        private readonly SimpleButton _addLine = new SimpleButton();
        private readonly SimpleButton _removeLine = new SimpleButton();
        private readonly SimpleButton _lineNote = new SimpleButton();
        private readonly SimpleButton _print = new SimpleButton();
        private readonly GridControl _linesGrid = new GridControl();
        private readonly GridControl _postGrid = new GridControl();
        private readonly GridView _linesView;
        private readonly GridView _postView;
        private FvnConsoleScreenFrame _frame;

        private DataTable _lines = new DataTable();
        private int _postingCount;
        private bool _busy;
        private string _lastAttempt;
        private string _lastKey;

        public long CurrentVoucherId { get { return _voucherId; } }

        /// <summary>Lập chứng từ CẤP NO_TRACK mới cho đúng một dòng kế hoạch Firm (mở từ Control Tower).</summary>
        public static FormLapChungTuKhoLinhKien ForNoTrackPlanLine(IWarehouseVoucherRepository repo, string siteCode,
            long productionPlanLineId, string planNo)
        {
            if (productionPlanLineId <= 0) throw new ArgumentOutOfRangeException(nameof(productionPlanLineId));
            var form = new FormLapChungTuKhoLinhKien(repo, siteCode, 0, WarehouseVoucherRules.NoTrackIssue);
            form._contextPlanLineId = productionPlanLineId;
            form._contextPlanNo = planNo ?? string.Empty;
            return form;
        }

        public FormLapChungTuKhoLinhKien(IWarehouseVoucherRepository repo, string siteCode, long voucherId, string presetType, DataRow header = null)
        {
            AuthorizationGuard.Demand("MES.COMPONENT_DEMAND", "VIEW");
            _repo = repo ?? throw new ArgumentNullException(nameof(repo));
            _site = siteCode;
            _voucherId = voucherId;
            _voucherType = presetType ?? WarehouseVoucherRules.ExtraIssue;
            _linesView = FvnGridLocalizer.Attach(new GridView(_linesGrid));
            _postView = FvnGridLocalizer.Attach(new GridView(_postGrid));
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            Size = new Size(1360, 850);
            MinimumSize = new Size(1050, 680);
            BuildUi();
            if (voucherId > 0) LoadHeader(header);
            Load += (s, e) =>
            {
                ApplyMode();
                LoadSlots();
                if (_voucherId > 0) ReloadAll();
                (_voucherId > 0 ? _scan : (Control)_reason).Focus();
            };
        }

        private static bool CanPost
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM"); }
        }

        private static string Actor
        {
            get { return UserSession.Current != null && !string.IsNullOrWhiteSpace(UserSession.Current.UserName) ? UserSession.Current.UserName : Environment.UserName; }
        }

        // ───────────────────────────── UI ─────────────────────────────

        private void BuildUi()
        {
            _typeBox.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _typeBox.Width = 290;
            foreach (string t in WarehouseVoucherRules.AllTypes) _typeBox.Properties.Items.Add(WarehouseVoucherRules.TypeLabel(t));
            _typeBox.SelectedIndex = Math.Max(0, Array.IndexOf(WarehouseVoucherRules.AllTypes, _voucherType));
            _typeBox.SelectedIndexChanged += (s, e) =>
            {
                if (_voucherId > 0) return;
                _voucherType = WarehouseVoucherRules.AllTypes[Math.Max(0, _typeBox.SelectedIndex)];
                ApplyMode();
                LoadSlots();
            };
            _reason.Width = 280;
            _reason.Properties.MaxLength = 300;
            _receiver.Width = 150;
            _receiver.Properties.MaxLength = 100;
            _note.Width = 220;
            _note.Properties.MaxLength = 400;

            var row1 = FvnConsoleScreen.CreateFilterCard(
                FvnConsoleScreen.Caption("Loại"), _typeBox,
                FvnConsoleScreen.Caption("Lý do"), _reason,
                FvnConsoleScreen.Caption("Người nhận"), _receiver,
                FvnConsoleScreen.Caption("Ghi chú"), _note);

            FvnConsoleScreen.StyleButton(_create, "TẠO CHỨNG TỪ", 140, (s, e) => Guard(CreateClick), CanPost);
            FvnConsoleScreen.StyleButton(_pickNoTrack, "TẠO CHỨNG TỪ CẤP NO_TRACK", 250, (s, e) => Guard(PickNoTrackClick), CanPost);
            FvnConsoleScreen.StyleButton(_reloadNoTrack, "TẢI LẠI DANH SÁCH", 160, (s, e) => Guard(RefreshNoTrackPreview));
            FvnConsoleScreen.StyleButton(_addLine, "THÊM DÒNG", 110, (s, e) => Guard(AddLineClick), CanPost);
            FvnConsoleScreen.StyleButton(_removeLine, "XÓA DÒNG", 100, (s, e) => Guard(RemoveLineClick), CanPost);
            FvnConsoleScreen.StyleButton(_lineNote, "GHI CHÚ GIAO BÙ", 150, (s, e) => Guard(LineNoteClick), CanPost);
            FvnConsoleScreen.StyleButton(_print, "IN CHỨNG TỪ", 120, (s, e) => Guard(PrintClick));
            var row2 = FvnConsoleScreen.CreateFilterCard(_create, _pickNoTrack, _reloadNoTrack, _addLine, _removeLine, _lineNote, _print);

            _slot.Width = 380;
            _slot.Properties.NullText = string.Empty;
            _slot.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.Standard;
            _slot.Properties.PopupFilterMode = DevExpress.XtraEditors.PopupFilterMode.Contains;
            _qty.Width = 90;
            _scan.Width = 360;
            _scan.Properties.MaxLength = 140;
            _scan.KeyDown += ScanKeyDown;
            var row3 = FvnConsoleScreen.CreateFilterCard(
                FvnConsoleScreen.Caption("Slot đích"), _slot,
                FvnConsoleScreen.Caption("SL (trống = tối đa)"), _qty,
                FvnConsoleScreen.Caption("Quét QR thùng"), _scan);

            // Mỗi thẻ phải Dock = Fill và cột phải 100% chiều rộng, nếu không thẻ co về cỡ mặc định và các ô Lý do / Người nhận / Quét QR bị cắt.
            foreach (Control row in new Control[] { row1, row2, row3 }) { row.Dock = DockStyle.Fill; row.Margin = new Padding(0, 0, 0, 4); }
            var top = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, BackColor = FvnConsoleTheme.Background };
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f));
            for (int i = 0; i < 3; i++) top.RowStyles.Add(new RowStyle(SizeType.Percent, 100f / 3f));
            top.Controls.Add(row1, 0, 0);
            top.Controls.Add(row2, 0, 1);
            top.Controls.Add(row3, 0, 2);

            FvnConsoleScreen.StyleGrid(_linesGrid, _linesView);
            FvnConsoleScreen.StyleGrid(_postGrid, _postView);
            _linesView.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                DataRow r = _linesView.GetDataRow(e.RowHandle);
                if (r == null || !r.Table.Columns.Contains("Completeness")) return;
                bool posted = Dec(r, "PostedQty") > 0M;
                if (Txt(r, "Completeness") == "DU") e.Appearance.BackColor = Color.FromArgb(226, 244, 229);
                else if (posted) e.Appearance.BackColor = Color.FromArgb(255, 244, 214);
            };

            var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 55));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 45));
            body.Controls.Add(Card(_linesGrid), 0, 0);
            body.Controls.Add(Card(_postGrid), 0, 1);

            _frame = FvnConsoleScreen.Compose(this, "LẬP / GHI NHẬN CHỨNG TỪ KHO LINH KIỆN",
                "Quét QR thùng FVN v3 → tồn ghi ngay | dòng chưa đủ phải có ghi chú giao bù trước khi in",
                top, 3 * FvnConsoleScreen.FilterCardHeight + 16, body);
        }

        private static Control Card(Control grid)
        {
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1), Margin = new Padding(0, 0, 0, 8) };
            card.Controls.Add(grid);
            return card;
        }

        private void ApplyMode()
        {
            bool exists = _voucherId > 0;
            bool post = CanPost;
            bool noTrack = _voucherType == WarehouseVoucherRules.NoTrackIssue;
            _typeBox.Enabled = !exists;
            _reason.Enabled = !exists;
            _receiver.Enabled = !exists;
            _note.Enabled = !exists;
            _create.Enabled = post && !exists && !noTrack;
            _pickNoTrack.Enabled = post && !exists && noTrack;
            _pickNoTrack.Visible = noTrack && !exists;
            _reloadNoTrack.Visible = noTrack && !exists;
            _reloadNoTrack.Enabled = noTrack && !exists;
            _create.Visible = !noTrack || exists;
            _addLine.Enabled = post && exists && !noTrack;
            _removeLine.Enabled = post && exists;
            _lineNote.Enabled = post && exists;
            _print.Enabled = exists;
            _slot.Enabled = post && exists;
            _qty.Enabled = post && exists;
            _scan.Enabled = post && exists;
            Text = exists ? "Chứng từ " + _voucherNo + " - " + WarehouseVoucherRules.TypeLabel(_voucherType)
                          : "Lập chứng từ kho linh kiện - " + WarehouseVoucherRules.TypeLabel(_voucherType);
            if (_frame != null)
            {
                _frame.SetRuntime("Site " + _site, true);
                if (!post) SetStatus("Tài khoản chưa có quyền ghi nhận xuất / trả linh kiện (MES.COMPONENT_ISSUE · CONFIRM): chỉ xem và in.", true);
                else if (!exists && noTrack) SetStatus("Đánh dấu linh kiện khuyến nghị (hoặc chọn một dòng để lấy cả dòng kế hoạch), nhập lý do rồi bấm TẠO CHỨNG TỪ CẤP NO_TRACK.", false);
                else if (!exists) SetStatus("Chọn loại, nhập lý do rồi TẠO CHỨNG TỪ; sau đó THÊM DÒNG và quét thùng.", false);
            }
            if (!exists) RefreshNoTrackPreview();
        }

        private void SetStatus(string text, bool warning)
        {
            if (_frame != null) _frame.SetStatus(text, warning);
        }

        // ───────────────────────────── Data ─────────────────────────────

        private void LoadHeader(DataRow header)
        {
            DataRow row = header;
            if (row == null || Lng(row, "VoucherId") != _voucherId)
            {
                DataTable all = _repo.List(_site, null, null, null, null);
                row = all.Rows.Cast<DataRow>().FirstOrDefault(r => Lng(r, "VoucherId") == _voucherId);
            }
            if (row == null) throw new InvalidOperationException("Không tìm thấy chứng từ #" + _voucherId + " tại Site " + _site + ".");
            _voucherType = Txt(row, "VoucherType");
            _voucherNo = Txt(row, "VoucherNo");
            _voucherStatus = Txt(row, "Status");
            _typeBox.SelectedIndex = Math.Max(0, Array.IndexOf(WarehouseVoucherRules.AllTypes, _voucherType));
            _reason.Text = Txt(row, "Reason");
            _receiver.Text = Txt(row, "ReceiverName");
        }

        private void LoadSlots()
        {
            try
            {
                string area = WarehouseVoucherRules.TargetArea(_voucherType);
                DataTable slots = _repo.GetSlots(_site, area);
                _slot.Properties.DataSource = slots;
                _slot.Properties.DisplayMember = "SlotDisplay";
                _slot.Properties.ValueMember = "SlotId";
                _slot.Properties.Columns.Clear();
                _slot.Properties.PopulateColumns();
                if (_slot.Properties.Columns["SlotId"] != null) _slot.Properties.Columns["SlotId"].Visible = false;
                _slot.EditValue = slots.Rows.Count == 1 ? slots.Rows[0]["SlotId"] : null;
            }
            catch (Exception ex) { SetStatus("Không tải được danh sách Slot " + WarehouseVoucherRules.TargetArea(_voucherType) + ": " + ex.Message, true); }
        }

        private void ReloadAll()
        {
            SetTreeMode(false);
            _lines = _repo.GetLines(_voucherId);
            _linesGrid.DataSource = _lines;
            Captions(_linesView, new Dictionary<string, string>
            {
                { "LineSeq", "STT" }, { "PartNo", "Mã linh kiện" }, { "PartDescription", "Mô tả" }, { "UomCode", "ĐVT" },
                { "Condition", "Tình trạng" }, { "PlannedQty", "SL dự kiến" }, { "PostedQty", "SL đã ghi" },
                { "RemainingQty", "Còn thiếu" }, { "Completeness", "Đủ / chưa đủ" }, { "ShortageNote", "Ghi chú giao bù" }
            }, "VoucherLineId", "ComponentDemandLineId");
            DataTable postings = _repo.GetPostings(_voucherId);
            _postingCount = postings.Rows.Count;
            _postGrid.DataSource = postings;
            Captions(_postView, new Dictionary<string, string>
            {
                { "LineSeq", "Dòng" }, { "PartNo", "Mã linh kiện" }, { "ContainerCode", "Mã thùng" }, { "LotNo", "LOT" },
                { "Quantity", "SL" }, { "FromSlotDisplay", "Từ vị trí" }, { "ToSlotDisplay", "Đến vị trí" },
                { "ActorCode", "Người thao tác" }, { "PostedAtUtc", "Ghi lúc (UTC)" }, { "InventoryTransactionId", "Giao dịch MES" }
            }, "WhVoucherPostingId");
        }

        private static void Captions(GridView view, IDictionary<string, string> captions, params string[] hidden)
        {
            view.PopulateColumns();
            foreach (KeyValuePair<string, string> c in captions)
                if (view.Columns[c.Key] != null) view.Columns[c.Key].Caption = c.Value;
            foreach (string h in hidden)
                if (view.Columns[h] != null) view.Columns[h].Visible = false;
            view.BestFitColumns();
        }

        private static string Txt(DataRow r, string c)
        {
            return r == null || !r.Table.Columns.Contains(c) || r[c] == DBNull.Value ? string.Empty : Convert.ToString(r[c]);
        }

        private static long Lng(DataRow r, string c)
        {
            return r == null || !r.Table.Columns.Contains(c) || r[c] == DBNull.Value ? 0 : Convert.ToInt64(r[c]);
        }

        private static decimal Dec(DataRow r, string c)
        {
            return r == null || !r.Table.Columns.Contains(c) || r[c] == DBNull.Value ? 0M : Convert.ToDecimal(r[c]);
        }

        private static decimal? ParseQty(string text)
        {
            string t = (text ?? string.Empty).Trim();
            if (t.Length == 0) return null;
            decimal value;
            if (decimal.TryParse(t, NumberStyles.Number, CultureInfo.CurrentCulture, out value) ||
                decimal.TryParse(t, NumberStyles.Number, CultureInfo.InvariantCulture, out value)) return value;
            throw new InvalidOperationException("Số lượng \"" + t + "\" không hợp lệ.");
        }

        private void Guard(Action action)
        {
            try { action(); }
            catch (Exception ex)
            {
                SetStatus(ex.Message, true);
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static void RequirePost()
        {
            if (!CanPost) throw new InvalidOperationException("Tài khoản chưa có quyền ghi nhận (MES.COMPONENT_ISSUE · CONFIRM).");
        }

        // ───────────────────────────── Tạo chứng từ / dòng ─────────────────────────────

        private string RequireReason(bool focus = false)
        {
            string reason = (_reason.Text ?? string.Empty).Trim();
            if (reason.Length == 0)
            {
                if (focus) _reason.Focus();
                throw new InvalidOperationException("Nhập lý do lập chứng từ.");
            }
            return reason;
        }

        private void AdoptCreated(DataTable created)
        {
            if (created == null || created.Rows.Count == 0) throw new InvalidOperationException("Không nhận được chứng từ vừa tạo.");
            _voucherId = Lng(created.Rows[0], "VoucherId");
            _voucherNo = Txt(created.Rows[0], "VoucherNo");
            _voucherStatus = Txt(created.Rows[0], "Status");
        }

        private void CreateClick()
        {
            RequirePost();
            if (_voucherType == WarehouseVoucherRules.NoTrackIssue)
                throw new InvalidOperationException("Chứng từ cấp NO_TRACK tạo bằng nút CHỌN MÃ NO_TRACK….");
            AdoptCreated(_repo.Create(_site, _voucherType, null, RequireReason(), _receiver.Text, _note.Text, Actor));
            ApplyMode();
            ReloadAll();
            SetStatus("Đã tạo chứng từ " + _voucherNo + ". Bấm THÊM DÒNG (mã + SL dự kiến) rồi quét thùng.", false);
        }

        private static readonly Dictionary<string, string> NoTrackCaptions = new Dictionary<string, string>
        {
            { "UpperRequirement", "Yêu cầu lớp trên" }, { "NoTrackGroup", "Bán thành phẩm NO_TRACK" },
            { "TreeDisplay", "Cấu trúc BOM" }, { "PartDescription", "Mô tả" }, { "NodeKind", "Loại" }, { "ParentPartNo", "Cha trực tiếp" },
            { "QtyPerParent", "Định mức / cha" }, { "NodeQty", "SL theo nhánh" }, { "UomCode", "ĐVT" },
            { "LineRequiredQty", "Tổng cần (cả mã)" }, { "IssuedQty", "Đã cấp" }, { "OutstandingQty", "Còn phải cấp (cả mã)" },
            { "PartAvailableQty", "Tồn PART khả dụng" }
        };

        /// <summary>Cây khuyến nghị: nhóm theo yêu cầu lớp trên / BTP, có ô đánh dấu, giữ đúng thứ tự BOM.</summary>
        private void SetTreeMode(bool tree)
        {
            _linesView.ClearSelection();
            _linesView.OptionsSelection.MultiSelect = tree;
            _linesView.OptionsSelection.MultiSelectMode = tree ? GridMultiSelectMode.CheckBoxRowSelect : GridMultiSelectMode.RowSelect;
            _linesView.OptionsCustomization.AllowSort = !tree;
            _linesView.OptionsView.ShowGroupPanel = false;
            if (!tree) _linesView.ClearGrouping();
        }

        /// <summary>Chưa có chứng từ: loại NO_TRACK hiện sẵn các mã NO_TRACK còn phải cấp trên lưới chính (không cần mở hộp thoại).</summary>
        private void RefreshNoTrackPreview()
        {
            if (_voucherId > 0) return;
            if (_voucherType != WarehouseVoucherRules.NoTrackIssue)
            {
                SetTreeMode(false);
                _linesGrid.DataSource = null;
                _postGrid.DataSource = null;
                return;
            }
            try
            {
                DataTable data = _repo.ListNoTrackTree(_site, null, null);
                if (_contextPlanLineId > 0)
                {
                    DataTable scoped = data.Clone();
                    foreach (DataRow r in data.Rows)
                        if (Lng(r, "ProductionPlanLineId") == _contextPlanLineId) scoped.ImportRow(r);
                    data = scoped;
                }
                _linesGrid.DataSource = data;
                SetTreeMode(true);
                Captions(_linesView, NoTrackCaptions, "ProductionPlanLineId", "PlanNo", "ProductionDate", "ProductionLineCode",
                    "ProductPartNo", "ProductPlannedQty", "SortKey", "BomLevel", "ComponentPartNo", "ComponentDemandLineId", "CanSelect");
                _linesView.Columns["SortKey"].SortOrder = DevExpress.Data.ColumnSortOrder.Ascending;
                _linesView.Columns["UpperRequirement"].GroupIndex = 0;
                _linesView.Columns["NoTrackGroup"].GroupIndex = 1;
                _linesView.ExpandAllGroups();
                LoadDeclaredNoTrack(data);
                int pending = data.Rows.Cast<DataRow>().Where(IsSelectable).Select(r => Lng(r, "ComponentDemandLineId")).Distinct().Count();
                if (data.Rows.Count == 0 && _contextPlanLineId > 0)
                    SetStatus("Kế hoạch " + _contextPlanNo + " không có linh kiện NO_TRACK nào kho cấp được lúc này. Nếu Control Tower ghi \"chưa đồng bộ\", bấm CẬP NHẬT PHÂN LOẠI ở đó trước.", true);
                else if (data.Rows.Count == 0)
                    SetStatus("Không có linh kiện NO_TRACK nào còn phải cấp tại Site " + _site +
                        ": nhu cầu của dòng kế hoạch Firm chưa sinh, đã cấp đủ, hoặc mã chưa khai báo NO_TRACK (chính sách còn hiệu lực).", true);
                else
                    SetStatus((_contextPlanLineId > 0 ? "Kế hoạch " + _contextPlanNo + ": có " : "Có ") + pending + " linh kiện khuyến nghị cấp. Đánh dấu dòng cần cấp (không đánh dấu = cả dòng kế hoạch đang chọn), nhập lý do rồi bấm TẠO CHỨNG TỪ CẤP NO_TRACK.", false);
            }
            catch (Exception ex)
            {
                _linesGrid.DataSource = null;
                SetStatus("Không tải được danh sách mã NO_TRACK: " + ex.Message, true);
            }
        }

        /// <summary>Lưới dưới: các mã đã khai báo NO_TRACK (chính sách) + trạng thái đã có nhu cầu Firm cần cấp hay chưa.</summary>
        private void LoadDeclaredNoTrack(DataTable requirements)
        {
            try
            {
                DataTable policies = _repo.ListNoTrackPolicies(_site);
                var view = new DataTable();
                view.Columns.Add("PartNo", typeof(string));
                view.Columns.Add("PartDescription", typeof(string));
                view.Columns.Add("ProductionLineCode", typeof(string));
                view.Columns.Add("OperationNo", typeof(string));
                view.Columns.Add("EffectiveFrom", typeof(DateTime));
                view.Columns.Add("EffectiveTo", typeof(DateTime));
                view.Columns.Add("Reason", typeof(string));
                view.Columns.Add("PlanLineCount", typeof(int));
                view.Columns.Add("OutstandingQty", typeof(decimal));
                view.Columns.Add("Status", typeof(string));
                foreach (DataRow p in policies.Rows)
                {
                    string part = Txt(p, "PartNo");
                    var plans = new HashSet<long>();
                    decimal outstanding = 0M;
                    bool isBtp = false;
                    var counted = new HashSet<long>();
                    foreach (DataRow r in requirements.Rows)
                    {
                        if (!string.Equals(Txt(r, "ComponentPartNo"), part, StringComparison.OrdinalIgnoreCase)) continue;
                        plans.Add(Lng(r, "ProductionPlanLineId"));
                        if (!IsSelectable(r)) { isBtp = true; continue; }
                        if (counted.Add(Lng(r, "ComponentDemandLineId"))) outstanding += Dec(r, "OutstandingQty");
                    }
                    DataRow n = view.NewRow();
                    n["PartNo"] = part; n["PartDescription"] = Txt(p, "PartDescription");
                    n["ProductionLineCode"] = Txt(p, "ProductionLineCode"); n["OperationNo"] = Txt(p, "OperationNo");
                    if (p["EffectiveFrom"] != DBNull.Value) n["EffectiveFrom"] = p["EffectiveFrom"];
                    if (p["EffectiveTo"] != DBNull.Value) n["EffectiveTo"] = p["EffectiveTo"];
                    n["Reason"] = Txt(p, "Reason"); n["PlanLineCount"] = plans.Count; n["OutstandingQty"] = outstanding;
                    n["Status"] = isBtp ? "BTP không theo dõi: cấp các linh kiện con trên cây"
                        : plans.Count > 0 ? "Có nhu cầu cần cấp"
                        : _contextPlanLineId > 0 ? "Không cần cấp cho kế hoạch đang lọc"
                        : "Chưa có nhu cầu: kế hoạch Firm chưa sinh nhu cầu có mã này trong BOM, hoặc đã cấp đủ";
                    view.Rows.Add(n);
                }
                _postGrid.DataSource = view;
                Captions(_postView, new Dictionary<string, string>
                {
                    { "PartNo", "Mã đã khai báo NO_TRACK" }, { "PartDescription", "Tên" }, { "ProductionLineCode", "Chuyền" },
                    { "OperationNo", "Công đoạn" }, { "EffectiveFrom", "Hiệu lực từ" }, { "EffectiveTo", "Hiệu lực đến" },
                    { "Reason", "Lý do khai báo" }, { "PlanLineCount", "Số dòng KH cần cấp" }, { "OutstandingQty", "Còn phải cấp" },
                    { "Status", "Trạng thái" }
                });
            }
            catch (Exception ex)
            {
                _postGrid.DataSource = null;
                SetStatus("Không tải được danh sách mã đã khai báo NO_TRACK: " + ex.Message, true);
            }
        }

        private void PickNoTrackClick()
        {
            RequirePost();
            DataTable all = _linesGrid.DataSource as DataTable;
            if (all == null) throw new InvalidOperationException("Danh sách mã NO_TRACK chưa được tải. Bấm TẢI LẠI DANH SÁCH.");
            List<DataRow> selected = _linesView.GetSelectedRows().Where(h => h >= 0)
                .Select(h => _linesView.GetDataRow(h)).Where(r => r != null && IsSelectable(r)).ToList();
            if (selected.Count == 0)
            {
                // Đang lọc theo một kế hoạch thì đứng ở dòng nhóm vẫn lấy đúng kế hoạch đó.
                long focusedPlan = _contextPlanLineId > 0 ? _contextPlanLineId : Lng(_linesView.GetFocusedDataRow(), "ProductionPlanLineId");
                if (focusedPlan <= 0) throw new InvalidOperationException("Đánh dấu linh kiện hoặc chọn một dòng trên cây trước.");
                selected = all.Rows.Cast<DataRow>().Where(r => Lng(r, "ProductionPlanLineId") == focusedPlan && IsSelectable(r)).ToList();
            }
            if (selected.Count == 0) throw new InvalidOperationException("Không còn linh kiện nào phải cấp cho lựa chọn này.");
            if (selected.Select(r => Lng(r, "ProductionPlanLineId")).Distinct().Count() > 1)
                throw new InvalidOperationException("Một chứng từ NO_TRACK chỉ gắn một dòng kế hoạch. Đánh dấu linh kiện của cùng một yêu cầu lớp trên.");
            long planLineId = Lng(selected[0], "ProductionPlanLineId");
            // Một mã có thể nằm ở nhiều nhánh BOM nhưng chỉ có một dòng nhu cầu => một dòng chứng từ.
            List<DataRow> picked = selected.GroupBy(r => Lng(r, "ComponentDemandLineId")).Select(g => g.First()).ToList();
            string reason = RequireReason(true);
            AdoptCreated(_repo.Create(_site, WarehouseVoucherRules.NoTrackIssue, planLineId, reason, _receiver.Text, _note.Text, Actor));
            var failed = new List<string>();
            int added = 0;
            foreach (DataRow r in picked)
            {
                try
                {
                    _repo.AddLine(_voucherId, null, null, Lng(r, "ComponentDemandLineId"), Actor);   // SL dự kiến = phần còn thiếu của nhu cầu
                    added++;
                }
                catch (Exception ex) { failed.Add(Txt(r, "ComponentPartNo") + ": " + ex.Message); }
            }
            ApplyMode();
            ReloadAll();
            SetStatus("Đã tạo chứng từ " + _voucherNo + " với " + added + " dòng NO_TRACK" +
                (failed.Count > 0 ? "; " + failed.Count + " dòng lỗi: " + string.Join(" | ", failed) : ". Quét thùng để ghi nhận cấp."), failed.Count > 0);
        }

        private static bool IsSelectable(DataRow r)
        {
            return r != null && r.Table.Columns.Contains("CanSelect") && r["CanSelect"] != DBNull.Value && Convert.ToBoolean(r["CanSelect"]);
        }

        private void AddLineClick()
        {
            RequirePost();
            if (_voucherId <= 0) throw new InvalidOperationException("Tạo chứng từ trước.");
            string part = XtraInputBox.Show("Mã linh kiện (PartNo):", "Thêm dòng", string.Empty);
            if (string.IsNullOrWhiteSpace(part)) return;
            string qtyText = XtraInputBox.Show("Số lượng dự kiến " + (_voucherType == WarehouseVoucherRules.ReturnToPart ? "trả về PART" : "cấp") + ":", "Thêm dòng", string.Empty);
            if (qtyText == null) return;
            decimal? qty = ParseQty(qtyText);
            if (!qty.HasValue) throw new InvalidOperationException("Nhập số lượng dự kiến.");
            _repo.AddLine(_voucherId, part.Trim().ToUpperInvariant(), qty, null, Actor);
            _voucherStatus = _voucherStatus == "POSTED_FULL" ? "POSTED_SHORT" : _voucherStatus;
            ReloadAll();
            SetStatus("Đã thêm dòng " + part.Trim().ToUpperInvariant() + " SL " + qty.Value.ToString("N3") + ".", false);
        }

        private DataRow FocusedLine()
        {
            DataRow r = _linesView.GetFocusedDataRow();
            if (r == null) throw new InvalidOperationException("Chọn một dòng chứng từ.");
            return r;
        }

        private void RemoveLineClick()
        {
            RequirePost();
            DataRow line = FocusedLine();
            if (Dec(line, "PostedQty") > 0M)
                throw new InvalidOperationException("Dòng đã có ghi nhận tồn kho, không được xóa. Hãy lập chứng từ trả để sửa.");
            if (XtraMessageBox.Show(this, "Xóa dòng " + Txt(line, "PartNo") + " khỏi chứng từ?", Text,
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            _repo.RemoveLine(Lng(line, "VoucherLineId"), Actor);
            ReloadAll();
            SetStatus("Đã xóa dòng " + Txt(line, "PartNo") + ".", false);
        }

        private void LineNoteClick()
        {
            RequirePost();
            DataRow line = FocusedLine();
            string note = XtraInputBox.Show("Ghi chú giao bù cho " + Txt(line, "PartNo") + " (còn thiếu " + Dec(line, "RemainingQty").ToString("N3") + "):",
                "Ghi chú giao bù", Txt(line, "ShortageNote"));
            if (note == null) return;
            _repo.SetLineNote(Lng(line, "VoucherLineId"), note, Actor);
            ReloadAll();
        }

        // ───────────────────────────── Quét thùng → ghi tồn ngay ─────────────────────────────

        private void ScanKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode != Keys.Enter) return;
            e.SuppressKeyPress = true;
            string raw = (_scan.Text ?? string.Empty).Trim();
            _scan.Text = string.Empty;
            if (raw.Length == 0) return;
            ScanAndPost(raw);
        }

        private async void ScanAndPost(string raw)
        {
            if (_busy) { SetStatus("Đang ghi nhận thùng trước, chờ xong rồi quét tiếp.", true); return; }
            try
            {
                RequirePost();
                if (_voucherId <= 0) throw new InvalidOperationException("Tạo chứng từ trước khi quét thùng.");
                if (!WarehouseVoucherRules.IsHandlingUnitQr(raw))
                    throw new InvalidOperationException("QR không hợp lệ. Kho phải quét QR thùng (" + WarehouseVoucherRules.QrFormatHint + "), không quét LOT rời.");
                if (_slot.EditValue == null || _slot.EditValue == DBNull.Value)
                    throw new InvalidOperationException("Chọn Slot đích " + WarehouseVoucherRules.TargetArea(_voucherType) + " trước khi quét.");
                int toSlot = Convert.ToInt32(_slot.EditValue);
                decimal? requested = ParseQty(_qty.Text);
                bool isReturn = _voucherType == WarehouseVoucherRules.ReturnToPart;

                _busy = true;
                _scan.Enabled = false;
                SetStatus("Đang kiểm tra thùng…", false);

                DataTable carton = await Task.Run(() => isReturn ? _repo.ResolveReturnCarton(_site, raw) : _repo.ResolveIssueCarton(_site, raw));
                if (carton == null || carton.Rows.Count == 0)
                    throw new InvalidOperationException(isReturn ? "Thùng không còn số lượng ở khu vực WIP." : "Không tìm thấy thùng còn khả dụng tại 20-PART.");
                DataRow c = carton.Rows[0];
                string partNo = Txt(c, "PartNo");
                DataRow line = _lines.Rows.Cast<DataRow>()
                    .FirstOrDefault(r => string.Equals(Txt(r, "PartNo"), partNo, StringComparison.OrdinalIgnoreCase));
                if (line == null)
                    throw new InvalidOperationException("Linh kiện " + partNo + " của thùng " + Txt(c, "ContainerCode") +
                        " chưa có dòng trên chứng từ" + (_voucherType == WarehouseVoucherRules.NoTrackIssue ? " (không thuộc các mã NO_TRACK đã chọn)." : ". Bấm THÊM DÒNG trước."));

                decimal cartonQty = isReturn
                    ? Dec(c, "WipAtSlotQty")
                    : Math.Min(Dec(c, "PartNotIssuedQty"), Dec(c, "AvailableQty"));
                decimal qty = WarehouseVoucherRules.PlanScanQuantity(Dec(line, "RemainingQty"), cartonQty, requested);
                int fromSlot = Convert.ToInt32(c["FromSlotId"]);
                long lineId = Lng(line, "VoucherLineId");

                // Cùng một thao tác bị lỗi giữa chừng (mất mạng...) thì lần quét lại dùng lại khóa → SQL không ghi đôi.
                string signature = lineId + "|" + raw + "|" + fromSlot + "|" + toSlot + "|" + qty.ToString(CultureInfo.InvariantCulture);
                string key = (signature == _lastAttempt && _lastKey != null) ? _lastKey : Guid.NewGuid().ToString("N");
                _lastAttempt = signature;
                _lastKey = key;

                string actor = Actor;
                DataTable result = await Task.Run(() => _repo.PostCarton(lineId, raw, fromSlot, toSlot, qty, actor, key));
                _lastAttempt = null;
                _lastKey = null;
                _qty.Text = string.Empty;
                if (result != null && result.Rows.Count > 0) _voucherStatus = Txt(result.Rows[0], "Status");
                ReloadAll();
                SetStatus("✔ " + Txt(c, "ContainerCode") + " | " + partNo + " | LOT " + Txt(c, "LotNo") + " | " +
                    (isReturn ? "trả " : "cấp ") + qty.ToString("N3") + " → " +
                    (result != null && result.Rows.Count > 0 ? "đã ghi " + Dec(result.Rows[0], "PostedQty").ToString("N3") + " / " + Dec(result.Rows[0], "PlannedQty").ToString("N3") : "đã ghi") +
                    " | " + WarehouseVoucherRules.StatusLabel(_voucherStatus), false);
            }
            catch (Exception ex)
            {
                SetStatus("✖ " + ex.Message, true);
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally
            {
                _busy = false;
                _scan.Enabled = CanPost && _voucherId > 0;
                _scan.Focus();
            }
        }

        // ───────────────────────────── In chứng từ ─────────────────────────────

        private void PrintClick()
        {
            if (_voucherId <= 0) throw new InvalidOperationException("Chưa có chứng từ để in.");
            ReloadAll();
            var states = _lines.Rows.Cast<DataRow>().Select(r => new WarehouseVoucherLineState
            {
                PlannedQty = Dec(r, "PlannedQty"), PostedQty = Dec(r, "PostedQty"), ShortageNote = Txt(r, "ShortageNote")
            }).ToList();
            if (_postingCount <= 0)
                throw new InvalidOperationException(WarehouseVoucherRules.PrintBlockReason(_postingCount, states));

            // Dòng chưa đủ mà chưa có ghi chú giao bù: hỏi ghi chú ngay tại đây (bắt buộc), hủy = không in.
            if (CanPost)
            {
                foreach (DataRow r in _lines.Rows.Cast<DataRow>().ToList())
                {
                    if (!WarehouseVoucherRules.NeedsShortageNote(Dec(r, "PlannedQty"), Dec(r, "PostedQty"), Txt(r, "ShortageNote"))) continue;
                    string note = XtraInputBox.Show("Dòng " + Txt(r, "PartNo") + " mới ghi " + Dec(r, "PostedQty").ToString("N3") + " / " +
                        Dec(r, "PlannedQty").ToString("N3") + ". Nhập ghi chú giao bù (bắt buộc để in):", "Ghi chú giao bù", string.Empty);
                    if (string.IsNullOrWhiteSpace(note)) { SetStatus("Chưa in: còn dòng chưa đủ chưa có ghi chú giao bù.", true); return; }
                    _repo.SetLineNote(Lng(r, "VoucherLineId"), note, Actor);
                }
                ReloadAll();
            }

            DataSet ds = _repo.GetPrint(_voucherId, Actor, true);   // SQL kiểm tra lại cả hai điều kiện in
            if (ds.Tables.Count < 3) throw new InvalidOperationException("Không nhận đủ dữ liệu in chứng từ.");
            ShowPrintPreview(ds.Tables[0], ds.Tables[1], ds.Tables[2]);
        }

        private void ShowPrintPreview(DataTable header, DataTable lines, DataTable postings)
        {
            // Cùng mẫu với Phiếu xuất linh kiện (XtraReport, QR = số chứng từ) — thay cho bản vẽ text cũ.
            var ds = new DataSet();
            ds.Tables.Add(header.Copy()); ds.Tables.Add(lines.Copy()); ds.Tables.Add(postings.Copy());
            string title = WarehouseVoucherRules.PrintTitle(Txt(header.Rows[0], "VoucherType"));
            PCTP.Modules.KhoLinhKien.ComponentSlipPrinter.PrintWarehouseVoucher(this, ds, title);
            ReloadAll();
        }
    }
}
