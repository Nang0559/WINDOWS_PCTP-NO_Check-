using System;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.Utils;
using DevExpress.Utils.Layout;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Quản lý master quy cách đóng gói chuẩn v3 (MES.FVN_PackagingSpec, migration 384/385; UNIFIED_LABEL_STANDARD.md §2.3):
    /// SpecCode/SpecVersion, LabelCategory (COMPONENT/WIP/FG), Uom, UnitsPerCarton, CartonsPerPallet,
    /// chính sách partial &amp; trộn LOT (AllowPartialCarton, AllowMultiLotCarton, AllowMultiLotPallet) và ngày hiệu lực.
    /// </summary>
    public sealed class FormFvnPackagingSpec : XtraForm
    {
        private const string QtyFormat = "#,##0.###";

        private string _site;
        private readonly FvnSiteLookupEdit _siteLookup = new FvnSiteLookupEdit { SyncActiveSite = false };
        private readonly ComboBoxEdit _categoryFilter = new ComboBoxEdit();
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26, AutoSizeMode = LabelAutoSizeMode.None };
        private readonly SimpleButton _btnAdd = new SimpleButton { Text = "Thêm…", Width = 96, Height = 32 };
        private readonly SimpleButton _btnEdit = new SimpleButton { Text = "Sửa / Phiên bản…", Width = 140, Height = 32 };
        private readonly SimpleButton _btnDeactivate = new SimpleButton { Text = "Vô hiệu", Width = 96, Height = 32 };
        private readonly SimpleButton _btnResolve = new SimpleButton { Text = "Thử Resolve…", Width = 120, Height = 32 };
        private readonly bool _canEdit;

        public FormFvnPackagingSpec(string siteCode = null)
        {
            _site = string.IsNullOrWhiteSpace(siteCode) ? string.Empty : siteCode.Trim().ToUpperInvariant();
            _canEdit = CheckCanEdit();
            _view = FvnGridLocalizer.Attach(new GridView(_grid));

            Text = "Quy cách đóng gói chuẩn FVN v3 (MES.FVN_PackagingSpec)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1240, 680);
            MinimumSize = new Size(960, 520);
            KeyPreview = true;
            KeyDown += (s, e) => { if (e.KeyCode == Keys.F5) { e.Handled = true; Reload(); } };

            BuildUi();
            Load += (s, e) => Reload();
        }

        private static bool CheckCanEdit()
        {
            if (LabelReportService.CanEdit()) return true;
            var session = UserSession.Current;
            return session != null
                && (session.HasPermission("WAREHOUSE.COMPONENT_PO", "CREATE")
                    || session.HasPermission("WAREHOUSE.COMPONENT_PO", "EDIT"));
        }

        private static string CurrentActor()
        {
            try
            {
                string actor = AuthorizationGuard.ActorCode;
                return string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor;
            }
            catch { return Environment.UserName; }
        }

        private void BuildUi()
        {
            var bar = new FlowLayoutPanel
            {
                Dock = DockStyle.Top,
                Height = 48,
                Padding = new Padding(8, 8, 8, 4),
                WrapContents = false
            };

            _siteLookup.Width = 150;
            _siteLookup.LoadForFunction(LabelReportService.DesignerFunction, false, _site);
            if (!string.IsNullOrEmpty(_siteLookup.SiteCode)) _site = _siteLookup.SiteCode.ToUpperInvariant();
            _siteLookup.SiteChanged += (s, e) =>
            {
                if (string.IsNullOrEmpty(_siteLookup.SiteCode)) return;
                _site = _siteLookup.SiteCode.ToUpperInvariant();
                Reload();
            };

            _categoryFilter.Width = 130;
            _categoryFilter.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _categoryFilter.Properties.Items.AddRange(new object[] { "(Tất cả)", "COMPONENT / PART", "WIP", "FG" });
            _categoryFilter.SelectedIndex = 0;
            _categoryFilter.SelectedIndexChanged += (s, e) => Reload();

            var btnReload = new SimpleButton { Text = "Tải lại (F5)", Width = 100, Height = 32 };
            var btnHuTemplates = new SimpleButton { Text = "Mẫu tem HU v3…", Width = 125, Height = 32 };
            btnReload.Click += (s, e) => Reload();
            btnHuTemplates.Click += (s, e) => { using (var f = new FormFvnHuTemplateCatalog(_site)) f.ShowDialog(this); };
            _btnAdd.Click += (s, e) => Edit(null);
            _btnEdit.Click += (s, e) => EditFocused();
            _btnDeactivate.Click += (s, e) => DeactivateFocused();
            _btnResolve.Click += (s, e) => TestResolve();

            _btnAdd.Enabled = _canEdit;
            _btnEdit.Enabled = _canEdit;
            _btnDeactivate.Enabled = _canEdit;

            bar.Controls.Add(new LabelControl { Text = "Site:", Padding = new Padding(0, 8, 4, 0) });
            bar.Controls.Add(_siteLookup);
            bar.Controls.Add(new LabelControl { Text = "Loại:", Padding = new Padding(10, 8, 4, 0) });
            bar.Controls.Add(_categoryFilter);
            bar.Controls.Add(btnReload);
            bar.Controls.Add(_btnAdd);
            bar.Controls.Add(_btnEdit);
            bar.Controls.Add(_btnDeactivate);
            bar.Controls.Add(_btnResolve);
            bar.Controls.Add(btnHuTemplates);

            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.OptionsView.EnableAppearanceEvenRow = true;
            _view.OptionsSelection.EnableAppearanceFocusedCell = false;
            _view.DoubleClick += (s, e) => { if (_canEdit) EditFocused(); };

            _status.Padding = new Padding(8, 4, 8, 4);
            _status.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _status.Appearance.Options.UseTextOptions = true;

            Controls.Add(_grid);
            Controls.Add(bar);
            Controls.Add(_status);
        }

        private void Reload()
        {
            if (string.IsNullOrEmpty(_site))
            {
                SetStatus("Chưa xác định được Site (kiểm tra phạm vi tài khoản).", true);
                return;
            }
            try
            {
                string cat = _categoryFilter.SelectedIndex <= 0 ? null : _categoryFilter.SelectedIndex == 1 ? "COMPONENT" : Convert.ToString(_categoryFilter.EditValue, CultureInfo.InvariantCulture);
                var table = new DataTable();
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand(@"
SELECT PackagingSpecId, SiteCode, SpecCode, SpecVersion, PartNo, LabelCategory,
       SupplierCode, CustomerCode, Uom, UnitsPerCarton, CartonsPerPallet,
       MinCloseQty, MaxCloseQty, AllowPartialCarton, AllowMultiLotCarton, AllowMultiLotPallet,
       EffectiveFromUtc, EffectiveToUtc, IsActive, Notes, CreatedBy, UpdatedBy,
       COALESCE(UpdatedAtUtc, CreatedAtUtc) AS LastUpdateUtc
FROM MES.FVN_PackagingSpec
WHERE SiteCode = @SiteCode
  AND (@Category IS NULL OR LabelCategory = @Category)
ORDER BY LabelCategory, PartNo, SpecCode, SpecVersion DESC;", cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    cmd.Parameters.Add("@Category", SqlDbType.VarChar, 10).Value = (object)cat ?? DBNull.Value;
                    using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
                }

                var counts = new DataTable();
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand(@"SELECT LabelCategory,COUNT_BIG(*) AS SpecCount,SUM(CASE WHEN IsActive=1 AND EffectiveFromUtc<=SYSUTCDATETIME() AND (EffectiveToUtc IS NULL OR EffectiveToUtc>SYSUTCDATETIME()) THEN CONVERT(bigint,1) ELSE CONVERT(bigint,0) END) AS ActiveEffectiveCount FROM MES.FVN_PackagingSpec WHERE SiteCode=@SiteCode GROUP BY LabelCategory;", cn))
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    using (var da = new SqlDataAdapter(cmd)) da.Fill(counts);
                }
                bool first = _grid.DataSource == null;
                _grid.DataSource = table;
                if (first) ConfigureColumns();
                SetStatus(table.Rows.Count + " dòng đang lọc (Site " + _site + "). " + CategorySummary(counts) +
                    (_canEdit ? string.Empty : "  (chỉ xem: cần quyền EDIT ADMIN.DOCUMENT_DESIGNER hoặc CREATE/EDIT WAREHOUSE.COMPONENT_PO)"), false);
            }
            catch (Exception ex)
            {
                SetStatus("Không tải được MES.FVN_PackagingSpec: " + ex.GetBaseException().Message, true);
            }
        }

        private static string CategorySummary(DataTable counts)
        {
            var sb = new System.Text.StringBuilder("Quy cách theo loại: ");
            foreach (string category in new[] { "COMPONENT", "WIP", "FG" })
            {
                DataRow[] rows = counts.Select("LabelCategory='" + category + "'");
                sb.Append(category).Append('=');
                if (rows.Length == 0) sb.Append("0 (chưa có dữ liệu)");
                else sb.Append(rows[0]["SpecCount"]).Append(" tổng/").Append(rows[0]["ActiveEffectiveCount"]).Append(" active-hiệu lực");
                sb.Append("; ");
            }
            return sb.ToString();
        }

        private void ConfigureColumns()
        {
            _view.BeginUpdate();
            try
            {
                foreach (GridColumn c in _view.Columns) c.Visible = false;
                Col("SpecCode", "Mã quy cách", 170, 0);
                Col("SpecVersion", "Phiên bản", 80, 1);
                Col("LabelCategory", "Loại tem", 90, 2);
                Col("PartNo", "Mã hàng", 150, 3);
                Col("SupplierCode", "NCC", 100, 4);
                Col("CustomerCode", "Khách hàng", 100, 5);
                Col("Uom", "Đvt", 60, 6);
                Col("UnitsPerCarton", "SL/thùng", 95, 7, QtyFormat);
                Col("CartonsPerPallet", "Thùng/palet", 90, 8);
                Col("MinCloseQty", "MinClose", 85, 9, QtyFormat);
                Col("MaxCloseQty", "MaxClose", 85, 10, QtyFormat);
                Col("AllowPartialCarton", "Cho thùng lẻ", 85, 11);
                Col("AllowMultiLotCarton", "Trộn LOT thùng", 95, 12);
                Col("AllowMultiLotPallet", "Trộn LOT palet", 95, 13);
                Col("EffectiveFromUtc", "Hiệu lực từ (UTC)", 135, 14, "dd/MM/yyyy HH:mm");
                Col("EffectiveToUtc", "Hiệu lực đến (UTC)", 135, 15, "dd/MM/yyyy HH:mm");
                Col("IsActive", "Đang dùng", 80, 16);
                Col("Notes", "Ghi chú", 220, 17);
                Col("LastUpdateUtc", "Cập nhật (UTC)", 130, 18, "dd/MM/yyyy HH:mm");

                _view.FormatRules.Clear();
                var inactive = new FormatConditionRuleExpression { Expression = "[IsActive] = False" };
                inactive.Appearance.ForeColor = Color.FromArgb(130, 130, 130);
                inactive.Appearance.Options.UseForeColor = true;
                _view.FormatRules.Add(new GridFormatRule { Name = "inactive", ApplyToRow = true, Rule = inactive });
            }
            finally { _view.EndUpdate(); }
        }

        private void Col(string field, string caption, int width, int index, string format = null)
        {
            GridColumn c = _view.Columns[field];
            if (c == null) return;
            c.Caption = caption;
            c.Width = width;
            c.Visible = true;
            c.VisibleIndex = index;
            if (format != null)
            {
                c.DisplayFormat.FormatType = FormatType.Custom;
                c.DisplayFormat.FormatString = format;
            }
        }

        private void EditFocused()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            Edit(row);
        }

        private void Edit(DataRow row)
        {
            try
            {
                using (var dlg = new SpecEditDialog(_site, row))
                {
                    if (dlg.ShowDialog(this) != DialogResult.OK) return;
                    SaveSpec(dlg.Payload);
                }
                Reload();
                SetStatus("Đã lưu quy cách vào MES.FVN_PackagingSpec.", false);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                SetStatus("Lưu thất bại: " + ex.GetBaseException().Message, true);
            }
        }

        private void DeactivateFocused()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) { SetStatus("Chưa chọn dòng nào.", true); return; }
            if (!Convert.ToBoolean(row["IsActive"])) { SetStatus("Quy cách này đã vô hiệu.", true); return; }
            string code = Convert.ToString(row["SpecCode"]);
            string ver = Convert.ToString(row["SpecVersion"]);
            if (XtraMessageBox.Show(this, "Vô hiệu quy cách " + code + " v" + ver + "?", Text,
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                SaveSpec(new SpecData
                {
                    SiteCode = _site,
                    SpecCode = code,
                    SpecVersion = ver,
                    PartNo = Convert.ToString(row["PartNo"]),
                    LabelCategory = Convert.ToString(row["LabelCategory"]),
                    SupplierCode = Convert.ToString(row["SupplierCode"]),
                    CustomerCode = Convert.ToString(row["CustomerCode"]),
                    Uom = Convert.ToString(row["Uom"]),
                    UnitsPerCarton = Convert.ToDecimal(row["UnitsPerCarton"], CultureInfo.InvariantCulture),
                    CartonsPerPallet = row.IsNull("CartonsPerPallet") ? (int?)null : Convert.ToInt32(row["CartonsPerPallet"], CultureInfo.InvariantCulture),
                    MinCloseQty = row.IsNull("MinCloseQty") ? (decimal?)null : Convert.ToDecimal(row["MinCloseQty"], CultureInfo.InvariantCulture),
                    MaxCloseQty = row.IsNull("MaxCloseQty") ? (decimal?)null : Convert.ToDecimal(row["MaxCloseQty"], CultureInfo.InvariantCulture),
                    AllowPartialCarton = Convert.ToBoolean(row["AllowPartialCarton"]),
                    AllowMultiLotCarton = Convert.ToBoolean(row["AllowMultiLotCarton"]),
                    AllowMultiLotPallet = Convert.ToBoolean(row["AllowMultiLotPallet"]),
                    EffectiveFromUtc = Convert.ToDateTime(row["EffectiveFromUtc"], CultureInfo.InvariantCulture),
                    EffectiveToUtc = row.IsNull("EffectiveToUtc") ? (DateTime?)null : Convert.ToDateTime(row["EffectiveToUtc"], CultureInfo.InvariantCulture),
                    IsActive = false,
                    Notes = row.IsNull("Notes") ? null : Convert.ToString(row["Notes"])
                });
                Reload();
                SetStatus("Đã vô hiệu " + code + " v" + ver + ".", false);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static void SaveSpec(SpecData s)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("MES.usp_FVN_PackagingSpec_Upsert", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = s.SiteCode;
                cmd.Parameters.Add("@SpecCode", SqlDbType.NVarChar, 40).Value = s.SpecCode;
                cmd.Parameters.Add("@SpecVersion", SqlDbType.NVarChar, 40).Value = s.SpecVersion;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = s.PartNo;
                cmd.Parameters.Add("@LabelCategory", SqlDbType.VarChar, 10).Value = s.LabelCategory;
                cmd.Parameters.Add("@SupplierCode", SqlDbType.NVarChar, 60).Value = s.SupplierCode ?? string.Empty;
                cmd.Parameters.Add("@CustomerCode", SqlDbType.NVarChar, 60).Value = s.CustomerCode ?? string.Empty;
                cmd.Parameters.Add("@Uom", SqlDbType.NVarChar, 20).Value = s.Uom;
                AddDec(cmd, "@UnitsPerCarton", s.UnitsPerCarton);
                cmd.Parameters.Add("@CartonsPerPallet", SqlDbType.Int).Value = s.CartonsPerPallet.HasValue ? (object)s.CartonsPerPallet.Value : DBNull.Value;
                AddDec(cmd, "@MinCloseQty", s.MinCloseQty);
                AddDec(cmd, "@MaxCloseQty", s.MaxCloseQty);
                cmd.Parameters.Add("@AllowPartialCarton", SqlDbType.Bit).Value = s.AllowPartialCarton;
                cmd.Parameters.Add("@AllowMultiLotCarton", SqlDbType.Bit).Value = s.AllowMultiLotCarton;
                cmd.Parameters.Add("@AllowMultiLotPallet", SqlDbType.Bit).Value = s.AllowMultiLotPallet;
                cmd.Parameters.Add("@EffectiveFromUtc", SqlDbType.DateTime2).Value = s.EffectiveFromUtc;
                cmd.Parameters.Add("@EffectiveToUtc", SqlDbType.DateTime2).Value = s.EffectiveToUtc.HasValue ? (object)s.EffectiveToUtc.Value : DBNull.Value;
                cmd.Parameters.Add("@IsActive", SqlDbType.Bit).Value = s.IsActive;
                cmd.Parameters.Add("@Notes", SqlDbType.NVarChar, 400).Value = string.IsNullOrWhiteSpace(s.Notes) ? (object)DBNull.Value : s.Notes.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = CurrentActor();
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }

        private static void AddDec(SqlCommand cmd, string name, decimal? value)
        {
            SqlParameter p = cmd.Parameters.Add(name, SqlDbType.Decimal);
            p.Precision = 19;
            p.Scale = 6;
            p.Value = value.HasValue ? (object)value.Value : DBNull.Value;
        }

        private void TestResolve()
        {
            DataRow row = _view.GetFocusedDataRow();
            string defaultPart = row == null ? string.Empty : Convert.ToString(row["PartNo"]);
            string part = XtraInputBox.Show("Nhập PartNo cần kiểm tra quy cách đang hiệu lực:", "Thử Resolve PackagingSpec", defaultPart);
            if (string.IsNullOrWhiteSpace(part)) return;
            string cat = row == null ? "COMPONENT" : Convert.ToString(row["LabelCategory"]);
            string sup = row == null ? string.Empty : Convert.ToString(row["SupplierCode"]);
            string cus = row == null ? string.Empty : Convert.ToString(row["CustomerCode"]);
            try
            {
                var dt = new DataTable();
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand("MES.usp_FVN_PackagingSpec_Resolve", cn) { CommandType = CommandType.StoredProcedure })
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = part.Trim();
                    cmd.Parameters.Add("@LabelCategory", SqlDbType.VarChar, 10).Value = cat;
                    cmd.Parameters.Add("@SupplierCode", SqlDbType.NVarChar, 60).Value = sup;
                    cmd.Parameters.Add("@CustomerCode", SqlDbType.NVarChar, 60).Value = cus;
                    using (var da = new SqlDataAdapter(cmd)) da.Fill(dt);
                }
                if (dt.Rows.Count == 0)
                {
                    XtraMessageBox.Show(this, "Không tìm thấy quy cách hiệu lực cho " + _site + " / " + part + " / " + cat + ".", Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                DataRow r = dt.Rows[0];
                string msg =
                    "SpecCode: " + r["SpecCode"] + " (v" + r["SpecVersion"] + ")\r\n" +
                    "Loại: " + r["LabelCategory"] + " | Đvt: " + r["Uom"] + "\r\n" +
                    "UnitsPerCarton: " + r["UnitsPerCarton"] + " | CartonsPerPallet: " + r["CartonsPerPallet"] + "\r\n" +
                    "AllowPartialCarton: " + r["AllowPartialCarton"] + "\r\n" +
                    "AllowMultiLotCarton: " + r["AllowMultiLotCarton"] + " | AllowMultiLotPallet: " + r["AllowMultiLotPallet"];
                XtraMessageBox.Show(this, msg, "Kết quả Resolve", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void SetStatus(string text, bool isError)
        {
            _status.Text = text;
            _status.Appearance.ForeColor = isError ? Color.DarkRed : Color.FromArgb(40, 40, 40);
            _status.Appearance.Options.UseForeColor = true;
        }

        private sealed class SpecData
        {
            public string SiteCode, SpecCode, SpecVersion, PartNo, LabelCategory, SupplierCode, CustomerCode, Uom, Notes;
            public decimal UnitsPerCarton;
            public int? CartonsPerPallet;
            public decimal? MinCloseQty, MaxCloseQty;
            public bool AllowPartialCarton, AllowMultiLotCarton, AllowMultiLotPallet, IsActive;
            public DateTime EffectiveFromUtc;
            public DateTime? EffectiveToUtc;
        }

        private sealed class SpecEditDialog : XtraForm
        {
            private readonly string _site;
            private readonly TextEdit _code = new TextEdit();
            private readonly TextEdit _version = new TextEdit();
            private readonly ComboBoxEdit _category = new ComboBoxEdit();
            private readonly TextEdit _part = new TextEdit();
            private readonly TextEdit _supplier = new TextEdit();
            private readonly TextEdit _customer = new TextEdit();
            private readonly TextEdit _uom = new TextEdit();
            private readonly SpinEdit _unitsPerCarton = new SpinEdit();
            private readonly SpinEdit _cartonsPerPallet = new SpinEdit();
            private readonly SpinEdit _minClose = new SpinEdit();
            private readonly SpinEdit _maxClose = new SpinEdit();
            private readonly CheckEdit _allowPartial = new CheckEdit { Text = "Cho phép thùng lẻ" };
            private readonly CheckEdit _allowMultiCarton = new CheckEdit { Text = "Cho phép trộn nhiều LOT trong CARTON" };
            private readonly CheckEdit _allowMultiPallet = new CheckEdit { Text = "Cho phép trộn nhiều LOT trên PALLET" };
            private readonly DateEdit _effFrom = new DateEdit();
            private readonly DateEdit _effTo = new DateEdit();
            private readonly CheckEdit _active = new CheckEdit { Text = "Đang dùng (IsActive)" };
            private readonly MemoEdit _notes = new MemoEdit();

            public SpecData Payload { get; private set; }

            public SpecEditDialog(string site, DataRow row)
            {
                _site = site;
                Text = row == null ? "Thêm quy cách đóng gói v3" : "Sửa quy cách đóng gói v3";
                StartPosition = FormStartPosition.CenterParent;
                FormBorderStyle = FormBorderStyle.FixedDialog;
                MaximizeBox = false; MinimizeBox = false;
                ClientSize = new Size(560, 620);

                _code.Properties.MaxLength = 40;
                _version.Properties.MaxLength = 40;
                _part.Properties.MaxLength = 100;
                _supplier.Properties.MaxLength = 60;
                _customer.Properties.MaxLength = 60;
                _uom.Properties.MaxLength = 20;
                _notes.Properties.MaxLength = 400;
                _category.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
                _category.Properties.Items.AddRange(new object[] { "COMPONENT", "WIP", "FG" });

                foreach (SpinEdit s in new[] { _unitsPerCarton, _minClose, _maxClose })
                {
                    s.Properties.Mask.EditMask = "n3";
                    s.Properties.Mask.UseMaskAsDisplayFormat = true;
                    s.Properties.MinValue = 0;
                    s.Properties.MaxValue = 1000000000;
                }
                _minClose.Properties.AllowNullInput = DefaultBoolean.True;
                _maxClose.Properties.AllowNullInput = DefaultBoolean.True;
                _cartonsPerPallet.Properties.IsFloatValue = false;
                _cartonsPerPallet.Properties.MinValue = 0;
                _cartonsPerPallet.Properties.MaxValue = 1000000;
                _cartonsPerPallet.Properties.AllowNullInput = DefaultBoolean.True;

                _effFrom.Properties.Mask.EditMask = "dd/MM/yyyy HH:mm";
                _effFrom.Properties.Mask.UseMaskAsDisplayFormat = true;
                _effTo.Properties.Mask.EditMask = "dd/MM/yyyy HH:mm";
                _effTo.Properties.Mask.UseMaskAsDisplayFormat = true;
                _effTo.Properties.AllowNullInput = DefaultBoolean.True;

                var panel = new TablePanel { Dock = DockStyle.Top, Height = 550, Padding = new Padding(12) };
                panel.Columns.Add(new TablePanelColumn { Style = TablePanelEntityStyle.Absolute, Width = 170 });
                panel.Columns.Add(new TablePanelColumn { Style = TablePanelEntityStyle.Relative, Width = 1F });
                for (int i = 0; i < 16; i++)
                    panel.Rows.Add(new TablePanelRow { Style = TablePanelEntityStyle.Absolute, Height = 30F });
                panel.Rows.Add(new TablePanelRow { Style = TablePanelEntityStyle.Relative, Height = 1F });

                AddRow(panel, 0, "SpecCode (<=40)", _code);
                AddRow(panel, 1, "SpecVersion (<=40)", _version);
                AddRow(panel, 2, "LabelCategory", _category);
                AddRow(panel, 3, "PartNo", _part);
                AddRow(panel, 4, "SupplierCode (tùy chọn)", _supplier);
                AddRow(panel, 5, "CustomerCode (tùy chọn)", _customer);
                AddRow(panel, 6, "Uom", _uom);
                AddRow(panel, 7, "UnitsPerCarton", _unitsPerCarton);
                AddRow(panel, 8, "CartonsPerPallet", _cartonsPerPallet);
                AddRow(panel, 9, "MinCloseQty", _minClose);
                AddRow(panel, 10, "MaxCloseQty", _maxClose);
                AddRow(panel, 11, string.Empty, _allowPartial);
                AddRow(panel, 12, string.Empty, _allowMultiCarton);
                AddRow(panel, 13, string.Empty, _allowMultiPallet);
                AddRow(panel, 14, "Hiệu lực từ (UTC)", _effFrom);
                AddRow(panel, 15, "Hiệu lực đến (UTC)", _effTo);
                AddRow(panel, 16, "Ghi chú", _notes);

                _active.SetBounds(12, 574, 200, 26);
                var ok = new SimpleButton { Text = "Lưu", Width = 100, Height = 32, Location = new Point(338, 572) };
                var cancel = new SimpleButton { Text = "Hủy", Width = 100, Height = 32, Location = new Point(448, 572), DialogResult = DialogResult.Cancel };
                ok.Click += (s, e) => Accept();
                AcceptButton = ok; CancelButton = cancel;

                Controls.Add(_active);
                Controls.Add(ok);
                Controls.Add(cancel);
                Controls.Add(panel);

                if (row == null)
                {
                    _version.Text = "1.0";
                    _category.EditValue = "COMPONENT";
                    _uom.Text = "PCS";
                    _allowPartial.Checked = true;
                    _allowMultiCarton.Checked = false;
                    _allowMultiPallet.Checked = true;
                    _effFrom.EditValue = DateTime.UtcNow;
                    _active.Checked = true;
                }
                else
                {
                    _code.Text = Convert.ToString(row["SpecCode"]);
                    _version.Text = Convert.ToString(row["SpecVersion"]);
                    _category.EditValue = Convert.ToString(row["LabelCategory"]);
                    _part.Text = Convert.ToString(row["PartNo"]);
                    _supplier.Text = Convert.ToString(row["SupplierCode"]);
                    _customer.Text = Convert.ToString(row["CustomerCode"]);
                    _uom.Text = Convert.ToString(row["Uom"]);
                    _unitsPerCarton.EditValue = Convert.ToDecimal(row["UnitsPerCarton"], CultureInfo.InvariantCulture);
                    _cartonsPerPallet.EditValue = row.IsNull("CartonsPerPallet") ? null : row["CartonsPerPallet"];
                    _minClose.EditValue = row.IsNull("MinCloseQty") ? null : row["MinCloseQty"];
                    _maxClose.EditValue = row.IsNull("MaxCloseQty") ? null : row["MaxCloseQty"];
                    _allowPartial.Checked = Convert.ToBoolean(row["AllowPartialCarton"]);
                    _allowMultiCarton.Checked = Convert.ToBoolean(row["AllowMultiLotCarton"]);
                    _allowMultiPallet.Checked = Convert.ToBoolean(row["AllowMultiLotPallet"]);
                    _effFrom.EditValue = Convert.ToDateTime(row["EffectiveFromUtc"], CultureInfo.InvariantCulture);
                    _effTo.EditValue = row.IsNull("EffectiveToUtc") ? null : row["EffectiveToUtc"];
                    _active.Checked = Convert.ToBoolean(row["IsActive"]);
                    _notes.Text = row.IsNull("Notes") ? string.Empty : Convert.ToString(row["Notes"]);
                }
            }

            private static void AddRow(TablePanel panel, int row, string caption, Control editor)
            {
                if (caption.Length > 0)
                {
                    var lbl = new LabelControl { Text = caption };
                    lbl.Appearance.TextOptions.VAlignment = VertAlignment.Center;
                    lbl.Appearance.Options.UseTextOptions = true;
                    panel.Controls.Add(lbl);
                    panel.SetCell(lbl, row, 0);
                }
                editor.Dock = DockStyle.Fill;
                editor.Margin = new Padding(0, 2, 0, 2);
                panel.Controls.Add(editor);
                panel.SetCell(editor, row, 1);
            }

            private static decimal? ReadDec(SpinEdit edit)
            {
                if (edit.EditValue == null || edit.EditValue == DBNull.Value) return null;
                decimal v = Convert.ToDecimal(edit.EditValue, CultureInfo.InvariantCulture);
                return v > 0 ? v : (decimal?)null;
            }

            private void Accept()
            {
                string code = (_code.Text ?? string.Empty).Trim();
                string ver = (_version.Text ?? string.Empty).Trim();
                string part = (_part.Text ?? string.Empty).Trim();
                string uom = (_uom.Text ?? string.Empty).Trim();
                decimal units = _unitsPerCarton.EditValue == null ? 0m : Convert.ToDecimal(_unitsPerCarton.EditValue, CultureInfo.InvariantCulture);
                if (code.Length == 0 || ver.Length == 0 || part.Length == 0 || uom.Length == 0 || units <= 0)
                {
                    XtraMessageBox.Show(this, "SpecCode, SpecVersion, PartNo, Uom và UnitsPerCarton (> 0) là bắt buộc.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                decimal? min = ReadDec(_minClose), max = ReadDec(_maxClose);
                if (min.HasValue && max.HasValue && min.Value > max.Value)
                {
                    XtraMessageBox.Show(this, "MinCloseQty không được lớn hơn MaxCloseQty.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                DateTime effFrom = _effFrom.EditValue == null || _effFrom.EditValue == DBNull.Value ? DateTime.UtcNow : Convert.ToDateTime(_effFrom.EditValue, CultureInfo.InvariantCulture);
                DateTime? effTo = _effTo.EditValue == null || _effTo.EditValue == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(_effTo.EditValue, CultureInfo.InvariantCulture);
                if (effTo.HasValue && effTo.Value <= effFrom)
                {
                    XtraMessageBox.Show(this, "Hiệu lực đến phải lớn hơn hiệu lực từ.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                int? cpp = null;
                if (_cartonsPerPallet.EditValue != null && _cartonsPerPallet.EditValue != DBNull.Value)
                {
                    int n = Convert.ToInt32(_cartonsPerPallet.EditValue, CultureInfo.InvariantCulture);
                    if (n > 0) cpp = n;
                }

                Payload = new SpecData
                {
                    SiteCode = _site,
                    SpecCode = code,
                    SpecVersion = ver,
                    PartNo = part,
                    LabelCategory = Convert.ToString(_category.EditValue, CultureInfo.InvariantCulture),
                    SupplierCode = (_supplier.Text ?? string.Empty).Trim(),
                    CustomerCode = (_customer.Text ?? string.Empty).Trim(),
                    Uom = uom,
                    UnitsPerCarton = units,
                    CartonsPerPallet = cpp,
                    MinCloseQty = min,
                    MaxCloseQty = max,
                    AllowPartialCarton = _allowPartial.Checked,
                    AllowMultiLotCarton = _allowMultiCarton.Checked,
                    AllowMultiLotPallet = _allowMultiPallet.Checked,
                    EffectiveFromUtc = effFrom,
                    EffectiveToUtc = effTo,
                    IsActive = _active.Checked,
                    Notes = _notes.Text
                };
                DialogResult = DialogResult.OK;
            }
        }
    }
}
