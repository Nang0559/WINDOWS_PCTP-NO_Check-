using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Thiết lập chính sách theo dõi bán thành phẩm theo Site/Line/Operation/Part.</summary>
    public sealed class FormProductionPartTrackingPolicy : XtraForm
    {
        private readonly string _site;
        private readonly string _cs;
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly FvnIfsProductionLineLookupEdit _line = new FvnIfsProductionLineLookupEdit { AllowEmpty = true };
        private readonly FvnBomOperationLookupEdit _operation = new FvnBomOperationLookupEdit { AllowEmpty = true };
        private readonly FvnPartLookupEdit _part = new FvnPartLookupEdit();
        private readonly ComboBoxEdit _mode = new ComboBoxEdit();
        private readonly DateEdit _from = new DateEdit();
        private readonly DateEdit _to = new DateEdit();
        private readonly MemoEdit _reason = new MemoEdit();
        private readonly LabelControl _status = new LabelControl();
        private readonly SimpleButton _deactivate = new SimpleButton { Text = "BỎ ÁP DỤNG CHÍNH SÁCH", Width = 190, Height = 30 };

        public FormProductionPartTrackingPolicy(string siteCode)
        {
            _site = (siteCode ?? string.Empty).Trim();
            if (_site.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.", nameof(siteCode));
            AuthorizationGuard.Demand("MES.PRODUCTION_LINE_SETUP", "VIEW");
            _cs = ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_cs)) throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            Text = "Chính sách TRACKED / VIRTUAL / NO_TRACK - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1180, 720);
            MinimumSize = new Size(950, 580);
            BuildUi();
            Load += (s, e) => { LoadMasters(); Reload(); };
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(10) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 230));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 32));

            var editor = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 5 };
            editor.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120));
            editor.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            editor.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120));
            editor.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            editor.RowStyles.Add(new RowStyle(SizeType.Absolute, 38)); editor.RowStyles.Add(new RowStyle(SizeType.Absolute, 38)); editor.RowStyles.Add(new RowStyle(SizeType.Absolute, 38)); editor.RowStyles.Add(new RowStyle(SizeType.Absolute, 70)); editor.RowStyles.Add(new RowStyle(SizeType.Absolute, 38));
            AddField(editor, 0, 0, "Chuyền (trống = tất cả):", _line);
            AddField(editor, 2, 0, "Công đoạn (trống = tất cả):", _operation);
            AddField(editor, 0, 1, "Mã bán thành phẩm:", _part);
            _mode.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _mode.Properties.Items.AddRange(new object[] { "TRACKED", "VIRTUAL", "NO_TRACK" });
            _mode.SelectedIndex = 0;
            AddField(editor, 2, 1, "Chế độ:", _mode);
            _from.DateTime = DateTime.Today;
            AddField(editor, 0, 2, "Hiệu lực từ:", _from);
            _to.EditValue = null; _to.Properties.NullText = "(không giới hạn)"; // trống = chính sách không hết hạn
            AddField(editor, 2, 2, "Hiệu lực đến:", _to);
            AddField(editor, 0, 3, "Lý do / căn cứ:", _reason);
            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.LeftToRight, WrapContents = false };
            var save = new SimpleButton { Text = "LƯU CHÍNH SÁCH", Width = 150, Height = 30 };
            var clear = new SimpleButton { Text = "NHẬP MỚI", Width = 100, Height = 30 };
            var refresh = new SimpleButton { Text = "TẢI LẠI", Width = 90, Height = 30 };
            save.Click += (s, e) => Save();
            clear.Click += (s, e) => Clear();
            refresh.Click += (s, e) => Reload();
            buttons.Controls.Add(save); buttons.Controls.Add(clear); buttons.Controls.Add(refresh);
            _deactivate.Click += (s, e) => DeactivateFocused();
            buttons.Controls.Add(_deactivate);
            editor.Controls.Add(buttons, 1, 4);
            editor.SetColumnSpan(buttons, 3);
            root.Controls.Add(editor, 0, 0);

            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.DoubleClick += (s, e) => LoadFocused();
            root.Controls.Add(_grid, 0, 1);
            _status.Dock = DockStyle.Fill;
            _status.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            root.Controls.Add(_status, 0, 2);
            Controls.Add(root);
        }

        private static void AddField(TableLayoutPanel panel, int labelColumn, int row, string caption, Control input)
        {
            panel.Controls.Add(new LabelControl { Text = caption, Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None }, labelColumn, row);
            input.Dock = DockStyle.Fill;
            panel.Controls.Add(input, labelColumn + 1, row);
        }

        /// <summary>Nạp danh mục chuẩn (chuyền IFS, công đoạn BOM, part IFS) của Site; không cho gõ tay.</summary>
        private void LoadMasters()
        {
            _line.Load(_site); _operation.Load(_site); _part.Load(_site);
            string error = _line.LastError + _operation.LastError + _part.LastError;
            if (error.Length > 0) _status.Text = "Không tải được danh mục: " + error;
        }

        private void Reload()
        {
            try
            {
                DataTable dt = Run("MES.usp_FVN_ProductionPartTrackingPolicy_List", cmd =>
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    cmd.Parameters.Add("@AsOfDate", SqlDbType.Date).Value = DateTime.Today;
                });
                _grid.DataSource = dt;
                Caption("ProductionLineCode", "Chuyền"); Caption("OperationNo", "Công đoạn");
                Caption("PartNo", "Mã bán thành phẩm"); Caption("PartDescription", "Tên");
                Caption("TrackingMode", "Chế độ"); Caption("EffectiveFrom", "Hiệu lực từ");
                Caption("EffectiveTo", "Hiệu lực đến"); Caption("IsActive", "Đang dùng");
                Caption("Reason", "Lý do"); Caption("UpdatedBy", "Người cập nhật");
                _view.BestFitColumns();
                _status.Text = "Site " + _site + " · " + dt.Rows.Count + " chính sách. Để trống Chuyền/Công đoạn nếu áp dụng rộng hơn.";
            }
            catch (Exception ex) { _status.Text = "Không tải được: " + ex.GetBaseException().Message; }
        }

        private void Caption(string field, string caption)
        {
            var c = _view.Columns[field]; if (c != null) c.Caption = caption;
        }

        private void LoadFocused()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) return;
            _line.Code = Value(row, "ProductionLineCode");
            _operation.Code = Value(row, "OperationNo");
            _part.Code = Value(row, "PartNo");
            _mode.Text = Value(row, "TrackingMode");
            _from.EditValue = row["EffectiveFrom"];
            _to.EditValue = row["EffectiveTo"] == DBNull.Value ? null : row["EffectiveTo"];
            _reason.Text = Value(row, "Reason");
        }

        private void Save()
        {
            try
            {
                AuthorizationGuard.DemandActionAndScope("MES.PRODUCTION_LINE_SETUP", "CREATE", "SITE", _site, _site);
                if (_part.Code.Length == 0) throw new InvalidOperationException("Chọn mã bán thành phẩm.");
                if (!_part.IsKnownCode || !_line.IsKnownCode || !_operation.IsKnownCode)
                    throw new InvalidOperationException("Chuyền / công đoạn / mã đang chọn không còn trong danh mục của Site; chọn lại từ danh sách.");
                if (string.IsNullOrWhiteSpace(_reason.Text)) throw new InvalidOperationException("Nhập lý do/căn cứ thiết lập.");
                DateTime from = Convert.ToDateTime(_from.EditValue);
                DateTime? to = _to.EditValue == null || _to.EditValue == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(_to.EditValue);
                Run("MES.usp_FVN_ProductionPartTrackingPolicy_Set", cmd =>
                {
                    cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _site;
                    cmd.Parameters.Add("@ProductionLineCode", SqlDbType.NVarChar, 30).Value = Db(_line.Code);
                    cmd.Parameters.Add("@OperationNo", SqlDbType.NVarChar, 40).Value = Db(_operation.Code);
                    cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = _part.Code;
                    cmd.Parameters.Add("@TrackingMode", SqlDbType.VarChar, 8).Value = _mode.Text;
                    cmd.Parameters.Add("@EffectiveFrom", SqlDbType.Date).Value = from.Date;
                    cmd.Parameters.Add("@EffectiveTo", SqlDbType.Date).Value = to.HasValue ? (object)to.Value.Date : DBNull.Value;
                    cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = _reason.Text.Trim();
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = AuthorizationGuard.ActorCode;
                });
                Reload();
                _status.Text = _mode.Text == "NO_TRACK"
                    ? "Đã lưu NO_TRACK: kho chủ động cấp; không tự trừ ảo và không gửi ComponentRequest sản xuất."
                    : "Đã lưu chính sách " + _mode.Text + ".";
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void DeactivateFocused()
        {
            try
            {
                DataRow row = _view.GetFocusedDataRow();
                if (row == null)
                    throw new InvalidOperationException("Chọn một chính sách trong danh sách trước khi bỏ áp dụng.");

                if (row["TrackingPolicyId"] == DBNull.Value)
                    throw new InvalidOperationException("Dòng đang chọn không có TrackingPolicyId.");

                long policyId = Convert.ToInt64(row["TrackingPolicyId"]);
                if (row["IsActive"] != DBNull.Value && !Convert.ToBoolean(row["IsActive"]))
                    throw new InvalidOperationException("Chính sách này đã được bỏ áp dụng.");

                string reason = _reason.Text == null ? string.Empty : _reason.Text.Trim();
                if (reason.Length == 0)
                    throw new InvalidOperationException("Nhập lý do/căn cứ trước khi bỏ áp dụng chính sách.");

                if (XtraMessageBox.Show(this,
                    "Bỏ áp dụng chính sách #" + policyId + "? Sau thao tác này, resolver sẽ quay về TRACKED nếu không còn chính sách phù hợp.",
                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                    return;

                AuthorizationGuard.DemandActionAndScope("MES.PRODUCTION_LINE_SETUP", "CREATE", "SITE", _site, _site);
                Run("MES.usp_FVN_ProductionPartTrackingPolicy_Deactivate", cmd =>
                {
                    cmd.Parameters.Add("@TrackingPolicyId", SqlDbType.BigInt).Value = policyId;
                    cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = reason;
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = AuthorizationGuard.ActorCode;
                });

                Reload();
                _status.Text = "Đã bỏ áp dụng chính sách #" + policyId + ". Chính sách được giữ lịch sử; mặc định quay về TRACKED.";
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void Clear()
        {
            _line.Code = string.Empty; _operation.Code = string.Empty; _part.Code = string.Empty;
            _mode.SelectedIndex = 0; _from.EditValue = DateTime.Today; _to.EditValue = null; _reason.Text = string.Empty;
        }

        private DataTable Run(string procedure, Action<SqlCommand> bind)
        {
            using (var cn = new SqlConnection(_cs))
            using (var cmd = new SqlCommand(procedure, cn))
            {
                cmd.CommandType = CommandType.StoredProcedure; cmd.CommandTimeout = 30; bind(cmd);
                var dt = new DataTable(); using (var da = new SqlDataAdapter(cmd)) da.Fill(dt); return dt;
            }
        }

        private static object Db(string value) { return string.IsNullOrWhiteSpace(value) ? (object)DBNull.Value : value.Trim(); }
        private static string Value(DataRow row, string field) { return row[field] == DBNull.Value ? string.Empty : Convert.ToString(row[field]); }
    }
}
