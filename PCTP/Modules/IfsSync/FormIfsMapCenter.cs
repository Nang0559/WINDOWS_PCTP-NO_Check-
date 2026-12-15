using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.Helpers;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Trung tâm đồng bộ &amp; map IFS (cùng kiểu Control Tower của Điều hành sản xuất): một màn hình cho cả chuỗi
    /// IFS → Site → Work Center → Chuyền → Kho → Location → Slot (+ Nhà cung cấp, Khách hàng, Mã bán, Mã khách). Mỗi công đoạn là một thẻ cho biết đã map / tổng số và còn bao nhiêu chưa map;
    /// bấm thẻ mở đúng màn hình xử lý, đóng màn hình đó thì số liệu tự làm mới. Nút "Đồng bộ IFS" mở màn đồng bộ dữ liệu IFS.
    /// Chỉ đọc số liệu từ MES.vw_FVN_IfsMapHub (migration 085); mọi thay đổi vẫn do từng màn hình riêng thực hiện với quyền riêng.
    /// </summary>
    public sealed class FormIfsMapCenter : XtraForm
    {
        private sealed class Stage
        {
            public string Code, Title, Hint;
            public Color Accent;
            public KeyValuePair<string, Func<Form>>[] Actions;
        }

        private readonly string _site;
        private readonly IIfsMapCenterRepository _repository;
        private readonly IWaitFormService _waitForm;
        private readonly Stage[] _stages;
        private readonly Dictionary<string, Panel> _cards = new Dictionary<string, Panel>();
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _next = new LabelControl { Dock = DockStyle.Bottom, Height = 34, Padding = new Padding(12, 6, 0, 0) };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26 };

        public FormIfsMapCenter(string siteCode) : this(siteCode, new IfsMapCenterRepository()) { }

        public FormIfsMapCenter(string siteCode, IIfsMapCenterRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(IfsMapCenterRepository.HubFunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            _waitForm = new WaitFormService(this);
            _stages = BuildStages();
            Text = "Trung tâm đồng bộ & Map IFS - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1560, 720);
            BuildUi();
            // Shown (không phải Load): wait form cần form chủ đã hiện.
            Shown += (s, e) => Reload();
        }

        private Stage[] BuildStages()
        {
            Func<string, Func<Form>, KeyValuePair<string, Func<Form>>> a = (t, f) => new KeyValuePair<string, Func<Form>>(t, f);
            string site = _site;
            return new[]
            {
                new Stage { Code = "SITE", Title = "01 SITE", Hint = "Site IFS được phép dùng ở PCTP", Accent = Color.FromArgb(52, 120, 220),
                    Actions = new[] { a("Khai báo Site PCTP…", () => new FormSiteSetup()) } },
                new Stage { Code = "WORK_CENTER", Title = "02 WORK CENTER", Hint = "Work Center IFS ↔ bộ phận LOT", Accent = Color.FromArgb(30, 160, 170),
                    Actions = new[]
                    {
                        a("① Work Center ↔ mã bộ phận 4 ký tự…", () => new FormDepartmentCodeCrossRef(site)),
                        a("③ Liên kết Work Center ↔ Bộ phận…", () => new FormWorkCenterDepartmentLink(site))
                    } },
                new Stage { Code = "PRODUCTION_LINE", Title = "03 CHUYỀN", Hint = "Chuyền IFS ↔ mã chuyền LOT", Accent = Color.FromArgb(110, 90, 210),
                    Actions = new[]
                    {
                        a("② Mã chuyền 5 ký tự ↔ 3 ký tự…", () => new FormLineCodeCrossRef(site)),
                        a("④ Khai báo chuyền sản xuất…", () => new PCTP.Modules.MesPlanning.UI.FormProductionLineSetup(site))
                    } },
                new Stage { Code = "WAREHOUSE", Title = "04 KHO", Hint = "Kho IFS ↔ dbo.FVN_Warehouse", Accent = Color.FromArgb(235, 140, 40),
                    Actions = new[] { a("Map Kho PCTP ↔ Kho IFS…", () => new FormWarehouseIfsMap(site)) } },
                new Stage { Code = "LOCATION", Title = "05 LOCATION", Hint = "Location IFS chọn cho từng Kho (Slot kế thừa)", Accent = Color.FromArgb(200, 90, 130),
                    Actions = new[] { a("Chọn Location IFS cho Kho…", () => new FormWarehouseIfsMap(site)) } },
                new Stage { Code = "SLOT", Title = "06 SLOT", Hint = "Slot (MES) có vùng + Location của Kho: sẵn sàng nhập / xuất linh kiện", Accent = Color.FromArgb(40, 160, 90),
                    Actions = new[] { a("Map Slot ↔ Vùng PART / WIP…", () => new PCTP.Modules.KhoLinhKien.UI.FormSlotMesLocation(site)) } },
                // Dùng chung toàn công ty (IFS không gắn Supplier / Customer với Site): không đổi theo Site đang xem.
                new Stage { Code = "SUPPLIER", Title = "07 NHÀ CUNG CẤP", Hint = "NCC IFS ↔ mã NCC 5 ký tự trong LOT (dùng chung mọi Site)", Accent = Color.FromArgb(150, 110, 60),
                    Actions = new[] { a("Đồng bộ Nhà cung cấp từ IFS…", () => new FormIfsSync()) } },
                new Stage { Code = "CUSTOMER", Title = "08 KHÁCH HÀNG", Hint = "Khách hàng IFS (dùng chung) ↔ khách hàng + cấu hình giao hàng của Site đang xem", Accent = Color.FromArgb(90, 130, 90),
                    Actions = new[]
                    {
                        a("Khách hàng IFS ↔ PCTP…", () => new FormCustomerIfsMap(site)),
                        a("Đồng bộ Khách hàng từ IFS…", () => new FormIfsSync())
                    } },
                // Theo Site (IFS CONTRACT): mã bán (Sales Part) và mã khách (Sales Part Cross Reference) -> mã nhà máy (Inventory Part).
                new Stage { Code = "SALES_PART", Title = "09 MÃ BÁN", Hint = "Sales Part IFS → Inventory Part (mã nhà máy) của Site", Accent = Color.FromArgb(170, 90, 60),
                    Actions = new[]
                    {
                        a("Kiểm tra Mã bán (Sales Part)…", () => new FormSalesPartCheck(site, FormSalesPartCheck.TabSalesPart)),
                        a("Xem / điều chỉnh Mã bán (PC-TP)…", () => new FormSalesPartManagement(site, FormSalesPartManagement.TabSalesPart)),
                        a("Biến thể Inventory Part theo Sales Part…", () => new FormSalesPartInventoryVariant(site)),
                        a("Đồng bộ Sales Part từ IFS…", () => new FormIfsSync())
                    } },
                new Stage { Code = "SALES_PART_CROSS_REF", Title = "10 MÃ KHÁCH", Hint = "Mã khách (Cross Reference) → Sales Part → mã nhà máy", Accent = Color.FromArgb(60, 110, 170),
                    Actions = new[]
                    {
                        a("Kiểm tra Mã khách ↔ mã nhà máy…", () => new FormSalesPartCheck(site, FormSalesPartCheck.TabCustomerPart)),
                        a("Xem / điều chỉnh Mã khách + kiểm tra mã tem (PC-TP)…", () => new FormSalesPartManagement(site, FormSalesPartManagement.TabCrossReference)),
                        a("Đồng bộ Cross Reference từ IFS…", () => new FormIfsSync())
                    } },
                // Theo Site: ItemId5 (Bravo B20Item.Id) của mã nhà máy, 5 số trong LOT sản xuất 20 ký tự YYMMDD + ItemId5 + Shift2 + Line3 + Machine4 (migration 121).
                new Stage { Code = "PRODUCTION_LOT_ITEM_ID", Title = "11 ITEM ID LOT", Hint = "Inventory Part ↔ Bravo B20Item.Id (5 số) để tạo / đọc LOT 20 ký tự", Accent = Color.FromArgb(120, 80, 160),
                    Actions = new[]
                    {
                        a("Item ID LOT (Bravo B20Item.Id)…", () => new FormProductionLotItemId(site)),
                        a("Biến thể Inventory Part theo Sales Part…", () => new FormSalesPartInventoryVariant(site))
                    } },
                // Theo Site: chuyền đã map LOT mà đã có danh sách mã hàng từ IFS "Production Line by Part" (migration 173 / 174).
                // Chuyền chưa có danh sách thì upload kế hoạch bị từ chối (fail closed).
                new Stage { Code = "PRODUCTION_LINE_PART", Title = "12 MÃ HÀNG THEO CHUYỀN", Hint = "Production Line by Part: mã hàng được sản xuất trên từng chuyền (kiểm tra khi upload kế hoạch)", Accent = Color.FromArgb(0, 130, 150),
                    Actions = new[]
                    {
                        a("Đồng bộ Production Line by Part từ IFS…", () => new FormIfsSync()),
                        a("Xem / điều chỉnh mã hàng theo chuyền (MES)…", () => new PCTP.Modules.MesPlanning.UI.FormProductionLinePart(site)),
                        a("Khai báo chuyền sản xuất…", () => new PCTP.Modules.MesPlanning.UI.FormProductionLineSetup(site))
                    } },
                // Theo Site: sản xuất xong nhập vào default MANUFACTURING (migration 245 / 246).
                new Stage { Code = "INVENTORY_PART_DEF_LOC", Title = "13 NHẬP SAU SẢN XUẤT", Hint = "Default Location MANUFACTURING: kho nhận mã hàng sau khi sản xuất", Accent = Color.FromArgb(180, 120, 30),
                    Actions = new[]
                    {
                        a("Xem mã hàng → kho nhận sau sản xuất…", () => new FormPartProductionDestination(site, _repository)),
                        a("Đồng bộ Default Location từ IFS…", () => new FormIfsSync())
                    } }
            };
        }

        private void BuildUi()
        {
            var top = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0) };
            top.Controls.Add(Button("LÀM MỚI", 100, (s, e) => Reload()));
            var sync = Button("ĐỒNG BỘ DỮ LIỆU IFS…", 190, (s, e) => OpenForm(() => new FormIfsSync()));
            top.Controls.Add(sync);
            var lotRules = Button("QUY TẮC / PHÁT HÀNH LOT…", 220,
                (s, e) => OpenForm(() => new FormLotCodeRuleAdmin(_site)));
            lotRules.ToolTip = "Đăng ký, preview, phát hành và ngừng hiệu lực phiên bản mã LOT cho Site " + _site;
            top.Controls.Add(lotRules);
            top.Controls.Add(new LabelControl
            {
                Text = "Chuỗi theo Site: IFS → Site → Work Center → Chuyền → Kho → Location → Slot. Dùng chung mọi Site: Nhà cung cấp, Khách hàng. Theo Site: Mã bán, Mã khách (Sales Part), Item ID LOT (Bravo), Mã hàng theo chuyền (IFS Production Line by Part). Bấm thẻ để xử lý phần còn thiếu.",
                Padding = new Padding(12, 8, 0, 0), AutoSizeMode = LabelAutoSizeMode.Default
            });

            var cards = new TableLayoutPanel { Dock = DockStyle.Top, Height = 150, ColumnCount = _stages.Length, Padding = new Padding(8) };
            for (int i = 0; i < _stages.Length; i++)
            {
                cards.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f / _stages.Length));
                Panel card = BuildCard(_stages[i]);
                _cards[_stages[i].Code] = card;
                cards.Controls.Add(card, i, 0);
            }

            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ColumnAutoWidth = true;
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);

            Controls.Add(_grid);
            Controls.Add(cards);
            Controls.Add(top);
            Controls.Add(_next);
            Controls.Add(_status);
        }

        private Panel BuildCard(Stage stage)
        {
            var card = new Panel { Dock = DockStyle.Fill, Margin = new Padding(6), BackColor = Color.White, BorderStyle = BorderStyle.FixedSingle, Cursor = Cursors.Hand };
            var count = new Label { Name = "count", Dock = DockStyle.Top, Height = 44, Font = new Font("Segoe UI", 20F, FontStyle.Bold), Text = "–", Padding = new Padding(8, 4, 0, 0) };
            var pending = new Label { Name = "pending", Dock = DockStyle.Bottom, Height = 24, Padding = new Padding(8, 2, 0, 0), ForeColor = Color.FromArgb(70, 85, 100), Text = "" };
            var hint = new Label { Dock = DockStyle.Fill, Padding = new Padding(8, 0, 0, 0), ForeColor = Color.FromArgb(90, 100, 115), Text = stage.Hint };
            var title = new Label { Dock = DockStyle.Top, Height = 26, Font = new Font("Segoe UI", 9.5F, FontStyle.Bold), Padding = new Padding(8, 6, 0, 0), Text = stage.Title };
            // WinForms: điều khiển Fill thêm trước, các cạnh thêm sau (cạnh thêm sau nằm ngoài cùng).
            card.Controls.Add(hint);
            card.Controls.Add(new Panel { Dock = DockStyle.Bottom, Height = 5, BackColor = stage.Accent });
            card.Controls.Add(pending);
            card.Controls.Add(count);
            card.Controls.Add(title);
            EventHandler click = (s, e) => RunStage(stage, card);
            foreach (Control c in card.Controls) c.Click += click;
            card.Click += click;
            return card;
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var b = new SimpleButton { Text = text, Width = width, Height = 30 };
            b.Click += click;
            return b;
        }

        private void RunStage(Stage stage, Control anchor)
        {
            if (stage.Actions.Length == 1) { OpenForm(stage.Actions[0].Value); return; }
            var menu = new ContextMenuStrip();
            foreach (var action in stage.Actions)
            {
                var factory = action.Value;
                menu.Items.Add(action.Key, null, (s, e) => OpenForm(factory));
            }
            menu.Show(anchor, new Point(0, anchor.Height));
        }

        /// <summary>Mở màn hình xử lý dạng hộp thoại; lỗi quyền / dữ liệu hiện thông báo rõ, đóng xong thì làm mới số liệu.</summary>
        private void OpenForm(Func<Form> factory)
        {
            try
            {
                using (Form f = factory()) f.ShowDialog(this);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không thể mở màn hình.\r\n\r\n" + ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            Reload();
        }

        private void SetStatus(string text, bool error)
        {
            _status.Text = text;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }

        private void Reload()
        {
            _waitForm.Show("Đang tải số liệu đồng bộ & map IFS...");
            try
            {
                ReloadCore();
            }
            finally
            {
                _waitForm.Close();
            }
        }

        private void ReloadCore()
        {
            try
            {
                DataTable hub = _repository.GetHub(_site);
                int siteStageRows = hub.Rows.Count;
                // Nhà cung cấp / Khách hàng là dữ liệu dùng chung (không có Site): ghép vào cùng bảng số liệu.
                hub.Merge(_repository.GetMasterHub());
                // Mã bán / mã khách thuộc Site (migration 099). Chưa chạy 099 thì chỉ hai thẻ này báo thiếu, các thẻ khác vẫn hiện.
                string salesHubError = null;
                try { hub.Merge(_repository.GetSalesHub(_site)); }
                catch (Exception ex) { salesHubError = ex.GetBaseException().Message; }
                // Item ID LOT thuộc Site (migration 121). Chưa chạy 121 thì chỉ thẻ này báo thiếu.
                string lotItemIdHubError = null;
                try { hub.Merge(new ProductionLotItemIdRepository().GetHub(_site)); }
                catch (Exception ex) { lotItemIdHubError = ex.GetBaseException().Message; }
                // Mã hàng theo chuyền (migration 174). Chưa chạy 173 / 174 thì chỉ thẻ này báo thiếu.
                string linePartHubError = null;
                try { hub.Merge(_repository.GetLinePartHub(_site)); }
                catch (Exception ex) { linePartHubError = ex.GetBaseException().Message; }
                // Kho nhận sau sản xuất (migration 246). Chưa chạy thì chỉ thẻ này báo thiếu.
                string defLocHubError = null;
                try { hub.Merge(_repository.GetPartDefaultLocationHub(_site)); }
                catch (Exception ex) { defLocHubError = ex.GetBaseException().Message; }
                var byStage = new Dictionary<string, DataRow>();
                foreach (DataRow r in hub.Rows) byStage[Convert.ToString(r["StageCode"])] = r;

                string firstPending = null;
                foreach (Stage stage in _stages)
                {
                    Panel card = _cards[stage.Code];
                    var count = (Label)card.Controls.Find("count", false)[0];
                    var pending = (Label)card.Controls.Find("pending", false)[0];
                    DataRow row;
                    if (!byStage.TryGetValue(stage.Code, out row))
                    {
                        count.Text = "0";
                        bool salesStage = stage.Code == "SALES_PART" || stage.Code == "SALES_PART_CROSS_REF";
                        bool lotItemIdStage = stage.Code == "PRODUCTION_LOT_ITEM_ID";
                        if (stage.Code == "INVENTORY_PART_DEF_LOC")
                        {
                            pending.Text = defLocHubError != null ? "Chưa chạy migration 245 / 246" : "Chưa có mã sản xuất";
                            pending.ForeColor = Color.DarkOrange;
                            if (firstPending == null)
                                firstPending = defLocHubError != null
                                    ? stage.Title + ": chưa đọc được số liệu (" + defLocHubError + "). Chạy migration 243 đến 246."
                                    : stage.Title + ": đồng bộ INVENTORY_PART và INVENTORY_PART_DEF_LOC trước.";
                            continue;
                        }
                        if (stage.Code == "PRODUCTION_LINE_PART")
                        {
                            pending.Text = linePartHubError != null ? "Chưa chạy migration 173 / 174" : "Chưa có chuyền đã map LOT";
                            pending.ForeColor = Color.DarkOrange;
                            if (firstPending == null)
                                firstPending = linePartHubError != null
                                    ? stage.Title + ": chưa đọc được số liệu (" + linePartHubError + "). Chạy migration 173 và 174."
                                    : stage.Title + ": Site chưa có chuyền nào đã map LOT (thẻ 03 CHUYỀN) hoặc chưa đồng bộ PRODUCTION_LINE.";
                            continue;
                        }
                        if (lotItemIdStage)
                        {
                            pending.Text = lotItemIdHubError != null ? "Chưa chạy migration 121" : "Chưa có mã bán / biến thể";
                            pending.ForeColor = Color.DarkOrange;
                            if (firstPending == null)
                                firstPending = lotItemIdHubError != null
                                    ? stage.Title + ": chưa đọc được số liệu (" + lotItemIdHubError + "). Chạy migration 120 và 121."
                                    : stage.Title + ": chưa có Sales Part / biến thể đang cho phép giao, đồng bộ Sales Part trước.";
                            continue;
                        }
                        pending.Text = salesStage && salesHubError != null ? "Chưa chạy migration 099" : "Chưa có dữ liệu IFS";
                        pending.ForeColor = Color.DarkOrange;
                        if (firstPending == null)
                            firstPending = salesStage && salesHubError != null
                                ? stage.Title + ": chưa đọc được số liệu (" + salesHubError + "). Chạy migration 097 và 099."
                                : stage.Title + ": chưa có dữ liệu IFS, đồng bộ nhóm tương ứng trước.";
                        continue;
                    }
                    int total = Convert.ToInt32(row["TotalCount"]), mapped = Convert.ToInt32(row["MappedCount"]), left = Convert.ToInt32(row["PendingCount"]);
                    count.Text = mapped + " / " + total;
                    pending.Text = left == 0 ? "Hoàn tất" : left + " chưa map";
                    pending.ForeColor = left == 0 ? Color.SeaGreen : Color.DarkOrange;
                    if (left > 0 && firstPending == null) firstPending = stage.Title + ": còn " + left + " mục chưa map — bấm thẻ để xử lý.";
                }

                var display = hub.Copy();
                _grid.DataSource = display.DefaultView;
                Cap("StageCode", "Công đoạn"); Cap("TotalCount", "Tổng (IFS)"); Cap("MappedCount", "Đã map");
                Cap("PendingCount", "Chưa map"); Cap("LastSyncUtc", "Đồng bộ lần cuối (UTC)");
                foreach (string hidden in new[] { "SiteCode", "StageOrder" })
                    if (_view.Columns[hidden] != null) _view.Columns[hidden].Visible = false;
                _next.Text = "Bước tiếp theo: " + (firstPending ?? "tất cả công đoạn của Site " + _site + " đã map đầy đủ.");
                SetStatus(siteStageRows == 0
                    ? "Site " + _site + " chưa có dữ liệu IFS. Mở \"Đồng bộ dữ liệu IFS\" và đồng bộ SITE, WORK_CENTER, PRODUCTION_LINE, WAREHOUSE, INVENTORY_LOCATION (và SALES_PART, SALES_PART_CROSS_REF, PRODUCTION_LINE_PART)."
                    : "Số liệu theo Site " + _site + " lúc " + DateTime.Now.ToString("dd/MM/yyyy HH:mm") + " (Nhà cung cấp, Khách hàng dùng chung mọi Site)", siteStageRows == 0);
            }
            catch (Exception ex) { SetStatus("Không tải được: " + ex.GetBaseException().Message, true); }
        }

        private void Cap(string field, string caption)
        {
            if (_view.Columns[field] != null) _view.Columns[field].Caption = caption;
        }
    }
}
