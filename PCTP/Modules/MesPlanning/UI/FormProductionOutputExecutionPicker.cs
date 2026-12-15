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
    /// <summary>Chọn một lần hoàn thành công đoạn cuối của LOT để mở đúng phân chia/bàn giao tương ứng.</summary>
    internal sealed class FormProductionOutputExecutionPicker : XtraForm
    {
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());

        public DataRow SelectedRow
        {
            get { return _view.GetFocusedDataRow(); }
        }

        public FormProductionOutputExecutionPicker(DataTable executions)
        {
            if (executions == null) throw new ArgumentNullException(nameof(executions));
            Text = "Lịch sử các lần hoàn thành / bàn giao thành phẩm";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(980, 520);
            MinimumSize = new Size(780, 420);

            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _grid.DataSource = executions;
            _view.OptionsBehavior.Editable = false;
            _view.OptionsSelection.EnableAppearanceFocusedCell = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ShowIndicator = true;
            _view.PopulateColumns();
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in _view.Columns)
                column.Visible = false;

            Configure("OperationExecutionId", "Lần hoàn thành #", 125, "N0");
            Configure("GoodQty", "Sản lượng OK", 110, "N3");
            Configure("DistributionId", "Mã phân chia", 105, "N0");
            Configure("AllocatedQty", "Đã phân chia", 105, "N3");
            Configure("WipRemainderQty", "Còn tại WIP", 105, "N3");
            Configure("DistributionStatus", "Trạng thái phân chia", 145, null);
            Configure("HandedOverAtUtc", "Bàn giao lúc (UTC)", 155, "dd/MM/yyyy HH:mm:ss");
            Configure("HandedOverBy", "Người bàn giao", 140, null);

            var actions = new FlowLayoutPanel
            {
                Dock = DockStyle.Bottom,
                Height = 52,
                FlowDirection = FlowDirection.RightToLeft,
                Padding = new Padding(8),
                WrapContents = false
            };
            var close = new SimpleButton { Text = "Đóng", Width = 100, Height = 32, DialogResult = DialogResult.Cancel };
            var open = new SimpleButton { Text = "Mở lần đã chọn", Width = 150, Height = 32 };
            open.Click += (s, e) => OpenSelected();
            close.Click += (s, e) => Close();
            actions.Controls.Add(close);
            actions.Controls.Add(open);
            Controls.Add(_grid);
            Controls.Add(actions);
            AcceptButton = open;
            CancelButton = close;

            _view.DoubleClick += (s, e) => OpenSelected();
            if (_view.DataRowCount > 0) _view.FocusedRowHandle = 0;
        }

        private void Configure(string field, string caption, int width, string format)
        {
            var column = _view.Columns[field];
            if (column == null) return;
            column.Caption = caption;
            column.Visible = true;
            column.Width = width;
            if (!string.IsNullOrWhiteSpace(format))
                column.DisplayFormat.FormatString = format;
        }

        private void OpenSelected()
        {
            if (SelectedRow == null)
            {
                XtraMessageBox.Show(this, "Chọn một lần hoàn thành để mở chi tiết.", "Chưa chọn lần hoàn thành",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            DialogResult = DialogResult.OK;
            Close();
        }
    }
}
