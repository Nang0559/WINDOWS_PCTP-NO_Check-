using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Mã bán (IFS Sales Part) và Mã khách (IFS Sales Part Cross Reference) của một Site, giống màn hình "Mã hàng theo chuyền".
    /// Xem toàn bộ dữ liệu đã đồng bộ từ IFS (kể cả dòng IFS đã gỡ) và cho phép PC-TP điều chỉnh riêng:
    /// ALLOW (dùng dù IFS không có / không active / khác mã nhà máy) hoặc BLOCK (bỏ qua dòng IFS).
    /// Điều chỉnh chỉ lưu trong FVN_PCTP (migration 177), KHÔNG ghi ngược IFS và đồng bộ không ghi đè.
    /// Kiểm tra mã khách khi đọc QR giao hàng (3 tầng: mã khách → mã bán → mã sản xuất) đọc kết quả sau điều chỉnh.
    /// Nút "KIỂM TRA MÃ TEM" cho biết vì sao một mã khách trên tem bị từ chối.
    /// </summary>
    public sealed class FormSalesPartManagement : XtraForm
    {
        public const int TabSalesPart = 0;
        public const int TabCrossReference = 1;
        private const string AllCustomers = "(Tất cả khách)";

        private static readonly string[][] SourceChoices =
        {
            new[] { "", "(Tất cả nguồn)" },
            new[] { "IFS", "Từ IFS" },
            new[] { "MES_ALLOW", "MES thêm / sửa (ALLOW)" },
            new[] { "MES_BLOCK", "MES chặn (BLOCK)" },
            new[] { "MES_CONFLICT", "Lệch hệ số quy đổi" },
            new[] { "IFS_RETIRED", "IFS đã gỡ" },
            new[] { "NOT_EFFECTIVE", "PC-TP không dùng" }
        };

        private sealed class Page
        {
            public XtraTabPage Tab;
            public GridControl Grid;
            public GridView View;
            public DataTable Data;
            public string Title;
        }

        private string _site;
        private readonly SalesPartOverrideService _service;
        // Form master theo Site: mọi lệnh gọi service truyền _site tường minh và quyền kiểm theo đúng Site đó,
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteLookupEdit _siteLookup = new FvnSiteLookupEdit { SyncActiveSite = false };
        private FvnConsoleScreenFrame _frame;
        private readonly XtraTabControl _tabs = new XtraTabControl { Dock = DockStyle.Fill };
        private readonly Page _sales = new Page { Title = "Mã bán (Sales Part)" };
        private readonly Page _cross = new Page { Title = "Mã khách (Cross Reference)" };
        private readonly ComboBoxEdit _customer = new ComboBoxEdit { Width = 170 };
        private readonly ComboBoxEdit _source = new ComboBoxEdit { Width = 190 };
        private readonly TextEdit _search = new TextEdit { Width = 190 };
        private readonly List<string> _customerCodes = new List<string>();
        private readonly LabelControl _note = new LabelControl
        {
            Dock = DockStyle.Top, Height = 28, AutoSizeMode = LabelAutoSizeMode.None,
            Text = "Dữ liệu gốc từ IFS (chỉ đọc). Điều chỉnh chỉ áp dụng ở PC-TP, không sửa ngược IFS; đồng bộ IFS không xóa / không ghi đè điều chỉnh. Một mã khách có thể có NHIỀU mã bán (IFS không cho, PC-TP cho). Mã khách so sánh không phân biệt '-', khoảng trắng, hoa/thường."
        };
        private bool _loading;
        private bool CanConfigure { get { return UserSession.Current != null && UserSession.Current.HasPermission(SalesPartOverrideService.Function, "CREATE"); } }
        private Page Current { get { return _tabs.SelectedTabPageIndex == TabCrossReference ? _cross : _sales; } }

        public FormSalesPartManagement(string siteCode, int startTab = TabSalesPart)
            : this(siteCode, new SalesPartOverrideService(new SalesPartOverrideRepository()), startTab) { }

        public FormSalesPartManagement(string siteCode, SalesPartOverrideService service, int startTab)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            _site = siteCode.Trim().ToUpperInvariant();
            _service = service ?? throw new ArgumentNullException("service");
            Text = "Mã bán / Mã khách IFS - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1360, 720);
            BuildUi();
            _tabs.SelectedTabPageIndex = startTab == TabCrossReference ? TabCrossReference : TabSalesPart;
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            foreach (Page p in new[] { _sales, _cross })
            {
                p.Grid = new GridControl { Dock = DockStyle.Fill };
                p.View = FvnGridLocalizer.Attach(new GridView(p.Grid));
                FvnConsoleScreen.StyleGrid(p.Grid, p.View);
                p.View.DoubleClick += (s, e) => EditFocused();
                p.View.RowStyle += OnRowStyle;
                // STT: số thứ tự theo thứ tự đang hiển thị (sau lọc / sắp xếp), nằm ở cột chỉ báo bên trái.
                p.View.OptionsView.ShowIndicator = true;
                p.View.IndicatorWidth = 46;
                p.View.CustomDrawRowIndicator += OnDrawRowNumber;
                p.Tab = new XtraTabPage { Text = p.Title };
                p.Tab.Controls.Add(p.Grid);
                _tabs.TabPages.Add(p.Tab);
            }
            _tabs.SelectedPageChanged += (s, e) => { UpdateCustomerFilterState(); ApplyFilter(Current); };

            _siteLookup.Width = 150;
            _siteLookup.LoadForFunction(SalesPartOverrideService.Function, false, _site);
            if (!string.IsNullOrEmpty(_siteLookup.SiteCode)) _site = _siteLookup.SiteCode.ToUpperInvariant();
            _siteLookup.SiteChanged += (s, e) =>
            {
                if (string.IsNullOrEmpty(_siteLookup.SiteCode)) return;
                _site = _siteLookup.SiteCode.ToUpperInvariant();
                Text = "Mã bán / Mã khách IFS - Site " + _site;
                Reload();
            };

            _customer.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _source.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            foreach (var c in SourceChoices) _source.Properties.Items.Add(c[1]);
            _source.SelectedIndex = 0;
            _search.Properties.NullValuePrompt = "Tìm mã bán / mã khách / mã nhà máy…";
            _customer.SelectedIndexChanged += (s, e) => { if (!_loading) ApplyFilter(_cross); };
            _source.SelectedIndexChanged += (s, e) => { if (!_loading) { ApplyFilter(_sales); ApplyFilter(_cross); } };
            _search.EditValueChanged += (s, e) => { if (!_loading) { ApplyFilter(_sales); ApplyFilter(_cross); } };

            var reload = new SimpleButton(); FvnConsoleScreen.StyleButton(reload, "TẢI LẠI", 90, (s, e) => Reload());
            var sync = new SimpleButton();
            FvnConsoleScreen.StyleButton(sync, "ĐỒNG BỘ IFS…", 120, (s, e) =>
            {
                using (var form = new FormIfsSync()) form.ShowDialog(this);
                Reload();
            });
            var add = new SimpleButton(); FvnConsoleScreen.StyleButton(add, "THÊM / CHẶN…", 120, (s, e) => AddOverride(), CanConfigure);
            var edit = new SimpleButton(); FvnConsoleScreen.StyleButton(edit, "SỬA ĐIỀU CHỈNH…", 140, (s, e) => EditFocused(), CanConfigure);
            var remove = new SimpleButton(); FvnConsoleScreen.StyleButton(remove, "BỎ ĐIỀU CHỈNH", 120, (s, e) => RemoveFocused(), CanConfigure);
            var history = new SimpleButton(); FvnConsoleScreen.StyleButton(history, "LỊCH SỬ…", 90, (s, e) => ShowHistory());
            var check = new SimpleButton(); FvnConsoleScreen.StyleButton(check, "KIỂM TRA MÃ TEM…", 150, (s, e) => CheckLabel());
            string tip = CanConfigure ? "Điều chỉnh chỉ áp dụng ở PC-TP, không ghi ngược IFS." : "Bạn chỉ có quyền xem; cần " + SalesPartOverrideService.Function + " / CREATE.";
            add.ToolTip = tip; edit.ToolTip = tip; remove.ToolTip = tip;
            check.ToolTip = "Nhập mã khách đọc từ tem để xem mã đó khớp / lệch Cross Reference nào và dẫn tới mã nhà máy nào.";

            var filter = FvnConsoleScreen.CreateFilterCard(
                FvnConsoleScreen.Caption("Site"), _siteLookup, FvnConsoleScreen.Caption("Khách"), _customer,
                FvnConsoleScreen.Caption("Nguồn"), _source, _search, reload, sync, add, edit, remove, history, check);

            _note.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            var tabCard = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1) };
            tabCard.Controls.Add(_tabs);
            var body = new Panel { Dock = DockStyle.Fill, BackColor = FvnConsoleTheme.Background };
            body.Controls.Add(tabCard);
            body.Controls.Add(_note);

            _frame = FvnConsoleScreen.Compose(this,
                "MÃ BÁN / MÃ KHÁCH (IFS SALES PART & CROSS REFERENCE)",
                "Mã khách → mã bán → mã sản xuất | Xem dữ liệu đồng bộ từ IFS và điều chỉnh riêng ở PC-TP | Đọc QR giao hàng kiểm tra theo kết quả sau điều chỉnh",
                filter, FvnConsoleScreen.FilterCardHeight, body);
            UpdateCustomerFilterState();
            if (_siteLookup.SiteCount == 0)
                SetStatus(string.IsNullOrEmpty(_siteLookup.LastError)
                    ? "Không tìm thấy Site trong phạm vi được cấp cho tài khoản." : _siteLookup.LastError, true);
        }

        private void SetStatus(string text, bool error) { if (_frame != null) _frame.SetStatus(text, error); }

        private void UpdateCustomerFilterState() { _customer.Enabled = _tabs.SelectedTabPageIndex == TabCrossReference; }

        private static void OnDrawRowNumber(object sender, RowIndicatorCustomDrawEventArgs e)
        {
            if (!e.Info.IsRowIndicator || e.RowHandle < 0) return;
            e.Info.DisplayText = (e.RowHandle + 1).ToString();
        }

        private void OnRowStyle(object sender, RowStyleEventArgs e)
        {
            var view = sender as GridView;
            var rv = view != null && e.RowHandle >= 0 ? view.GetRow(e.RowHandle) as DataRowView : null;
            if (rv == null) return;
            switch (Convert.ToString(rv["SourceCode"]))
            {
                case "MES_ALLOW": e.Appearance.BackColor = Color.FromArgb(220, 240, 255); break;
                case "MES_BLOCK": e.Appearance.BackColor = Color.FromArgb(255, 226, 226); break;
                case "MES_CONFLICT": e.Appearance.BackColor = Color.FromArgb(255, 238, 200); break;
                case "IFS_RETIRED": e.Appearance.BackColor = Color.FromArgb(235, 235, 235); e.Appearance.ForeColor = Color.DimGray; break;
            }
        }

        private void Reload()
        {
            if (string.IsNullOrEmpty(_site)) return;
            try
            {
                _frame.SetRuntime("Site " + _site, true);
                _sales.Data = _service.ListSalesParts(_site);
                _cross.Data = _service.ListCrossReferences(_site);
                string keepCustomer = SelectedCustomer;
                _loading = true;
                try
                {
                    _customerCodes.Clear(); _customer.Properties.Items.Clear();
                    _customerCodes.Add(null); _customer.Properties.Items.Add(AllCustomers);
                    foreach (string code in _cross.Data.Rows.Cast<DataRow>().Select(r => Str(r, "CustomerNo")).Where(c => c.Length > 0)
                                 .Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(c => c, StringComparer.OrdinalIgnoreCase))
                    {
                        _customerCodes.Add(code);
                        _customer.Properties.Items.Add(code);
                    }
                    int idx = keepCustomer == null ? 0 : _customerCodes.FindIndex(c => string.Equals(c, keepCustomer, StringComparison.OrdinalIgnoreCase));
                    _customer.SelectedIndex = idx < 0 ? 0 : idx;
                }
                finally { _loading = false; }
                ApplyFilter(_sales);
                ApplyFilter(_cross);

                int salesOverrides = _sales.Data.Rows.Cast<DataRow>().Count(r => !r.IsNull("OverrideAction"));
                int crossOverrides = _cross.Data.Rows.Cast<DataRow>().Count(r => !r.IsNull("OverrideAction"));
                bool empty = _sales.Data.Rows.Count == 0 || _cross.Data.Rows.Count == 0;
                SetStatus(empty
                    ? "Site " + _site + " chưa có Sales Part / Cross Reference IFS. Đồng bộ SALES_PART và SALES_PART_CROSS_REF trước."
                    : _sales.Data.Rows.Count + " mã bán (" + salesOverrides + " điều chỉnh), " + _cross.Data.Rows.Count + " mã khách (" + crossOverrides + " điều chỉnh MES).",
                    empty);
            }
            catch (Exception ex) { SetStatus("Không tải được (đã chạy migration 097 / 106 / 177 chưa?): " + ex.GetBaseException().Message, true); }
        }

        private string SelectedCustomer
        {
            get { int i = _customer.SelectedIndex; return i > 0 && i < _customerCodes.Count ? _customerCodes[i] : null; }
        }

        private static string EscapeLike(string value)
        {
            return (value ?? string.Empty).Replace("'", "''").Replace("[", "[[]").Replace("%", "[%]").Replace("*", "[*]");
        }

        private void ApplyFilter(Page page)
        {
            if (page == null || page.Data == null) return;
            var parts = new List<string>();
            int s = _source.SelectedIndex;
            string src = s > 0 ? SourceChoices[s][0] : null;
            if (src == "NOT_EFFECTIVE") parts.Add("IsEffective = 0");
            else if (src != null) parts.Add("SourceCode = '" + src + "'");

            string q = EscapeLike((_search.Text ?? string.Empty).Trim());
            if (q.Length > 0)
            {
                if (page == _sales)
                    parts.Add("(CatalogNo LIKE '%" + q + "%' OR InventoryPartNo LIKE '%" + q + "%' OR IfsInventoryPartNo LIKE '%" + q + "%' OR Description LIKE '%" + q + "%')");
                else
                {
                    string key = EscapeLike(SalesPartOverrideService.NormalizeCustomerPart(_search.Text));
                    parts.Add("(CustomerPartNo LIKE '%" + q + "%' OR CatalogNo LIKE '%" + q + "%' OR InventoryPartNo LIKE '%" + q + "%'"
                        + (key.Length > 0 ? " OR CustomerPartKey LIKE '%" + key + "%'" : string.Empty) + ")");
                }
            }
            if (page == _cross && SelectedCustomer != null) parts.Add("CustomerNo = '" + SelectedCustomer.Replace("'", "''") + "'");

            page.Data.DefaultView.RowFilter = string.Join(" AND ", parts);
            page.Grid.DataSource = page.Data.DefaultView;
            if (page == _sales)
            {
                Cap(page, "CatalogNo", "Mã bán"); Cap(page, "InventoryPartNo", "Mã nhà máy (đang dùng)"); Cap(page, "IfsInventoryPartNo", "Mã nhà máy theo IFS");
                Cap(page, "Description", "Mô tả"); Cap(page, "IfsActivePart", "IFS active"); Cap(page, "IfsSalesPartStatus", "IFS trạng thái");
            }
            else
            {
                Cap(page, "CustomerNo", "Khách"); Cap(page, "CustomerPartNo", "Mã khách"); Cap(page, "CustomerPartKey", "Mã khách chuẩn hóa");
                Cap(page, "CatalogNo", "Mã bán"); Cap(page, "InventoryPartNo", "Mã nhà máy"); Cap(page, "IfsPairPresent", "IFS có cặp Khách + Mã bán"); Cap(page, "CatalogCountForKey", "Số mã bán / mã khách");
            }
            Cap(page, "SourceCode", "Nguồn"); Cap(page, "IsEffective", "PC-TP dùng"); Cap(page, "IfsPresent", "IFS đang có");
            Cap(page, "IfsSyncedAtUtc", "Đồng bộ IFS (UTC)"); Cap(page, "OverrideAction", "Điều chỉnh MES"); Cap(page, "OverrideReason", "Lý do");
            Cap(page, "OverrideBy", "Người sửa"); Cap(page, "OverrideAtUtc", "Sửa lúc (UTC)");
            page.View.BestFitColumns();
            page.Tab.Text = page.Title + " (" + page.Data.DefaultView.Count + " / " + page.Data.Rows.Count + ")";
        }

        private static void Cap(Page page, string field, string caption) { var c = page.View.Columns[field]; if (c != null) c.Caption = caption; }

        private new DataRow Focused() { var rv = Current.View.GetFocusedRow() as DataRowView; return rv == null ? null : rv.Row; }
        private static string Str(DataRow r, string c) { return r.IsNull(c) ? string.Empty : Convert.ToString(r[c]).Trim(); }

        private void AddOverride()
        {
            if (!CanConfigure) return;
            DataRow row = Focused();
            if (Current == _sales) OpenSalesPart(row == null ? null : Str(row, "CatalogNo"), null, null, null, true, row == null ? null : Str(row, "IfsInventoryPartNo"));
            else OpenCrossReference(SelectedCustomer ?? (row == null ? null : Str(row, "CustomerNo")), row == null ? null : Str(row, "CustomerPartNo"), null, null, null, true);
        }

        private void EditFocused()
        {
            if (!CanConfigure) return;
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            if (Current == _sales)
                OpenSalesPart(Str(row, "CatalogNo"), Str(row, "OverrideAction"), Str(row, "InventoryPartNo"), Str(row, "OverrideReason"), false, Str(row, "IfsInventoryPartNo"));
            else
                OpenCrossReference(Str(row, "CustomerNo"), Str(row, "CustomerPartNo"), Str(row, "CatalogNo"), Str(row, "OverrideAction"), Str(row, "OverrideReason"), false);
        }

        private void OpenSalesPart(string catalog, string action, string inventory, string reason, bool isNew, string ifsInventory)
        {
            try
            {
                // Dòng IFS chưa có điều chỉnh: gợi ý mã nhà máy theo IFS, hành động mặc định theo dòng đang chọn.
                using (var dlg = new SalesPartDialog(catalog, action, isNew && string.IsNullOrEmpty(inventory) ? ifsInventory : inventory, reason, isNew))
                {
                    if (dlg.ShowDialog(this) != DialogResult.OK) return;
                    _service.SetSalesPart(_site, dlg.CatalogNo, dlg.Action, dlg.InventoryPartNo, dlg.Reason);
                }
                Reload();
                SetStatus("Đã lưu điều chỉnh mã bán (không ghi ngược IFS).", false);
            }
            catch (Exception ex) { Fail("Lưu điều chỉnh mã bán", ex); }
        }

        private void OpenCrossReference(string customer, string customerPart, string catalog, string action, string reason, bool isNew)
        {
            bool reopened = false;
            try
            {
                using (var dlg = new CrossReferenceDialog(customer, customerPart, catalog, action, reason, isNew))
                {
                    if (dlg.ShowDialog(this) != DialogResult.OK) return;
                    if (dlg.Action == SalesPartOverrideService.ActionAllow && !IfsPairExists(dlg.CustomerNo, dlg.CatalogNo)
                        && XtraMessageBox.Show(this,
                            "IFS chưa có cặp Khách [" + dlg.CustomerNo + "] + Mã bán [" + dlg.CatalogNo + "].\r\n" +
                            "Đọc QR giao hàng sẽ nhận mã này, nhưng lưu phiếu giao có thể bị ràng buộc FK_FVN_LUU_CrossRef chặn.\r\n" +
                            "Nên bổ sung Cross Reference ở IFS. Vẫn lưu điều chỉnh ở PC-TP?",
                            Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
                    _service.SetCrossReference(_site, dlg.CustomerNo, dlg.CatalogNo, dlg.CustomerPartNo, dlg.Action, dlg.Reason);
                    // migration 180: ALLOW trên dòng IFS đang có mà PC-TP từng BLOCK = mở lại dòng đó (dòng quay về theo IFS).
                    reopened = dlg.Action == SalesPartOverrideService.ActionAllow
                        && string.Equals(action, SalesPartOverrideService.ActionBlock, StringComparison.OrdinalIgnoreCase);
                }
                Reload();
                SetStatus(reopened
                    ? "Đã mở lại mã khách (bỏ BLOCK của PC-TP, dòng quay về theo IFS)."
                    : "Đã lưu điều chỉnh mã khách (không ghi ngược IFS).", false);
            }
            catch (Exception ex) { Fail("Lưu điều chỉnh mã khách", ex); }
        }

        private bool IfsPairExists(string customer, string catalog)
        {
            if (_cross.Data == null) return false;
            return _cross.Data.Rows.Cast<DataRow>().Any(r =>
                string.Equals(Str(r, "CustomerNo"), customer, StringComparison.OrdinalIgnoreCase)
                && string.Equals(Str(r, "CatalogNo"), catalog, StringComparison.OrdinalIgnoreCase)
                && !r.IsNull("IfsPairPresent") && Convert.ToBoolean(r["IfsPairPresent"]));
        }

        private void RemoveFocused()
        {
            if (!CanConfigure) return;
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            try
            {
                if (row.IsNull("OverrideAction")) { SetStatus("Dòng này không có điều chỉnh MES (đang theo IFS).", true); return; }
                bool isSales = Current == _sales;
                string label = isSales ? Str(row, "CatalogNo") : Str(row, "CustomerNo") + " / " + Str(row, "CustomerPartNo") + " → " + Str(row, "CatalogNo");
                if (XtraMessageBox.Show(this, "Bỏ điều chỉnh " + Str(row, "OverrideAction") + " của " + label + "?\r\nDòng sẽ quay về đúng theo IFS.",
                        Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                if (isSales) _service.RemoveSalesPart(_site, Str(row, "CatalogNo"));
                else _service.RemoveCrossReference(_site, Str(row, "CustomerNo"), Str(row, "CatalogNo"), Str(row, "CustomerPartNo"));
                Reload();
                SetStatus("Đã bỏ điều chỉnh MES của " + label + ".", false);
            }
            catch (Exception ex) { Fail("Bỏ điều chỉnh", ex); }
        }

        private void ShowHistory()
        {
            DataRow row = Focused();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            try
            {
                bool isSales = Current == _sales;
                DataTable audit = isSales
                    ? _service.ListSalesPartAudit(_site, Str(row, "CatalogNo"))
                    : _service.ListCrossReferenceAudit(_site, Str(row, "CustomerNo"), Str(row, "CatalogNo"), Str(row, "CustomerPartNo"));
                string text = audit.Rows.Count == 0 ? "Chưa có thay đổi MES nào cho dòng này." :
                    string.Join("\r\n", audit.Rows.Cast<DataRow>().Select(r =>
                        Convert.ToDateTime(r["ChangedAtUtc"]).ToString("yyyy-MM-dd HH:mm") + " UTC | " + Str(r, "ChangedBy") + " | " + Str(r, "ChangeType") +
                        " " + Str(r, "OverrideAction") + (isSales && Str(r, "InventoryPartNo").Length > 0 ? " → " + Str(r, "InventoryPartNo") : string.Empty) + " | " + Str(r, "Reason")));
                XtraMessageBox.Show(this, text, "Lịch sử " + (isSales ? Str(row, "CatalogNo") : Str(row, "CustomerPartNo") + " / " + Str(row, "CatalogNo")),
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex) { Fail("Xem lịch sử", ex); }
        }

        private void CheckLabel()
        {
            DataRow row = _tabs.SelectedTabPageIndex == TabCrossReference ? Focused() : null;
            using (var dlg = new LabelCheckDialog(_service, _site, row == null ? SelectedCustomer : Str(row, "CustomerNo"),
                       row == null ? string.Empty : Str(row, "CustomerPartNo"), row == null ? string.Empty : Str(row, "InventoryPartNo")))
                dlg.ShowDialog(this);
        }

        private void Fail(string caption, Exception ex)
        {
            string message = ex.GetBaseException().Message;
            SetStatus(caption + " thất bại: " + message, true);
            XtraMessageBox.Show(this, message, caption, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        private static void AddRow(Control host, int index, string caption, Control editor)
        {
            int y = 20 + index * 28;
            host.Controls.Add(new LabelControl { Text = caption, Location = new Point(12, y + 3), Width = 140 });
            editor.Location = new Point(160, y); editor.Width = 348;
            host.Controls.Add(editor);
        }

        private sealed class SalesPartDialog : XtraForm
        {
            private readonly TextEdit _catalog = new TextEdit();
            private readonly ComboBoxEdit _action = new ComboBoxEdit();
            private readonly TextEdit _inventory = new TextEdit();
            private readonly MemoEdit _reason = new MemoEdit();
            public string CatalogNo { get; private set; }
            public string Action { get; private set; }
            public string InventoryPartNo { get; private set; }
            public string Reason { get; private set; }

            public SalesPartDialog(string catalog, string action, string inventory, string reason, bool isNew)
            {
                Text = isNew ? "Thêm / chặn mã bán (Sales Part)" : "Sửa điều chỉnh mã bán";
                StartPosition = FormStartPosition.CenterParent;
                FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
                ClientSize = new Size(520, 320);
                AddRow(this, 0, "Mã bán (CatalogNo):", _catalog);
                AddRow(this, 1, "Hành động:", _action);
                _action.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
                _action.Properties.Items.Add("ALLOW — dùng mã bán này với mã nhà máy bên dưới");
                _action.Properties.Items.Add("BLOCK — bỏ qua mã bán của IFS");
                AddRow(this, 2, "Mã nhà máy (Inventory):", _inventory);
                Controls.Add(new LabelControl { Text = "Lý do (bắt buộc):", Location = new Point(12, 107 + 28), Width = 140 });
                _reason.Location = new Point(160, 104 + 28); _reason.Size = new Size(348, 90); _reason.Properties.MaxLength = 400;
                Controls.Add(_reason);
                Controls.Add(new LabelControl
                {
                    Text = "ALLOW: thêm mã bán IFS không có, bật lại mã không active hoặc đổi mã nhà máy (quy đổi đơn vị 1:1 nếu IFS không có mã bán này). Chỉ áp dụng ở PC-TP; không sửa dữ liệu IFS.",
                    Location = new Point(12, 232), AutoSizeMode = LabelAutoSizeMode.None, Size = new Size(496, 40),
                    Appearance = { ForeColor = Color.DarkSlateGray }
                });
                var ok = new SimpleButton { Text = "Lưu", Width = 90, Location = new Point(320, 282) };
                var cancel = new SimpleButton { Text = "Hủy", Width = 90, Location = new Point(418, 282), DialogResult = DialogResult.Cancel };
                ok.Click += (s, e) => Accept();
                Controls.Add(ok); Controls.Add(cancel); CancelButton = cancel;

                _catalog.Text = catalog ?? string.Empty;
                _action.SelectedIndex = string.Equals(action, "BLOCK", StringComparison.OrdinalIgnoreCase) ? 1 : 0;
                _inventory.Text = inventory ?? string.Empty;
                _reason.Text = reason ?? string.Empty;
                if (!isNew) _catalog.Enabled = false;
            }

            private void Accept()
            {
                string catalog = (_catalog.Text ?? string.Empty).Trim();
                string inventory = (_inventory.Text ?? string.Empty).Trim();
                string reason = (_reason.Text ?? string.Empty).Trim();
                bool allow = _action.SelectedIndex != 1;
                string error = catalog.Length == 0 ? "Nhập mã bán."
                    : _action.SelectedIndex < 0 ? "Chọn hành động."
                    : allow && inventory.Length == 0 ? "ALLOW cần mã nhà máy (Inventory Part)."
                    : reason.Length == 0 ? "Nhập lý do điều chỉnh." : null;
                if (error != null) { XtraMessageBox.Show(this, error, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
                CatalogNo = catalog; Action = allow ? "ALLOW" : "BLOCK"; InventoryPartNo = allow ? inventory : null; Reason = reason;
                DialogResult = DialogResult.OK;
            }
        }

        private sealed class CrossReferenceDialog : XtraForm
        {
            private readonly TextEdit _customer = new TextEdit();
            private readonly TextEdit _customerPart = new TextEdit();
            private readonly TextEdit _catalog = new TextEdit();
            private readonly ComboBoxEdit _action = new ComboBoxEdit();
            private readonly MemoEdit _reason = new MemoEdit();
            public string CustomerNo { get; private set; }
            public string CustomerPartNo { get; private set; }
            public string CatalogNo { get; private set; }
            public string Action { get; private set; }
            public string Reason { get; private set; }

            public CrossReferenceDialog(string customer, string customerPart, string catalog, string action, string reason, bool isNew)
            {
                Text = isNew ? "Thêm / chặn mã khách (Cross Reference)" : "Sửa điều chỉnh mã khách";
                StartPosition = FormStartPosition.CenterParent;
                FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = false; MinimizeBox = false;
                ClientSize = new Size(520, 368);
                AddRow(this, 0, "Khách (CustomerNo IFS):", _customer);
                AddRow(this, 1, "Mã khách (trên tem):", _customerPart);
                AddRow(this, 2, "Mã bán (CatalogNo):", _catalog);
                AddRow(this, 3, "Hành động:", _action);
                _action.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
                _action.Properties.Items.Add("ALLOW — chấp nhận mã khách này dù IFS không có");
                _action.Properties.Items.Add("BLOCK — bỏ qua dòng Cross Reference của IFS");
                Controls.Add(new LabelControl { Text = "Lý do (bắt buộc):", Location = new Point(12, 107 + 56), Width = 140 });
                _reason.Location = new Point(160, 104 + 56); _reason.Size = new Size(348, 80); _reason.Properties.MaxLength = 400;
                Controls.Add(_reason);
                Controls.Add(new LabelControl
                {
                    Text = "Thêm một mã bán khác cho CÙNG mã khách: giữ mã khách, nhập mã bán mới, chọn ALLOW. Mã khách so sánh không phân biệt '-', khoảng trắng, hoa/thường. Chỉ áp dụng ở PC-TP; không sửa IFS và không bị đồng bộ IFS ghi đè. Mã bán phải đang dùng được ở PC-TP. Dòng IFS đang bị BLOCK: chọn ALLOW để mở lại (bỏ BLOCK, quay về theo IFS).",
                    Location = new Point(12, 250), AutoSizeMode = LabelAutoSizeMode.None, Size = new Size(496, 58),
                    Appearance = { ForeColor = Color.DarkSlateGray }
                });
                var ok = new SimpleButton { Text = "Lưu", Width = 90, Location = new Point(320, 328) };
                var cancel = new SimpleButton { Text = "Hủy", Width = 90, Location = new Point(418, 328), DialogResult = DialogResult.Cancel };
                ok.Click += (s, e) => Accept();
                Controls.Add(ok); Controls.Add(cancel); CancelButton = cancel;

                _customer.Text = customer ?? string.Empty;
                _customerPart.Text = customerPart ?? string.Empty;
                _catalog.Text = catalog ?? string.Empty;
                _action.SelectedIndex = string.Equals(action, "BLOCK", StringComparison.OrdinalIgnoreCase) ? 1 : 0;
                _reason.Text = reason ?? string.Empty;
                if (!isNew) { _customer.Enabled = false; _customerPart.Enabled = false; _catalog.Enabled = false; }
            }

            private void Accept()
            {
                string customer = (_customer.Text ?? string.Empty).Trim();
                string customerPart = (_customerPart.Text ?? string.Empty).Trim();
                string catalog = (_catalog.Text ?? string.Empty).Trim();
                string reason = (_reason.Text ?? string.Empty).Trim();
                string error = customer.Length == 0 ? "Nhập khách (CustomerNo IFS)."
                    : customerPart.Length == 0 ? "Nhập mã khách."
                    : catalog.Length == 0 ? "Nhập mã bán."
                    : _action.SelectedIndex < 0 ? "Chọn hành động."
                    : reason.Length == 0 ? "Nhập lý do điều chỉnh." : null;
                if (error != null) { XtraMessageBox.Show(this, error, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
                CustomerNo = customer; CustomerPartNo = customerPart; CatalogNo = catalog;
                Action = _action.SelectedIndex == 1 ? "BLOCK" : "ALLOW"; Reason = reason;
                DialogResult = DialogResult.OK;
            }
        }

        /// <summary>Hỏi: mã khách này trên tem của khách này dẫn tới mã nhà máy nào, và vì sao bị từ chối (chỉ đọc).</summary>
        private sealed class LabelCheckDialog : XtraForm
        {
            private readonly SalesPartOverrideService _service;
            private readonly string _site;
            private readonly TextEdit _customer = new TextEdit();
            private readonly TextEdit _label = new TextEdit();
            private readonly TextEdit _factory = new TextEdit();
            private readonly MemoEdit _result = new MemoEdit();

            public LabelCheckDialog(SalesPartOverrideService service, string site, string customer, string label, string factory)
            {
                _service = service; _site = site;
                Text = "Kiểm tra mã khách trên tem - Site " + site;
                StartPosition = FormStartPosition.CenterParent;
                ClientSize = new Size(760, 520);
                MinimumSize = new Size(640, 420);
                AddRow(this, 0, "Khách (CustomerNo IFS):", _customer);
                AddRow(this, 1, "Mã khách trên tem:", _label);
                AddRow(this, 2, "Mã FCC trên dòng đơn:", _factory);
                _customer.Width = _label.Width = _factory.Width = 360;
                var run = new SimpleButton { Text = "KIỂM TRA", Width = 110, Location = new Point(540, 20) };
                run.Click += (s, e) => Run();
                Controls.Add(run);
                Controls.Add(new LabelControl
                {
                    Text = "Ví dụ: mã trên tem 28130KWW7403, mã FCC 28130-KWW-7403-HTVG. Bỏ trống mã FCC để chỉ xem mã tem dẫn tới mã nhà máy nào.",
                    Location = new Point(12, 108), AutoSizeMode = LabelAutoSizeMode.None, Size = new Size(736, 34),
                    Appearance = { ForeColor = Color.DarkSlateGray }
                });
                _result.Location = new Point(12, 148); _result.Size = new Size(736, 360);
                _result.Anchor = AnchorStyles.Top | AnchorStyles.Bottom | AnchorStyles.Left | AnchorStyles.Right;
                _result.Properties.ReadOnly = true; _result.Properties.ScrollBars = ScrollBars.Vertical;
                _result.Properties.Appearance.Font = new Font("Consolas", 9F);
                Controls.Add(_result);
                _customer.Text = customer ?? string.Empty; _label.Text = label ?? string.Empty; _factory.Text = factory ?? string.Empty;
            }

            private void Run()
            {
                try
                {
                    LabelDiagnosis d = _service.DiagnoseLabel(_site, _customer.Text, _label.Text, _factory.Text);
                    var sb = new StringBuilder();
                    sb.AppendLine("Mã khách trên tem chuẩn hóa: " + d.NormalizedLabelPart);
                    sb.AppendLine();
                    if (d.CheckStatus != null)
                    {
                        sb.AppendLine("Kết luận kiểm tra giao hàng với mã FCC [" + _factory.Text.Trim() + "]: " + d.CheckStatus);
                        sb.AppendLine("  " + Explain(d.CheckStatus));
                        if (!string.IsNullOrEmpty(d.MatchedStockPartNo)) sb.AppendLine("  Mã nhà máy khớp: " + d.MatchedStockPartNo + " (quy đổi SL: " + d.MatchedQtyConversion + ")");
                        sb.AppendLine();
                    }
                    sb.AppendLine("Mã nhà máy mà mã tem dẫn tới cho khách [" + _customer.Text.Trim() + "] (" + d.Candidates.Rows.Count + "):");
                    if (d.Candidates.Rows.Count == 0) sb.AppendLine("  (không có — khách này chưa có Cross Reference dùng được cho mã tem này)");
                    foreach (DataRow r in d.Candidates.Rows)
                        sb.AppendLine("  " + Str(r, "StockPartNo") + "  | mã bán " + Str(r, "CatalogNo") + " | " + Str(r, "SourceKind") + " | quy đổi " + Str(r, "QtyConversion"));
                    sb.AppendLine();
                    sb.AppendLine("Cross Reference giống mã tem, mọi khách (" + d.SimilarCrossReferences.Rows.Count + "):");
                    if (d.SimilarCrossReferences.Rows.Count == 0) sb.AppendLine("  (không có dòng nào trùng hoặc cùng tiền tố/hậu tố với mã tem)");
                    foreach (DataRow r in d.SimilarCrossReferences.Rows)
                        sb.AppendLine("  khách " + Str(r, "CustomerNo") + " | mã khách " + Str(r, "CustomerPartNo") + " | mã bán " + Str(r, "CatalogNo")
                            + " | mã nhà máy " + Str(r, "InventoryPartNo") + " | " + Str(r, "SourceCode") + (Convert.ToBoolean(r["IsEffective"]) ? string.Empty : " | PC-TP KHÔNG dùng"));
                    _result.Text = sb.ToString();
                }
                catch (Exception ex) { _result.Text = "Không kiểm tra được: " + ex.GetBaseException().Message; }
            }

            private static string Explain(string status)
            {
                switch (status)
                {
                    case "MATCH": return "Hợp lệ: mã tem dẫn tới đúng mã FCC này.";
                    case "MATCH_CONVERSION": return "Khớp nhưng cần quy đổi đơn vị; đọc QR từ chối cho tới khi quy đổi 1:1 (sửa ở IFS).";
                    case "NOT_FOUND": return "Khách này chưa có Cross Reference nào cho mã tem (IFS lẫn điều chỉnh MES). Thêm mã khách ở tab Mã khách (ALLOW) hoặc sửa ở IFS.";
                    case "MISMATCH": return "Có Cross Reference nhưng không dẫn tới đúng một mã nhà máy trùng mã FCC (khác mã, nhiều mã hoặc nhiều mã bán).";
                    default: return string.Empty;
                }
            }

            private static string Str(DataRow r, string c) { return r.IsNull(c) ? string.Empty : Convert.ToString(r[c]).Trim(); }
        }
    }
}
