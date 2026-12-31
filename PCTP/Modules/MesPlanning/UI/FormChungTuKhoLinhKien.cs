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
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// "Chứng từ yêu cầu linh kiện" = chứng từ TỰ KHAI BÁO của kho linh kiện (migration 196), KHÔNG gắn phiếu yêu cầu của sản xuất:
    /// cấp mã NO_TRACK, cấp bổ sung ngoài BOM, trả linh kiện thừa về PART. Tồn kho được ghi ngay khi quét thùng; chứng từ in ra có chữ ký
    /// chỉ in được sau khi đã ghi nhận trên phần mềm (đủ / chưa đủ kèm ghi chú giao bù).
    /// Phiếu yêu cầu do sản xuất gửi từ Control Tower vẫn xử lý ở màn "Yêu cầu / Xuất linh kiện PART → WIP".
    /// </summary>
    public sealed class FormChungTuKhoLinhKien : XtraForm
    {
        private readonly IWarehouseVoucherRepository _repo;
        private readonly GridControl _vouchers = new GridControl();
        private readonly GridControl _lines = new GridControl();
        private readonly GridView _voucherView;
        private readonly GridView _lineView;
        // Form theo Site: mọi lệnh gọi service truyền Site tường minh và quyền kiểm theo đúng Site đó (AuthorizationGuard.DemandScope),
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteLookupEdit _site = new FvnSiteLookupEdit { SyncActiveSite = false };
        private readonly ComboBoxEdit _maker = new ComboBoxEdit();
        private readonly ComboBoxEdit _status = new ComboBoxEdit();
        private readonly List<string> _makerCodes = new List<string> { null };
        private FvnConsoleScreenFrame _frame;
        private readonly SimpleButton _proposalButton = new SimpleButton();

        private static readonly string[] StatusCodes = { null, "DRAFT", "POSTED_SHORT", "POSTED_FULL" };

        public FormChungTuKhoLinhKien() : this(new WarehouseVoucherRepository()) { }

        public FormChungTuKhoLinhKien(IWarehouseVoucherRepository repo)
        {
            AuthorizationGuard.Demand("MES.COMPONENT_DEMAND", "VIEW");
            _repo = repo ?? throw new ArgumentNullException(nameof(repo));
            _voucherView = FvnGridLocalizer.Attach(new GridView(_vouchers));
            _lineView = FvnGridLocalizer.Attach(new GridView(_lines));
            Text = "Chứng từ kho linh kiện";
            AutoScaleMode = AutoScaleMode.Dpi;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            Size = new Size(1360, 850);
            MinimumSize = new Size(1280, 720);
            BuildUi();
            Load += (s, e) =>
            {
                _site.LoadForFunctions(new[] { "MES.COMPONENT_DEMAND", "MES.COMPONENT_ISSUE" });
                if (_site.SiteCount == 0)
                {
                    SetStatus(string.IsNullOrEmpty(_site.LastError)
                        ? "Không tìm thấy Site trong phạm vi được cấp cho tài khoản." : _site.LastError, true);
                    return;
                }
                LoadMakers();
                LoadVouchers(0);
            };
        }

        private static bool CanPost
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM"); }
        }

        private void BuildUi()
        {
            _site.Width = 150;
            _site.SiteChanged += (s, e) => LoadVouchers(0);

            _maker.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _maker.Width = 190;
            _maker.Properties.Items.Add("Tất cả Maker");
            _maker.SelectedIndex = 0;
            _maker.SelectedIndexChanged += (s, e) => LoadVouchers(0);
            _status.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _status.Width = 160;
            _status.Properties.Items.AddRange(new object[] { "Tất cả trạng thái", WarehouseVoucherRules.StatusLabel("DRAFT"),
                WarehouseVoucherRules.StatusLabel("POSTED_SHORT"), WarehouseVoucherRules.StatusLabel("POSTED_FULL") });
            _status.SelectedIndex = 0;
            _status.SelectedIndexChanged += (s, e) => LoadVouchers(0);

            var reload = new SimpleButton();
            FvnConsoleScreen.StyleButton(reload, "TẢI LẠI", 100, (s, e) => LoadVouchers(0));
            var noTrack = new SimpleButton();
            FvnConsoleScreen.StyleButton(noTrack, "CẤP NO_TRACK", 140, (s, e) => OpenEditor(0, WarehouseVoucherRules.NoTrackIssue), CanPost);
            FvnConsoleScreen.StyleButton(_proposalButton, "ĐỀ XUẤT TỪ SX", 170, (s, e) => OpenProposals());
            var extra = new SimpleButton();
            FvnConsoleScreen.StyleButton(extra, "CẤP BỔ SUNG", 130, (s, e) => OpenEditor(0, WarehouseVoucherRules.ExtraIssue), CanPost);
            var ret = new SimpleButton();
            FvnConsoleScreen.StyleButton(ret, "TRẢ VỀ PART", 120, (s, e) => OpenEditor(0, WarehouseVoucherRules.ReturnToPart), CanPost);
            var open = new SimpleButton();
            FvnConsoleScreen.StyleButton(open, "MỞ / GHI NHẬN / IN", 160, (s, e) => OpenSelected());
            var reconcile = new SimpleButton();
            FvnConsoleScreen.StyleButton(reconcile, "ĐỐI SOÁT TỒN", 130, (s, e) => OpenReconcile());

            var filter = CreateWrappedFilterCard(
                FvnConsoleScreen.Caption("Site"), _site,
                FvnConsoleScreen.Caption("Maker"), _maker,
                FvnConsoleScreen.Caption("Trạng thái"), _status, reload, _proposalButton, noTrack, extra, ret, open, reconcile);
            filter.Height = 96;

            FvnConsoleScreen.StyleGrid(_vouchers, _voucherView);
            FvnConsoleScreen.StyleGrid(_lines, _lineView);
            _voucherView.SelectionChanged += (s, e) => LoadLines();
            _vouchers.DoubleClick += (s, e) =>
            {
                var hit = _voucherView.CalcHitInfo(_vouchers.PointToClient(Control.MousePosition));
                if (hit.InRow || hit.InRowCell) OpenSelected();
            };
            _voucherView.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.SuppressKeyPress = true;
                OpenSelected();
            };

            var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 58));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 42));
            body.Controls.Add(Card(_vouchers), 0, 0);
            body.Controls.Add(Card(_lines), 0, 1);

            _frame = FvnConsoleScreen.Compose(this,
                "CHỨNG TỪ KHO LINH KIỆN",
                "Kho tự khai báo: cấp mã NO_TRACK · cấp bổ sung ngoài BOM · trả linh kiện thừa về PART | tồn ghi ngay khi quét thùng, in chứng từ sau khi đã ghi nhận",
                filter, 96, body);
        }

        private static Control Card(Control grid)
        {
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1), Margin = new Padding(0, 0, 0, 8) };
            card.Controls.Add(grid);
            return card;
        }

        private static FvnCardPanel CreateWrappedFilterCard(params Control[] controls)
        {
            var card = new FvnCardPanel();
            var flow = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill, WrapContents = true, AutoScroll = false,
                FlowDirection = FlowDirection.LeftToRight, BackColor = Color.White, Padding = new Padding(0, 3, 0, 0)
            };
            foreach (Control control in controls)
            {
                if (control == null) continue;
                if (!(control is LabelControl)) control.Margin = new Padding(2, 2, 10, 0);
                flow.Controls.Add(control);
            }
            card.Controls.Add(flow);
            return card;
        }

        private void SetStatus(string text, bool warning)
        {
            if (_frame != null) _frame.SetStatus(text, warning);
        }

        private static string Txt(DataRow r, string c)
        {
            return r == null || !r.Table.Columns.Contains(c) || r[c] == DBNull.Value ? string.Empty : Convert.ToString(r[c]);
        }

        private static long Lng(DataRow r, string c)
        {
            return r == null || !r.Table.Columns.Contains(c) || r[c] == DBNull.Value ? 0 : Convert.ToInt64(r[c]);
        }

        private void LoadVouchers(long keepVoucherId)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(_site.SiteCode))
                    throw new InvalidOperationException("Chọn Site để tải đúng phạm vi chứng từ được phân quyền.");
                DataTable data = _repo.List(_site.SiteCode, StatusCodes[Math.Max(0, _status.SelectedIndex)], null, null, null);
                string maker = _maker.SelectedIndex > 0 && _maker.SelectedIndex < _makerCodes.Count
                    ? _makerCodes[_maker.SelectedIndex] : null;
                if (!string.IsNullOrWhiteSpace(maker))
                {
                    DataTable makerVouchers = _repo.ListVoucherIdsByMaker(_site.SiteCode, maker);
                    var ids = new HashSet<long>();
                    foreach (DataRow row in makerVouchers.Rows) ids.Add(Lng(row, "VoucherId"));
                    var filtered = data.Clone();
                    foreach (DataRow row in data.Rows)
                        if (ids.Contains(Lng(row, "VoucherId"))) filtered.ImportRow(row);
                    data = filtered;
                }
                data.Columns.Add("TypeText", typeof(string));
                data.Columns.Add("StatusText", typeof(string));
                foreach (DataRow r in data.Rows)
                {
                    r["TypeText"] = WarehouseVoucherRules.TypeLabel(Txt(r, "VoucherType"));
                    r["StatusText"] = WarehouseVoucherRules.StatusLabel(Txt(r, "Status"));
                }
                _vouchers.DataSource = data;
                ApplyCaptions(_voucherView, new Dictionary<string, string>
                {
                    { "VoucherNo", "Số chứng từ" }, { "TypeText", "Loại" }, { "StatusText", "Trạng thái" }, { "Reason", "Lý do" },
                    { "ReceiverName", "Người nhận" }, { "CreatedBy", "Người lập" }, { "CreatedAtUtc", "Tạo lúc (UTC)" },
                    { "LastPostedAtUtc", "Ghi nhận gần nhất (UTC)" }, { "PrintCount", "Số lần in" }, { "PlanNo", "Kế hoạch" },
                    { "ProductPartNo", "Mã thành phẩm" }, { "LineCount", "Số dòng" }, { "ShortLineCount", "Dòng chưa đủ" },
                    { "PostingCount", "Số thùng đã ghi" }
                }, "VoucherId", "VoucherType", "Status");
                if (keepVoucherId > 0)
                    for (int i = 0; i < _voucherView.RowCount; i++)
                        if (Lng(_voucherView.GetDataRow(i), "VoucherId") == keepVoucherId) { _voucherView.FocusedRowHandle = i; break; }
                _frame.SetRuntime("Site " + _site.SiteCode, true);
                SetStatus(_voucherView.RowCount == 0
                    ? "Chưa có chứng từ nào. Lập mới bằng CẤP NO_TRACK / CẤP BỔ SUNG / TRẢ VỀ PART."
                    : "Bấm đúp một chứng từ để quét thùng ghi nhận, nhập ghi chú giao bù và in.", false);
                ShowNoTrackRecommendation();
                RefreshProposalCount();
                LoadLines();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        /// <summary>Nhắc kho PART còn linh kiện NO_TRACK khuyến nghị cấp (migration 451). Lỗi ở đây không chặn danh sách chứng từ.</summary>
        private void ShowNoTrackRecommendation()
        {
            try
            {
                var lines = new HashSet<long>();
                var plans = new HashSet<long>();
                foreach (DataRow r in _repo.ListNoTrackTree(_site.SiteCode, null, null).Rows)
                {
                    if (r["CanSelect"] == DBNull.Value || !Convert.ToBoolean(r["CanSelect"])) continue;
                    lines.Add(Lng(r, "ComponentDemandLineId"));
                    plans.Add(Lng(r, "ProductionPlanLineId"));
                }
                if (lines.Count > 0)
                    SetStatus("Khuyến nghị: " + lines.Count + " linh kiện NO_TRACK của " + plans.Count +
                        " dòng kế hoạch chờ kho cấp. Bấm CẤP NO_TRACK để xem cây BOM và lập chứng từ.", true);
            }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("ListNoTrackTree: " + ex.Message); }
        }

        private void LoadMakers()
        {
            try
            {
                DataTable makers = _repo.ListMakers();
                _maker.Properties.Items.Clear();
                _makerCodes.Clear();
                _makerCodes.Add(null);
                _maker.Properties.Items.Add("Tất cả Maker");
                foreach (DataRow row in makers.Rows)
                {
                    string code = Txt(row, "SupplierCode");
                    string name = Txt(row, "SupplierName");
                    if (!string.IsNullOrWhiteSpace(code))
                    {
                        _makerCodes.Add(code);
                        _maker.Properties.Items.Add(code + (string.IsNullOrWhiteSpace(name) ? "" : " - " + name));
                    }
                }
                _maker.SelectedIndex = 0;
            }
            catch (Exception ex) { SetStatus("Không tải được danh sách Maker: " + ex.Message, true); }
        }

        private void LoadLines()
        {
            try
            {
                long id = Lng(_voucherView.GetFocusedDataRow(), "VoucherId");
                DataTable lines = id > 0 ? _repo.GetLines(id) : new DataTable();
                _lines.DataSource = lines;
                ApplyCaptions(_lineView, new Dictionary<string, string>
                {
                    { "LineSeq", "STT" }, { "PartNo", "Mã linh kiện" }, { "PartDescription", "Mô tả" }, { "UomCode", "ĐVT" },
                    { "Condition", "Tình trạng" }, { "PlannedQty", "SL dự kiến" }, { "PostedQty", "SL đã ghi" },
                    { "RemainingQty", "Còn thiếu" }, { "Completeness", "Đủ / chưa đủ" }, { "ShortageNote", "Ghi chú giao bù" }
                }, "VoucherLineId", "ComponentDemandLineId");
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private static void ApplyCaptions(GridView view, IDictionary<string, string> captions, params string[] hidden)
        {
            view.PopulateColumns();
            foreach (KeyValuePair<string, string> c in captions)
                if (view.Columns[c.Key] != null) view.Columns[c.Key].Caption = c.Value;
            foreach (string h in hidden)
                if (view.Columns[h] != null) view.Columns[h].Visible = false;
            view.BestFitColumns();
            view.OptionsView.ColumnAutoWidth = true;
        }

        private void OpenSelected()
        {
            long id = Lng(_voucherView.GetFocusedDataRow(), "VoucherId");
            if (id <= 0) { SetStatus("Chọn một chứng từ.", true); return; }
            OpenEditor(id, null);
        }

        private void OpenEditor(long voucherId, string presetType)
        {
            try
            {
                string site = _site.SiteCode;
                if (string.IsNullOrWhiteSpace(site)) throw new InvalidOperationException("Chọn Site.");
                using (var form = new FormLapChungTuKhoLinhKien(_repo, site, voucherId, presetType,
                    voucherId > 0 ? _voucherView.GetFocusedDataRow() : null))
                {
                    form.ShowDialog(this);
                    LoadVouchers(form.CurrentVoucherId > 0 ? form.CurrentVoucherId : voucherId);
                }
            }
            catch (Exception ex) { ShowError(ex); }
        }

        /// <summary>Số đề xuất NO_TRACK đang chờ (migration 454). Chưa cài thì giữ tên nút, không chặn màn.</summary>
        private void RefreshProposalCount()
        {
            try
            {
                int count = _repo.ListNoTrackProposals(_site.SiteCode).Rows.Count;
                _proposalButton.Text = count > 0 ? "ĐỀ XUẤT TỪ SX (" + count + ")" : "ĐỀ XUẤT TỪ SX";
            }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("ListNoTrackProposals: " + ex.Message); }
        }

        /// <summary>Hàng đợi đề xuất của sản xuất: bấm đúp một dòng mới mở form lập chứng từ.</summary>
        private void OpenProposals()
        {
            try
            {
                string site = _site.SiteCode;
                if (string.IsNullOrWhiteSpace(site)) throw new InvalidOperationException("Chọn Site.");
                DataTable data = _repo.ListNoTrackProposals(site);
                if (data.Rows.Count == 0) { SetStatus("Không có đề xuất NO_TRACK nào đang chờ tại Site " + site + ".", false); RefreshProposalCount(); return; }

                DataRow picked = null;
                using (var dialog = new XtraForm { Text = "Đề xuất cấp NO_TRACK từ sản xuất - " + site, Size = new Size(1150, 480),
                    StartPosition = FormStartPosition.CenterParent, MinimizeBox = false })
                {
                    var grid = new GridControl { Dock = DockStyle.Fill };
                    var view = FvnGridLocalizer.Attach(new GridView(grid));
                    FvnConsoleScreen.StyleGrid(grid, view);
                    Action choose = () =>
                    {
                        picked = view.GetFocusedDataRow();
                        if (picked != null) dialog.DialogResult = DialogResult.OK;
                    };
                    var open = new SimpleButton { Text = "LẬP / MỞ CHỨNG TỪ", Dock = DockStyle.Bottom, Height = 36 };
                    open.Click += (s, e) => choose();
                    grid.DoubleClick += (s, e) =>
                    {
                        var hit = view.CalcHitInfo(grid.PointToClient(Control.MousePosition));
                        if (hit.InRow || hit.InRowCell) choose();
                    };
                    dialog.Controls.Add(grid);
                    dialog.Controls.Add(open);
                    dialog.Load += (s, e) =>
                    {
                        grid.DataSource = data;
                        ApplyCaptions(view, new Dictionary<string, string>
                        {
                            { "PlanNo", "Kế hoạch" }, { "ProductionDate", "Ngày SX" }, { "ProductionLineCode", "Chuyền" },
                            { "ProductPartNo", "Mã thành phẩm" }, { "LineCount", "Số mã" }, { "Parts", "Linh kiện còn thiếu" },
                            { "RequestedBy", "Người gửi" }, { "RequestedAtUtc", "Gửi lúc (UTC)" }, { "OpenVoucherNo", "Chứng từ đang mở" }
                        }, "ProposalId", "ProductionPlanLineId", "OpenVoucherId");
                    };
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                }
                OpenProposal(site, picked);
            }
            catch (Exception ex)
            {
                var sql = ex.GetBaseException() as System.Data.SqlClient.SqlException;
                ShowError(sql != null && sql.Number == 2812 ? new InvalidOperationException("CSDL chưa cài migration 454.", ex) : ex);
            }
        }

        private void OpenProposal(string site, DataRow proposal)
        {
            long voucherId = Lng(proposal, "OpenVoucherId");
            if (voucherId > 0)
            {
                DialogResult answer = XtraMessageBox.Show(this, "Kế hoạch này đã có chứng từ " + Txt(proposal, "OpenVoucherNo")
                    + " chưa đủ.\nYes: mở chứng từ đó.  No: lập chứng từ mới.", "Đề xuất NO_TRACK",
                    MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
                if (answer == DialogResult.Cancel) return;
                if (answer == DialogResult.No) voucherId = 0;
            }
            using (var form = voucherId > 0
                ? new FormLapChungTuKhoLinhKien(_repo, site, voucherId, WarehouseVoucherRules.NoTrackIssue)
                : FormLapChungTuKhoLinhKien.ForNoTrackPlanLine(_repo, site, Lng(proposal, "ProductionPlanLineId"), Txt(proposal, "PlanNo")))
            {
                form.ShowDialog(this);
                LoadVouchers(form.CurrentVoucherId);
            }
        }

        private void OpenReconcile()
        {
            try
            {
                string site = _site.SiteCode;
                if (string.IsNullOrWhiteSpace(site)) throw new InvalidOperationException("Chọn Site.");
                new FormDoiSoatTonLinhKien(_repo, site).Show(this);
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void ShowError(Exception ex)
        {
            SetStatus(ex.Message, true);
            XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
