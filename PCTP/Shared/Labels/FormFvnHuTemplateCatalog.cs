using System;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Shared.Labels
{
    /// <summary>Versioned JSON v3 HU definition registry. Printing still uses the approved label renderer/layout.</summary>
    public sealed class FormFvnHuTemplateCatalog : XtraForm
    {
        private readonly FvnSiteLookupEdit _site = new FvnSiteLookupEdit { SyncActiveSite = false, Width = 150 };
        private readonly ComboBoxEdit _category = new ComboBoxEdit { Width = 145 };
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly string _initialSite;
        private readonly bool _canEdit;

        public FormFvnHuTemplateCatalog(string siteCode = null)
        {
            _initialSite = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            _canEdit = LabelReportService.CanEdit() || (UserSession.Current != null &&
                (UserSession.Current.HasPermission("WAREHOUSE.COMPONENT_PO", "CREATE") || UserSession.Current.HasPermission("WAREHOUSE.COMPONENT_PO", "EDIT")));
            _view = new GridView(_grid);
            Text = "Mẫu tem HU v3 — JSON version catalog";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1120, 640);
            MinimumSize = new Size(900, 480);
            BuildUi();
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 80, Padding = new Padding(7), WrapContents = true };
            _site.LoadForFunction("REPORT.COMPONENT_TRACEABILITY", false, _initialSite);
            _site.SiteChanged += (s, e) => Reload();
            _category.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _category.Properties.Items.AddRange(new object[] { "(Tất cả)", "COMPONENT / PART", "WIP", "FG" });
            _category.SelectedIndex = 0;
            _category.SelectedIndexChanged += (s, e) => Reload();
            AddButton(bar, "Tải lại", (s, e) => Reload());
            AddButton(bar, "Thêm mẫu", (s, e) => { if (_canEdit) Edit(null); });
            AddButton(bar, "Sửa / tạo phiên bản", (s, e) => { if (_canEdit) Edit(FocusedRow()); });
            AddButton(bar, "Kích hoạt", (s, e) => { if (_canEdit) RunAction("MES.usp_FVN_HuLabelTemplate_Activate"); });
            AddButton(bar, "Đặt mặc định", (s, e) => { if (_canEdit) RunAction("MES.usp_FVN_HuLabelTemplate_SetDefault"); });
            AddButton(bar, "Vô hiệu hóa", (s, e) => { if (_canEdit) RunAction("MES.usp_FVN_HuLabelTemplate_Deactivate"); });
            AddButton(bar, "Preview / validate", (s, e) => Preview(FocusedRow()));
            bar.Controls.Add(new LabelControl { Text = "Site", Padding = new Padding(4, 8, 2, 0) });
            bar.Controls.Add(_site);
            bar.Controls.Add(new LabelControl { Text = "Loại", Padding = new Padding(4, 8, 2, 0) });
            bar.Controls.Add(_category);
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;
            Controls.Add(_grid);
            Controls.Add(bar);
            Controls.Add(_status);
        }

        private static void AddButton(Control parent, string text, EventHandler click)
        {
            var button = new SimpleButton { Text = text, AutoSize = true, Height = 30, Margin = new Padding(2) };
            button.Click += click;
            parent.Controls.Add(button);
        }

        private DataRow FocusedRow() => _view.GetFocusedDataRow();
        private string CategoryValue => _category.SelectedIndex == 1 ? "COMPONENT" : _category.SelectedIndex == 2 ? "WIP" : _category.SelectedIndex == 3 ? "FG" : null;

        private void Reload()
        {
            string site = _site.SiteCode;
            if (string.IsNullOrWhiteSpace(site)) { _grid.DataSource = null; _status.Text = "Chọn Site hợp lệ trong phạm vi tài khoản."; return; }
            try
            {
                var table = new DataTable();
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand(@"SELECT TemplateId,SiteCode,TemplateCode,TemplateName,LabelCategory,TemplateVersion,TemplateStatus,IsDefault,EffectiveFromUtc,EffectiveToUtc,CreatedBy,CreatedAtUtc,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HuLabelTemplate WHERE SiteCode=@Site AND (@Category IS NULL OR LabelCategory=@Category) ORDER BY LabelCategory,TemplateCode,TRY_CONVERT(int,TemplateVersion) DESC,TemplateVersion DESC;", cn))
                {
                    cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = site;
                    cmd.Parameters.Add("@Category", SqlDbType.VarChar, 10).Value = (object)CategoryValue ?? DBNull.Value;
                    using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
                }
                _grid.DataSource = table;
                _view.PopulateColumns();
                SetColumn("TemplateId", false); SetColumn("SiteCode", false); SetColumn("CreatedBy", false); SetColumn("CreatedAtUtc", false); SetColumn("UpdatedBy", false); SetColumn("UpdatedAtUtc", false);
                Caption("TemplateCode", "Mã mẫu", 150); Caption("TemplateName", "Tên mẫu", 190); Caption("LabelCategory", "Loại", 100); Caption("TemplateVersion", "Phiên bản", 90); Caption("TemplateStatus", "Trạng thái", 90); Caption("IsDefault", "Mặc định", 80); Caption("EffectiveFromUtc", "Hiệu lực từ (UTC)", 145); Caption("EffectiveToUtc", "Hiệu lực đến (UTC)", 145);
                _status.Text = table.Rows.Count == 0 ? "Site " + site + ": chưa có mẫu HU v3 cho bộ lọc này. Thêm mẫu JSON hoặc triển khai mẫu đã được nghiệp vụ duyệt." : table.Rows.Count + " mẫu HU v3 — Site " + site + ".";
                if (!_canEdit) _status.Text += " Chỉ xem: cần quyền thiết kế tem để thay đổi catalog.";
            }
            catch (Exception ex) { _status.Text = "Chưa tải catalog. Áp migration 401 và kiểm tra quyền: " + ex.GetBaseException().Message; }
        }

        private void SetColumn(string field, bool visible) { GridColumn c = _view.Columns[field]; if (c != null) c.Visible = visible; }
        private void Caption(string field, string title, int width) { GridColumn c = _view.Columns[field]; if (c != null) { c.Caption = title; c.Width = width; } }

        private void Edit(DataRow row)
        {
            if (!_canEdit) { XtraMessageBox.Show(this, "Tài khoản chỉ có quyền xem catalog."); return; }
            string site = _site.SiteCode;
            if (string.IsNullOrWhiteSpace(site)) { XtraMessageBox.Show(this, "Chọn Site trước."); return; }
            bool isDraft = row != null && Convert.ToString(row["TemplateStatus"]) == "DRAFT";
            string code = row == null ? "" : Convert.ToString(row["TemplateCode"]);
            string name = row == null ? "" : Convert.ToString(row["TemplateName"]);
            string cat = row == null ? (CategoryValue ?? "COMPONENT") : Convert.ToString(row["LabelCategory"]);
            string version = row == null ? "1" : isDraft ? Convert.ToString(row["TemplateVersion"]) : NextVersion(Convert.ToString(row["TemplateVersion"]));
            if (row != null && !isDraft) code += "-V" + version;
            string json = row == null ? SampleJson(site, cat) : ReadDefinition(Convert.ToInt64(row["TemplateId"]));
            using (var form = new TemplateEditor(code, name, cat, version, json))
            {
                if (form.ShowDialog(this) != DialogResult.OK) return;
                try
                {
                    ValidateDefinition(form.JsonText, site, form.Category);
                    using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                    using (var cmd = new SqlCommand("MES.usp_FVN_HuLabelTemplate_Upsert", cn) { CommandType = CommandType.StoredProcedure })
                    {
                        cmd.Parameters.Add("@TemplateId", SqlDbType.BigInt).Value = isDraft ? row["TemplateId"] : (object)DBNull.Value;
                        cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                        cmd.Parameters.Add("@TemplateCode", SqlDbType.NVarChar, 80).Value = form.Code;
                        cmd.Parameters.Add("@TemplateName", SqlDbType.NVarChar, 160).Value = form.TemplateName;
                        cmd.Parameters.Add("@LabelCategory", SqlDbType.VarChar, 10).Value = form.Category;
                        cmd.Parameters.Add("@TemplateVersion", SqlDbType.NVarChar, 40).Value = form.Version;
                        cmd.Parameters.Add("@DefinitionJson", SqlDbType.NVarChar, -1).Value = form.JsonText;
                        cmd.Parameters.Add("@EffectiveFromUtc", SqlDbType.DateTime2).Value = DateTime.UtcNow;
                        cmd.Parameters.Add("@EffectiveToUtc", SqlDbType.DateTime2).Value = DBNull.Value;
                        cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Environment.UserName;
                        cn.Open(); cmd.ExecuteNonQuery();
                    }
                    Reload();
                }
                catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, "Không lưu được mẫu", MessageBoxButtons.OK, MessageBoxIcon.Error); }
            }
        }

        private string ReadDefinition(long id)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("SELECT DefinitionJson FROM MES.FVN_HuLabelTemplate WHERE TemplateId=@Id", cn))
            { cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = id; cn.Open(); return Convert.ToString(cmd.ExecuteScalar()); }
        }

        private void RunAction(string procedure)
        {
            if (!_canEdit) { XtraMessageBox.Show(this, "Tài khoản chỉ có quyền xem catalog."); return; }
            DataRow row = FocusedRow(); if (row == null) { XtraMessageBox.Show(this, "Chọn một mẫu trước."); return; }
            try
            {
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure })
                { cmd.Parameters.Add("@TemplateId", SqlDbType.BigInt).Value = row["TemplateId"]; cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Environment.UserName; cn.Open(); cmd.ExecuteNonQuery(); }
                Reload();
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, "Không cập nhật được trạng thái", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private void Preview(DataRow row)
        {
            if (row == null) { XtraMessageBox.Show(this, "Chọn một mẫu trước."); return; }
            try { string raw = ReadDefinition(Convert.ToInt64(row["TemplateId"])); string qr = ValidateDefinition(raw, _site.SiteCode, Convert.ToString(row["LabelCategory"])); XtraMessageBox.Show(this, "JSON hợp lệ; QR: " + qr, "Preview / validate"); }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, "Validate thất bại", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private static string ValidateDefinition(string json, string site, string category)
        {
            JObject obj = JObject.Parse(json);
            if (Convert.ToString((string)obj["schema"]) != "FVN" || (int?)obj["version"] != 3) throw new InvalidOperationException("JSON phải có schema=FVN và version=3.");
            var snapshot = obj.ToObject<FvnLabelSnapshot>();
            FvnLabelSnapshot decoded; string error;
            string jsonQr = FvnLabelCodec.Prefix + FvnLabelCodec.Base64UrlEncode(Encoding.UTF8.GetBytes(obj.ToString(Formatting.None)));
            if (!FvnLabelCodec.TryDecode(jsonQr, out decoded, out error)) throw new InvalidOperationException("FVN| JSON: " + error);
            if (!string.Equals(snapshot.Site, site, StringComparison.OrdinalIgnoreCase) || !string.Equals(snapshot.LabelCategory, category, StringComparison.Ordinal)) throw new InvalidOperationException("Site/LabelCategory trong JSON không khớp phạm vi catalog.");
            string qr = FvnLabelCodec.Encode(snapshot);
            if (!FvnLabelCodec.TryDecode(qr, out decoded, out error)) throw new InvalidOperationException("QR generated: " + error);
            ValidateSqlQr(jsonQr, snapshot.LabelId);
            ValidateSqlQr(qr, snapshot.LabelId);
            if (snapshot.LabelCategory == FvnLabelCodec.CategoryComponent && snapshot.LabelType == FvnLabelCodec.TypeCarton && snapshot.Contents.Count == 1)
            {
                var c = snapshot.Contents[0];
                string compact = FvnLabelCodec.CompactComponentPrefix + string.Join("|", snapshot.LabelId, snapshot.Site, snapshot.PartNo, c.LotNo, c.Quantity.ToString("0.####", System.Globalization.CultureInfo.InvariantCulture), c.Uom);
                if (FvnLabelCodec.TryDecode(compact, out decoded, out error)) ValidateSqlQr(compact, snapshot.LabelId);
            }
            return "Validated FVN| JSON and generated QR: " + qr;
        }

        private static void ValidateSqlQr(string qr, string labelId)
        {
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand("SELECT MES.ufn_FVN_QrV3Check(@Qr,@LabelId),MES.ufn_FVN_QrV3Json(@Qr)", cn))
            {
                cmd.Parameters.Add("@Qr", SqlDbType.NVarChar, 850).Value = qr;
                cmd.Parameters.Add("@LabelId", SqlDbType.VarChar, 36).Value = labelId;
                cn.Open(); using (var reader = cmd.ExecuteReader()) { if (!reader.Read() || reader.IsDBNull(1) || Convert.ToInt32(reader[0]) != 1) throw new InvalidOperationException("Live MES QR validator không chấp nhận payload " + (qr.StartsWith(FvnLabelCodec.CompactComponentPrefix, StringComparison.Ordinal) ? "FVN3C|" : "FVN|") + " (check/json). Kiểm tra migration 400."); }
            }
        }

        private static string SampleJson(string site, string category)
        {
            return JsonConvert.SerializeObject(new FvnLabelSnapshot { LabelId = Guid.NewGuid().ToString("D").ToLowerInvariant(), LabelCategory = category, LabelType = "CARTON", PartNo = "SAMPLE-PART", Site = site, Contents = new[] { new FvnLabelContent("SAMPLE-LOT", 1m, "PCS") } }, new JsonSerializerSettings { ContractResolver = new Newtonsoft.Json.Serialization.CamelCasePropertyNamesContractResolver(), Formatting = Formatting.Indented });
        }

        private static string NextVersion(string value) { int n; return int.TryParse(value, out n) ? (n + 1).ToString() : value + ".1"; }

        private sealed class TemplateEditor : XtraForm
        {
            private readonly TextEdit _code = new TextEdit(); private readonly TextEdit _name = new TextEdit(); private readonly TextEdit _version = new TextEdit(); private readonly ComboBoxEdit _cat = new ComboBoxEdit(); private readonly MemoEdit _json = new MemoEdit();
            public string Code => _code.Text.Trim(); public string TemplateName => _name.Text.Trim(); public string Version => _version.Text.Trim(); public string Category => _cat.SelectedIndex == 1 ? "WIP" : _cat.SelectedIndex == 2 ? "FG" : "COMPONENT"; public string JsonText => _json.Text;
            public TemplateEditor(string code, string name, string category, string version, string json)
            {
                Text = "HU v3 — tạo / sửa Draft"; StartPosition = FormStartPosition.CenterParent; Size = new Size(760, 570); MinimumSize = new Size(650, 450);
                var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 2, RowCount = 6 };
                layout.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120)); layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
                AddField(layout, 0, "Mã mẫu", _code); AddField(layout, 1, "Tên mẫu", _name); AddField(layout, 2, "Loại", _cat); AddField(layout, 3, "Phiên bản", _version);
                _cat.Properties.Items.AddRange(new object[] { "COMPONENT / PART", "WIP", "FG" }); _cat.SelectedIndex = category == "WIP" ? 1 : category == "FG" ? 2 : 0;
                _code.Text = code; _name.Text = name; _version.Text = version;
                layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100)); layout.Controls.Add(new LabelControl { Text = "JSON v3", Padding = new Padding(0, 6, 0, 0) }, 0, 4); _json.Dock = DockStyle.Fill; _json.Properties.ScrollBars = ScrollBars.Both; _json.Properties.WordWrap = false; _json.Font = new Font("Consolas", 9F); _json.Text = json; layout.Controls.Add(_json, 1, 4);
                var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft }; var ok = new SimpleButton { Text = "Validate & lưu Draft", Width = 145 }; var cancel = new SimpleButton { Text = "Hủy", Width = 80 }; ok.Click += (s, e) => { if (Code.Length == 0 || TemplateName.Length == 0 || Version.Length == 0) { XtraMessageBox.Show(this, "Mã, tên và phiên bản là bắt buộc."); return; } try { JObject.Parse(JsonText); DialogResult = DialogResult.OK; Close(); } catch (Exception ex) { XtraMessageBox.Show(this, ex.Message, "JSON không hợp lệ"); } }; cancel.Click += (s, e) => { DialogResult = DialogResult.Cancel; Close(); }; buttons.Controls.Add(ok); buttons.Controls.Add(cancel); layout.Controls.Add(buttons, 1, 5); layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 42)); Controls.Add(layout);
            }
            private static void AddField(TableLayoutPanel p, int row, string label, Control input) { p.RowStyles.Add(new RowStyle(SizeType.Absolute, 34)); p.Controls.Add(new LabelControl { Text = label, Padding = new Padding(0, 6, 0, 0) }, 0, row); input.Dock = DockStyle.Fill; p.Controls.Add(input, 1, row); }
        }
    }
}
