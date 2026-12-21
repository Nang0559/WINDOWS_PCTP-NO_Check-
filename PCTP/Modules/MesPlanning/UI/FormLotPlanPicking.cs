using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Infrastructure.Security;
using PCTP.Modules.KhoLinhKien;
using PCTP.Shared.Labels;
using System;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Soạn linh kiện theo LOT (migration 357/358): lập kế hoạch FIFO → quét thùng bất kỳ của LOT đến lượt → hoàn tất.
    /// Màn này KHÔNG trừ tồn: tem kết quả được quét tiếp ở màn xuất hiện có để ghi sổ.
    /// </summary>
    public sealed class FormLotPlanPicking : XtraForm
    {
        private const string Function = "MES.COMPONENT_ISSUE";
        private readonly IComponentDemandService _service = new ComponentDemandService(new ComponentDemandRepository());
        private readonly TextEdit _site = new TextEdit { Width = 80 };
        private readonly TextEdit _part = new TextEdit { Width = 160 };
        private readonly SpinEdit _qty = new SpinEdit { Width = 90 };
        private readonly ComboBoxEdit _source = new ComboBoxEdit { Width = 170 };
        private readonly TextEdit _ref = new TextEdit { Width = 130 };
        private readonly TextEdit _scan = new TextEdit { Dock = DockStyle.Top };
        private readonly GridControl _lines = new GridControl { Dock = DockStyle.Fill };
        private readonly GridControl _recon = new GridControl { Dock = DockStyle.Fill };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, AutoSizeMode = LabelAutoSizeMode.Vertical };
        private long _planId;
        private string _planSite;

        public FormLotPlanPicking(string site = null, string partNo = null, decimal qty = 0m,
            string demandSource = "MANUAL", string demandRef = null)
        {
            AuthorizationGuard.Demand(Function, "CONFIRM");
            Text = "Soạn linh kiện theo LOT (FIFO)";
            Size = new Size(1100, 700);
            StartPosition = FormStartPosition.CenterParent;
            _source.Properties.Items.AddRange(new[] { "MANUAL", "PRODUCTION_REQUEST", "ORDER", "COMPONENT_SALE" });
            _source.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _site.Text = site; _part.Text = partNo; _qty.Value = qty; _source.Text = demandSource; _ref.Text = demandRef;

            var top = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 68, Padding = new Padding(6) };
            Field(top, "Site", _site); Field(top, "Mã linh kiện", _part); Field(top, "SL cần", _qty);
            Field(top, "Nguồn", _source); Field(top, "Số chứng từ", _ref);
            AddButton(top, "Lập kế hoạch", CreatePlan);
            AddButton(top, "Hoàn tất", Finish);
            AddButton(top, "Hủy kế hoạch", CancelPlan);
            AddButton(top, "Nhả tem kết quả", ReleaseResult);
            AddButton(top, "Đối soát LOT ↔ tem", Reconcile);

            _scan.Properties.NullValuePrompt = "Quét tem thùng của LOT đang đến lượt rồi Enter";
            _scan.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.Handled = e.SuppressKeyPress = true; Run(Scan); _scan.SelectAll(); } };

            var tabs = new XtraTabControl { Dock = DockStyle.Fill };
            var planTab = new XtraTabPage { Text = "Kế hoạch" };
            var reconTab = new XtraTabPage { Text = "Đối soát LOT ↔ tem" };
            InitGrid(_lines); InitGrid(_recon);
            planTab.Controls.Add(_lines);
            planTab.Controls.Add(_scan);
            reconTab.Controls.Add(_recon);
            tabs.TabPages.AddRange(new[] { planTab, reconTab });
            Controls.Add(tabs);
            Controls.Add(_status);
            Controls.Add(top);
            FormClosing += (s, e) =>
            {
                if (_planId > 0 && XtraMessageBox.Show(this, "Kế hoạch #" + _planId + " chưa hoàn tất và vẫn đang GIỮ tồn. Đóng màn hình?",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) e.Cancel = true;
            };
        }

        private new string Site() { return (_site.Text ?? string.Empty).Trim().ToUpperInvariant(); }

        private void CreatePlan()
        {
            if (_planId > 0) throw new InvalidOperationException("Đang có kế hoạch mở: hoàn tất hoặc hủy trước.");
            if (Site().Length == 0 || string.IsNullOrWhiteSpace(_part.Text) || _qty.Value <= 0)
                throw new InvalidOperationException("Nhập Site, mã linh kiện và SL cần > 0.");
            AuthorizationGuard.DemandScope(Function, "SITE", Site(), Site());
            DataTable plan = LotAllocationService.CreatePlan(Site(), "COMPONENT", _part.Text.Trim(), _qty.Value, _source.Text,
                string.IsNullOrWhiteSpace(_ref.Text) ? null : _ref.Text.Trim(), null, "LOTPLAN-" + Guid.NewGuid().ToString("N"));
            if (plan.Rows.Count == 0) throw new InvalidOperationException("Không lập được kế hoạch.");
            _planId = Convert.ToInt64(plan.Rows[0]["LotPlanId"]);
            _planSite = Site();
            Show(_lines, plan);
            decimal shortage = Convert.ToDecimal(plan.Rows[0]["ShortageQty"]);
            _status.Text = "Kế hoạch #" + _planId + (shortage > 0
                ? " — THIẾU " + shortage.ToString("#,##0.###") + ", không hoàn tất được. Hủy và giảm SL nếu cần xuất phần có."
                : " — lấy LOT theo thứ tự LineSeq.");
            _scan.Focus();
        }

        private void Scan()
        {
            string qr = (_scan.Text ?? string.Empty).Trim();
            if (qr.Length == 0) return;
            if (_planId <= 0) throw new InvalidOperationException("Chưa lập kế hoạch.");
            string template = PCTP.Shared.Labels.FvnLabelCatalog.CartonCode;
            string taken = LotAllocationService.ScanStrict(_planId, _planSite, qr, template, LabelLayoutStore.GetVersion(template),
                draft => ComponentTemLabelPrinter.PrintDraftOnly(this, _service, _planSite, draft, "In tem tách"));
            RefreshLines();
            _status.Text = "Đã nhận thùng " + taken;
        }

        private void Finish()
        {
            if (_planId <= 0) throw new InvalidOperationException("Chưa lập kế hoạch.");
            string template = PCTP.Shared.Labels.FvnLabelCatalog.CartonCode;
            string result = LotAllocationService.Finish(_planId, _planSite, template, LabelLayoutStore.GetVersion(template),
                draft => ComponentTemLabelPrinter.PrintDraftOnly(this, _service, _planSite, draft, "In tem ghép"));
            _planId = 0;
            _status.Text = "Hoàn tất. Quét tem " + result + " ở màn xuất để ghi sổ.";
            Clipboard.SetText(result);
        }

        private void CancelPlan()
        {
            if (_planId <= 0) return;
            LotAllocationService.Cancel(_planId);
            _planId = 0;
            _lines.DataSource = null;
            _status.Text = "Đã hủy kế hoạch. Thùng đã tách (nếu có) vẫn giữ tem mới.";
        }

        /// <summary>Kế hoạch đã ra tem kết quả nhưng không xuất nữa: hủy để tem được tách/ghép và cấp cho kế hoạch khác.</summary>
        private void ReleaseResult()
        {
            if (Site().Length == 0) throw new InvalidOperationException("Nhập Site trước.");
            AuthorizationGuard.DemandActionAndScope(Function, "CONFIRM", "SITE", Site(), Site());
            string input = (XtraInputBox.Show("Quét tem kết quả hoặc nhập số kế hoạch:", "Nhả tem kết quả", string.Empty) ?? string.Empty)
                .Trim().TrimStart('#');
            if (input.Length == 0) return;

            var found = new DataTable();
            using (var cn = new SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
            using (var da = new SqlDataAdapter(
                "SELECT p.LotPlanId,p.PartNo,p.RequiredQty,p.ResultQr," +
                "CONVERT(bit,CASE WHEN EXISTS(SELECT 1 FROM MES.vw_FVN_LotPlanHeldHu k WHERE k.LotPlanId=p.LotPlanId AND k.HoldKind='RESULT') THEN 1 ELSE 0 END) AS Held " +
                "FROM MES.FVN_LotPlan p WHERE p.SiteCode=@Site AND p.Kind='COMPONENT' AND p.PlanStatus='LINKED' " +
                "AND (p.ResultQr=@Input OR CONVERT(nvarchar(20),p.LotPlanId)=@Input)", cn))
            {
                da.SelectCommand.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = Site();
                da.SelectCommand.Parameters.Add("@Input", SqlDbType.NVarChar, 120).Value = input;
                da.Fill(found);
            }
            if (found.Rows.Count == 0)
                throw new InvalidOperationException("Không thấy kế hoạch linh kiện đã ra tem kết quả khớp \"" + input + "\" tại Site " + Site() + ".");

            // Một tem có thể là kết quả của nhiều kế hoạch cũ; chỉ xét kế hoạch còn đang giữ.
            DataRow[] held = found.Select("Held = true");
            if (held.Length == 0)
                throw new InvalidOperationException("Tem này đã xuất hoặc đã giao, không còn bị giữ. Không cần nhả.");
            if (held.Length > 1)
                throw new InvalidOperationException("Có nhiều kế hoạch cùng giữ tem này; hãy nhập số kế hoạch.");

            DataRow plan = held[0];
            long planId = Convert.ToInt64(plan["LotPlanId"]);
            if (XtraMessageBox.Show(this, "Hủy kế hoạch #" + planId + " (" + plan["PartNo"] + ", SL " +
                    Convert.ToDecimal(plan["RequiredQty"]).ToString("#,##0.###") + ") và nhả tem " + plan["ResultQr"] + "?\n" +
                    "Tem vẫn giữ nguyên, không ghép ngược lại các thùng nguồn.",
                    "Nhả tem kết quả", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
            LotAllocationService.Cancel(planId);
            _status.Text = "Đã hủy kế hoạch #" + planId + ". Tem " + plan["ResultQr"] + " đã được nhả.";
        }

        private void Reconcile()
        {
            AuthorizationGuard.DemandScope(Function, "SITE", Site(), Site());
            Show(_recon, Query("SELECT PartNo,LotNo,StockQty AS [Tồn LOT],TemQty AS [SL trên tem],DiffQty AS [Lệch]," +
                "ActiveTem AS [Tem hiệu lực],PrintOverdueTem AS [Tem chờ in >24h] FROM MES.vw_FVN_LotStockVsTem " +
                "WHERE Kind='COMPONENT' AND SiteCode=@Site AND (@Part=N'' OR PartNo=@Part) AND (DiffQty<>0 OR PrintOverdueTem>0) " +
                "ORDER BY PartNo,LotNo", 0));
            _status.Text = "Chỉ hiện LOT lệch hoặc có tem chờ in quá hạn (cảnh báo, không chặn).";
        }

        private void RefreshLines()
        {
            Show(_lines, Query("SELECT LineSeq,LotNo,PlanQty,ConfirmedQty FROM MES.FVN_LotPlanLine WHERE LotPlanId=@Plan ORDER BY LineSeq", _planId));
        }

        private DataTable Query(string sql, long planId)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
            using (var da = new SqlDataAdapter(sql, cn))
            {
                da.SelectCommand.Parameters.Add("@Plan", SqlDbType.BigInt).Value = planId;
                da.SelectCommand.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = Site();
                da.SelectCommand.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = (_part.Text ?? string.Empty).Trim();
                da.Fill(table);
            }
            return table;
        }

        private void Run(Action action)
        {
            try { Cursor = Cursors.WaitCursor; action(); }
            catch (Exception ex)
            {
                _status.Text = ex.Message;
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally { Cursor = Cursors.Default; }
        }

        private void AddButton(Control parent, string text, Action action)
        {
            var button = new SimpleButton { Text = text, AutoWidthInLayoutControl = true, Width = 130 };
            button.Click += (s, e) => Run(action);
            parent.Controls.Add(button);
        }

        private static void Field(Control parent, string caption, Control editor)
        {
            parent.Controls.Add(new LabelControl { Text = caption, Margin = new Padding(8, 6, 3, 0) });
            parent.Controls.Add(editor);
        }

        private static void InitGrid(GridControl grid)
        {
            var view = new GridView();
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
        }

        private static void Show(GridControl grid, DataTable table)
        {
            grid.DataSource = null;
            ((GridView)grid.MainView).Columns.Clear();
            grid.DataSource = table;
            ((GridView)grid.MainView).BestFitColumns();
        }
    }
}
