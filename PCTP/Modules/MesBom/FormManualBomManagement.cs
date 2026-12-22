using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using Newtonsoft.Json;
using PCTP.Infrastructure.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesBom
{
    /// <summary>
    /// PCTP-owned manual Part and BOM authoring. This screen never reads/writes IFS master or BOM tables.
    /// Demand posting, inventory, labels and production execution are intentionally outside this phase.
    /// </summary>
    public sealed class FormManualBomManagement : XtraForm
    {
        private const string FunctionCode = "MES.MANUAL_BOM";
        private readonly string _connectionString;
        private readonly ComboBoxEdit _site = new ComboBoxEdit();
        private readonly TextEdit _partNo = new TextEdit();
        private readonly TextEdit _description = new TextEdit();
        private readonly TextEdit _uom = new TextEdit();
        private readonly ComboBoxEdit _partKind = new ComboBoxEdit();
        private readonly ComboBoxEdit _supply = new ComboBoxEdit();
        private readonly ComboBoxEdit _tracking = new ComboBoxEdit();
        private readonly GridControl _partsGrid = new GridControl();
        private readonly GridView _partsView = FvnGridLocalizer.Attach(new GridView());
        private readonly TextEdit _parent = new TextEdit();
        private readonly TextEdit _previewParent = new TextEdit();
        private readonly TextEdit _revision = new TextEdit();
        private readonly TextEdit _alternate = new TextEdit();
        private readonly DateEdit _effectiveFrom = new DateEdit();
        private readonly CheckEdit _hasEffectiveTo = new CheckEdit();
        private readonly DateEdit _effectiveTo = new DateEdit();
        private readonly GridControl _revisionGrid = new GridControl();
        private readonly GridView _revisionView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _linesGrid = new GridControl();
        private readonly GridView _linesView = FvnGridLocalizer.Attach(new GridView());
        private readonly SpinEdit _plannedQty = new SpinEdit();
        private readonly DateEdit _asOf = new DateEdit();
        private readonly TextEdit _previewAlternate = new TextEdit();
        private readonly MemoEdit _preview = new MemoEdit();
        private readonly GridControl _demandGrid = new GridControl();
        private readonly GridView _demandView = FvnGridLocalizer.Attach(new GridView());
        private long? _selectedRevisionId;
        private bool _loading;

        public FormManualBomManagement()
        {
            AuthorizationGuard.Demand(FunctionCode, "VIEW");
            _connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            Text = "Manual Part & BOM - MES";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1180, 760);
            BuildUi();
            Load += (s, e) => LoadSites();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(8), ColumnCount = 1, RowCount = 2 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            Controls.Add(root);

            var top = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Padding = new Padding(4) };
            top.Controls.Add(new LabelControl { Text = "Site:", AutoSize = true, Padding = new Padding(0, 8, 0, 0) });
            _site.Width = 130;
            _site.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _site.SelectedIndexChanged += (s, e) => { if (!_loading) { DemandSite("VIEW"); ReloadAll(); } };
            top.Controls.Add(_site);
            top.Controls.Add(new LabelControl { Text = "Nguồn MANUAL · Không ghi ngược IFS · Có demand kế hoạch; chưa liên thông tồn kho / LOT", AutoSize = true, Padding = new Padding(12, 8, 0, 0) });
            var reload = new SimpleButton { Text = "TẢI LẠI", Width = 90 };
            reload.Click += (s, e) => ReloadAll();
            top.Controls.Add(reload);
            root.Controls.Add(top, 0, 0);

            var tabs = new XtraTabControl { Dock = DockStyle.Fill };
            var partTab = new XtraTabPage { Text = "1. Danh mục Part nội bộ" };
            partTab.Controls.Add(BuildPartPage());
            var bomTab = new XtraTabPage { Text = "2. Khai báo BOM" };
            bomTab.Controls.Add(BuildBomPage());
            var previewTab = new XtraTabPage { Text = "3. Xem trước nhu cầu" };
            previewTab.Controls.Add(BuildPreviewPage());
            tabs.TabPages.Add(partTab);
            tabs.TabPages.Add(bomTab);
            tabs.TabPages.Add(previewTab);
            var demandTab = new XtraTabPage { Text = "4. Nhu cầu kế hoạch MANUAL" };
            demandTab.Controls.Add(BuildDemandPage());
            tabs.TabPages.Add(demandTab);
            root.Controls.Add(tabs, 0, 1);
        }

        private Control BuildPartPage()
        {
            var split = new SplitContainer { Dock = DockStyle.Fill, SplitterDistance = 390, FixedPanel = FixedPanel.Panel1 };
            var editor = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 2, RowCount = 8 };
            editor.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 125));
            editor.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            AddEditorRow(editor, 0, "Part No", _partNo);
            AddEditorRow(editor, 1, "Mô tả", _description);
            AddEditorRow(editor, 2, "Đơn vị", _uom);
            FillChoices(_partKind, "FG", "SFG", "RAW", "OTHER");
            FillChoices(_supply, "MAKE", "BUY");
            FillChoices(_tracking, "TRACKED", "NO_TRACK", "VIRTUAL");
            AddEditorRow(editor, 3, "Loại Part", _partKind);
            AddEditorRow(editor, 4, "Cung ứng", _supply);
            AddEditorRow(editor, 5, "Tracking", _tracking);
            var save = new SimpleButton { Text = "LƯU PART", Height = 34 };
            save.Click += (s, e) => SavePart();
            editor.Controls.Add(save, 1, 6);
            var note = new LabelControl { Text = "Mã Part này thuộc PCTP, độc lập IFS. Site + PartNo là khóa.", AutoSizeMode = LabelAutoSizeMode.Vertical, Dock = DockStyle.Fill };
            editor.Controls.Add(note, 0, 7);
            editor.SetColumnSpan(note, 2);
            split.Panel1.Controls.Add(editor);
            ConfigureGrid(_partsGrid, _partsView);
            _partsView.DoubleClick += (s, e) =>
            {
                var row = _partsView.GetFocusedDataRow();
                if (row == null) return;
                _partNo.Text = Convert.ToString(row["PartNo"]);
                _description.Text = Convert.ToString(row["Description"]);
                _uom.Text = Convert.ToString(row["UnitMeas"]);
                _partKind.EditValue = Convert.ToString(row["PartKind"]);
                _supply.EditValue = Convert.ToString(row["SupplyMode"]);
                _tracking.EditValue = Convert.ToString(row["TrackingMode"]);
            };
            split.Panel2.Controls.Add(_partsGrid);
            return split;
        }

        private Control BuildBomPage()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 88));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 45));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 55));
            var header = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = true };
            AddLabeled(header, "Part cha", _parent, 150);
            AddLabeled(header, "Revision", _revision, 95);
            AddLabeled(header, "Alternative", _alternate, 80);
            _alternate.Text = "*";
            _effectiveFrom.Properties.DisplayFormat.FormatString = "dd/MM/yyyy";
            _effectiveFrom.EditValue = DateTime.Today;
            AddLabeled(header, "Hiệu lực từ", _effectiveFrom, 120);
            _hasEffectiveTo.Text = "Có ngày kết thúc";
            _hasEffectiveTo.CheckedChanged += (s, e) => _effectiveTo.Enabled = _hasEffectiveTo.Checked;
            header.Controls.Add(_hasEffectiveTo);
            _effectiveTo.Enabled = false;
            AddLabeled(header, "Đến", _effectiveTo, 120);
            var fresh = new SimpleButton { Text = "BOM MỚI", Width = 90 };
            fresh.Click += (s, e) => NewDraft();
            header.Controls.Add(fresh);
            var save = new SimpleButton { Text = "LƯU DRAFT", Width = 105 };
            save.Click += (s, e) => SaveDraft();
            var approve = new SimpleButton { Text = "DUYỆT BOM", Width = 105 };
            approve.Click += (s, e) => ApproveBom();
            header.Controls.Add(save);
            header.Controls.Add(approve);
            root.Controls.Add(header, 0, 0);

            ConfigureGrid(_revisionGrid, _revisionView);
            _revisionView.DoubleClick += (s, e) => LoadSelectedRevision();
            root.Controls.Add(_revisionGrid, 0, 1);
            ConfigureGrid(_linesGrid, _linesView);
            _linesView.OptionsBehavior.Editable = true;
            _linesView.OptionsView.NewItemRowPosition = NewItemRowPosition.Bottom;
            _linesView.Columns.AddVisible("LineNo", "Dòng").Width = 55;
            _linesView.Columns.AddVisible("ComponentPartNo", "Part linh kiện").Width = 180;
            _linesView.Columns.AddVisible("QtyPer", "Định lượng").Width = 100;
            _linesView.Columns.AddVisible("UomCode", "ĐVT").Width = 80;
            _linesView.Columns.AddVisible("OperationNo", "Công đoạn").Width = 100;
            _linesView.Columns.AddVisible("ScrapFactor", "Hao hụt").Width = 90;
            _linesGrid.DataSource = CreateLineTable();
            root.Controls.Add(_linesGrid, 0, 2);
            return root;
        }

        private Control BuildDemandPage()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 44));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill };
            var reload = new SimpleButton { Text = "TẢI NHU CẦU MANUAL", Width = 180 };
            reload.Click += (s, e) => LoadManualDemand();
            bar.Controls.Add(reload);
            root.Controls.Add(bar, 0, 0);
            ConfigureGrid(_demandGrid, _demandView);
            root.Controls.Add(_demandGrid, 0, 1);
            return root;
        }

        private void LoadManualDemand()
        {
            try
            {
                DemandSite("VIEW");
                using (var cn = new SqlConnection(_connectionString))
                using (var da = new SqlDataAdapter(@"SELECT h.PlanNo,l.[LineNo],cd.Status AS DemandStatus,d.ProductPartNo,d.PlannedQty,d.PlanDate,
                    d.AlternateNo,d.RootManualBomRevisionId,x.BomLevel,x.ParentPartNo,x.VirtualParentPartNo,x.ComponentPartNo,x.Disposition,
                    p.Description,x.SupplyMode,x.TrackingMode,x.RequiredQty,x.UomCode,x.OperationNo,x.ManualBomRevisionId
                    FROM MES.FVN_ManualComponentDemandHeader d
                    JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId=d.ProductionPlanLineId
                    JOIN MES.FVN_ProductionPlan h ON h.ProductionPlanId=l.ProductionPlanId
                    JOIN MES.FVN_ComponentDemandHeader cd ON cd.ComponentDemandId=d.ComponentDemandId
                    JOIN MES.FVN_ManualComponentDemandLine x ON x.ManualComponentDemandId=d.ManualComponentDemandId
                    JOIN MES.FVN_ManualPart p ON p.SiteCode=d.SiteCode AND p.PartNo=x.ComponentPartNo
                    WHERE d.SiteCode=@Site ORDER BY h.PlanNo,l.[LineNo],x.NodeNo", cn))
                {
                    da.SelectCommand.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = SiteCode;
                    var t = new DataTable(); da.Fill(t); _demandGrid.DataSource = t; FvnGridLocalizer.Apply(_demandView);
                }
                SetStatus("Đã tải demand MANUAL từ kế hoạch đã FIRM. Demand này chưa có tồn kho khả dụng và chưa được phép xuất WIP.", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private Control BuildPreviewPage()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, Padding = new Padding(8) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false };
            AddLabeled(bar, "Part gốc", _previewParent, 160);
            _plannedQty.Properties.IsFloatValue = true;
            _plannedQty.Properties.MinValue = 0.000001M;
            _plannedQty.Properties.MaxValue = 1000000000M;
            _plannedQty.EditValue = 100M;
            AddLabeled(bar, "SL kế hoạch", _plannedQty, 100);
            _asOf.EditValue = DateTime.Today;
            AddLabeled(bar, "Ngày", _asOf, 110);
            _previewAlternate.Text = "*";
            AddLabeled(bar, "Alternative", _previewAlternate, 85);
            var run = new SimpleButton { Text = "TÍNH BOM PREVIEW", Width = 155 };
            run.Click += (s, e) => ExplodePreview();
            bar.Controls.Add(run);
            root.Controls.Add(bar, 0, 0);
            _preview.Dock = DockStyle.Fill;
            _preview.Properties.ReadOnly = true;
            root.Controls.Add(_preview, 0, 1);
            return root;
        }

        private static void AddEditorRow(TableLayoutPanel panel, int row, string caption, Control editor)
        {
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            panel.Controls.Add(new LabelControl { Text = caption, Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None }, 0, row);
            editor.Dock = DockStyle.Fill;
            panel.Controls.Add(editor, 1, row);
        }

        private static void AddLabeled(FlowLayoutPanel panel, string caption, Control editor, int width)
        {
            panel.Controls.Add(new LabelControl { Text = caption, AutoSize = true, Padding = new Padding(0, 8, 0, 0) });
            editor.Width = width;
            panel.Controls.Add(editor);
        }

        private static void FillChoices(ComboBoxEdit edit, params string[] values)
        {
            edit.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            edit.Properties.Items.AddRange(values);
            edit.SelectedIndex = 0;
        }

        private static DataTable CreateLineTable()
        {
            var t = new DataTable();
            t.Columns.Add("LineNo", typeof(int));
            t.Columns.Add("ComponentPartNo", typeof(string));
            t.Columns.Add("QtyPer", typeof(decimal));
            t.Columns.Add("UomCode", typeof(string));
            t.Columns.Add("OperationNo", typeof(string));
            t.Columns.Add("ScrapFactor", typeof(decimal));
            return t;
        }

        private static void ConfigureGrid(GridControl grid, GridView view)
        {
            grid.Dock = DockStyle.Fill;
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ShowAutoFilterRow = true;
            view.OptionsBehavior.Editable = false;
            view.OptionsSelection.MultiSelect = false;
            view.OptionsView.ColumnAutoWidth = false;
        }

        private void LoadSites()
        {
            try
            {
                _loading = true;
                _site.Properties.Items.Clear();
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("SELECT SiteCode FROM dbo.FVN_PCTPSite WHERE IsActive=1 ORDER BY SiteCode", cn))
                {
                    cn.Open();
                    using (var rd = cmd.ExecuteReader())
                        while (rd.Read())
                        {
                            string site = rd.GetString(0);
                            try { AuthorizationGuard.DemandScope(FunctionCode, "SITE", site, site); _site.Properties.Items.Add(site); }
                            catch (UnauthorizedAccessException) { }
                        }
                }
                if (_site.Properties.Items.Count > 0) _site.SelectedIndex = 0;
                else SetStatus("Không có Site trong phạm vi quyền MES.MANUAL_BOM.", true);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
            finally { _loading = false; }
            ReloadAll();
        }

        private string SiteCode { get { return Convert.ToString(_site.EditValue ?? _site.Text).Trim(); } }

        private void DemandSite(string action)
        {
            if (string.IsNullOrWhiteSpace(SiteCode)) throw new InvalidOperationException("Vui lòng chọn Site.");
            AuthorizationGuard.DemandActionAndScope(FunctionCode, action, "SITE", SiteCode, SiteCode);
        }

        private void ReloadAll()
        {
            if (string.IsNullOrWhiteSpace(SiteCode)) return;
            try
            {
                DemandSite("VIEW");
                using (var cn = new SqlConnection(_connectionString))
                {
                    cn.Open();
                    using (var da = new SqlDataAdapter("SELECT SiteCode,PartNo,Description,UnitMeas,PartKind,SupplyMode,TrackingMode,IsActive FROM MES.FVN_ManualPart WHERE SiteCode=@Site ORDER BY PartNo", cn))
                    {
                        da.SelectCommand.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = SiteCode;
                        var t = new DataTable(); da.Fill(t); _partsGrid.DataSource = t; FvnGridLocalizer.Apply(_partsView);
                    }
                    using (var da = new SqlDataAdapter(@"SELECT ManualBomRevisionId,ParentPartNo,RevisionCode,AlternateNo,BomStatus,EffectiveFrom,EffectiveTo,ApprovedBy FROM MES.FVN_ManualBomRevision WHERE SiteCode=@Site ORDER BY ParentPartNo,EffectiveFrom DESC,RevisionCode", cn))
                    {
                        da.SelectCommand.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = SiteCode;
                        var t = new DataTable(); da.Fill(t); _revisionGrid.DataSource = t; FvnGridLocalizer.Apply(_revisionView);
                    }
                }
                SetStatus("Đã tải Manual Part và BOM tại Site " + SiteCode + ".", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private void SavePart()
        {
            try
            {
                bool exists = false;
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("SELECT COUNT(1) FROM MES.FVN_ManualPart WHERE SiteCode=@S AND PartNo=@P", cn))
                {
                    cmd.Parameters.Add("@S", SqlDbType.NVarChar, 30).Value = SiteCode;
                    cmd.Parameters.Add("@P", SqlDbType.NVarChar, 100).Value = _partNo.Text.Trim();
                    cn.Open(); exists = Convert.ToInt32(cmd.ExecuteScalar()) > 0;
                }
                DemandSite(exists ? "EDIT" : "CREATE");
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_ManualPart_Save", cn) { CommandType = CommandType.StoredProcedure })
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = SiteCode;
                    cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = _partNo.Text.Trim();
                    cmd.Parameters.Add("@Description", SqlDbType.NVarChar, 500).Value = _description.Text.Trim();
                    cmd.Parameters.Add("@UnitMeas", SqlDbType.NVarChar, 40).Value = _uom.Text.Trim();
                    cmd.Parameters.Add("@PartKind", SqlDbType.VarChar, 16).Value = Convert.ToString(_partKind.EditValue);
                    cmd.Parameters.Add("@SupplyMode", SqlDbType.VarChar, 8).Value = Convert.ToString(_supply.EditValue);
                    cmd.Parameters.Add("@TrackingMode", SqlDbType.VarChar, 12).Value = Convert.ToString(_tracking.EditValue);
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = AuthorizationGuard.ActorCode;
                    cn.Open(); cmd.ExecuteNonQuery();
                }
                ReloadAll();
                SetStatus("Đã lưu Part nội bộ " + _partNo.Text.Trim() + ".", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private void NewDraft()
        {
            _selectedRevisionId = null;
            _parent.Text = string.Empty;
            _previewParent.Text = string.Empty;
            _revision.Text = string.Empty;
            _alternate.Text = "*";
            _effectiveFrom.EditValue = DateTime.Today;
            _hasEffectiveTo.Checked = false;
            _effectiveTo.EditValue = null;
            _linesGrid.DataSource = CreateLineTable();
            _linesView.OptionsBehavior.Editable = true;
            SetStatus("Đã tạo biểu mẫu BOM DRAFT mới; chưa ghi dữ liệu.", false);
        }

        private void SaveDraft()
        {
            try
            {
                DemandSite(_selectedRevisionId.HasValue ? "EDIT" : "CREATE");
                _linesView.CloseEditor(); _linesView.UpdateCurrentRow();
                var rows = ((DataTable)_linesGrid.DataSource).AsEnumerable()
                    .Where(r => !r.IsNull("ComponentPartNo") && !string.IsNullOrWhiteSpace(Convert.ToString(r["ComponentPartNo"])))
                    .Select(r => new
                    {
                        lineNo = r.IsNull("LineNo") ? 0 : Convert.ToInt32(r["LineNo"]),
                        componentPartNo = Convert.ToString(r["ComponentPartNo"]).Trim(),
                        qtyPer = r.IsNull("QtyPer") ? 0M : Convert.ToDecimal(r["QtyPer"]),
                        uomCode = Convert.ToString(r["UomCode"]).Trim(),
                        operationNo = r.IsNull("OperationNo") ? null : Convert.ToString(r["OperationNo"]),
                        scrapFactor = r.IsNull("ScrapFactor") ? 0M : Convert.ToDecimal(r["ScrapFactor"])
                    }).ToList();
                if (rows.Count == 0) throw new InvalidOperationException("BOM phải có ít nhất một dòng.");
                long? id = _selectedRevisionId;
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_ManualBom_SaveDraft", cn) { CommandType = CommandType.StoredProcedure })
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = SiteCode;
                    cmd.Parameters.Add("@ParentPartNo", SqlDbType.NVarChar, 100).Value = _parent.Text.Trim();
                    cmd.Parameters.Add("@RevisionCode", SqlDbType.NVarChar, 40).Value = _revision.Text.Trim();
                    cmd.Parameters.Add("@AlternateNo", SqlDbType.NVarChar, 40).Value = string.IsNullOrWhiteSpace(_alternate.Text) ? "*" : _alternate.Text.Trim();
                    cmd.Parameters.Add("@EffectiveFrom", SqlDbType.Date).Value = Convert.ToDateTime(_effectiveFrom.EditValue).Date;
                    cmd.Parameters.Add("@EffectiveTo", SqlDbType.Date).Value = _hasEffectiveTo.Checked ? (object)Convert.ToDateTime(_effectiveTo.EditValue).Date : DBNull.Value;
                    cmd.Parameters.Add("@LinesJson", SqlDbType.NVarChar, -1).Value = JsonConvert.SerializeObject(rows);
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = AuthorizationGuard.ActorCode;
                    var output = cmd.Parameters.Add("@ManualBomRevisionId", SqlDbType.BigInt); output.Direction = ParameterDirection.InputOutput; output.Value = id.HasValue ? (object)id.Value : DBNull.Value;
                    cn.Open(); cmd.ExecuteNonQuery(); _selectedRevisionId = Convert.ToInt64(output.Value);
                }
                ReloadAll();
                SetStatus("Đã lưu BOM DRAFT #" + _selectedRevisionId + ".", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private void LoadSelectedRevision()
        {
            var row = _revisionView.GetFocusedDataRow();
            if (row == null) return;
            try
            {
                _selectedRevisionId = Convert.ToInt64(row["ManualBomRevisionId"]);
                _linesView.OptionsBehavior.Editable = string.Equals(Convert.ToString(row["BomStatus"]), "DRAFT", StringComparison.OrdinalIgnoreCase);
                _parent.Text = Convert.ToString(row["ParentPartNo"]);
                _previewParent.Text = _parent.Text;
                _revision.Text = Convert.ToString(row["RevisionCode"]);
                _alternate.Text = Convert.ToString(row["AlternateNo"]);
                _effectiveFrom.EditValue = Convert.ToDateTime(row["EffectiveFrom"]);
                _hasEffectiveTo.Checked = !row.IsNull("EffectiveTo");
                _effectiveTo.Enabled = _hasEffectiveTo.Checked;
                if (_hasEffectiveTo.Checked) _effectiveTo.EditValue = Convert.ToDateTime(row["EffectiveTo"]);
                using (var cn = new SqlConnection(_connectionString))
                using (var da = new SqlDataAdapter(@"SELECT LineNo,ComponentPartNo,QtyPer,UomCode,OperationNo,ScrapFactor FROM MES.FVN_ManualBomComponent WHERE ManualBomRevisionId=@Id ORDER BY LineNo", cn))
                {
                    da.SelectCommand.Parameters.Add("@Id", SqlDbType.BigInt).Value = _selectedRevisionId.Value;
                    var t = new DataTable(); da.Fill(t); _linesGrid.DataSource = t; FvnGridLocalizer.Apply(_linesView);
                }
                SetStatus("Đã nạp BOM #" + _selectedRevisionId + " (" + Convert.ToString(row["BomStatus"]) + ").", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private void ApproveBom()
        {
            try
            {
                DemandSite("APPROVE");
                if (!_selectedRevisionId.HasValue)
                {
                    var row = _revisionView.GetFocusedDataRow();
                    if (row != null) _selectedRevisionId = Convert.ToInt64(row["ManualBomRevisionId"]);
                }
                if (!_selectedRevisionId.HasValue) throw new InvalidOperationException("Chọn BOM DRAFT trước khi duyệt.");
                if (MessageBox.Show("Duyệt BOM này? Sau khi duyệt, không thể sửa nội dung revision.", "Xác nhận duyệt BOM",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_ManualBom_Approve", cn) { CommandType = CommandType.StoredProcedure })
                {
                    cmd.Parameters.Add("@ManualBomRevisionId", SqlDbType.BigInt).Value = _selectedRevisionId.Value;
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = AuthorizationGuard.ActorCode;
                    cn.Open(); cmd.ExecuteNonQuery();
                }
                ReloadAll();
                SetStatus("Đã duyệt BOM #" + _selectedRevisionId + ".", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private void ExplodePreview()
        {
            try
            {
                DemandSite("VIEW");
                using (var cn = new SqlConnection(_connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_ManualBom_ExplodePreview", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 60 })
                using (var da = new SqlDataAdapter(cmd))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = SiteCode;
                    cmd.Parameters.Add("@ParentPartNo", SqlDbType.NVarChar, 100).Value = _previewParent.Text.Trim();
                    cmd.Parameters.Add("@AsOf", SqlDbType.Date).Value = Convert.ToDateTime(_asOf.EditValue).Date;
                    var qty = cmd.Parameters.Add("@PlannedQty", SqlDbType.Decimal); qty.Precision = 19; qty.Scale = 6; qty.Value = Convert.ToDecimal(_plannedQty.EditValue);
                    cmd.Parameters.Add("@MaxDepth", SqlDbType.Int).Value = 10;
                    cmd.Parameters.Add("@AlternateNo", SqlDbType.NVarChar, 40).Value = string.IsNullOrWhiteSpace(_previewAlternate.Text) ? "*" : _previewAlternate.Text.Trim();
                    var t = new DataTable(); da.Fill(t);
                    _preview.Text = DataTableToText(t);
                }
                SetStatus("Đã tính BOM preview. Kết quả chỉ để kiểm tra; demand thực tế được tạo khi chốt FIRM kế hoạch MANUAL.", false);
            }
            catch (Exception ex) { SetStatus(ex.Message, true); }
        }

        private static string DataTableToText(DataTable table)
        {
            var lines = new System.Text.StringBuilder();
            foreach (DataColumn c in table.Columns) lines.Append(c.ColumnName).Append("\t");
            lines.AppendLine();
            foreach (DataRow r in table.Rows)
            {
                foreach (DataColumn c in table.Columns) lines.Append(Convert.ToString(r[c], CultureInfo.InvariantCulture)).Append("\t");
                lines.AppendLine();
            }
            return lines.ToString();
        }

        private void SetStatus(string message, bool error)
        {
            Text = "Manual Part & BOM - MES | " + (error ? "LỖI: " : string.Empty) + message;
        }
    }
}
