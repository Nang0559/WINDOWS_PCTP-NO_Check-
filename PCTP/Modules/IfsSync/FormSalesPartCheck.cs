using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Helpers;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Kiểm tra mã bán / mã khách IFS của một Site (migration 097, 098): Sales Part → Inventory Part (mã nhà máy), Cross Reference (mã khách → mã nhà máy)
    /// và đối chiếu bảng cũ tbl_QR_ComparePart với IFS. Chỉ đọc; map do IFS quyết định, đồng bộ không tạo map tay.
    /// Mặc định chỉ hiện dòng có vấn đề (không phải OK / UNIQUE / AGREE). Quyền: MES.IFS_MAP_CENTER (VIEW) theo Site.
    /// </summary>
    public sealed class FormSalesPartCheck : XtraForm
    {
        public const int TabSalesPart = 0;
        public const int TabCustomerPart = 1;
        public const int TabComparePart = 2;

        private sealed class Page
        {
            public XtraTabPage Tab;
            public GridControl Grid;
            public GridView View;
            public string StatusColumn, OkValue, Title, Info;
            public Func<DataTable> Load;
            public string Error;
        }

        private readonly string _site;
        private readonly IIfsMapCenterRepository _repository;
        private readonly IWaitFormService _waitForm;
        private readonly XtraTabControl _tabs = new XtraTabControl { Dock = DockStyle.Fill };
        private readonly CheckEdit _onlyProblems = new CheckEdit { Text = "Chỉ dòng có vấn đề", Checked = true, Width = 160 };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26 };
        private readonly Page[] _pages;

        public FormSalesPartCheck(string siteCode, int startTab) : this(new IfsMapCenterRepository(), siteCode, startTab) { }

        public FormSalesPartCheck(IIfsMapCenterRepository repository, string siteCode, int startTab)
        {
            _repository = repository ?? throw new ArgumentNullException("repository");
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            AuthorizationGuard.Demand(IfsMapCenterRepository.HubFunctionCode, "VIEW");
            _site = siteCode.Trim().ToUpperInvariant();
            _waitForm = new WaitFormService(this);
            _pages = new[]
            {
                NewPage("Mã bán (Sales Part)", "CheckStatus", "OK", () => _repository.GetSalesPartStatus(_site)),
                NewPage("Mã khách ↔ mã nhà máy", "ResolveStatus", "UNIQUE", () => _repository.GetCustomerPartResolve(_site)),
                NewPage("Đối chiếu bảng cũ", "ReconcileStatus", "AGREE", () => _repository.GetComparePartReconcile(_site))
            };
            Text = "Mã bán / Mã khách IFS - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1300, 640);
            BuildUi();
            _tabs.SelectedTabPageIndex = startTab >= 0 && startTab < _pages.Length ? startTab : 0;
            Shown += (s, e) => Reload();
        }

        private Page NewPage(string title, string statusColumn, string okValue, Func<DataTable> load)
        {
            var page = new Page { Title = title, StatusColumn = statusColumn, OkValue = okValue, Load = load };
            page.Grid = new GridControl { Dock = DockStyle.Fill };
            page.View = new GridView(page.Grid);
            page.Grid.MainView = page.View;
            page.Grid.ViewCollection.Add(page.View);
            page.View.OptionsBehavior.Editable = false;
            page.View.OptionsView.ShowAutoFilterRow = true;
            page.View.OptionsView.ColumnAutoWidth = false;
            page.Tab = new XtraTabPage { Text = title };
            page.Tab.Controls.Add(page.Grid);
            return page;
        }

        private void BuildUi()
        {
            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0) };
            var reload = new SimpleButton { Text = "TẢI LẠI", Width = 90, Height = 30 };
            reload.Click += (s, e) => Reload();
            bar.Controls.Add(reload);
            _onlyProblems.CheckedChanged += (s, e) => ApplyFilter();
            bar.Controls.Add(_onlyProblems);
            bar.Controls.Add(new LabelControl
            {
                Text = "Map do IFS quyết định (Sales Part → Inventory Part; Cross Reference). Sửa dữ liệu ở IFS rồi đồng bộ lại.",
                Padding = new Padding(12, 8, 0, 0), AutoSizeMode = LabelAutoSizeMode.Default
            });
            foreach (Page p in _pages) _tabs.TabPages.Add(p.Tab);
            Controls.Add(_tabs);
            Controls.Add(bar);
            Controls.Add(_status);
        }

        private void Reload()
        {
            var problems = new System.Text.StringBuilder();
            var notes = new System.Text.StringBuilder();
            _waitForm.Show("Đang tải mã bán / mã khách IFS...");
            try
            {
                foreach (Page p in _pages)
                {
                    _waitForm.SetCaption("Đang tải: " + p.Title + "...");
                    try
                    {
                        p.Error = null;
                        p.Info = null;
                        p.Grid.DataSource = p.Load().DefaultView;
                        p.View.BestFitColumns();
                    }
                    catch (ComparePartReconcileUnavailableException ex)
                    {
                        // Không áp dụng (thiếu bảng cũ / migration 098): thông báo trung tính, không tính là lỗi.
                        p.Info = ex.Message;
                        p.Grid.DataSource = null;
                        notes.Append(p.Title).Append(": ").Append(p.Info).Append("  ");
                    }
                    catch (Exception ex)
                    {
                        // Thiếu migration (097 / 098) chỉ làm hỏng tab đó, không làm hỏng các tab khác.
                        p.Error = ex.GetBaseException().Message;
                        p.Grid.DataSource = null;
                        problems.Append(p.Title).Append(": ").Append(p.Error).Append("  ");
                    }
                }
            }
            finally
            {
                _waitForm.Close();
            }
            ApplyFilter();
            _status.Appearance.ForeColor = problems.Length > 0 ? Color.Firebrick : Color.FromArgb(70, 85, 100);
            string loaded = "Site " + _site + " lúc " + DateTime.Now.ToString("dd/MM/yyyy HH:mm");
            _status.Text = problems.Length > 0
                ? "Không tải được: " + problems + (notes.Length > 0 ? "| " + notes : string.Empty)
                : loaded + (notes.Length > 0 ? " | " + notes : string.Empty);
        }

        private void ApplyFilter()
        {
            foreach (Page p in _pages)
            {
                var view = p.Grid.DataSource as DataView;
                if (view == null) { p.Tab.Text = p.Title + (p.Error != null ? " (lỗi)" : p.Info != null ? " (không áp dụng)" : ""); continue; }
                view.RowFilter = _onlyProblems.Checked ? "[" + p.StatusColumn + "] <> '" + p.OkValue + "'" : string.Empty;
                int total = view.Table.Rows.Count;
                int bad = view.Table.Select("[" + p.StatusColumn + "] <> '" + p.OkValue + "'").Length;
                p.Tab.Text = p.Title + " (" + bad + " / " + total + ")";
            }
        }
    }
}
