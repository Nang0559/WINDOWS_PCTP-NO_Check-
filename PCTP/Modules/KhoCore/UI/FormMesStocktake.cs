using System;
using System.Data;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Windows.Forms;
using OfficeOpenXml;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Security;
using PCTP.Modules.KhoCore.Repositories;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoCore.UI
{
    /// <summary>Register and first-pass operator workspace for PART/WIP/FG stocktake.</summary>
    public sealed class FormMesStocktake : XtraForm
    {
        private readonly MesStocktakeRepository _repository;
        private readonly string _siteCode;
        private readonly string _actor;
        private readonly ComboBoxEdit _area = new ComboBoxEdit();
        private readonly LookUpEdit _warehouse = new LookUpEdit();
        private readonly GridControl _headers = new GridControl();
        private readonly GridView _headerView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _lines = new GridControl();
        private readonly GridView _lineView = FvnGridLocalizer.Attach(new GridView());
        private readonly SpinEdit _countedQty = new SpinEdit();
        private readonly TextEdit _reason = new TextEdit();
        private readonly TextEdit _scan = new TextEdit();
        private readonly LabelControl _status = new LabelControl();
        private readonly CheckEdit _blind = new CheckEdit();
        private readonly CheckEdit _varianceOnly = new CheckEdit();
        private long _selectedId;
        private readonly Dictionary<string, SimpleButton> _actionButtons = new Dictionary<string, SimpleButton>();
        private readonly Dictionary<string, string> _actionTips = new Dictionary<string, string>();
        private readonly LabelControl _hint = new LabelControl();   // "Bước tiếp theo" theo trạng thái đợt đang chọn
        private SimpleButton _createButton;
        private string _pendingArea, _pendingNode;
        private long _pendingId;
        private bool _loaded;
        private bool _lastWasError;
        private readonly System.Collections.Generic.Dictionary<string, bool> _freezeRequired =
            new System.Collections.Generic.Dictionary<string, bool>();

        // Đếm mù: người đếm không được thấy tồn hệ thống / chênh lệch (docs/WMS_STOCKTAKE_DESIGN.md §7.3).
        private static readonly string[] BlindLineColumns =
            { "ExpectedQty", "ReservedQty", "VarianceQty", "CurrentOnHandQty", "DriftQty", "CurrentReservedQty",
              "VariancePct", "ReasonRequired", "ReasonMissing", "VarianceReason" };
        private static readonly string[] BlindHeaderColumns = { "VarianceLineCount", "ReasonMissingLineCount" };
        private const string StockAdjust = "WAREHOUSE.STOCK_ADJUST";
        private const string FreezeFunction = "WAREHOUSE.STOCKTAKE_FREEZE";
        private const string UploadFunction = "WAREHOUSE.STOCKTAKE_UPLOAD";

        public FormMesStocktake() : this(new MesStocktakeRepository(), AppSettingsSiteContext.Default.SiteCode) { }

        public FormMesStocktake(MesStocktakeRepository repository, string siteCode)
        {
            AuthorizationGuard.Demand("WAREHOUSE.STOCK_VIEW", "VIEW");
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
            _siteCode = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            _actor = AuthorizationGuard.ActorCode;
            if (string.IsNullOrWhiteSpace(_siteCode)) throw new InvalidOperationException("Chưa xác định Site MES.");
            Text = "MES — Kiểm kê kho PART / WIP / FG";
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1100, 680);
            BuildUi();
            Load += (s, e) =>
            {
                // Bản ứng dụng này đọc cột / view của migration 206: chặn sớm với thông báo rõ thay vì lỗi SQL khi nạp dòng.
                string reason;
                if (!_repository.IsSchemaReady(out reason))
                {
                    MessageBox.Show(this, reason, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    BeginInvoke(new Action(Close));
                    return;
                }
                _area.SelectedIndex = AreaIndex(_pendingArea);
                _loaded = true;
                ApplyPendingContext();
            };
        }

        private static int AreaIndex(string areaCode)
        {
            return string.Equals(areaCode, "WIP", StringComparison.OrdinalIgnoreCase) ? 1
                : string.Equals(areaCode, "FG", StringComparison.OrdinalIgnoreCase) ? 2 : 0;
        }

        /// <summary>
        /// Nhận ngữ cảnh từ Quản lý luồng dữ liệu kiểm kê (bấm node): chọn Area + đợt và đưa focus tới đúng nút thao tác.
        /// CHỈ chọn và focus - không tự chạy lệnh ghi; mọi lệnh vẫn do người dùng bấm, kiểm quyền và xác nhận tại đây.
        /// nodeKey: create | freeze | count | submit | approve | post | unfreeze | audit (hoặc null).
        /// </summary>
        public void PreloadContext(string siteCode, string areaCode, long stocktakeId, string nodeKey)
        {
            if (!string.IsNullOrWhiteSpace(siteCode) && !string.Equals(siteCode.Trim(), _siteCode, StringComparison.OrdinalIgnoreCase))
            {
                SetStatus("Cửa sổ Kiểm kê đang mở ở Site " + _siteCode + "; không chuyển sang Site " + siteCode.Trim() + ". Đóng cửa sổ này rồi mở lại.");
                return;
            }
            _pendingArea = areaCode;
            _pendingId = stocktakeId;
            _pendingNode = nodeKey;
            if (_loaded) ApplyPendingContext();
        }

        private void ApplyPendingContext()
        {
            string area = _pendingArea, node = _pendingNode;
            long id = _pendingId;
            _pendingArea = null; _pendingNode = null; _pendingId = 0;
            if (!string.IsNullOrWhiteSpace(area) && AreaIndex(area) != _area.SelectedIndex)
                _area.SelectedIndex = AreaIndex(area);   // kích hoạt LoadData đồng bộ
            if (id > 0 && !SelectHeader(id))
                SetStatus("Đợt #" + id + " không nằm trong bộ lọc Area / Kho hiện tại (hoặc ngoài phạm vi quyền).");
            FocusAction(node);
        }

        private bool SelectHeader(long id)
        {
            for (int i = 0; i < _headerView.RowCount; i++)
            {
                DataRow row = _headerView.GetDataRow(i);
                if (row != null && row.Table.Columns.Contains("StocktakeId") && !row.IsNull("StocktakeId")
                    && Convert.ToInt64(row["StocktakeId"]) == id)
                {
                    _headerView.FocusedRowHandle = i;
                    return true;
                }
            }
            return false;
        }

        private void FocusAction(string nodeKey)
        {
            Control target = null;
            string hint = null;
            switch (nodeKey)
            {
                case "create": target = _createButton; hint = "Chọn Area / Kho rồi bấm Tạo đợt kiểm kê."; break;
                case "freeze": target = GetActionButton("Đóng kho (khoá GD)"); hint = "Đóng kho: cần WAREHOUSE.STOCKTAKE_FREEZE / CONFIRM."; break;
                case "count": target = _scan; hint = "Quét hoặc chọn dòng, nhập SL thực đếm rồi bấm Ghi số đếm."; break;
                case "submit": target = GetActionButton("Nộp kiểm kê"); hint = "Nộp khi mọi dòng đã đếm và không còn dòng cần đếm lại."; break;
                case "approve":
                case "post": target = GetActionButton("Duyệt & ghi sổ"); hint = "Người duyệt phải khác người đếm / nộp."; break;
                case "unfreeze": target = GetActionButton("Mở kho"); hint = "Mở kho: cần WAREHOUSE.STOCKTAKE_FREEZE / CANCEL và lý do."; break;
                case "audit": target = GetActionButton("Lịch sử"); hint = "Bấm Lịch sử để xem từng lần đếm / duyệt."; break;
            }
            if (target == null) return;
            target.Focus();
            SetStatus(hint);
        }

        private SimpleButton GetActionButton(string caption)
        {
            SimpleButton button;
            return _actionButtons.TryGetValue(caption, out button) ? button : null;
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 42));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 58));
            Controls.Add(root);

            var filters = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Padding = new Padding(2, 8, 2, 0) };
            filters.Controls.Add(new LabelControl { Text = "Site: " + _siteCode, AutoSizeMode = DevExpress.XtraEditors.LabelAutoSizeMode.None, Width = 130, Padding = new Padding(0, 7, 0, 0) });
            _area.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _area.Properties.Items.AddRange(new object[] { "PART — Kho linh kiện", "WIP — Kho sản xuất", "FG — Kho thành phẩm" });
            _area.Width = 190;
            _area.SelectedIndexChanged += (s, e) => LoadData();
            filters.Controls.Add(_area);

            _warehouse.Properties.DisplayMember = "WarehouseName";
            _warehouse.Properties.ValueMember = "WarehouseId";
            _warehouse.Properties.NullText = "Tất cả kho trong Area";
            _warehouse.Width = 220;
            _warehouse.EditValueChanged += Warehouse_EditValueChanged;
            filters.Controls.Add(_warehouse);

            var create = new SimpleButton { Text = "Tạo đợt kiểm kê", Width = 130 };
            create.Click += (s, e) => RunActionWithFeedback("Tạo đợt kiểm kê", CreateStocktake);
            _createButton = create;
            create.ToolTip = "Bước 1: tạo đợt kiểm kê mới cho Area / Kho đang chọn và chụp snapshot tồn MES (trạng thái COUNTING).";
            filters.Controls.Add(create);
            var refresh = new SimpleButton { Text = "Làm mới", Width = 90 };
            refresh.Click += (s, e) => LoadData();
            refresh.ToolTip = "Nạp lại danh sách đợt kiểm kê và các dòng LOT từ hệ thống.";
            filters.Controls.Add(refresh);

            _blind.Text = "Đếm mù (ẩn tồn hệ thống)";
            _blind.Checked = true;
            _blind.Width = 190;
            _blind.ToolTip = "Bật: ẩn tồn hệ thống và chênh lệch để người đếm không bị ảnh hưởng. Chỉ người có quyền duyệt mới tắt được.";
            _blind.CheckedChanged += (s, e) => OnBlindChanged();
            filters.Controls.Add(_blind);
            _varianceOnly.Text = "Chỉ dòng lệch";
            _varianceOnly.Width = 110;
            _varianceOnly.Enabled = false;
            _varianceOnly.CheckedChanged += (s, e) => ApplyVarianceFilter();
            filters.Controls.Add(_varianceOnly);
            root.Controls.Add(filters, 0, 0);

            ConfigureGrid(_headers, _headerView);
            _headerView.FocusedRowChanged += (s, e) => { LoadLines(); UpdateActionStates(); };
            root.Controls.Add(_headers, 0, 1);

            ConfigureGrid(_lines, _lineView);
            _lineView.OptionsBehavior.Editable = false;
            _lineView.FocusedRowChanged += (s, e) => UpdateActionStates();
            _lineView.SelectionChanged += (s, e) => UpdateActionStates();
            _lineView.OptionsSelection.MultiSelect = true;   // chọn nhiều dòng cho "Xác nhận khớp" / "Ghi lý do"
            root.Controls.Add(_lines, 0, 2);

            // Vùng thao tác: gợi ý bước tiếp theo -> ô nhập -> các nhóm nút theo thứ tự quy trình ①→⑤.
            var bottom = new Panel { Dock = DockStyle.Bottom, Height = 235 };
            var groups = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = true, AutoScroll = true, Padding = new Padding(8, 4, 0, 0) };
            var inputs = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 34, WrapContents = false, Padding = new Padding(8, 5, 0, 0) };
            _hint.Dock = DockStyle.Top;
            _hint.AutoSizeMode = DevExpress.XtraEditors.LabelAutoSizeMode.None;
            _hint.Height = 28;
            _hint.Padding = new Padding(8, 6, 0, 0);
            _hint.Appearance.Font = new Font(Font, FontStyle.Bold);
            _hint.Appearance.ForeColor = Color.FromArgb(0, 84, 166);

            _countedQty.Properties.IsFloatValue = true;
            _countedQty.Properties.Mask.EditMask = "n3";
            _countedQty.Properties.MinValue = 0;
            _countedQty.Properties.MaxValue = 1000000000000m;
            _countedQty.Properties.AllowNullInput = DevExpress.Utils.DefaultBoolean.True;
            _countedQty.EditValue = null;
            _countedQty.Width = 130;
            _countedQty.ToolTip = "Số lượng thực tế đếm được cho dòng LOT đang chọn (nhập 0 nếu không còn hàng).";
            _scan.Width = 190;
            _scan.Properties.NullValuePrompt = "Quét QR / LOT / PART rồi Enter";
            _scan.ToolTip = "Quét mã QR (hoặc gõ LOT / PART) rồi Enter để tự chọn đúng dòng trên lưới.";
            _scan.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; LocateScanned(); } };
            inputs.Controls.Add(_scan);
            inputs.Controls.Add(new LabelControl { Text = "SL thực đếm", Width = 85, Padding = new Padding(8, 7, 0, 0) });
            inputs.Controls.Add(_countedQty);
            _reason.Width = 260;
            _reason.Properties.NullValuePrompt = "Lý do / ghi chú";
            _reason.ToolTip = "Lý do / ghi chú. BẮT BUỘC khi: Từ chối, Huỷ, Mở lại, Đồng bộ lại tồn, Mở kho, Ghi lý do lệch; tuỳ chọn khi Ghi số đếm.";
            inputs.Controls.Add(_reason);

            FlowLayoutPanel g1 = AddGroup(groups, "① CHUẨN BỊ (sau khi Tạo đợt)");
            AddAction(g1, "Đóng kho (khoá GD)", "Khoá mọi giao dịch tồn tại các Location của đợt để số đếm không bị lệch. Làm TRƯỚC khi đếm. Cần quyền đóng kho; chỉ dùng khi đợt đang mở.", FreezeWarehouse, 130);
            AddAction(g1, "Đồng bộ lại tồn", "Đọc lại tồn MES hiện tại nếu tồn đã đổi từ lúc tạo snapshot. Dòng đã đổi sẽ mất số đếm và phải đếm lại. Cần nhập lý do. Chỉ khi đợt COUNTING.", Rebase, 120);
            AddAction(g1, "In phiếu kiểm", "In phiếu kiểm (không có tồn hệ thống) để người đếm ghi tay.", PrintCountSheet, 100);
            AddAction(g1, "Xuất phiếu Excel", "Xuất phiếu kiểm ra Excel để điền cột CountedQty, rồi dùng \"Nhập số đếm Excel\".", ExportCountSheet, 120);

            FlowLayoutPanel g2 = AddGroup(groups, "② ĐẾM (đợt COUNTING)");
            AddAction(g2, "Ghi số đếm", "Ghi SL thực đếm cho dòng LOT đang chọn. Quét QR hoặc chọn dòng, nhập SL rồi bấm. Ô Lý do là tuỳ chọn.", CountLine);
            AddAction(g2, "Nhập số đếm Excel", "Nhập số đếm hàng loạt từ file Excel (mẫu lấy từ \"Xuất phiếu Excel\"). Ô SL để trống = chưa đếm.", ImportCountsFromExcel, 130);
            AddAction(g2, "Thêm dòng ngoài snapshot", "Thêm LOT thực tế có ở kho nhưng KHÔNG có trong snapshot (hàng thừa / sai vị trí). Bắt buộc có lý do.", AddUnexpectedLine, 170);
            AddAction(g2, "Xác nhận khớp (dòng chọn)", "Xác nhận SL đếm = tồn hệ thống cho các dòng đã chọn (Ctrl/Shift). Bạn sẽ được tính là người đếm, chỉ dùng khi đã kiểm tra thực tế.", ConfirmMatchSelected, 170);
            AddAction(g2, "Xác nhận khớp tất cả chưa đếm", "Xác nhận khớp cho TẤT CẢ dòng chưa đếm. Dùng thận trọng, chỉ khi đã kiểm tra thực tế.", ConfirmMatchAll, 190);

            FlowLayoutPanel g3 = AddGroup(groups, "③ NỘP → ④ DUYỆT");
            AddAction(g3, "Nộp kiểm kê", "Nộp đợt để chờ duyệt. Chỉ nộp được khi mọi dòng đã đếm và không còn dòng cần đếm lại (đợt COUNTING).", Submit);
            AddAction(g3, "Ghi lý do lệch (dòng chọn)", "Người duyệt ghi lý do cho các dòng lệch đã chọn. Cần tắt \"Đếm mù\", nhập lý do ở ô Lý do. Chỉ khi đợt SUBMITTED.", SetReasonSelected, 170);
            AddAction(g3, "Duyệt & ghi sổ", "Người duyệt (khác người đếm / nộp) duyệt và ghi chênh lệch vào sổ tồn MES. KHÔNG thể huỷ. Chỉ khi đợt SUBMITTED.", ApproveAndPost);
            AddAction(g3, "Từ chối", "Từ chối đợt đã nộp (REJECTED) để đếm lại. Bắt buộc nhập lý do. Chỉ khi đợt SUBMITTED.", Reject);

            FlowLayoutPanel g4 = AddGroup(groups, "⑤ KẾT THÚC / XỬ LÝ KHÁC");
            AddAction(g4, "Mở kho", "Mở khoá giao dịch kho sau khi đợt ghi sổ / huỷ (cần lý do). Chỉ khi kho đang đóng.", UnfreezeWarehouse, 80);
            AddAction(g4, "Mở lại", "Mở lại đợt bị từ chối (REJECTED) để đếm lại. Bắt buộc nhập lý do.", Reopen);
            AddAction(g4, "Huỷ", "Huỷ đợt kiểm kê (COUNTING / REJECTED / SUBMITTED). Bắt buộc nhập lý do. Đợt đã ghi sổ không huỷ được.", CancelStocktake);

            FlowLayoutPanel g5 = AddGroup(groups, "TRA CỨU");
            AddAction(g5, "Lịch sử", "Xem lịch sử đếm / nộp / duyệt của đợt đang chọn.", ShowHistory);
            AddAction(g5, "Xuất Excel", "Xuất các dòng đang hiển thị ra Excel.", ExportLines);

            bottom.Controls.Add(groups);
            bottom.Controls.Add(inputs);
            bottom.Controls.Add(_hint);
            Controls.Add(bottom);
            bottom.BringToFront();

            _lineView.RowStyle += LineView_RowStyle;

            _status.Dock = DockStyle.Bottom;
            _status.Height = 24;
            _status.Padding = new Padding(8, 4, 0, 0);
            Controls.Add(_status);
            _status.BringToFront();
            UpdateActionStates();
        }

        private static FlowLayoutPanel AddGroup(Control container, string title)
        {
            var flow = new FlowLayoutPanel { AutoSize = true, AutoSizeMode = System.Windows.Forms.AutoSizeMode.GrowAndShrink, WrapContents = false, Location = new Point(6, 18) };
            var box = new GroupBox
            {
                Text = title,
                AutoSize = true,
                AutoSizeMode = System.Windows.Forms.AutoSizeMode.GrowAndShrink,
                Margin = new Padding(0, 0, 12, 4),
                Padding = new Padding(4, 2, 4, 4)
            };
            box.Controls.Add(flow);
            container.Controls.Add(box);
            return flow;
        }

        private void SetAction(string caption, bool enabled, string whyNot)
        {
            SimpleButton button;
            if (!_actionButtons.TryGetValue(caption, out button)) return;
            button.Enabled = enabled;
            string tip;
            _actionTips.TryGetValue(caption, out tip);
            button.ToolTip = enabled || string.IsNullOrEmpty(whyNot) ? tip : tip + "\n⛔ Chưa dùng được: " + whyNot;
        }

        /// <summary>
        /// Bật/tắt nút theo trạng thái đợt đang chọn (khớp điều kiện trạng thái của các stored procedure) và gợi ý bước tiếp theo.
        /// Chỉ hướng dẫn thao tác; quyền và kiểm tra thật vẫn do AuthorizationGuard / SQL quyết định.
        /// </summary>
        private void UpdateActionStates()
        {
            DataRow header = _headerView.GetFocusedDataRow();
            bool has = header != null && _selectedId > 0;
            string status = has && header.Table.Columns.Contains("Status") ? Convert.ToString(header["Status"]) : string.Empty;
            bool frozen = has && SelectedIsFrozen();
            bool lineSelected = has && _lineView.GetFocusedDataRow() != null;
            bool counting = status == "COUNTING", submitted = status == "SUBMITTED", rejected = status == "REJECTED";
            bool open = counting || submitted || rejected;
            bool requireFreeze = open && IsFreezeRequired();
            bool blocked = requireFreeze && !frozen;   // SQL sẽ từ chối đếm / nộp / duyệt
            const string freezeFirst = "kho chưa đóng (chính sách bắt buộc đóng kho trước).";
            bool canCount = counting && !blocked;
            string whyNoCount = !counting ? null : freezeFirst;

            // CANCELLED: khóa ô nhập. Ô Lý do vẫn mở khi kho còn đóng vì "Mở kho" cần lý do.
            bool cancelled = status == "CANCELLED";
            _scan.Enabled = !cancelled;
            _countedQty.Enabled = !cancelled;
            _reason.Enabled = !cancelled || frozen;

            const string pickHeader = "chọn một đợt kiểm kê ở lưới trên.";
            Func<string, string> needStatus = needed => !has ? pickHeader : "đợt đang ở trạng thái " + status + ", cần " + needed + ".";

            SetAction("Đóng kho (khoá GD)", open && !frozen, !has ? pickHeader : frozen ? "kho đã đóng." : "chỉ đóng kho khi đợt đang mở (COUNTING / SUBMITTED / REJECTED).");
            SetAction("Đồng bộ lại tồn", counting, needStatus("COUNTING"));
            SetAction("In phiếu kiểm", has, pickHeader);
            SetAction("Xuất phiếu Excel", has, pickHeader);

            SetAction("Ghi số đếm", canCount && lineSelected, !counting ? needStatus("COUNTING") : blocked ? freezeFirst : "chọn một dòng LOT (hoặc quét QR) trước.");
            SetAction("Nhập số đếm Excel", canCount, whyNoCount ?? needStatus("COUNTING"));
            SetAction("Thêm dòng ngoài snapshot", canCount, whyNoCount ?? needStatus("COUNTING"));
            SetAction("Xác nhận khớp (dòng chọn)", canCount && lineSelected, !counting ? needStatus("COUNTING") : blocked ? freezeFirst : "chọn các dòng cần xác nhận (Ctrl/Shift).");
            SetAction("Xác nhận khớp tất cả chưa đếm", canCount, whyNoCount ?? needStatus("COUNTING"));

            SetAction("Nộp kiểm kê", canCount, whyNoCount ?? needStatus("COUNTING"));
            SetAction("Ghi lý do lệch (dòng chọn)", submitted && !IsBlind, !submitted ? needStatus("SUBMITTED") : "tắt \"Đếm mù\" (cần quyền duyệt) để thấy dòng lệch.");
            SetAction("Duyệt & ghi sổ", submitted && !blocked, submitted ? freezeFirst : needStatus("SUBMITTED"));
            SetAction("Từ chối", submitted, needStatus("SUBMITTED"));

            SetAction("Mở kho", has && frozen && status != "APPROVED", !has ? pickHeader : status == "APPROVED" ? "đợt đang duyệt & ghi sổ." : "kho không ở trạng thái đóng.");
            SetAction("Mở lại", rejected, needStatus("REJECTED"));
            SetAction("Huỷ", open, !has ? pickHeader : "đợt " + status + " không huỷ được.");

            SetAction("Lịch sử", has, pickHeader);
            SetAction("Xuất Excel", has, pickHeader);

            _hint.Text = BuildHint(has, status, frozen, requireFreeze);
        }

        /// <summary>Đọc chính sách một lần cho mỗi Area đến lần nạp lại; không đọc được thì không khóa nút, để SQL quyết định.</summary>
        private bool IsFreezeRequired()
        {
            string area = AreaCode;
            if (area == null) return false;
            bool required;
            if (_freezeRequired.TryGetValue(area, out required)) return required;
            try { required = _repository.RequiresFreeze(_siteCode, area); }
            catch (Exception) { return false; }
            _freezeRequired[area] = required;
            return required;
        }

        private static string BuildHint(bool has, string status, bool frozen, bool requireFreeze)
        {
            if (!has) return "BƯỚC 1 → Chọn Area / Kho rồi bấm \"Tạo đợt kiểm kê\" (hoặc chọn một đợt ở lưới trên).";
            switch (status)
            {
                case "COUNTING":
                    return frozen || !requireFreeze
                        ? "BƯỚC 3 → Quét QR / LOT, nhập SL thực đếm rồi \"Ghi số đếm\" (hoặc \"Nhập số đếm Excel\"). Đếm xong mọi dòng → \"Nộp kiểm kê\"."
                        : "BƯỚC 2 → Kho chưa đóng: bấm \"Đóng kho (khoá GD)\" (cần quyền). Nếu tồn đã đổi từ lúc tạo đợt, bấm thêm \"Đồng bộ lại tồn\". Sau đó mới đếm.";
                case "SUBMITTED":
                    return "BƯỚC 4 → Người duyệt (khác người đếm): tắt \"Đếm mù\" xem dòng lệch → \"Ghi lý do lệch\" → \"Duyệt & ghi sổ\" hoặc \"Từ chối\".";
                case "REJECTED":
                    return "Đợt bị từ chối → nhập lý do rồi bấm \"Mở lại\" để đếm lại, hoặc \"Huỷ\".";
                case "APPROVED":
                    return "Đợt đang được duyệt & ghi sổ — chờ hệ thống hoàn tất rồi làm mới.";
                case "POSTED":
                    return frozen
                        ? "BƯỚC 5 → Đã ghi sổ nhưng kho VẪN ĐÓNG: nhập lý do rồi bấm \"Mở kho\" để cho giao dịch trở lại."
                        : "Hoàn tất. Dùng \"Lịch sử\" / \"Xuất Excel\" để tra cứu.";
                case "CANCELLED":
                    return frozen ? "Đợt đã huỷ nhưng kho còn đóng: nhập lý do rồi bấm \"Mở kho\"." : "Đợt đã huỷ.";
                default:
                    return string.Empty;
            }
        }

        private static void ConfigureGrid(GridControl grid, GridView view)
        {
            grid.Dock = DockStyle.Fill;
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ShowAutoFilterRow = true;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsBehavior.Editable = false;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
        }

        private void AddAction(FlowLayoutPanel panel, string caption, string tip, Action action, int width = 112)
        {
            var button = new SimpleButton { Text = caption, Width = width, ToolTip = tip };
            _actionButtons[caption] = button;
            _actionTips[caption] = tip;
            button.Click += (s, e) => RunActionWithFeedback(caption, action);
            panel.Controls.Add(button);
        }

        // Mọi thao tác nghiệp vụ phải có phản hồi nổi bật; không để lỗi chỉ nằm ở status bar dưới cùng.
        private void RunActionWithFeedback(string caption, Action action)
        {
            _status.Text = string.Empty;
            _lastWasError = false;
            try { action(); }
            catch (Exception ex) { SetError(ex.Message); }

            string message = (_status.Text ?? string.Empty).Trim();
            bool noResult = message.Length == 0;
            if (noResult)
                message = "Thao tác đã kết thúc nhưng không có kết quả được ghi nhận. Hãy bấm Làm mới và kiểm tra trạng thái đợt kiểm kê.";

            bool warning = noResult || _lastWasError || message.StartsWith("⚠", StringComparison.Ordinal);
            MessageBox.Show(this, message, caption, MessageBoxButtons.OK,
                warning ? MessageBoxIcon.Warning : MessageBoxIcon.Information);
        }

        private string AreaCode
        {
            get
            {
                if (_area.SelectedIndex < 0) return null;
                return _area.SelectedIndex == 0 ? "PART" : _area.SelectedIndex == 1 ? "WIP" : "FG";
            }
        }

        private void LoadData()
        {
            if (string.IsNullOrWhiteSpace(AreaCode)) return;
            _freezeRequired.Clear();
            try
            {
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                _blind.Enabled = CanReviewVariance();
                if (!_blind.Enabled) _blind.Checked = true;
                _warehouse.EditValueChanged -= Warehouse_EditValueChanged;
                var warehouses = _repository.ListWarehouses(_siteCode, AreaCode);
                var session = UserSession.Current;
                bool hasWarehousePolicy = HasWarehousePolicy;
                var all = warehouses.Clone();
                // Người bị giới hạn theo kho không được chọn "Tất cả kho" (sẽ vượt phạm vi kho được cấp).
                if (!hasWarehousePolicy)
                {
                    var row = all.NewRow(); row["WarehouseId"] = DBNull.Value; row["WarehouseName"] = "Tất cả kho trong Area"; all.Rows.Add(row);
                }
                foreach (DataRow item in warehouses.Rows)
                {
                    string warehouseId = Convert.ToString(item["WarehouseId"]);
                    if (!hasWarehousePolicy || (session != null && session.HasDataScope("WAREHOUSE.STOCK_VIEW", "WAREHOUSE", warehouseId, _siteCode)))
                        all.ImportRow(item);
                }
                _warehouse.Properties.DataSource = all;
                _warehouse.EditValue = all.Rows.Count > 0 ? all.Rows[0]["WarehouseId"] : DBNull.Value;
                _warehouse.EditValueChanged += Warehouse_EditValueChanged;
                LoadHeaders();
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void Warehouse_EditValueChanged(object sender, EventArgs e) { LoadHeaders(); }

        private void LoadHeaders()
        {
            if (string.IsNullOrWhiteSpace(AreaCode)) return;
            _freezeRequired.Clear();
            try
            {
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                if (SelectedWarehouseId.HasValue)
                    AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "WAREHOUSE", SelectedWarehouseId.Value.ToString(), _siteCode);
                _headers.DataSource = _repository.List(_siteCode, AreaCode, SelectedWarehouseId);
                ApplyBlindMode();
                LoadLines();
                UpdateActionStates();
                SetStatus("Site " + _siteCode + " · Area " + AreaCode + FrozenSummary());
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void LoadLines()
        {
            var row = _headerView.GetFocusedDataRow();
            if (row == null) { _selectedId = 0; _lines.DataSource = null; return; }
            _selectedId = Convert.ToInt64(row["StocktakeId"]);
            try
            {
                _lines.DataSource = _repository.ListLines(_selectedId, _actor, !IsBlind);
                ApplyBlindMode();
                string notice = FreezeNotice("đếm");
                if (notice != null) SetStatus("⚠ " + notice);
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        /// <summary>Nạp lại dòng nhưng giữ nguyên dòng đang chọn và vị trí cuộn (đợt có hàng nghìn dòng).</summary>
        private void ReloadLines()
        {
            long focusedLine = 0;
            int top = _lineView.TopRowIndex;
            DataRow current = _lineView.GetFocusedDataRow();
            if (current != null && current.Table.Columns.Contains("StocktakeLineId") && current["StocktakeLineId"] != DBNull.Value)
                focusedLine = Convert.ToInt64(current["StocktakeLineId"]);
            LoadLines();
            if (focusedLine <= 0) return;
            for (int i = 0; i < _lineView.DataRowCount; i++)
            {
                DataRow row = _lineView.GetDataRow(i);
                if (row == null || row["StocktakeLineId"] == DBNull.Value || Convert.ToInt64(row["StocktakeLineId"]) != focusedLine) continue;
                _lineView.FocusedRowHandle = i;
                _lineView.TopRowIndex = top;
                return;
            }
        }

        private bool IsBlind { get { return _blind.Checked; } }

        /// <summary>Chỉ tài khoản có quyền duyệt trong Area mới được tắt chế độ đếm mù; lỗi quyền → giữ đếm mù (fail closed).</summary>
        private bool CanReviewVariance()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "APPROVE", "AREA", AreaCode, _siteCode);
                return true;
            }
            catch (Exception) { return false; }
        }

        private void OnBlindChanged()
        {
            if (IsBlind && _varianceOnly.Checked) _varianceOnly.Checked = false;
            _varianceOnly.Enabled = !IsBlind;
            ApplyBlindMode();
            // Số liệu hệ thống do SQL cấp theo chế độ đếm mù: đổi chế độ thì nạp lại dòng.
            if (_selectedId > 0) LoadLines();
            UpdateActionStates();
        }

        private void ApplyBlindMode()
        {
            foreach (string name in BlindLineColumns)
            {
                GridColumn column = _lineView.Columns[name];
                if (column != null) column.Visible = !IsBlind;
            }
            foreach (string name in BlindHeaderColumns)
            {
                GridColumn column = _headerView.Columns[name];
                if (column != null) column.Visible = !IsBlind;
            }
            // Chặn menu cột (Column Chooser) để người đếm không bật lại cột tồn. Đây là lớp chặn ở UI, không phải bảo mật phía server.
            _lineView.OptionsMenu.EnableColumnMenu = !IsBlind;
            _headerView.OptionsMenu.EnableColumnMenu = !IsBlind;
            _lineView.RefreshData();
        }

        private void ApplyVarianceFilter()
        {
            // Bộ lọc dựa trên VarianceQty nên không bao giờ bật khi đang đếm mù.
            _lineView.ActiveFilterString = _varianceOnly.Checked && !IsBlind
                ? "[CountedQty] Is Not Null And [VarianceQty] <> 0"
                : string.Empty;
        }

        private static bool HasWarehousePolicy
        {
            get
            {
                var session = UserSession.Current;
                return session != null && session.DataScopes.Any(scope =>
                    string.Equals(scope.FunctionCode, "WAREHOUSE.STOCK_VIEW", StringComparison.OrdinalIgnoreCase) &&
                    string.Equals(scope.ScopeType, "WAREHOUSE", StringComparison.OrdinalIgnoreCase));
            }
        }

        /// <summary>
        /// Quyền thao tác trên đợt đang chọn: kiểm tra Area và, khi tài khoản bị giới hạn theo kho, cả kho của đợt.
        /// Đợt toàn Area (WarehouseId NULL) bị từ chối với tài khoản chỉ có phạm vi kho.
        /// </summary>
        private void DemandStocktakeScope(string action, string functionCode = StockAdjust)
        {
            try { DemandStocktakeScopeCore(action, functionCode); }
            catch (UnauthorizedAccessException ex) when (!string.Equals(functionCode, StockAdjust, StringComparison.OrdinalIgnoreCase))
            {
                // Quyền của 3 chức năng mới (STOCKTAKE_FREEZE / _UPLOAD / _POLICY) nạp vào phiên lúc ĐĂNG NHẬP: quyền vừa cấp chưa có hiệu lực cho tới khi đăng nhập lại.
                throw new UnauthorizedAccessException(ex.Message + " Nếu quyền này vừa được cấp, hãy đăng xuất rồi đăng nhập lại để nhận quyền mới.", ex);
            }
        }

        private void DemandStocktakeScopeCore(string action, string functionCode)
        {
            bool own = string.Equals(functionCode, StockAdjust, StringComparison.OrdinalIgnoreCase);
            // Chức năng mới (đóng/mở kho, upload) kiểm quyền ở chính chức năng đó; phạm vi Area/Kho luôn lấy theo WAREHOUSE.STOCK_ADJUST (khớp phía SQL).
            if (own) AuthorizationGuard.DemandActionAndScope(StockAdjust, action, "AREA", AreaCode, _siteCode);
            else
            {
                AuthorizationGuard.Demand(functionCode, action);
                AuthorizationGuard.DemandScope(StockAdjust, "AREA", AreaCode, _siteCode);
            }
            if (!HasWarehousePolicy) return;
            var header = _headerView.GetFocusedDataRow();
            object warehouse = header == null || !header.Table.Columns.Contains("WarehouseId") ? null : header["WarehouseId"];
            if (warehouse == null || warehouse == DBNull.Value)
                throw new UnauthorizedAccessException("Đợt kiểm kê toàn Area không thuộc phạm vi kho được cấp cho tài khoản này.");
            if (own) AuthorizationGuard.DemandActionAndScope(StockAdjust, action, "WAREHOUSE", Convert.ToString(warehouse), _siteCode);
            else AuthorizationGuard.DemandScope(StockAdjust, "WAREHOUSE", Convert.ToString(warehouse), _siteCode);
        }

        /// <summary>
        /// SQL từ chối đếm / thêm dòng / nhập Excel / xác nhận khớp / nộp / duyệt khi chính sách RequireFreeze=1 mà đợt chưa đóng kho (lỗi 58504).
        /// Người đếm thường chỉ có quyền EDIT nên không tự đóng kho được: quy trình là người duyệt (có WAREHOUSE.STOCKTAKE_FREEZE / CONFIRM) đóng kho trước, rồi mới đếm.
        /// Kiểm trước ở đây để báo đúng việc cần làm; SQL vẫn là nơi chặn thật.
        /// </summary>
        private void DemandWarehouseFrozen(string doing)
        {
            string notice = FreezeNotice(doing);
            if (notice != null) throw new InvalidOperationException(notice);
        }

        private string FreezeNotice(string doing)
        {
            DataRow header = _headerView.GetFocusedDataRow();
            if (header == null || _selectedId <= 0 || SelectedIsFrozen()) return null;
            string status = header.Table.Columns.Contains("Status") ? Convert.ToString(header["Status"]) : string.Empty;
            if (status != "COUNTING" && status != "REJECTED" && status != "SUBMITTED" && status != "APPROVED") return null;
            bool require;
            try { require = _repository.RequiresFreeze(_siteCode, AreaCode); }
            catch (Exception) { return null; }   // không đọc được chính sách: để SQL quyết định
            if (!require) return null;
            var session = UserSession.Current;
            bool canFreeze = session != null && session.HasPermission(FreezeFunction, "CONFIRM");
            return canFreeze
                ? "Kho chưa đóng. Bấm \"Đóng kho (khoá GD)\" trước khi " + doing + "."
                : "Kho chưa đóng và tài khoản này không có quyền đóng kho (" + FreezeFunction + " / CONFIRM). Nhờ người duyệt có quyền đó đóng kho trước, rồi mới " + doing + ".";
        }

        private int? SelectedWarehouseId
        {
            get { return _warehouse.EditValue == null || _warehouse.EditValue == DBNull.Value ? (int?)null : Convert.ToInt32(_warehouse.EditValue); }
        }

        private void CreateStocktake()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "CREATE", "AREA", AreaCode, _siteCode);
                if (HasWarehousePolicy)
                {
                    if (!SelectedWarehouseId.HasValue) throw new UnauthorizedAccessException("Chọn một kho trong phạm vi được cấp để tạo đợt kiểm kê.");
                    AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "CREATE", "WAREHOUSE", SelectedWarehouseId.Value.ToString(), _siteCode);
                }
                if (MessageBox.Show("Tạo snapshot tồn MES hiện tại cho Area " + AreaCode + "? Đợt kiểm kê phải được thực hiện trong khung thời gian kiểm soát giao dịch kho.",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                _selectedId = _repository.Create(_siteCode, AreaCode, SelectedWarehouseId, _actor);
                LoadHeaders();
                SetStatus("Đã tạo đợt kiểm kê #" + _selectedId + ". A0 ảo không nằm trong kiểm kê vật lý. Cần \"Đóng kho\" trước khi đếm.");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void CountLine()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                DemandWarehouseFrozen("đếm");
                var row = _lineView.GetFocusedDataRow();
                if (_selectedId <= 0 || row == null) throw new InvalidOperationException("Chọn một dòng LOT cần kiểm đếm.");
                if (_countedQty.EditValue == null || _countedQty.EditValue == DBNull.Value)
                    throw new InvalidOperationException("Nhập SL thực đếm (nhập 0 nếu không còn hàng).");
                _repository.SetCount(_selectedId, Convert.ToInt64(row["StocktakeLineId"]), _countedQty.Value, _actor, _reason.Text);
                ReloadLines();
                // Không giữ số đếm cũ cho dòng kế tiếp: tránh ghi nhầm cùng một số cho LOT khác.
                _countedQty.EditValue = null;
                _scan.Text = string.Empty;
                _scan.Focus();
                SetStatus("Đã ghi số đếm cho " + Convert.ToString(row["PartNo"]) + " / " + Convert.ToString(row["LotNo"]));
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void Submit()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                DemandWarehouseFrozen("nộp kiểm kê");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                _repository.Submit(_selectedId, _actor);
                LoadHeaders();
                SetStatus("Đã nộp đợt kiểm kê để duyệt.");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void ApproveAndPost()
        {
            try
            {
                DemandStocktakeScope("APPROVE");
                DemandWarehouseFrozen("duyệt & ghi sổ");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (MessageBox.Show("Duyệt và ghi toàn bộ chênh lệch vào MES Inventory Ledger? Thao tác không thể huỷ.",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
                _repository.ApproveAndPost(_selectedId, _actor);
                LoadHeaders();
                SetStatus("Đã duyệt và ghi sổ điều chỉnh tồn MES.");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void Reject()
        {
            try
            {
                DemandStocktakeScope("APPROVE");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do từ chối.");
                _repository.Reject(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus("Đã từ chối đợt kiểm kê.");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void CancelStocktake()
        {
            try
            {
                // Đợt đã nộp là hồ sơ chờ duyệt: huỷ cần quyền duyệt như Từ chối (SQL kiểm lại); COUNTING / REJECTED chỉ cần EDIT.
                var header = _headerView.GetFocusedDataRow();
                bool submitted = header != null && header.Table.Columns.Contains("Status") && Convert.ToString(header["Status"]) == "SUBMITTED";
                DemandStocktakeScope(submitted ? "APPROVE" : "EDIT");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do huỷ.");
                string stocktakeNo = header != null && header.Table.Columns.Contains("StocktakeNo")
                    ? Convert.ToString(header["StocktakeNo"]) : "#" + _selectedId;
                string warning = "Xác nhận HUỶ đợt kiểm kê " + stocktakeNo + "?\n\n"
                    + "Lý do: " + _reason.Text.Trim() + "\n\n"
                    + "Đợt kiểm kê sẽ chuyển sang CANCELLED. Nếu đợt đang đóng kho, hệ thống sẽ xử lý mở kho theo quy tắc SQL. "
                    + "Thao tác này được ghi vào lịch sử và không thể tiếp tục đếm trên đợt đã huỷ.";
                if (MessageBox.Show(this, warning, "Xác nhận huỷ kiểm kê",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes)
                {
                    SetStatus("Đã giữ nguyên đợt kiểm kê; không thực hiện huỷ.");
                    return;
                }
                _repository.Cancel(_selectedId, _actor, _reason.Text.Trim());
                LoadHeaders();
                SetStatus("Đã huỷ đợt kiểm kê " + stocktakeNo + ".");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void Reopen()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do mở lại.");
                _repository.Reopen(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus("Đã mở lại đợt kiểm kê để đếm lại.");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void Rebase()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do đồng bộ lại tồn.");
                if (MessageBox.Show("Đọc lại tồn MES hiện tại. Các dòng đã đổi so với snapshot sẽ bị xoá số đếm và phải đếm lại. Tiếp tục?",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                int changed = _repository.Rebase(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus(changed == 0 ? "Tồn MES không thay đổi so với snapshot." : "Đã đồng bộ lại " + changed + " dòng; cần đếm lại các dòng này.");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void AddUnexpectedLine()
        {
            try
            {
                DemandStocktakeScope("EDIT");
                DemandWarehouseFrozen("thêm dòng");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                var location = new TextEdit(); var part = new TextEdit(); var lot = new TextEdit();
                var state = new ComboBoxEdit(); var qty = new SpinEdit(); var note = new TextEdit(); var slot = new TextEdit();
                state.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
                state.Properties.Items.AddRange(new object[] { "AVAILABLE", "QUARANTINE", "WIP", "FG", "BLOCKED" });
                state.SelectedIndex = AreaCode == "WIP" ? 2 : AreaCode == "FG" ? 3 : 0;
                qty.Properties.IsFloatValue = true; qty.Properties.Mask.EditMask = "n3"; qty.Properties.MinValue = 0; qty.Properties.MaxValue = 1000000000000m;
                note.Text = _reason.Text;
                using (var dialog = new XtraForm { Text = "Thêm dòng ngoài snapshot (hàng thừa / sai vị trí)", Size = new Size(430, 368), StartPosition = FormStartPosition.CenterParent, FormBorderStyle = FormBorderStyle.FixedDialog, MaximizeBox = false, MinimizeBox = false })
                {
                    string[] captions = { "Location", "PartNo", "LotNo", "Trạng thái", "SL thực đếm", "Lý do (bắt buộc)", "SlotId (nếu cần)" };
                    Control[] editors = { location, part, lot, state, qty, note, slot };
                    for (int i = 0; i < editors.Length; i++)
                    {
                        dialog.Controls.Add(new LabelControl { Text = captions[i], Location = new Point(16, 22 + i * 38), Width = 110 });
                        editors[i].Location = new Point(130, 18 + i * 38); editors[i].Width = 260;
                        dialog.Controls.Add(editors[i]);
                    }
                    var ok = new SimpleButton { Text = "Thêm", DialogResult = DialogResult.OK, Location = new Point(214, 294), Width = 84 };
                    var cancel = new SimpleButton { Text = "Đóng", DialogResult = DialogResult.Cancel, Location = new Point(306, 294), Width = 84 };
                    dialog.Controls.Add(ok); dialog.Controls.Add(cancel);
                    dialog.AcceptButton = ok; dialog.CancelButton = cancel;
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                }
                int parsedSlot = 0;
                if (slot.Text.Trim().Length > 0 && (!int.TryParse(slot.Text.Trim(), out parsedSlot) || parsedSlot <= 0))
                    throw new InvalidOperationException("SlotId phải là số nguyên dương.");
                long lineId = _repository.AddLine(_selectedId, location.Text, part.Text, lot.Text, Convert.ToString(state.EditValue), qty.Value, _actor, note.Text,
                    parsedSlot > 0 ? (int?)parsedSlot : null);
                LoadLines();
                SetStatus("Đã thêm dòng ngoài snapshot #" + lineId + " (đánh dấu IsUnexpected).");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void ShowHistory()
        {
            try
            {
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                var grid = new GridControl { Dock = DockStyle.Fill };
                var view = FvnGridLocalizer.Attach(new GridView());
                ConfigureGrid(grid, view);
                grid.DataSource = _repository.ListEvents(_selectedId);
                using (var dialog = new XtraForm { Text = "Lịch sử đợt kiểm kê #" + _selectedId, Size = new Size(1100, 520), StartPosition = FormStartPosition.CenterParent })
                {
                    dialog.Controls.Add(grid);
                    dialog.ShowDialog(this);
                }
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void ExportLines()
        {
            try
            {
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                AuthorizationGuard.DemandScope("WAREHOUSE.STOCK_VIEW", "AREA", AreaCode, _siteCode);
                using (var dialog = new SaveFileDialog { Filter = "Excel (*.xlsx)|*.xlsx", FileName = "KiemKe_" + AreaCode + "_" + _selectedId + ".xlsx" })
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    _lineView.ExportToXlsx(dialog.FileName);
                    SetStatus("Đã xuất " + Path.GetFileName(dialog.FileName));
                }
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        /// <summary>
        /// Tìm dòng theo chuỗi quét. Một dòng chỉ được chọn khi khớp LOT hoặc PART của một token trong mã QR;
        /// token Location chỉ dùng để thu hẹp. Nếu vẫn còn nhiều dòng ngang điểm thì KHÔNG tự chọn dòng đầu tiên.
        /// </summary>
        private void LocateScanned()
        {
            string raw = (_scan.Text ?? string.Empty).Trim();
            if (raw.Length == 0 || _lineView.DataRowCount == 0) return;
            string[] tokens = raw.Split(new[] { ':', ';', '|', ',', ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);

            var best = new List<int>();
            int bestScore = 0;
            var locationOnly = new List<int>();
            for (int i = 0; i < _lineView.DataRowCount; i++)
            {
                DataRow row = _lineView.GetDataRow(i);
                if (row == null) continue;
                bool lot = TokenMatches(tokens, row["LotNo"]);
                bool part = TokenMatches(tokens, row["PartNo"]);
                bool location = TokenMatches(tokens, row["LocationNo"]);
                if (!lot && !part)
                {
                    if (location) locationOnly.Add(i);
                    continue;
                }
                int score = (lot ? 4 : 0) + (part ? 2 : 0) + (location ? 1 : 0);
                if (score > bestScore) { bestScore = score; best.Clear(); }
                if (score == bestScore) best.Add(i);
            }

            if (best.Count == 0) best = locationOnly;
            if (best.Count == 1)
            {
                int handle = best[0];
                DataRow row = _lineView.GetDataRow(handle);
                _lineView.FocusedRowHandle = handle;
                _lineView.MakeRowVisible(handle);
                _scan.SelectAll();
                _countedQty.Focus();
                SetStatus("Đã chọn " + Convert.ToString(row["PartNo"]) + " / " + Convert.ToString(row["LotNo"]) + " @ " + Convert.ToString(row["LocationNo"]) +
                          ". Nhập SL thực đếm rồi Ghi số đếm.");
                return;
            }
            if (best.Count > 1)
            {
                SetStatus("Có " + best.Count + " dòng khớp \"" + raw + "\" (cùng PART/LOT ở nhiều Location hoặc trạng thái). Quét thêm Location hoặc chọn đúng dòng trên lưới.");
                return;
            }
            SetStatus("Không có dòng nào khớp \"" + raw + "\". Dùng \"Thêm dòng ngoài snapshot\" nếu là hàng thừa.");
        }

        private static bool TokenMatches(string[] tokens, object value)
        {
            string text = Convert.ToString(value);
            if (string.IsNullOrEmpty(text)) return false;
            return tokens.Any(t => string.Equals(t, text, StringComparison.OrdinalIgnoreCase));
        }

        private void LineView_RowStyle(object sender, RowStyleEventArgs e)
        {
            if (e.RowHandle < 0) return;
            DataRow row = _lineView.GetDataRow(e.RowHandle);
            if (row == null) return;
            decimal reserved = row["CurrentReservedQty"] == DBNull.Value ? 0m : Convert.ToDecimal(row["CurrentReservedQty"]);
            bool counted = row["CountedQty"] != DBNull.Value;
            Color color;
            if (row["DriftQty"] != DBNull.Value && Convert.ToDecimal(row["DriftQty"]) != 0m)
                color = Color.FromArgb(255, 235, 156);           // tồn MES đã đổi sau snapshot → cần đồng bộ & đếm lại
            else if (row.Table.Columns.Contains("RecountRequired") && row["RecountRequired"] != DBNull.Value && Convert.ToBoolean(row["RecountRequired"]))
                color = Color.FromArgb(248, 203, 173);           // lệch vượt ngưỡng: người khác phải đếm lại (không lộ số khi đếm mù)
            else if (!IsBlind && counted && Convert.ToDecimal(row["CountedQty"]) < reserved)
                color = Color.FromArgb(255, 199, 206);           // đếm thấp hơn lượng reserve
            else if (!IsBlind && counted && row["VarianceQty"] != DBNull.Value && Convert.ToDecimal(row["VarianceQty"]) != 0m)
                color = Color.FromArgb(252, 228, 214);           // có chênh lệch
            else if (row["IsUnexpected"] != DBNull.Value && Convert.ToBoolean(row["IsUnexpected"]))
                color = Color.FromArgb(221, 235, 247);           // dòng ngoài snapshot
            else return;
            // HighPriority ép màu trạng thái lên cả dòng đang chọn nên che mất nền chọn (chọn nhiều dòng cho "Xác nhận khớp" / "Ghi lý do" không thấy dòng nào được chọn).
            // Dòng được chọn: trộn màu trạng thái với màu chọn để vẫn nhận ra cả hai.
            if (_lineView.IsRowSelected(e.RowHandle)) color = Blend(color, SelectedRowColor, 0.55);
            e.Appearance.BackColor = color;
            e.Appearance.ForeColor = Color.Black;
            e.HighPriority = true;
        }

        private static readonly Color SelectedRowColor = Color.FromArgb(91, 155, 213);

        /// <summary>Trộn hai màu: <paramref name="weight"/> là tỉ trọng của <paramref name="top"/> (0..1).</summary>
        private static Color Blend(Color baseColor, Color top, double weight)
        {
            Func<int, int, int> mix = (a, b) => (int)Math.Round(a * (1 - weight) + b * weight);
            return Color.FromArgb(mix(baseColor.R, top.R), mix(baseColor.G, top.G), mix(baseColor.B, top.B));
        }

        private string FrozenSummary()
        {
            int frozen = 0, total = 0;
            if (_headers.DataSource is DataTable table && table.Columns.Contains("IsFrozen"))
                foreach (DataRow r in table.Rows)
                {
                    string status = Convert.ToString(r["Status"]);
                    if (status == "COUNTING" || status == "SUBMITTED" || status == "REJECTED" || status == "APPROVED") total++;
                    if (r["IsFrozen"] != DBNull.Value && Convert.ToBoolean(r["IsFrozen"])) frozen++;
                }
            return frozen > 0 ? " · KHO ĐANG ĐÓNG (" + frozen + " đợt) — giao dịch tồn bị chặn" : (total > 0 ? " · kho chưa đóng" : string.Empty);
        }

        private bool SelectedIsFrozen()
        {
            var header = _headerView.GetFocusedDataRow();
            return header != null && header.Table.Columns.Contains("IsFrozen") && header["IsFrozen"] != DBNull.Value && Convert.ToBoolean(header["IsFrozen"]);
        }

        private void FreezeWarehouse()
        {
            try
            {
                DemandStocktakeScope("CONFIRM", FreezeFunction);
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (MessageBox.Show("Đóng kho: mọi giao dịch tồn (nhập, xuất, chuyển, điều chỉnh...) tại các Location của đợt này sẽ bị chặn cho đến khi đợt được ghi sổ hoặc huỷ (kho tự mở), hoặc bấm \"Mở kho\". Tiếp tục?",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
                _repository.Freeze(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus("Đã đóng kho cho đợt #" + _selectedId + ". Nếu tồn đã đổi từ lúc tạo snapshot, bấm \"Đồng bộ lại tồn\" rồi mới đếm." + FrozenSummary());
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void UnfreezeWarehouse()
        {
            try
            {
                DemandStocktakeScope("CANCEL", FreezeFunction);
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                var header = _headerView.GetFocusedDataRow();
                string status = header != null && header.Table.Columns.Contains("Status") ? Convert.ToString(header["Status"]) : string.Empty;
                if ((status == "POSTED" || status == "CANCELLED") && !SelectedIsFrozen())
                    throw new InvalidOperationException("Kho đã tự mở khi đợt " + (status == "POSTED" ? "ghi sổ" : "bị huỷ") + "; không cần mở kho.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do mở kho.");
                if (MessageBox.Show("Mở kho: cho phép giao dịch tồn trở lại. Nếu đợt còn mở, phải đóng kho lại và kiểm tra drift trước khi duyệt. Tiếp tục?",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                _repository.Unfreeze(_selectedId, _actor, _reason.Text);
                LoadHeaders();
                SetStatus("Đã mở kho cho đợt #" + _selectedId + "." + FrozenSummary());
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        /// <summary>Phiếu kiểm: chỉ Location / Part / LOT / ĐVT, KHÔNG có tồn hệ thống (đếm mù), cột trống để ghi tay.</summary>
        private DataTable BuildCountSheet()
        {
            if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
            DemandStocktakeScope("EDIT");
            DataTable lines = _repository.ListLines(_selectedId, _actor, false);   // phiếu kiểm luôn mù: không bao giờ xin tồn hệ thống
            var sheet = new DataTable();
            foreach (string c in new[] { "LocationNo", "SlotId", "PartNo", "LotNo", "StockState", "UomCode" }) sheet.Columns.Add(c, typeof(string));
            foreach (DataRow r in lines.Rows)
            {
                if (r["InventoryTransactionId"] != DBNull.Value) continue;
                sheet.Rows.Add(r["LocationNo"], r["PostingSlotId"], r["PartNo"], r["LotNo"], r["StockState"], r["UomCode"]);
            }
            return sheet;
        }

        private void PrintCountSheet()
        {
            try
            {
                DataTable sheet = BuildCountSheet();
                sheet.Columns.Add("CountedQty", typeof(string));
                sheet.Columns.Add("CountedBy", typeof(string));
                sheet.Columns.Add("Note", typeof(string));
                var grid = new GridControl();
                var view = FvnGridLocalizer.Attach(new GridView());
                ConfigureGrid(grid, view);
                grid.DataSource = sheet;
                view.PopulateColumns();
                view.OptionsPrint.AutoWidth = true;
                view.OptionsPrint.PrintHeader = true;
                view.OptionsView.ShowAutoFilterRow = false;
                grid.ForceInitialize();
                grid.ShowPrintPreview();
                SetStatus("Phiếu kiểm " + sheet.Rows.Count + " dòng (không có tồn hệ thống).");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void ExportCountSheet()
        {
            try
            {
                DataTable sheet = BuildCountSheet();
                using (var dialog = new SaveFileDialog { Filter = "Excel (*.xlsx)|*.xlsx", FileName = "PhieuKiemKe_" + AreaCode + "_" + _selectedId + ".xlsx" })
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    using (var package = new ExcelPackage())
                    {
                        ExcelWorksheet ws = package.Workbook.Worksheets.Add("KiemKe");
                        string[] headers = { "LocationNo", "PartNo", "LotNo", "StockState", "UomCode", "CountedQty", "Note" };
                        for (int c = 0; c < headers.Length; c++) ws.Cells[1, c + 1].Value = headers[c];
                        for (int i = 0; i < sheet.Rows.Count; i++)
                            for (int c = 0; c < 5; c++) ws.Cells[i + 2, c + 1].Value = Convert.ToString(sheet.Rows[i][c]);
                        ws.Cells[1, 1, 1, headers.Length].Style.Font.Bold = true;
                        ws.Cells[2, 6, Math.Max(2, sheet.Rows.Count + 1), 6].Style.Numberformat.Format = "#,##0.000";
                        ws.Cells.AutoFitColumns();
                        package.SaveAs(new FileInfo(dialog.FileName));
                    }
                    SetStatus("Đã xuất phiếu " + sheet.Rows.Count + " dòng. Điền cột CountedQty rồi dùng \"Nhập số đếm Excel\".");
                }
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private static string Cell(ExcelWorksheet ws, int row, int col)
        {
            return col <= 0 ? null : (Convert.ToString(ws.Cells[row, col].Value) ?? string.Empty).Trim();
        }

        private void ImportCountsFromExcel()
        {
            try
            {
                DemandStocktakeScope("CREATE", UploadFunction);
                DemandWarehouseFrozen("nhập số đếm");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                string path;
                using (var dialog = new OpenFileDialog { Filter = "Excel (*.xlsx)|*.xlsx" })
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    path = dialog.FileName;
                }
                var rows = new DataTable();
                rows.Columns.Add("RowNo", typeof(int));
                rows.Columns.Add("LocationNo", typeof(string));
                rows.Columns.Add("PartNo", typeof(string));
                rows.Columns.Add("LotNo", typeof(string));
                rows.Columns.Add("StockState", typeof(string));
                rows.Columns.Add("CountedQty", typeof(decimal));
                rows.Columns.Add("Note", typeof(string));
                rows.Columns.Add("SlotId", typeof(int));
                var parseErrors = new List<string>();
                int blank = 0;
                using (var package = new ExcelPackage(new FileInfo(path)))
                {
                    ExcelWorksheet ws = package.Workbook.Worksheets.FirstOrDefault();
                    if (ws == null || ws.Dimension == null) throw new InvalidOperationException("File Excel trống.");
                    var col = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                    for (int c = 1; c <= ws.Dimension.End.Column; c++)
                    {
                        string h = Cell(ws, 1, c);
                        if (!string.IsNullOrEmpty(h) && !col.ContainsKey(h)) col[h] = c;
                    }
                    foreach (string need in new[] { "LocationNo", "PartNo", "LotNo", "CountedQty" })
                        if (!col.ContainsKey(need)) throw new InvalidOperationException("Thiếu cột \"" + need + "\" ở dòng tiêu đề (dùng \"Xuất phiếu Excel\" làm mẫu).");
                    int stateCol = col.ContainsKey("StockState") ? col["StockState"] : 0;
                    int noteCol = col.ContainsKey("Note") ? col["Note"] : 0;
                    int slotCol = col.ContainsKey("SlotId") ? col["SlotId"] : 0;
                    for (int r = 2; r <= ws.Dimension.End.Row; r++)
                    {
                        string location = Cell(ws, r, col["LocationNo"]), part = Cell(ws, r, col["PartNo"]), lot = Cell(ws, r, col["LotNo"]);
                        string qtyText = Cell(ws, r, col["CountedQty"]);
                        if (location.Length == 0 && part.Length == 0 && lot.Length == 0) continue;
                        if (qtyText.Length == 0) { blank++; continue; }   // ô SL trống = chưa đếm, không gửi
                        decimal qty;
                        object raw = ws.Cells[r, col["CountedQty"]].Value;
                        if (raw is double) qty = Convert.ToDecimal((double)raw);
                        else
                        {
                            // Ô văn bản: chỉ nhận dạng 12 hoặc 12.5 / 12,5 (dấu . hoặc , là dấu thập phân). "1,234.5" hay "1.234,5" bị từ chối
                            // vì không thể biết dấu nào là dấu nghìn — tránh đọc "1,5" thành 15.
                            if (!System.Text.RegularExpressions.Regex.IsMatch(qtyText, @"^[0-9]+([.,][0-9]{1,6})?$") ||
                                !decimal.TryParse(qtyText.Replace(',', '.'), System.Globalization.NumberStyles.AllowDecimalPoint,
                                    System.Globalization.CultureInfo.InvariantCulture, out qty))
                            { parseErrors.Add("Dòng " + r + ": SL \"" + qtyText + "\" không đọc được (nhập ô số, hoặc văn bản dạng 12 / 12.5)."); continue; }
                        }
                        if (location.Length == 0 || part.Length == 0 || lot.Length == 0) { parseErrors.Add("Dòng " + r + ": thiếu LocationNo / PartNo / LotNo."); continue; }
                        string state = Cell(ws, r, stateCol);
                        string note = Cell(ws, r, noteCol);
                        string slotText = slotCol == 0 ? string.Empty : Cell(ws, r, slotCol);
                        int slotId = 0;
                        if (slotText.Length > 0 && (!int.TryParse(slotText, out slotId) || slotId <= 0))
                        { parseErrors.Add("Dòng " + r + ": SlotId \"" + slotText + "\" không hợp lệ."); continue; }
                        rows.Rows.Add(r, location, part, lot, string.IsNullOrEmpty(state) ? (object)DBNull.Value : state, qty,
                            string.IsNullOrEmpty(note) ? (object)DBNull.Value : note, slotId > 0 ? (object)slotId : DBNull.Value);
                    }
                }
                if (parseErrors.Count > 0)
                {
                    ShowTextDialog("File có " + parseErrors.Count + " dòng lỗi định dạng — chưa gửi gì lên hệ thống", string.Join(Environment.NewLine, parseErrors.Take(200)));
                    return;
                }
                if (rows.Rows.Count == 0) throw new InvalidOperationException("Không có dòng nào có SL đếm (bỏ qua " + blank + " dòng để trống).");
                DialogResult choice = MessageBox.Show("Ghi " + rows.Rows.Count + " dòng số đếm (bỏ qua " + blank + " dòng để trống)?\r\n\r\nYes = tất cả hoặc không (một dòng lỗi thì không ghi dòng nào)\r\nNo = ghi dòng hợp lệ, liệt kê dòng lỗi\r\nCancel = huỷ",
                    Text, MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
                if (choice == DialogResult.Cancel) return;
                var result = _repository.ImportCounts(_selectedId, _actor, rows, Path.GetFileName(path), choice == DialogResult.Yes);
                ReloadLines();
                LoadHeaders();
                string summary = "Import: ghi " + result.Applied + ", từ chối " + result.Rejected + (result.ImportBatchId.HasValue ? " (batch #" + result.ImportBatchId + ")" : " (không ghi gì)") + ".";
                SetStatus(summary);
                if (result.Rejected > 0 || result.Applied == 0)
                {
                    _lastWasError = true;
                    var lines = result.Rows.AsEnumerable().Where(x => Convert.ToString(x["Status"]) != "APPLIED")
                        .Select(x => "Dòng " + x["RowNo"] + " [" + x["Status"] + "] " + x["LocationNo"] + " / " + x["PartNo"] + " / " + x["LotNo"] + ": " + x["Message"]);
                    ShowTextDialog(summary, string.Join(Environment.NewLine, lines.Take(500)));
                }
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void ShowTextDialog(string title, string body)
        {
            using (var dialog = new XtraForm { Text = title, Size = new Size(900, 520), StartPosition = FormStartPosition.CenterParent })
            {
                dialog.Controls.Add(new MemoEdit { Dock = DockStyle.Fill, Text = body, Properties = { ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false } });
                dialog.ShowDialog(this);
            }
        }

        private List<long> SelectedLineIds()
        {
            var ids = new List<long>();
            foreach (int handle in _lineView.GetSelectedRows())
            {
                DataRow row = _lineView.GetDataRow(handle);
                if (row != null && row["StocktakeLineId"] != DBNull.Value) ids.Add(Convert.ToInt64(row["StocktakeLineId"]));
            }
            if (ids.Count == 0)
            {
                DataRow focused = _lineView.GetFocusedDataRow();
                if (focused != null && focused["StocktakeLineId"] != DBNull.Value) ids.Add(Convert.ToInt64(focused["StocktakeLineId"]));
            }
            return ids;
        }

        private void ConfirmMatch(bool all)
        {
            try
            {
                DemandStocktakeScope("CONFIRM", UploadFunction);
                DemandWarehouseFrozen("xác nhận khớp");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                List<long> ids = all ? new List<long>() : SelectedLineIds();
                if (!all && ids.Count == 0) throw new InvalidOperationException("Chọn (Ctrl/Shift) các dòng cần xác nhận khớp.");
                string what = all ? "TẤT CẢ dòng chưa đếm" : ids.Count + " dòng đã chọn (chỉ dòng chưa đếm)";
                if (MessageBox.Show("Xác nhận SL đếm = tồn hệ thống cho " + what + "? Bạn đã thấy số tồn nên sẽ được tính là người đếm các dòng này (không được duyệt đợt này). Chỉ làm khi đã kiểm tra thực tế.",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
                var r = _repository.ConfirmMatch(_selectedId, _actor, ids, all);
                ReloadLines();
                LoadHeaders();
                SetStatus("Xác nhận khớp " + r.Item1 + " dòng; bỏ qua " + r.Item2 + " dòng lệch drift (cần Đồng bộ lại tồn) và " + r.Item3 + " dòng khác (đã đếm / ngoài snapshot).");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void ConfirmMatchSelected() { ConfirmMatch(false); }
        private void ConfirmMatchAll() { ConfirmMatch(true); }

        /// <summary>Ghi lý do ở bước duyệt: một lý do áp cho các dòng lệch đang chọn (hoặc dòng đang focus).</summary>
        private void SetReasonSelected()
        {
            try
            {
                DemandStocktakeScope("APPROVE");
                if (_selectedId <= 0) throw new InvalidOperationException("Chọn đợt kiểm kê.");
                if (IsBlind) throw new InvalidOperationException("Tắt chế độ đếm mù để thấy dòng lệch trước khi ghi lý do.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do vào ô \"Lý do / ghi chú\".");
                List<long> ids = SelectedLineIds();
                if (ids.Count == 0) throw new InvalidOperationException("Chọn các dòng lệch cần ghi lý do.");
                var map = new Dictionary<long, string>();
                foreach (long id in ids) map[id] = _reason.Text.Trim();
                int updated = _repository.SetVarianceReasons(_selectedId, _actor, map);
                ReloadLines();
                LoadHeaders();
                SetStatus("Đã ghi lý do cho " + updated + " dòng lệch (dòng không lệch bị bỏ qua). Chỉ ghi được khi đợt đã nộp (SUBMITTED).");
            }
            catch (Exception ex) { SetError(ex.Message); }
        }

        private void SetStatus(string message) { _lastWasError = false; _status.Text = message ?? string.Empty; }

        private void SetError(string message) { SetStatus(message); _lastWasError = true; }
    }
}