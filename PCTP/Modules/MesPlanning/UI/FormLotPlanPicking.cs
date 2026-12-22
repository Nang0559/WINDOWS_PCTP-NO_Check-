using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Infrastructure.Security;
using PCTP.Modules.KhoLinhKien;
using PCTP.Shared.Labels;
using PCTP.Shared.MesControls;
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
        private readonly FvnSiteLookupEdit _site = new FvnSiteLookupEdit { Width = 100, SyncActiveSite = false };
        private readonly FvnPartLookupEdit _part = new FvnPartLookupEdit { Width = 260 };
        private readonly CheckEdit _includeNoStockParts = new CheckEdit { Text = "Hiện cả mã PART hết tồn", Width = 175 };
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
            _source.Properties.Items.AddRange(new[] { "FIFO", "YÊU CẦU XUẤT", "ORDER", "CORQ" });
            _source.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _qty.Value = qty; _source.Text = SourceLabel(demandSource); _ref.Text = demandRef;
            _site.SiteChanged += (s, e) => LoadParts(null);
            _includeNoStockParts.CheckedChanged += (s, e) => LoadParts(_part.Code);
            Load += (s, e) =>
            {
                _site.LoadForFunction(Function, false, site);
                if (_site.SiteCount == 0) _status.Text = "Không có Site trong phạm vi MES.COMPONENT_ISSUE.";
                else LoadParts(partNo);
            };

            var top = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 68, Padding = new Padding(6) };
            Field(top, "Site", _site); Field(top, "Mã linh kiện", _part); top.Controls.Add(_includeNoStockParts); Field(top, "SL cần", _qty);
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

        private string SelectedSite() { return (_site.SiteCode ?? string.Empty).Trim().ToUpperInvariant(); }

        private void LoadParts(string preferred)
        {
            if (SelectedSite().Length == 0) { _part.LoadFrom(null); return; }
            int count;
            DataTable choices = null;
            try
            {
                choices = new DataTable();
                using (var cn = new SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand(@"
SELECT ip.PartNo, ip.Description, ip.UnitMeas, ip.PartStatus,
       ISNULL(st.AvailableQty, 0) AS AvailableQty, ISNULL(st.AvailableLots, N'') AS AvailableLots
FROM IFS.FVN_InventoryPart ip
OUTER APPLY (
    SELECT SUM(CASE WHEN b.OnHandQty>b.ReservedQty THEN b.OnHandQty-b.ReservedQty ELSE 0 END) AS AvailableQty,
           STUFF((SELECT TOP (3) N', ' + x.LotNo
                    FROM MES.FVN_InventoryBalance bx
                    JOIN MES.FVN_MaterialLot x ON x.MaterialLotId=bx.MaterialLotId
                    JOIN MES.vw_FVN_LocationArea ax ON ax.SiteCode=bx.SiteCode AND ax.LocationNo=bx.LocationNo AND ax.AreaCode='PART' AND ax.AreaCount=1
                   WHERE bx.SiteCode=ip.SiteCode AND bx.PartNo=ip.PartNo AND bx.OnHandQty>bx.ReservedQty
                   ORDER BY x.LotNo FOR XML PATH(N''),TYPE).value('.', 'nvarchar(500)'), 1, 2, N'') AS AvailableLots
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea a ON a.SiteCode=b.SiteCode AND a.LocationNo=b.LocationNo AND a.AreaCode='PART' AND a.AreaCount=1
    WHERE b.SiteCode=ip.SiteCode AND b.PartNo=ip.PartNo
) st
WHERE ip.SiteCode=@Site
  AND (
        EXISTS (SELECT 1 FROM MES.FVN_ComponentLot cl
                WHERE cl.SiteCode=ip.SiteCode AND cl.PartNo=ip.PartNo AND cl.Status<>'CANCELLED')
        OR EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine pol
                   WHERE pol.SiteCode=ip.SiteCode AND pol.PartNo=ip.PartNo)
        OR EXISTS (SELECT 1 FROM MES.FVN_InventoryBalance bp
                   JOIN MES.vw_FVN_LocationArea ap ON ap.SiteCode=bp.SiteCode AND ap.LocationNo=bp.LocationNo
                      AND ap.AreaCode='PART' AND ap.AreaCount=1
                   WHERE bp.SiteCode=ip.SiteCode AND bp.PartNo=ip.PartNo)
      )
  AND (@IncludeNoStock=1 OR EXISTS (
        SELECT 1 FROM MES.FVN_InventoryBalance ba
        JOIN MES.vw_FVN_LocationArea aa ON aa.SiteCode=ba.SiteCode AND aa.LocationNo=ba.LocationNo
           AND aa.AreaCode='PART' AND aa.AreaCount=1
        WHERE ba.SiteCode=ip.SiteCode AND ba.PartNo=ip.PartNo AND ba.OnHandQty>ba.ReservedQty
      ))
ORDER BY ip.PartNo;", cn))
                {
                    cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = SelectedSite();
                    cmd.Parameters.Add("@IncludeNoStock", SqlDbType.Bit).Value = _includeNoStockParts.Checked;
                    using (var da = new SqlDataAdapter(cmd)) da.Fill(choices);
                }
                count = _part.LoadFrom(choices);
            }
            catch (Exception ex)
            {
                // Fail closed: never fall back to the unrestricted IFS inventory-part catalog.
                count = _part.LoadFrom(null);
                _status.Text = "Không tải được danh mục linh kiện PART tại Site " + SelectedSite() + ": " + ex.Message;
            }
            if (choices != null && !string.IsNullOrWhiteSpace(preferred))
            {
                foreach (DataRow row in choices.Rows)
                {
                    if (string.Equals(Convert.ToString(row["PartNo"]), preferred, StringComparison.OrdinalIgnoreCase))
                    {
                        _part.Code = preferred;
                        break;
                    }
                }
            }
            if (count == 0 && _part.LastError.Length > 0) _status.Text = "Không tải được danh mục linh kiện: " + _part.LastError;
        }

        private void CreatePlan()
        {
            if (_planId > 0) throw new InvalidOperationException("Đang có kế hoạch mở: hoàn tất hoặc hủy trước.");
            if (SelectedSite().Length == 0 || !_part.IsKnownCode || string.IsNullOrWhiteSpace(_part.Code) || _qty.Value <= 0)
                throw new InvalidOperationException("Chọn Site hợp lệ, mã linh kiện thuộc Site và SL cần > 0.");
            ValidateDemandSource();
            string demandSourceCode = DemandSourceCode();
            AuthorizationGuard.DemandScope(Function, "SITE", SelectedSite(), SelectedSite());
            DataTable plan = LotAllocationService.CreatePlan(SelectedSite(), "COMPONENT", _part.Code, _qty.Value, demandSourceCode,
                string.IsNullOrWhiteSpace(_ref.Text) ? null : _ref.Text.Trim(), null, "LOTPLAN-" + Guid.NewGuid().ToString("N"));
            if (plan.Rows.Count == 0) throw new InvalidOperationException("Không lập được kế hoạch.");
            _planId = Convert.ToInt64(plan.Rows[0]["LotPlanId"]);
            _planSite = SelectedSite();
            Show(_lines, plan);
            decimal shortage = Convert.ToDecimal(plan.Rows[0]["ShortageQty"]);
            _status.Text = "Kế hoạch #" + _planId + (shortage > 0
                ? " — THIẾU " + shortage.ToString("#,##0.###") + ", không hoàn tất được. Hủy và giảm SL nếu cần xuất phần có."
                : " — lấy LOT theo thứ tự LineSeq.");
            _scan.Focus();
        }

        private void ValidateDemandSource()
        {
            string source = DemandSourceCode();
            if (source != "MANUAL" && string.IsNullOrWhiteSpace(_ref.Text))
                throw new InvalidOperationException("Nguồn " + _source.Text + " cần có số yêu cầu / đơn hàng / CORQ trong ô Số chứng từ.");
        }

        private string DemandSourceCode()
        {
            switch ((_source.Text ?? string.Empty).Trim().ToUpperInvariant())
            {
                case "FIFO": return "MANUAL";
                case "YÊU CẦU XUẤT": return "PRODUCTION_REQUEST";
                case "ORDER": return "ORDER";
                case "CORQ": return "COMPONENT_SALE";
                default: throw new InvalidOperationException("Chọn nguồn chuẩn bị hàng: FIFO, YÊU CẦU XUẤT, ORDER hoặc CORQ.");
            }
        }

        private static string SourceLabel(string source)
        {
            switch ((source ?? string.Empty).Trim().ToUpperInvariant())
            {
                case "MANUAL": return "FIFO";
                case "PRODUCTION_REQUEST": return "YÊU CẦU XUẤT";
                case "ORDER": return "ORDER";
                case "COMPONENT_SALE": return "CORQ";
                default: return "FIFO";
            }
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
            if (SelectedSite() != _planSite) throw new InvalidOperationException("Site hiện tại không khớp Site của kế hoạch đang mở.");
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
            if (SelectedSite().Length == 0) throw new InvalidOperationException("Nhập Site trước.");
            AuthorizationGuard.DemandActionAndScope(Function, "CONFIRM", "SITE", SelectedSite(), SelectedSite());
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
                da.SelectCommand.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = SelectedSite();
                da.SelectCommand.Parameters.Add("@Input", SqlDbType.NVarChar, 120).Value = input;
                da.Fill(found);
            }
            if (found.Rows.Count == 0)
                throw new InvalidOperationException("Không thấy kế hoạch linh kiện đã ra tem kết quả khớp \"" + input + "\" tại Site " + SelectedSite() + ".");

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
            AuthorizationGuard.DemandScope(Function, "SITE", SelectedSite(), SelectedSite());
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
                da.SelectCommand.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = SelectedSite();
                da.SelectCommand.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = _part.Code;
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
