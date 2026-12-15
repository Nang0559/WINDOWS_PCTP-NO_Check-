using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Điều hành sản xuất rà soát thiếu hụt trước khi gửi ComponentRequest sang kho.
    /// Chỉ số lượng duyệt và lý do điều chỉnh được sửa; BOM và số tồn luôn chỉ đọc.
    /// </summary>
    public sealed class FormComponentDemandReviewDialog : XtraForm
    {
        private readonly string _siteCode;
        private readonly long _reviewId;
        private readonly IComponentRequestService _service;
        private readonly DataTable _rows;
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly DateEdit _neededAt = new DateEdit();
        private readonly MemoEdit _note = new MemoEdit();
        private readonly LabelControl _hint = new LabelControl();
        private readonly SimpleButton _submit = new SimpleButton();
        private readonly SimpleButton _cancel = new SimpleButton();

        public string ResultMessage { get; private set; }

        public FormComponentDemandReviewDialog(string siteCode, DataTable reviewRows, IComponentRequestService service)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", nameof(siteCode));
            if (reviewRows == null || reviewRows.Rows.Count == 0) throw new ArgumentException("Không có dòng nhu cầu để rà soát.", nameof(reviewRows));
            _siteCode = siteCode.Trim();
            _rows = reviewRows;
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _reviewId = Convert.ToInt64(_rows.Rows[0]["ComponentDemandReviewId"]);

            Text = "Rà soát và xác nhận yêu cầu linh kiện - " + _siteCode;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1180, 700);
            MinimumSize = new Size(920, 560);
            BuildUi();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 4, Padding = new Padding(10) };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 76));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));

            _hint.Text = "Kiểm tra số thiếu theo BOM và WIP. Có thể giảm số lượng gửi kho; phần chưa yêu cầu sẽ được giữ lại để rà soát ở đợt tiếp theo. Khi gửi, SQL sẽ tính lại tồn WIP và request đang mở.";
            _hint.Dock = DockStyle.Fill;
            _hint.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _hint.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            root.Controls.Add(_hint, 0, 0);

            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.OptionsBehavior.Editable = true;
            _view.OptionsBehavior.EditorShowMode = DevExpress.Utils.EditorShowMode.Click;
            _view.CellValueChanged += (s, e) =>
            {
                if (e.Column.FieldName == "ApprovedQty" || e.Column.FieldName == "AdjustmentReason")
                    _view.RefreshRow(e.RowHandle);
            };
            _view.RowStyle += (s, e) =>
            {
                // Dòng nhu cầu có nguồn từ BTP VIRTUAL (cột chỉ có sau migration 191): nền xanh nhạt.
                if (e.RowHandle < 0 || _view.Columns["VirtualParentPartNos"] == null) return;
                if (string.IsNullOrWhiteSpace(Convert.ToString(_view.GetRowCellValue(e.RowHandle, "VirtualParentPartNos")))) return;
                e.Appearance.BackColor = System.Drawing.Color.FromArgb(232, 240, 253);
                e.Appearance.Options.UseBackColor = true;
            };
            _grid.DataSource = _rows;
            ConfigureColumns();
            root.Controls.Add(_grid, 0, 1);

            var meta = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2, Padding = new Padding(0, 6, 0, 0) };
            meta.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 150));
            meta.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            meta.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
            meta.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            meta.Controls.Add(new LabelControl { Text = "Thời điểm cần hàng:", Dock = DockStyle.Fill, AutoSizeMode = DevExpress.XtraEditors.LabelAutoSizeMode.None }, 0, 0);
            _neededAt.Dock = DockStyle.Left;
            _neededAt.Width = 220;
            _neededAt.Properties.DisplayFormat.FormatString = "dd/MM/yyyy";
            _neededAt.Properties.EditFormat.FormatString = "dd/MM/yyyy";
            _neededAt.Properties.Mask.EditMask = "dd/MM/yyyy";
            meta.Controls.Add(_neededAt, 1, 0);
            meta.Controls.Add(new LabelControl { Text = "Ghi chú gửi kho:", Dock = DockStyle.Fill, AutoSizeMode = DevExpress.XtraEditors.LabelAutoSizeMode.None }, 0, 1);
            _note.Dock = DockStyle.Fill;
            meta.Controls.Add(_note, 1, 1);
            root.Controls.Add(meta, 0, 2);

            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false, Padding = new Padding(0, 6, 0, 0) };
            _submit.Text = "XÁC NHẬN VÀ GỬI KHO";
            _submit.Width = 190;
            _submit.Height = 32;
            _submit.Click += SubmitClick;
            _cancel.Text = "ĐÓNG";
            _cancel.Width = 100;
            _cancel.Height = 32;
            _cancel.DialogResult = DialogResult.Cancel;
            buttons.Controls.Add(_submit);
            buttons.Controls.Add(_cancel);
            root.Controls.Add(buttons, 0, 3);

            Controls.Add(root);
            CancelButton = _cancel;
            AcceptButton = _submit;
        }

        private void ConfigureColumns()
        {
            SetColumn("SiteCode", "Site", 70, false);
            SetColumn("ComponentDemandReviewId", "Review ID", 85, false);
            SetColumn("ReviewNo", "Đợt rà soát", 90, false);
            SetColumn("ComponentPartNo", "Mã linh kiện", 150, false);
            SetColumn("ComponentDescription", "Tên linh kiện", 230, false);
            SetColumn("VirtualParentPartNos", "BTP ảo (nguồn bung BOM)", 150, false);
            var virtualColumn = _view.Columns["VirtualParentPartNos"];
            var descriptionColumn = _view.Columns["ComponentDescription"];
            if (virtualColumn != null && descriptionColumn != null) virtualColumn.VisibleIndex = descriptionColumn.VisibleIndex + 1;
            SetColumn("UomCode", "ĐVT", 65, false);
            SetColumn("RequiredQtyAtReview", "Nhu cầu BOM", 110, false);
            SetColumn("WipAvailableQtyAtReview", "Tồn WIP", 100, false);
            SetColumn("OutstandingQtyAtReview", "Thiếu tại lúc rà soát", 135, false);
            SetColumn("ApprovedQty", "SL xác nhận gửi kho", 145, true);
            SetColumn("AdjustmentReason", "Lý do điều chỉnh", 220, true);
            SetColumn("ComponentDemandReviewLineId", "Review line ID", 110, false);
            SetColumn("ComponentDemandLineId", "Demand line ID", 110, false);
            SetColumn("SubmittedQty", "Đã gửi", 85, false);
            foreach (var name in new[] { "RequiredQtyAtReview", "WipAvailableQtyAtReview", "OutstandingQtyAtReview", "ApprovedQty", "SubmittedQty" })
            {
                var c = _view.Columns[name];
                if (c != null) { c.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric; c.DisplayFormat.FormatString = "#,##0.####"; }
            }
            _view.BestFitColumns();
        }

        private void SetColumn(string field, string caption, int width, bool editable)
        {
            var column = _view.Columns[field];
            if (column == null) return;
            column.Caption = caption;
            column.Width = width;
            column.OptionsColumn.AllowEdit = editable;
            column.OptionsColumn.ReadOnly = !editable;
        }

        private void SubmitClick(object sender, EventArgs e)
        {
            try
            {
                _view.PostEditor();
                _view.UpdateCurrentRow();
                foreach (DataRow row in _rows.Rows)
                {
                    long lineId = Convert.ToInt64(row["ComponentDemandReviewLineId"]);
                    decimal qty = row["ApprovedQty"] == DBNull.Value ? 0m : Convert.ToDecimal(row["ApprovedQty"]);
                    string reason = row["AdjustmentReason"] == DBNull.Value ? null : Convert.ToString(row["AdjustmentReason"]);
                    _service.SetReviewLine(_siteCode, lineId, qty, reason);
                }

                DateTime? neededAt = _neededAt.EditValue == null || _neededAt.EditValue == DBNull.Value
                    ? (DateTime?)null : Convert.ToDateTime(_neededAt.EditValue);
                DataTable result = _service.SubmitReview(_siteCode, _reviewId, neededAt, _note.Text);
                if (result == null || result.Rows.Count == 0)
                    throw new InvalidOperationException("Không nhận được kết quả ComponentRequest sau khi gửi.");
                DataRow sent = result.Rows[0];
                ResultMessage = "Đã xác nhận và gửi " + Convert.ToString(sent["RequestNo"]) +
                    " | " + Convert.ToString(sent["LineCount"]) + " mã linh kiện | tổng " +
                    Convert.ToDecimal(sent["TotalQty"]).ToString("N3") +
                    ". Phần thiếu chưa duyệt sẽ được rà soát ở đợt cấp tiếp theo.";
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "Gửi yêu cầu linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
