using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using System.Configuration;
using System.Data.SqlClient;
using System.Linq;
using Newtonsoft.Json.Linq;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Security;
using System.Globalization;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Quản lý typed Delivery Profile theo Site + Customer + DeliveryMode + OrderSource.
    /// Quyền dùng MES.IFS_MAP_CENTER VIEW/EDIT tại Site.
    /// </summary>
    public sealed class FormDeliveryCustomerProfile : XtraForm
    {
        private readonly string _site;
        private readonly string _customerNo;
        private readonly string _customerName;
        private readonly IIfsMapCenterRepository _repository;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 26 };

        private const string DeliveryConfigTemplate = @"{
  ""CustomerName"": """",
  ""NhaMayMatchPatterns"": [],
  ""Delivery"": {
    ""TmpTable"": """",
    ""IfsTable"": """",
    ""DocQRTable"": """",
    ""ViewTablePrefix"": """",
    ""TmpTableSP"": """",
    ""IfsTableSP"": """",
    ""DocQRTableSP"": """",
    ""TmpTableGiaoDB"": """",
    ""IfsTableGiaoDB"": """",
    ""DocQRTableGiaoDB"": """",
    ""OrderTable"": """",
    ""GearHistoryColumn"": """",
    ""OrderTableGiaoDacBiet"": """",
    ""CoGear"": false,
    ""CoLoaiSP"": false,
    ""DockCodeSP"": """",
    ""CustomerNoIFS"": """",
    ""LabelDocQR"": """",
    ""BatBuocPickChoGiao"": false,
    ""CoNhieuNhaMay"": false,
    ""AddNmMacDinh"": 0,
    ""TenNhaMay"": """",
    ""NhaMayStrategy"": ""EMPTY"",
    ""NhaMayShipAddrNo"": 1,
    ""NhaMayShipAddrNoValue"": """",
    ""NhaMayShipAddrOtherValue"": """",
    ""LoadTheoNgay"": false,
    ""RequirePoRelNo"": true,
    ""CoHoanThanhYMVN"": false,
    ""DanhSachAddNm"": [],
    ""Labels"": { ""Formats"": [] }
  }
}";
        private static bool CanEdit
        {
            get { return UserSession.Current != null && UserSession.Current.HasPermission(IfsMapCenterRepository.HubFunctionCode, "EDIT"); }
        }

        public FormDeliveryCustomerProfile(string siteCode, string customerNo, string customerName)
            : this(siteCode, customerNo, customerName, new IfsMapCenterRepository()) { }

        public FormDeliveryCustomerProfile(string siteCode, string customerNo, string customerName, IIfsMapCenterRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", nameof(siteCode));
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo là bắt buộc.", nameof(customerNo));
            _site = siteCode.Trim().ToUpperInvariant();
            _customerNo = customerNo.Trim();
            _customerName = customerName ?? string.Empty;
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
            AuthorizationGuard.DemandScope(IfsMapCenterRepository.HubFunctionCode, "SITE", _site, _site);
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Delivery Profile — " + _site + " / " + _customerNo + " " + _customerName;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1180, 620);
            BuildUi();
            Shown += (s, e) => Reload();
        }

        private void BuildUi()
        {
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 44, Padding = new Padding(6, 6, 6, 0) };
            bar.Controls.Add(Button("TẢI LẠI", 90, (s, e) => Reload()));
            SimpleButton add = Button("THÊM", 80, (s, e) => EditProfile(null));
            SimpleButton edit = Button("SỬA", 80, (s, e) => EditSelected());
            SimpleButton disable = Button("XÓA / NGƯNG", 120, (s, e) => Deactivate());
            SimpleButton config = Button("CẤU HÌNH ĐỘNG JSON", 170, (s, e) => EditConfigJson());
            foreach (SimpleButton b in new[] { add, edit, disable, config })
            {
                b.Enabled = CanEdit;
                if (!CanEdit) b.ToolTip = "Cần quyền " + IfsMapCenterRepository.HubFunctionCode + " / EDIT.";
                bar.Controls.Add(b);
            }
            Controls.Add(_grid);
            Controls.Add(bar);
            Controls.Add(_status);
        }

        private static SimpleButton Button(string text, int width, EventHandler click)
        {
            var b = new SimpleButton { Text = text, Width = width, Height = 30 };
            b.Click += click;
            return b;
        }

        private void SetStatus(string text, bool error)
        {
            _status.Text = text;
            _status.Appearance.ForeColor = error ? Color.Firebrick : Color.FromArgb(70, 85, 100);
        }

        private void Reload()
        {
            try
            {
                DataTable table = _repository.GetDeliveryCustomerProfiles(_site, _customerNo);
                _grid.DataSource = table.DefaultView;
                Cap("DeliveryMode", "MP / SP");
                Cap("OrderSource", "Nguồn đơn");
                Cap("PartMappingPolicy", "Quy tắc mã");
                Cap("LabelProfile", "Profile tem");
                Cap("RequirePoRelease", "Bắt buộc PO release");
                Cap("RequireShipment", "Bắt buộc Shipment");
                Cap("RequirePick", "Bắt buộc Pick");
                Cap("AllowGearGrouping", "Cho ghép Gear");
                Cap("IsActive", "Đang dùng");
                Cap("DeliveryConfigJson", "Cấu hình động JSON");
                if (_view.Columns["DeliveryConfigJson"] != null) _view.Columns["DeliveryConfigJson"].Visible = false;
                Cap("UpdatedBy", "Người sửa");
                Cap("UpdatedAtUtc", "Sửa lúc (UTC)");
                _view.BestFitColumns();
                SetStatus(table.Rows.Count + " profile cho khách hàng này tại Site.", false);
            }
            catch (Exception ex) { SetStatus("Không tải được profile: " + ex.GetBaseException().Message, true); }
        }

        private void Cap(string field, string caption)
        {
            if (_view.Columns[field] != null) _view.Columns[field].Caption = caption;
        }

        private void EditSelected()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) { SetStatus("Chưa chọn Delivery Profile để sửa.", true); return; }
            EditProfile(row);
        }

        private void EditProfile(DataRow row)
        {
            if (!CanEdit) { SetStatus("Bạn không có quyền sửa Delivery Profile.", true); return; }
            bool isNew = row == null;
            string modeValue = isNew ? "MP" : Convert.ToString(row["DeliveryMode"]);
            string sourceValue = isNew ? "IFS" : Convert.ToString(row["OrderSource"]);
            string policyValue = isNew ? "CUSTOMER_CATALOG_FACTORY" : Convert.ToString(row["PartMappingPolicy"]);
            string labelValue = isNew || row["LabelProfile"] == DBNull.Value ? string.Empty : Convert.ToString(row["LabelProfile"]);

            using (var dialog = new XtraForm())
            {
                dialog.Text = (isNew ? "Thêm" : "Sửa") + " Delivery Profile — " + _customerNo;
                dialog.StartPosition = FormStartPosition.CenterParent;
                dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
                dialog.MaximizeBox = false;
                dialog.MinimizeBox = false;
                dialog.ClientSize = new Size(590, 440);

                var mode = Combo(18, 38, 250, new[] { "MP", "SP" }, modeValue);
                var source = Combo(310, 38, 250, new[] { "IFS", "TABLE_ORDER", "GIAODB", "UPLOAD" }, sourceValue);
                var policy = Combo(18, 100, 542, new[] { "CUSTOMER_CATALOG_FACTORY", "CUSTOMER_FACTORY", "CATALOG_FACTORY" }, policyValue);
                var label = new DevExpress.XtraEditors.TextEdit { Left = 18, Top = 162, Width = 542, Text = labelValue };
                var po = Check(18, 224, "RequirePoRelease", GetBool(row, "RequirePoRelease"));
                var shipment = Check(300, 224, "RequireShipment", GetBool(row, "RequireShipment"));
                var pick = Check(18, 260, "RequirePick", GetBool(row, "RequirePick"));
                var gear = Check(300, 260, "AllowGearGrouping", GetBool(row, "AllowGearGrouping"));
                var active = Check(18, 296, "IsActive", isNew || GetBool(row, "IsActive"));

                var ok = new SimpleButton { Text = "LƯU", Left = 360, Top = 382, Width = 90, Height = 30, DialogResult = DialogResult.None };
                ok.Click += (s, e) =>
                {
                    if (string.IsNullOrWhiteSpace(label.Text))
                    {
                        SetStatus("LabelProfile không được để trống.", true);
                        return;
                    }
                    dialog.DialogResult = DialogResult.OK;
                };
                var cancel = new SimpleButton { Text = "HỦY", Left = 460, Top = 382, Width = 100, Height = 30, DialogResult = DialogResult.Cancel };
                dialog.Controls.AddRange(new Control[]
                {
                    new LabelControl { Text = "DeliveryMode:", Left = 18, Top = 18 }, mode,
                    new LabelControl { Text = "OrderSource:", Left = 310, Top = 18 }, source,
                    new LabelControl { Text = "PartMappingPolicy:", Left = 18, Top = 80 }, policy,
                    new LabelControl { Text = "LabelProfile (mã template đã được app hỗ trợ):", Left = 18, Top = 142 }, label,
                    po, shipment, pick, gear, active,
                    new LabelControl { Text = "Key profile: Site + Customer + Mode + Source. Các cờ nghiệp vụ phải được xác nhận với chủ quy trình.", Left = 18, Top = 340, Width = 542 },
                    ok, cancel
                });
                dialog.AcceptButton = ok;
                dialog.CancelButton = cancel;
                if (dialog.ShowDialog(this) != DialogResult.OK) return;
                if (string.IsNullOrWhiteSpace(Convert.ToString(label.EditValue)))
                {
                    SetStatus("LabelProfile không được để trống.", true);
                    return;
                }

                try
                {
                    _repository.SaveDeliveryCustomerProfile(_site, _customerNo,
                        Convert.ToString(mode.EditValue), Convert.ToString(source.EditValue),
                        Convert.ToString(policy.EditValue), label.Text.Trim(),
                        po.Checked, shipment.Checked, pick.Checked, gear.Checked, active.Checked);
                    Reload();
                }
                catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
            }
        }

        private static void ValidateConfiguredLabels(string json)
        {
            JObject root = JObject.Parse(json);
            JToken labelsToken = root["Delivery"] == null ? null : root["Delivery"]["Labels"];
            if (labelsToken == null) return;
            CustomerLabelSpec spec = labelsToken.ToObject<CustomerLabelSpec>();
            if (spec == null || !spec.HasFormats) return;
            var errors = spec.Validate();
            if (errors.Count > 0)
                throw new InvalidOperationException("Labels cấu hình không hợp lệ:\r\n- " + string.Join("\r\n- ", errors));
        }

        private void ShowLabelTest(string json, string mode, string source)
        {
            try
            {
                JObject root = JObject.Parse(json);
                JToken token = root["Delivery"] == null ? null : root["Delivery"]["Labels"];
                CustomerLabelSpec spec = token == null ? null : token.ToObject<CustomerLabelSpec>();
                if (spec == null || !spec.HasFormats)
                    throw new InvalidOperationException("Delivery.Labels.Formats chưa được cấu hình.");
                var dialog = new XtraForm
                {
                    Text = "TEST TEM — " + _customerNo + " / " + mode + " / " + source,
                    StartPosition = FormStartPosition.CenterParent,
                    Size = new Size(760, 480)
                };
                var raw = new MemoEdit { Dock = DockStyle.Top, Height = 90 };
                var parse = new SimpleButton { Text = "PARSE", Dock = DockStyle.Top, Height = 34 };
                var asOf = new DateTimePicker
                {
                    Dock = DockStyle.Top,
                    Format = DateTimePickerFormat.Custom,
                    CustomFormat = "yyyy-MM-dd",
                    Value = DateTime.Today,
                    Height = 28
                };
                var output = new MemoEdit { Dock = DockStyle.Fill, ReadOnly = true };
                parse.Click += (s, e) =>
                {
                    try
                    {
                        ParsedLabel label;
                        string error;
                        if (!spec.TryParse(raw.Text, asOf.Value.Date, out label, out error))
                        {
                            output.Text = "KHÔNG KHỚP\r\n" + error;
                            return;
                        }
                        bool coGear = root["Delivery"] != null
                            && root["Delivery"]["CoGear"] != null
                            && root["Delivery"]["CoGear"].Value<bool>();
                        bool totalLabel = label.Has(LabelKey.Counter) && label.Has(LabelKey.TemCode);
                        string route;
                        if (label.IsRole(LabelRole.Fcc))
                        {
                            if (coGear)
                                route = totalLabel ? "FCC/YMVN — ScanYMVN_SixParts" : "FCC/YMVN — ScanFCC_YMVN";
                            else if (totalLabel)
                                route = "FCC — ScanFCC_TongTem";
                            else if (string.Equals(mode, "SP", StringComparison.OrdinalIgnoreCase))
                                route = "FCC/SP — ScanFCC_SP";
                            else
                                route = "FCC/MP — ScanFCC";
                        }
                        else if (label.EffectivePairing == LabelPairing.PoPart)
                            route = "CUSTOMER — PO_PART / ScanTemYamaha";
                        else if (label.EffectivePairing == LabelPairing.Lot)
                            route = "CUSTOMER — LOT / ScanHVN";
                        else
                            route = "CUSTOMER — Pairing không hỗ trợ: " + label.EffectivePairing;

                        int qty;
                        bool qtyOk = label.TryGetInt(LabelKey.Qty, out qty) && qty > 0;
                        string gear = label.Get(LabelKey.Gear);
                        bool gearOk = !coGear || !label.IsRole(LabelRole.Fcc) || !string.IsNullOrWhiteSpace(gear);
                        string parseValidator = qtyOk && gearOk
                            ? "PASS — Qty=" + qty + (coGear && label.IsRole(LabelRole.Fcc) ? ", Gear=" + gear : string.Empty)
                            : "FAIL — " + (!qtyOk ? "Qty không hợp lệ. " : string.Empty)
                                + (!gearOk ? "Thiếu Gear theo cấu hình." : string.Empty);

                        output.Text = "MATCH\r\nAsOf: " + asOf.Value.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) + "\r\nFormat: " + label.FormatName + "\r\nRole: " + label.Role
                            + "\r\nPairing: " + label.Pairing
                            + "\r\nLuồng dự kiến: " + route
                            + "\r\nKiểm tra parse Gear/Qty: " + parseValidator
                            + "\r\nKiểm tra Gear có trong đơn / tổng số lượng giao: CHƯA CHẠY — màn hình cấu hình không có order/scan session đang mở."
                            + "\r\n\r\n" + string.Join("\r\n", label.Values.Select(x => x.Key + " = " + x.Value));
                    }
                    catch (Exception ex) { output.Text = ex.GetBaseException().Message; }
                };
                dialog.Controls.Add(output);
                dialog.Controls.Add(parse);
                dialog.Controls.Add(asOf);
                dialog.Controls.Add(raw);
                dialog.ShowDialog(this);
                dialog.Dispose();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "TEST TEM", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void EditConfigJson()
        {
            if (!CanEdit) { SetStatus("Bạn không có quyền sửa cấu hình khách hàng.", true); return; }
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) { SetStatus("Chưa chọn Delivery Profile.", true); return; }
            string mode = Convert.ToString(row["DeliveryMode"]);
            string source = Convert.ToString(row["OrderSource"]);
            try
            {
                string current = _repository.GetDeliveryCustomerConfigJson(_site, _customerNo, mode, source);
                if (string.IsNullOrWhiteSpace(current) || current.Trim() == "{}") current = DeliveryConfigTemplate;
                using (var dialog = new XtraForm())
                {
                    dialog.Text = "Cấu hình động — " + _customerNo + " / " + mode + " / " + source;
                    dialog.StartPosition = FormStartPosition.CenterParent;
                    dialog.Size = new Size(900, 650);
                    var editor = new MemoEdit { Dock = DockStyle.Fill, Text = current };
                    var footer = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 44, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(8) };
                    var save = new SimpleButton { Text = "LƯU JSON", Width = 110, Height = 30 };
                    var provisionProfile = new SimpleButton { Text = "KIỂM TRA / DỰNG OBJECT", Width = 220, Height = 30 };
                    var cancel = new SimpleButton { Text = "HỦY", Width = 90, Height = 30, DialogResult = DialogResult.Cancel };
                    save.Click += (s, e) =>
                    {
                        try
                        {
                            if (string.IsNullOrWhiteSpace(editor.Text)) editor.Text = "{}";
                            ValidateConfiguredLabels(editor.Text);
                            dialog.DialogResult = DialogResult.OK;
                        }
                        catch (Exception ex)
                        {
                            XtraMessageBox.Show(dialog, ex.GetBaseException().Message, "Cấu hình tem chưa hợp lệ",
                                MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        }
                    };
                    var testLabel = new SimpleButton { Text = "TEST TEM", Width = 110, Height = 30 };
                    testLabel.Click += (s, e) => ShowLabelTest(editor.Text, mode, source);
                    provisionProfile.Click += (s, e) =>
                    {
                        try
                        {
                            if (!CanEdit)
                                throw new UnauthorizedAccessException("Bạn không có quyền cấu hình Delivery Profile.");

                            JObject root = JObject.Parse(editor.Text);
                            if (root["Delivery"] == null)
                                throw new InvalidOperationException("JSON phải có object Delivery.");
                            ValidateConfiguredLabels(editor.Text);

                            // Adapter naming: tên bảng lõi để trống được suy ra theo quy ước trước khi lưu/dựng,
                            // và JSON đã điền được hiện lại trong editor để người quản trị thấy đúng tên sẽ dùng.
                            string configJson = PCTP.Modules.GiaoHangKhach.Configuration.CustomerDeliveryProfileResolver
                                .NormalizeConfigJson(editor.Text.Trim(), _customerNo);
                            editor.Text = JObject.Parse(configJson).ToString(Newtonsoft.Json.Formatting.Indented);

                            // Persist the exact JSON being provisioned, so SQL and the saved profile
                            // cannot diverge if the administrator closes the editor afterward.
                            _repository.SaveDeliveryCustomerConfigJson(_site, _customerNo, mode, source, configJson);

                            string connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"] == null
                                ? null : ConfigurationManager.ConnectionStrings["FVN_PCTP"].ConnectionString;
                            if (string.IsNullOrWhiteSpace(connectionString))
                                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");

                            using (var connection = new SqlConnection(connectionString))
                            using (var command = new SqlCommand("MES.usp_FVN_DeliveryProfile_ProvisionConfiguredObjects", connection))
                            {
                                command.CommandType = System.Data.CommandType.StoredProcedure;
                                command.CommandTimeout = 120;
                                command.Parameters.Add("@SiteCode", System.Data.SqlDbType.NVarChar, 30).Value = _site;
                                command.Parameters.Add("@CustomerNo", System.Data.SqlDbType.NVarChar, 30).Value = _customerNo;
                                command.Parameters.Add("@DeliveryMode", System.Data.SqlDbType.VarChar, 10).Value = mode;
                                command.Parameters.Add("@OrderSource", System.Data.SqlDbType.VarChar, 20).Value = source;
                                command.Parameters.Add("@DeliveryConfigJson", System.Data.SqlDbType.NVarChar, -1).Value = configJson;
                                string actor = PCTP.Security.UserSession.Current == null
                                    ? Environment.UserName : PCTP.Security.UserSession.Current.ActorCode;
                                command.Parameters.Add("@Actor", System.Data.SqlDbType.NVarChar, 128).Value =
                                    string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor;
                                command.Parameters.Add("@Provision", System.Data.SqlDbType.Bit).Value = true;
                                connection.Open();
                                using (var adapter = new SqlDataAdapter(command))
                                {
                                    var result = new DataTable();
                                    adapter.Fill(result);
                                    string report = string.Join(Environment.NewLine, result.Rows.Cast<DataRow>()
                                        .Select(x => Convert.ToString(x["ConfigKey"]) + " — "
                                            + Convert.ToString(x["ProvisionStatus"]) + " — "
                                            + Convert.ToString(x["Details"])));
                                    XtraMessageBox.Show(this,
                                        "Đã kiểm tra/cấp phát các object trong profile:\r\n\r\n" + report
                                        + "\r\n\r\nCác bảng nguồn mới tạo chưa có dữ liệu PO.",
                                        "Delivery Profile Provisioning", MessageBoxButtons.OK, MessageBoxIcon.Information);
                                }
                            }
                        }
                        catch (Exception ex)
                        {
                            XtraMessageBox.Show(this, ex.GetBaseException().Message,
                                "Không kiểm tra/cấp phát được Delivery Profile", MessageBoxButtons.OK, MessageBoxIcon.Error);
                        }
                    };
                    footer.Controls.Add(save);
                    footer.Controls.Add(provisionProfile);
                    footer.Controls.Add(testLabel);
                    footer.Controls.Add(cancel);
                    dialog.Controls.Add(editor);
                    dialog.Controls.Add(footer);
                    dialog.Controls.Add(new LabelControl { Dock = DockStyle.Top, Height = 70, AutoSizeMode = DevExpress.XtraEditors.LabelAutoSizeMode.None, Text = "Lưu JSON rồi dùng KIỂM TRA / DỰNG OBJECT để cấp phát các bảng TMP, snapshot IFS, DOCQR và bảng nguồn theo schema MES đã duyệt. Không chạy SQL từ JSON. Bảng nguồn mới tạo chưa có dữ liệu PO. ViewTablePrefix là cấu hình legacy theo máy, không còn tạo bảng hostname. Để trống TmpTable, IfsTable, DocQRTable, ViewTablePrefix: adapter tự đặt tên theo quy ước <TIỀN TỐ>_<MÃ KHÁCH>; tên đã khai (khách legacy) luôn được giữ nguyên." });
                    dialog.AcceptButton = save;
                    dialog.CancelButton = cancel;
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                    _repository.SaveDeliveryCustomerConfigJson(_site, _customerNo, mode, source, editor.Text.Trim());
                }
                Reload();
                SetStatus("Đã lưu cấu hình JSON. Hãy dùng KIỂM TRA / DỰNG OBJECT để chuẩn bị các bảng profile trước khi mở phiếu.", false);
            }
            catch (Exception ex) { SetStatus("Không lưu được cấu hình động: " + ex.GetBaseException().Message, true); }
        }

        private new void Deactivate()
        {
            if (!CanEdit) { SetStatus("Bạn không có quyền ngừng profile.", true); return; }
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) { SetStatus("Chưa chọn profile.", true); return; }
            string mode = Convert.ToString(row["DeliveryMode"]);
            string source = Convert.ToString(row["OrderSource"]);
            if (XtraMessageBox.Show(this, "Ngừng Delivery Profile " + mode + " / " + source + "?\r\nLịch sử giao hàng sẽ được giữ nguyên.",
                Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                _repository.DeleteDeliveryCustomerProfile(_site, _customerNo, mode, source);
                Reload();
            }
            catch (Exception ex) { SetStatus(ex.GetBaseException().Message, true); }
        }

        private static ComboBoxEdit Combo(int left, int top, int width, string[] values, string selected)
        {
            var combo = new ComboBoxEdit { Left = left, Top = top, Width = width };
            combo.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            combo.Properties.Items.AddRange(values);
            combo.EditValue = selected;
            return combo;
        }

        private static CheckEdit Check(int left, int top, string text, bool value)
        {
            return new CheckEdit { Left = left, Top = top, Width = 260, Text = text, Checked = value };
        }

        private static bool GetBool(DataRow row, string field)
        {
            return row != null && row[field] != DBNull.Value && Convert.ToBoolean(row[field]);
        }
    }
}
