using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Danh sách phiếu "Request linh kiện" sản xuất gửi sang kho Linh kiện: phiếu ở trên, linh kiện của phiếu ở dưới
    /// (yêu cầu / đã cấp / còn lại / tồn PART). Kho cấp PART → WIP ở màn hình Yêu cầu và xuất linh kiện; phiếu tự cập nhật.
    /// </summary>
    public sealed class FormComponentRequestBoard : XtraForm
    {
        private readonly IComponentRequestService _service;
        private readonly string _site;
        private readonly GridControl _requests = new GridControl();
        private readonly GridView _requestView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _lines = new GridControl();
        private readonly GridView _lineView = FvnGridLocalizer.Attach(new GridView());
        private readonly ComboBoxEdit _status = new ComboBoxEdit();
        private readonly SimpleButton _refresh = new SimpleButton();
        private readonly SimpleButton _cancel = new SimpleButton();
        private readonly SimpleButton _printList = new SimpleButton();
        private readonly LabelControl _info = new LabelControl();
        private readonly Timer _timer = new Timer();
        private long _loadedLinesFor;

        public FormComponentRequestBoard(string siteCode)
            : this(siteCode, MesComponentRequestComposition.Create())
        {
        }

        public FormComponentRequestBoard(string siteCode, IComponentRequestService service)
        {
            AuthorizationGuard.Demand("MES.COMPONENT_DEMAND", "VIEW");
            _site = (siteCode ?? string.Empty).Trim();
            _service = service ?? throw new ArgumentNullException(nameof(service));
            Text = "Phiếu yêu cầu linh kiện từ sản xuất - Site " + _site;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1280, 780);
            MinimumSize = new Size(960, 560);
            BuildUi();
            Load += (s, e) => LoadRequests();
            _timer.Interval = 15000;
            _timer.Tick += (s, e) => LoadRequests();
            _timer.Start();
            FormClosed += (s, e) => _timer.Dispose();
        }

        private void BuildUi()
        {
            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 46, Padding = new Padding(8, 8, 0, 0), WrapContents = false };
            bar.Controls.Add(new LabelControl { Text = "Trạng thái", Margin = new Padding(0, 6, 6, 0) });
            _status.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _status.Properties.Items.AddRange(new object[] { "Đang mở (chờ cấp)", "Đã cấp đủ", "Đã hủy", "Tất cả" });
            _status.SelectedIndex = 0;
            _status.Width = 170;
            _status.SelectedIndexChanged += (s, e) => LoadRequests();
            bar.Controls.Add(_status);
            _refresh.Text = "LÀM MỚI";
            _refresh.Width = 100;
            _refresh.Click += (s, e) => LoadRequests();
            bar.Controls.Add(_refresh);
            _cancel.Text = "HỦY YÊU CẦU";
            _cancel.Width = 130;
            _cancel.Enabled = false;
            _cancel.Click += (s, e) => CancelSelected();
            bar.Controls.Add(_cancel);
            _printList.Text = "IN DS YÊU CẦU (NGÀY)";
            _printList.Width = 170;
            _printList.Click += (s, e) => PrintDailyList();
            bar.Controls.Add(_printList);
            _info.Margin = new Padding(16, 6, 0, 0);
            _info.Text = "Kho cấp PART → WIP tại màn hình Yêu cầu / Xuất linh kiện; số đã cấp tự cập nhật vào phiếu.";
            bar.Controls.Add(_info);

            _requests.MainView = _requestView;
            _requests.ViewCollection.Add(_requestView);
            _requestView.GridControl = _requests;
            StyleView(_requestView);
            _requestView.FocusedRowChanged += (s, e) => { UpdateButtons(); LoadLines(); };
            _requestView.RowCellStyle += (s, e) =>
            {
                if (e.Column.FieldName != "Status") return;
                var row = _requestView.GetDataRow(e.RowHandle);
                string status = row == null ? string.Empty : Convert.ToString(row["Status"]);
                if (status == "REQUESTED") e.Appearance.BackColor = Color.FromArgb(255, 236, 200);
                else if (status == "PARTIAL") e.Appearance.BackColor = Color.FromArgb(255, 248, 214);
                else if (status == "ISSUED") e.Appearance.BackColor = Color.FromArgb(214, 240, 222);
                else if (status == "CANCELLED") e.Appearance.ForeColor = Color.Gray;
            };
            _requestView.CustomColumnDisplayText += (s, e) =>
            {
                if (e.Column.FieldName != "Status") return;
                switch (Convert.ToString(e.Value))
                {
                    case "REQUESTED": e.DisplayText = "Chờ cấp"; break;
                    case "PARTIAL": e.DisplayText = "Đã cấp một phần"; break;
                    case "ISSUED": e.DisplayText = "Đã cấp đủ"; break;
                    case "CANCELLED": e.DisplayText = "Đã hủy"; break;
                }
            };

            _lines.MainView = _lineView;
            _lines.ViewCollection.Add(_lineView);
            _lineView.GridControl = _lines;
            StyleView(_lineView);
            _lineView.OptionsView.ShowFooter = true;
            _lineView.RowCellStyle += (s, e) =>
            {
                if (e.Column.FieldName != "PartStockQty") return;
                var row = _lineView.GetDataRow(e.RowHandle);
                if (row == null) return;
                if (Dec(row["OpenQty"]) > Dec(row["PartStockQty"]))
                {
                    e.Appearance.BackColor = Color.FromArgb(255, 226, 214);
                    e.Appearance.ForeColor = Color.FromArgb(160, 40, 20);
                }
            };

            var split = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Horizontal, SplitterDistance = 330 };
            _requests.Dock = DockStyle.Fill;
            _lines.Dock = DockStyle.Fill;
            split.Panel1.Controls.Add(_requests);
            split.Panel2.Controls.Add(_lines);
            Controls.Add(split);
            Controls.Add(bar);
        }

        private static void StyleView(GridView view)
        {
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ColumnAutoWidth = false;
        }

        private static decimal Dec(object value)
        {
            return value == null || value == DBNull.Value ? 0m : Convert.ToDecimal(value);
        }

        private string StatusFilter()
        {
            switch (_status.SelectedIndex)
            {
                case 1: return "ISSUED";
                case 2: return "CANCELLED";
                case 3: return "ALL";
                default: return null; // đang mở
            }
        }

        private void LoadRequests()
        {
            try
            {
                long keep = FocusedRequestId();
                DataTable table = _service.List(_site, StatusFilter());
                _requests.DataSource = table;
                Configure(_requestView, new[,]
                {
                    { "RequestNo", "Số phiếu", "140" }, { "Status", "Trạng thái", "130" }, { "PlanNo", "Kế hoạch", "150" },
                    { "ProductPartNo", "Mã sản phẩm", "140" }, { "ProductDescription", "Tên sản phẩm", "240" },
                    { "ProductionLineCode", "Chuyền", "90" }, { "LineCount", "Số mã LK", "80" },
                    { "RequestedQty", "SL yêu cầu", "100" }, { "IssuedQty", "Đã cấp", "90" }, { "OpenQty", "Còn lại", "90" },
                    { "NeededAtUtc", "Cần lúc", "130" }, { "RequestedBy", "Người yêu cầu", "130" },
                    { "RequestedAtUtc", "Gửi lúc", "130" }, { "Note", "Ghi chú", "200" }
                });
                if (keep > 0)
                    for (int i = 0; i < _requestView.RowCount; i++)
                    {
                        var row = _requestView.GetDataRow(i);
                        if (row != null && Convert.ToInt64(row["ComponentRequestId"]) == keep) { _requestView.FocusedRowHandle = i; break; }
                    }
                _loadedLinesFor = 0;
                UpdateButtons();
                LoadLines();
                _info.Text = table.Rows.Count + " phiếu. Cập nhật " + DateTime.Now.ToString("HH:mm:ss") +
                    " · kho cấp PART → WIP ở màn hình Yêu cầu / Xuất linh kiện.";
            }
            catch (Exception ex)
            {
                _info.Text = "Không tải được phiếu yêu cầu: " + ex.Message + " (đã chạy migration 183?)";
            }
        }

        private void LoadLines()
        {
            long id = FocusedRequestId();
            if (id == _loadedLinesFor) return;
            _loadedLinesFor = id;
            if (id <= 0) { _lines.DataSource = null; return; }
            try
            {
                _lines.DataSource = _service.GetLines(_site, id);
                Configure(_lineView, new[,]
                {
                    { "ComponentPartNo", "Mã linh kiện", "160" }, { "ComponentDescription", "Tên linh kiện", "260" },
                    { "OperationNo", "Công đoạn", "90" }, { "RequestedQty", "SL yêu cầu", "100" },
                    { "IssuedQty", "Đã cấp", "100" }, { "OpenQty", "Còn lại", "100" },
                    { "PartStockQty", "Tồn kho PART", "110" }, { "UomCode", "ĐVT", "60" }
                });
                foreach (var name in new[] { "RequestedQty", "IssuedQty", "OpenQty", "PartStockQty" })
                {
                    var col = _lineView.Columns[name];
                    if (col == null) continue;
                    col.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                    col.DisplayFormat.FormatString = "#,##0.####";
                    if (name != "PartStockQty" && col.Summary.Count == 0)
                        col.Summary.Add(DevExpress.Data.SummaryItemType.Sum, name, "{0:#,##0.####}");
                }
            }
            catch (Exception ex) { _info.Text = "Không tải được dòng linh kiện: " + ex.Message; }
        }

        private static void Configure(GridView view, string[,] layout)
        {
            foreach (GridColumn column in view.Columns) column.Visible = false;
            for (int i = 0; i < layout.GetLength(0); i++)
            {
                var column = view.Columns[layout[i, 0]];
                if (column == null) continue;
                column.Caption = layout[i, 1];
                column.Width = int.Parse(layout[i, 2]);
                column.Visible = true;
                column.VisibleIndex = i;
                if (layout[i, 0].EndsWith("Qty") && layout[i, 0] != "PartStockQty")
                {
                    column.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
                    column.DisplayFormat.FormatString = "#,##0.####";
                }
                if (layout[i, 0].EndsWith("AtUtc"))
                {
                    column.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                    column.DisplayFormat.FormatString = "dd/MM/yyyy HH:mm";
                }
            }
        }

        private DataRow FocusedRequest() { return _requestView.GetFocusedDataRow(); }

        private long FocusedRequestId()
        {
            var row = FocusedRequest();
            return row == null || row["ComponentRequestId"] == DBNull.Value ? 0 : Convert.ToInt64(row["ComponentRequestId"]);
        }

        private void UpdateButtons()
        {
            var row = FocusedRequest();
            bool canCancel = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "CREATE");
            _cancel.Enabled = canCancel && row != null && Convert.ToString(row["Status"]) == "REQUESTED";
        }

        /// <summary>Mỗi ngày sản xuất in 1 danh sách phiếu yêu cầu theo chuyền gửi kho Linh kiện (QR = số phiếu).</summary>
        private void PrintDailyList()
        {
            using (var dlg = new XtraForm())
            {
                dlg.Text = "In danh sách phiếu yêu cầu linh kiện";
                dlg.StartPosition = FormStartPosition.CenterParent;
                dlg.FormBorderStyle = FormBorderStyle.FixedDialog;
                dlg.MaximizeBox = false; dlg.MinimizeBox = false;
                dlg.ClientSize = new Size(360, 170);
                var fromEdit = new DateEdit { Location = new Point(110, 14), Width = 230 };
                var to = new DateEdit { Location = new Point(110, 48), Width = 230 };
                var line = new TextEdit { Location = new Point(110, 82), Width = 230 };
                fromEdit.EditValue = DateTime.Today; to.EditValue = DateTime.Today;
                var ok = new SimpleButton { Text = "XEM / IN", Location = new Point(110, 124), Width = 110, DialogResult = DialogResult.OK };
                var cancel = new SimpleButton { Text = "ĐÓNG", Location = new Point(230, 124), Width = 110, DialogResult = DialogResult.Cancel };
                dlg.Controls.Add(new LabelControl { Text = "Từ ngày yêu cầu", Location = new Point(14, 18) });
                dlg.Controls.Add(new LabelControl { Text = "Đến ngày", Location = new Point(14, 52) });
                dlg.Controls.Add(new LabelControl { Text = "Chuyền (trống = tất cả)", Location = new Point(14, 86), AutoSizeMode = LabelAutoSizeMode.None, Width = 94 });
                dlg.Controls.AddRange(new Control[] { fromEdit, to, line, ok, cancel });
                dlg.AcceptButton = ok; dlg.CancelButton = cancel;
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                DateTime d1 = Convert.ToDateTime(fromEdit.EditValue ?? DateTime.Today);
                DateTime d2 = Convert.ToDateTime(to.EditValue ?? d1);
                string user = UserSession.Current != null ? (UserSession.Current.DisplayName ?? UserSession.Current.UserName) : string.Empty;
                PCTP.Modules.KhoLinhKien.ComponentSlipPrinter.PrintDailyRequestList(this, _site, d1, d2, line.Text, user);
            }
        }

        private void CancelSelected()
        {
            var row = FocusedRequest();
            if (row == null) return;
            string no = Convert.ToString(row["RequestNo"]);
            string reason = XtraInputBox.Show("Lý do hủy phiếu " + no + ":", "Hủy yêu cầu linh kiện", string.Empty);
            if (string.IsNullOrWhiteSpace(reason)) return;
            try
            {
                _service.Cancel(_site, Convert.ToInt64(row["ComponentRequestId"]), reason);
                LoadRequests();
                XtraMessageBox.Show(this,
                    "Đã hủy phiếu " + no + ". Hủy phiếu không làm giảm nhu cầu BOM: phần thiếu vẫn còn cho đến khi được cấp.\n" +
                    "Mã NO_TRACK không gửi yêu cầu lại; kho cấp ở màn Chứng từ kho linh kiện (xem cột \"Cách cấp\" trên Control Tower).",
                    Text, MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
