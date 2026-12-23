using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.Utils;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Base;
using DevExpress.XtraGrid.Views.Grid;

namespace PCTP.Shared.MesControls
{
    /// <summary>Reusable read-only workflow event timeline. It never loads data or performs transitions.</summary>
    public sealed class FvnWorkflowTimelineControl : XtraUserControl
    {
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view;
        private readonly LabelControl _message = new LabelControl();
        private readonly TextEdit _correlationId = new TextEdit();
        private readonly TextEdit _statusTransition = new TextEdit();
        private readonly MemoEdit _reason = new MemoEdit();

        public FvnWorkflowTimelineControl()
        {
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsBehavior.ReadOnly = true;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.HorzScrollVisibility = ScrollVisibility.Auto;
            _view.OptionsSelection.MultiSelect = false;
            _view.OptionsSelection.EnableAppearanceFocusedCell = false;
            _view.FocusedRowChanged += ViewFocusedRowChanged;
            _view.RowCellStyle += ViewRowCellStyle;

            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                ColumnCount = 1,
                RowCount = 3,
                Padding = new Padding(0),
                Margin = new Padding(0)
            };
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 98));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));

            var details = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                ColumnCount = 4,
                RowCount = 2,
                Padding = new Padding(8, 4, 8, 4),
                BackColor = Color.FromArgb(248, 250, 252),
                Margin = new Padding(0)
            };
            details.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 108));
            details.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            details.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 112));
            details.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            details.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));
            details.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            _correlationId.Dock = DockStyle.Fill;
            _correlationId.Properties.ReadOnly = true;
            _correlationId.Properties.NullValuePrompt = "Chọn một sự kiện";
            _statusTransition.Dock = DockStyle.Fill;
            _statusTransition.Properties.ReadOnly = true;
            _reason.Dock = DockStyle.Fill;
            _reason.Properties.ReadOnly = true;
            _reason.Properties.ScrollBars = ScrollBars.Vertical;
            _reason.Properties.NullValuePrompt = "Không có lý do";

            details.Controls.Add(new LabelControl { Text = "Correlation Id", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 0);
            details.Controls.Add(_correlationId, 1, 0);
            details.Controls.Add(new LabelControl { Text = "Trạng thái", AutoSize = true, Anchor = AnchorStyles.Left }, 2, 0);
            details.Controls.Add(_statusTransition, 3, 0);
            details.Controls.Add(new LabelControl { Text = "Lý do", AutoSize = true, Anchor = AnchorStyles.Left | AnchorStyles.Top, Padding = new Padding(0, 6, 0, 0) }, 0, 1);
            details.Controls.Add(_reason, 1, 1);
            details.SetColumnSpan(_reason, 3);

            _message.Dock = DockStyle.Fill;
            _message.Padding = new Padding(6, 0, 0, 0);
            _message.Appearance.TextOptions.VAlignment = VertAlignment.Center;
            _message.Appearance.ForeColor = Color.FromArgb(75, 85, 99);

            root.Controls.Add(_grid, 0, 0);
            root.Controls.Add(details, 0, 1);
            root.Controls.Add(_message, 0, 2);
            Controls.Add(root);
        }

        public string SelectedCorrelationId
        {
            get { return Convert.ToString(_correlationId.EditValue).Trim(); }
        }

        public void Bind(DataTable events, string entityType, long entityId)
        {
            _grid.DataSource = events ?? new DataTable();
            ConfigureColumns();
            var type = (entityType ?? string.Empty).Trim().ToUpperInvariant();
            _message.Text = "Đã tải " + _view.RowCount.ToString("N0") + " sự kiện " + type + " #" + entityId + ".";
            if (_view.DataRowCount > 0) _view.FocusedRowHandle = _view.GetVisibleRowHandle(0);
            else ClearDetails();
        }

        public void Clear(string message)
        {
            _grid.DataSource = null;
            ClearDetails();
            _message.Text = (message ?? string.Empty).Trim();
        }

        private void ConfigureColumns()
        {
            _view.PopulateColumns();
            FvnGridLocalizer.Apply(_view);
            HideColumn("CorrelationId");
            HideColumn("Reason");
            HideColumn("EntityId");
            HideColumn("RelatedId");
            HideColumn("ProcessCode");

            SetCaption("WorkflowEventId", "Mã sự kiện workflow");
            SetCaption("EntityType", "Đối tượng");
            SetCaption("FromStatus", "Trạng thái từ");
            SetCaption("ToStatus", "Trạng thái đến");

            var occurred = _view.Columns.ColumnByFieldName("OccurredAtUtc");
            if (occurred != null)
            {
                occurred.Caption = "Thời điểm sự kiện (UTC)";
                occurred.DisplayFormat.FormatType = FormatType.DateTime;
                occurred.DisplayFormat.FormatString = "dd/MM/yyyy HH:mm:ss 'UTC'";
            }

            _view.BestFitColumns();
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in _view.Columns)
            {
                if (!column.Visible) continue;
                int minimum = string.Equals(column.FieldName, "OccurredAtUtc", StringComparison.OrdinalIgnoreCase) ? 170 : 84;
                int maximum = string.Equals(column.FieldName, "ActionName", StringComparison.OrdinalIgnoreCase) ? 150 : 220;
                column.Width = Math.Max(minimum, Math.Min(maximum, column.Width));
            }
            _view.HorzScrollVisibility = ScrollVisibility.Auto;
            FvnGridLocalizer.Apply(_view);
        }

        private void HideColumn(string fieldName)
        {
            var column = _view.Columns.ColumnByFieldName(fieldName);
            if (column != null) column.Visible = false;
        }

        private void SetCaption(string fieldName, string caption)
        {
            var column = _view.Columns.ColumnByFieldName(fieldName);
            if (column != null) column.Caption = caption;
        }

        private void ViewFocusedRowChanged(object sender, FocusedRowChangedEventArgs e)
        {
            var row = _view.GetDataRow(e.FocusedRowHandle);
            if (row == null)
            {
                ClearDetails();
                return;
            }

            _correlationId.Text = ReadValue(row, "CorrelationId");
            _reason.Text = ReadValue(row, "Reason");
            string from = ReadValue(row, "FromStatus");
            string to = ReadValue(row, "ToStatus");
            _statusTransition.Text = from + "  →  " + to;
        }

        private void ViewRowCellStyle(object sender, RowCellStyleEventArgs e)
        {
            if (!string.Equals(e.Column.FieldName, "ActionName", StringComparison.OrdinalIgnoreCase)) return;
            string action = Convert.ToString(e.CellValue).Trim();
            if (string.Equals(action, "FIRM", StringComparison.OrdinalIgnoreCase))
            {
                e.Appearance.BackColor = Color.FromArgb(220, 252, 231);
                e.Appearance.ForeColor = Color.FromArgb(22, 101, 52);
            }
            else if (string.Equals(action, "VALIDATE", StringComparison.OrdinalIgnoreCase))
            {
                e.Appearance.BackColor = Color.FromArgb(219, 234, 254);
                e.Appearance.ForeColor = Color.FromArgb(30, 64, 175);
            }
        }

        private static string ReadValue(DataRow row, string name)
        {
            return row.Table.Columns.Contains(name) && row[name] != DBNull.Value
                ? Convert.ToString(row[name]).Trim()
                : string.Empty;
        }

        private void ClearDetails()
        {
            _correlationId.Text = string.Empty;
            _statusTransition.Text = string.Empty;
            _reason.Text = string.Empty;
        }
    }
}
